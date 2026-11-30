// Standalone controlled-network experiment. Uses the production canvas/store;
// this supplements, and cannot replace, real-main-application CDN captures.
import AppKit
import ImageIO
import QuartzCore

private final class LoadingBenchmarkProtocol: URLProtocol, @unchecked Sendable {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var small = Data(), large = Data(), bytes = 0, calls = 0, cancellations = 0
    }
    private static let state = State()
    private let lock = NSRecursiveLock()
    private var closed = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    static func prepare() {
        func jpeg(_ side: Int) -> Data {
            var pixels = [UInt8](repeating: 0, count: side * side * 4), random: UInt64 = 71
            for i in pixels.indices { random = random &* 6364136223846793005 &+ 1; pixels[i] = UInt8(truncatingIfNeeded: random >> 32) }
            return pixels.withUnsafeMutableBytes { data in
                let context = CGContext(data: data.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                let bytes = NSMutableData(), writer = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil)!
                CGImageDestinationAddImage(writer, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
                precondition(CGImageDestinationFinalize(writer)); return bytes as Data
            }
        }
        let small = jpeg(192), large = jpeg(1200)
        state.lock.withLock { state.small = small; state.large = large }
    }
    static func reset() { state.lock.withLock { state.bytes = 0; state.calls = 0; state.cancellations = 0 } }
    static var statistics: [String:Int] { state.lock.withLock { ["bytes": state.bytes, "requests": state.calls, "cancellations": state.cancellations] } }
    override func startLoading() {
        let small = request.url!.query?.contains("192y192") == true
        let data = Self.state.lock.withLock { Self.state.calls += 1; return small ? Self.state.small : Self.state.large }
        let delay = 0.06 + Double(data.count) / 450_000
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
            lock.withLock {
                guard !closed else { return }; closed = true
                Self.state.lock.withLock { Self.state.bytes += data.count }
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
            }
        }
    }
    override func stopLoading() { lock.withLock { if !closed { closed = true; Self.state.lock.withLock { Self.state.cancellations += 1 } } } }
}

@main struct CarouselLoadingBenchmark {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        LoadingBenchmarkProtocol.prepare()
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        let background = Int(ProcessInfo.processInfo.environment["SONO_BENCHMARK_BACKGROUND"] ?? "1") ?? 1
        var rounds: [[String:Any]] = []
        for round in 0..<5 {
            LoadingBenchmarkProtocol.reset(); BrowseDiagnostics.shared.begin()
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [LoadingBenchmarkProtocol.self]; config.urlCache = nil
            let session = URLSession(configuration: config)
            #if CAROUSEL_PREFETCH_EXPERIMENT
            let store = BrowseArtworkStore(session: session, backgroundLimit: background)
            #else
            let store = BrowseArtworkStore(session: session)
            #endif
            let browser = MusicBrowser(); browser.setLayout(.carousel)
            browser.switchSource("playlist/controlled-\(round)", intent: .root)
            let folder = UUID(), tracks = (0..<1376).map { index in
                LocalTrack(id: "controlled-\(index)", folderID: folder, url: URL(fileURLWithPath: "/\(index).wav"), title: "Track \(index)", artist: "Test", album: "", duration: 10,
                           coverURL: URL(string: "https://p3.music.126.net/controlled-\(index)")!, playable: true)
            }
            let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), artworkStore: store)
            let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
            scene.configure(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in })
            let start = CACurrentMediaTime()
            scene.validationCarouselJump(to: 1318)
            var firstCenter: Double?, allReal: Double?, allHD: Double?, gapEnd: Double?, maximumGap = 0
            while CACurrentMediaTime() - start < 10 {
                let elapsed = CACurrentMediaTime() - start, snapshot = scene.validationSnapshot()
                let visible = snapshot.frames.filter { $0.value.intersects(scene.bounds) }.keys.sorted { Int($0.split(separator: "-").last!)! < Int($1.split(separator: "-").last!)! }
                if firstCenter == nil && snapshot.loadedPixels["controlled-1318", default: 0] > 0 { firstCenter = elapsed }
                var run = 0, gap = 0
                for id in visible { run = snapshot.loadedPixels[id, default: 0] > 0 ? 0 : run + 1; gap = max(gap, run) }
                maximumGap = max(maximumGap, gap)
                if gap >= 2 { gapEnd = elapsed }
                if allReal == nil && !visible.isEmpty && visible.allSatisfy({ snapshot.loadedPixels[$0, default: 0] > 0 }) { allReal = elapsed }
                if allHD == nil && !visible.isEmpty && visible.allSatisfy({ snapshot.loadedPixels[$0, default: 0] >= snapshot.requestedPixels[$0, default: 1] }) { allHD = elapsed }
                if let allHD, elapsed > allHD + 1 { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
            let row: [String:Any] = ["round": round + 1, "centerMs": firstCenter.map { $0 * 1000 } as Any? ?? NSNull(), "real95Ms": allReal.map { $0 * 1000 } as Any? ?? NSNull(), "hdMs": allHD.map { $0 * 1000 } as Any? ?? NSNull(), "continuousGapMs": (gapEnd ?? 0) * 1000, "maximumGap": maximumGap, "network": LoadingBenchmarkProtocol.statistics, "peakRSSMiB": Double(usage.ru_maxrss) / 1048576, "diagnostics": BrowseDiagnostics.shared.report()]
            rounds.append(row); scene.dispose(); window.close(); session.invalidateAndCancel()
            print("round \(round+1): real \(String(describing: allReal)), HD \(String(describing: allHD))")
        }
        let report: [String:Any] = ["backgroundLimit": background, "boundary": "Controlled 60ms request latency plus encoded bytes / 450000 bytes/sec, real ImageIO decoding, production canvas/store; not real CDN or actual FPS", "rounds": rounds]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted,.sortedKeys]).write(to: output)
    }
}
