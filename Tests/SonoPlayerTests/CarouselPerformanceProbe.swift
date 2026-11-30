// Standalone production-canvas comparison, compiled by run-carousel-probe.py.
import AppKit
import ImageIO
import QuartzCore
import Darwin

@main
struct CarouselPerformanceProbe {
    @MainActor static func main() async throws {
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        let root = output.deletingLastPathComponent().appendingPathComponent("carousel-fixtures-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let app = NSApplication.shared; app.setActivationPolicy(.regular)
        var reports: [[String: Any]] = []
        func resources() -> [String: Double] {
            var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
            return ["cpuSeconds": Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6,
                    "processPeakRSSMiB": Double(usage.ru_maxrss) / 1048576]
        }
        for round in 1...3 {
            var covers: [URL] = []
            for index in 0..<64 {
                let url = root.appendingPathComponent("r\(round)-\(index).jpg")
                let context = CGContext(data: nil, width: 1200, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                context.setFillColor(CGColor(red: Double(index % 7) / 7, green: Double(index % 5) / 5, blue: 0.6, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
                let writer = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
                CGImageDestinationAddImage(writer, context.makeImage()!, nil)
                guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
                covers.append(url)
            }
            let folder = UUID(), size = CGSize(width: 1440, height: 900)
            let tracks = (0..<1376).map { i in
                LocalTrack(id: "probe-\(i)", folderID: folder, url: root.appendingPathComponent("\(i).wav"),
                           title: "Carousel \(i)", artist: "Controlled", album: "", duration: 10, coverURL: covers[i % 64], playable: true)
            }
            let browser = MusicBrowser(); browser.setLayout(.carousel)
            browser.switchSource("playlist/carousel-probe", intent: .root)
            let store = BrowseArtworkStore()
            BrowseDiagnostics.shared.begin()
            let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: size), artworkStore: store)
            let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.title = "Sono — carousel performance"
            window.contentView = scene; window.makeKeyAndOrderFront(nil); app.activate()
            guard let screen = window.screen, screen.maximumFramesPerSecond > 0 else { throw CocoaError(.featureUnsupported) }
            scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
            let deadline = CACurrentMediaTime() + 15
            while scene.validationSnapshot().phase != "idle" {
                guard CACurrentMediaTime() < deadline else { throw CocoaError(.coderReadCorrupt) }
                try await Task.sleep(for: .milliseconds(10))
            }
            scene.validationInterruptLayout()
            func route() async throws {
                scene.validationScroll(delta: 0, precise: true, phase: .began)
                for frame in 0..<180 {
                    scene.validationScroll(delta: frame < 90 ? -24 : 24, precise: true, phase: .changed)
                    try await Task.sleep(for: .seconds(1.0 / 120))
                }
                scene.validationScroll(delta: 0, precise: true, phase: .ended)
                try await Task.sleep(for: .milliseconds(450))
            }
            try await route() // Warm the exact route, including return/culling.
            for scenario in ["warm-return", "new-region"] {
                if scenario == "new-region" { scene.validationCarouselJump(to: 35) }
                let before = resources()
                BrowseDiagnostics.shared.begin(metadata: ["scenario": scenario, "round": String(round), "tracks": "1376", "screenMaxFPS": String(screen.maximumFramesPerSecond),
                    "backingScale": String(describing: window.backingScaleFactor), "cache": "fresh store per round; warm exact route; new region has new local resource identities; OS disk cache not purged"])
                try await route()
                var report = BrowseDiagnostics.shared.report(frameBudgetMs: screen.minimumRefreshInterval * 1000)
                let counts = report["counts"] as? [String: Int] ?? [:]
                guard counts["scene.render", default: 0] > 100 else { throw CocoaError(.coderReadCorrupt) }
                let after = resources()
                report["cpuSeconds"] = after["cpuSeconds"]! - before["cpuSeconds"]!
                report["processPeakRSSMiB"] = after["processPeakRSSMiB"]
                let snapshot = scene.validationSnapshot()
                report["hiddenWithDecodedImage"] = snapshot.frames.filter { id, rect in rect.intersects(scene.bounds) && snapshot.loadedPixels[id, default: 0] > 0 && snapshot.hidden[id] == true }.count
                reports.append(report)
                print("CAROUSEL_PROBE \(round) \(scenario)")
            }
            scene.dispose(); window.close()
        }
        let data = try JSONSerialization.data(withJSONObject: ["runs": reports,
            "boundary": "Production CALayer canvas; 1376 controlled metadata records and 64 local covers; scripted native input; CPU spans and display callbacks are not GPU presentation or physical trackpad latency"], options: [.prettyPrinted, .sortedKeys])
        try data.write(to: output, options: .atomic)
    }
}
