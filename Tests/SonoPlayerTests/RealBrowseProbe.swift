// Standalone real-cover probe. The runner injects only the artwork store into
// a saved copy of BrowseCanvas; all scene and loader logic stays production code.
import AppKit
import CryptoKit
import ImageIO
import Darwin

@MainActor enum ProbeContext {
    static var artwork = BrowseArtworkStore()
}

private final class RealCoverProtocol: URLProtocol, @unchecked Sendable {
    private final class RecordingState: @unchecked Sendable {
        let lock = NSLock()
        var active = 0
    }
    private static let recording = RecordingState()
    static var activeRecordings: Int { recording.lock.withLock { recording.active } }
    private let state = NSLock()
    private var stopped = false
    private var transfer: URLSessionDataTask?
    static let network = URLSession(configuration: .ephemeral)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        parts.fragment = nil
        parts.queryItems = parts.queryItems?.filter { $0.name != "param" }
        let identity = parts.url!.absoluteString
        let hash = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SONO_REAL_CORPUS"]!)
        let file = root.appendingPathComponent(hash + ".jpg")
        let delay = Double(Int(hash.prefix(2), radix: 16)! % 180 + 70) / 1000
        if let bytes = try? Data(contentsOf: file) {
            BrowseDiagnostics.shared.count("replay.hit")
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in deliver(bytes) }
            return
        }
        guard ProcessInfo.processInfo.environment["SONO_REAL_MODE"] == "record" else {
            BrowseDiagnostics.shared.count("replay.missing")
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist)); return
        }
        parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "param", value: "1200y1200")]
        let request = URLRequest(url: parts.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        Self.recording.lock.withLock { Self.recording.active += 1 }
        let task = Self.network.dataTask(with: request) { [self] data, response, error in
            defer { Self.recording.lock.withLock { Self.recording.active -= 1 } }
            guard let data, let http = response as? HTTPURLResponse, http.statusCode == 200,
                  CGImageSourceCreateWithData(data as CFData, nil) != nil else {
                state.withLock { if !stopped { client?.urlProtocol(self, didFailWithError: error ?? URLError(.badServerResponse)) } }; return
            }
            try? data.write(to: file, options: .atomic)
            deliver(data)
        }
        state.withLock { self.transfer = task; if !stopped { task.resume() } }
    }
    private func deliver(_ data: Data) {
        state.withLock {
            guard !stopped else { return }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {
        state.withLock {
            stopped = true
            // Recording alone completes inbound sample collection after the scene
            // cancels a consumer. Replay never uses this network path.
            if ProcessInfo.processInfo.environment["SONO_REAL_MODE"] != "record" { transfer?.cancel() }
        }
    }
}

@main struct RealBrowseProbe {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        let output = URL(fileURLWithPath: args[2])
        let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
        let tracks = try JSONDecoder().decode([LocalTrack].self, from: data)
        let mode = ProcessInfo.processInfo.environment["SONO_REAL_MODE"] ?? "replay"
        NSApplication.shared.setActivationPolicy(.regular)
        let size = CGSize(width: 1440, height: 900)
        var results: [[String: Any]] = []
        for round in 1...5 {
            let config = URLSessionConfiguration.ephemeral
            if mode != "live" { config.protocolClasses = [RealCoverProtocol.self] }
            config.urlCache = nil
            let session = URLSession(configuration: config)
            ProbeContext.artwork = BrowseArtworkStore(session: session)
            let browser = MusicBrowser(); browser.setLayout(.wall)
            let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: size), artworkStore: ProbeContext.artwork)
            let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = "Sono — 真实歌单 1376 首 / 真实封面 " + mode + " / \(round)"
            window.contentView = scene; window.makeKeyAndOrderFront(nil); NSApplication.shared.activate()
            var usageBefore = rusage(); getrusage(RUSAGE_SELF, &usageBefore)
            BrowseDiagnostics.shared.begin(metadata: ["scenario": "real-covers-" + mode, "round": String(round), "tracks": String(tracks.count), "viewport": "1440x900", "cache": "new ephemeral HTTP session and bitmap store per round", "completion": "valid source bitmap delivered with no pending upgrade; original images may be smaller than requested pixels", "replay": "real 1200px CDN JPEGs; fixed per-resource 70...249ms response latency; no live-network gain assertion"])
            let started = CACurrentMediaTime()
            let metadataStart = BrowseDiagnostics.shared.start()
            browser.prepare(tracks: tracks, viewport: size)
            BrowseDiagnostics.shared.end("metadata.prepare", metadataStart)
            func configure() { scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in }) }
            configure()
            if mode == "record" && round == 1 { try screenshot(scene, output.deletingLastPathComponent().appendingPathComponent("real-covers-pending.png")) }
            let needed = scene.validationSnapshot().frames.filter { $0.value.intersects(scene.bounds) }.keys
            var first = false, firstScreen = false, opaque = false, demandsComplete = false
            repeat {
                let snap = scene.validationSnapshot()
                if !first && snap.loadedPixels.values.contains(where: { $0 > 0 }) {
                    first = true; BrowseDiagnostics.shared.record("cold.firstRealCover", (CACurrentMediaTime() - started) * 1000)
                    if mode == "record" && round == 1 { try screenshot(scene, output.deletingLastPathComponent().appendingPathComponent("real-covers-first.png")) }
                }
                if !firstScreen && needed.allSatisfy({ scene.validationResolvedArtwork.contains($0) }) {
                    firstScreen = true; BrowseDiagnostics.shared.record("cold.firstScreenRealCovers", (CACurrentMediaTime() - started) * 1000)
                }
                if !opaque && firstScreen && needed.allSatisfy({ snap.opacities[$0, default: 0] >= 0.95 }) {
                    opaque = true; BrowseDiagnostics.shared.record("cold.firstScreenOpaqueLayers", (CACurrentMediaTime() - started) * 1000)
                }
                if !demandsComplete && ProbeContext.artwork.validationPendingRequests == 0 {
                    demandsComplete = true; BrowseDiagnostics.shared.record("cold.allRequestedRealCovers", (CACurrentMediaTime() - started) * 1000)
                }
                try await Task.sleep(for: .milliseconds(8))
            } while (ProbeContext.artwork.validationPendingRequests > 0 || !opaque) && CACurrentMediaTime() - started < 45
            BrowseDiagnostics.shared.set("firstScreenCompleted", String(firstScreen))
            BrowseDiagnostics.shared.set("firstScreenOpaque", String(opaque))
            BrowseDiagnostics.shared.set("pendingAtDeadline", String(ProbeContext.artwork.validationPendingRequests))
            try await Task.sleep(for: .milliseconds(700))
            if round == 1 { try screenshot(scene, output.deletingLastPathComponent().appendingPathComponent("real-covers-loaded.png")) }
            // Separate movement from the variable wait for downloads/prefetch and
            // expensive validation snapshots. One core at full load is 100%.
            var movementUsageBefore = rusage(); getrusage(RUSAGE_SELF, &movementUsageBefore)
            let movementStarted = CACurrentMediaTime()
            for i in 0..<240 {
                let start = BrowseDiagnostics.shared.start()
                let event = NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: i % 80 < 40 ? 9 : -9, wheel2: i % 120 < 60 ? 18 : -18, wheel3: 0)!)!
                scene.scrollWheel(with: event)
                configure()
                BrowseDiagnostics.shared.end("input.realCoverWallEvent", start)
                try await Task.sleep(for: .seconds(1.0 / 240))
            }
            let movementSeconds = CACurrentMediaTime() - movementStarted
            var movementUsageAfter = rusage(); getrusage(RUSAGE_SELF, &movementUsageAfter)
            let movementCPUSeconds = Double(movementUsageAfter.ru_utime.tv_sec + movementUsageAfter.ru_stime.tv_sec - movementUsageBefore.ru_utime.tv_sec - movementUsageBefore.ru_stime.tv_sec) + Double(movementUsageAfter.ru_utime.tv_usec + movementUsageAfter.ru_stime.tv_usec - movementUsageBefore.ru_utime.tv_usec - movementUsageBefore.ru_stime.tv_usec) / 1_000_000
            _ = browser.captureView?()
            try await Task.sleep(for: .milliseconds(500))
            if round == 1 { try screenshot(scene, output.deletingLastPathComponent().appendingPathComponent("real-covers-pan.png")) }
            var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
            var report = BrowseDiagnostics.shared.report(frameBudgetMs: (window.screen?.minimumRefreshInterval ?? 1 / 60) * 1000)
            report["cpuSeconds"] = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec - usageBefore.ru_utime.tv_sec - usageBefore.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec - usageBefore.ru_utime.tv_usec - usageBefore.ru_stime.tv_usec) / 1_000_000
            report["peakRSSMiBProcessSoFar"] = Double(usage.ru_maxrss) / 1048576
            report["movement"] = ["inputEvents": 240, "seconds": movementSeconds, "cpuSeconds": movementCPUSeconds, "meanCPUPercent": 100 * movementCPUSeconds / movementSeconds,
                                  "boundary": "Production scene, synthetic input plus explicit configure; excludes initial loading/observation and final screenshots; includes display callbacks and concurrent work during movement"] as [String: Any]
            results.append(report)
            scene.dispose(); window.close(); session.invalidateAndCancel()
            print("REAL_COVER_PROBE \(mode) \(round) firstScreen=\(firstScreen)")
        }
        if mode == "record" {
            let deadline = CACurrentMediaTime() + 25
            while RealCoverProtocol.activeRecordings > 0 && CACurrentMediaTime() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        }
        try JSONSerialization.data(withJSONObject: ["runs": results, "boundary": "Real user playlist metadata and real CDN cover bitmaps, production canvas and loader. CPU assignment/display callbacks only; not GPU presentation. Metadata starts from saved complete page, not online pagination."], options: [.prettyPrinted, .sortedKeys]).write(to: output, options: .atomic)
    }
    @MainActor static func screenshot(_ scene: NSView, _ output: URL) throws {
        guard let bitmap = scene.bitmapImageRepForCachingDisplay(in: scene.bounds) else { return }
        scene.cacheDisplay(in: scene.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: output)
    }
}
