// Standalone entry point, compiled separately by run-cold-browse-probe.py.
import AppKit
import ImageIO
import QuartzCore
import Darwin

@main
struct ColdBrowseProbe {
    @MainActor static func main() async throws {
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        let root = output.deletingLastPathComponent().appendingPathComponent("cold-fixtures-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let app = NSApplication.shared; app.setActivationPolicy(.regular)
        var reports: [[String: Any]] = []
        func cpu() -> (seconds: Double, rss: Double) {
            var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
            return (Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000, Double(usage.ru_maxrss) / 1048576)
        }
        for round in 1...5 {
            var covers: [URL] = []
            for i in 0..<24 {
                let url = root.appendingPathComponent("\(round)-\(i).jpg")
                let context = CGContext(data: nil, width: 1800, height: 1800, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                context.setFillColor(CGColor(red: Double(i % 7) / 7, green: Double(i % 5) / 5, blue: 0.45, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1800, height: 1800))
                context.setFillColor(CGColor(gray: 0.8, alpha: 1)); context.fillEllipse(in: CGRect(x: i * 12, y: 250, width: 1100, height: 1100))
                let writer = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
                CGImageDestinationAddImage(writer, context.makeImage()!, nil)
                guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }; covers.append(url)
            }
            let tracks = (0..<1376).map { i in LocalTrack(id: "track-\(i)", folderID: UUID(), url: root.appendingPathComponent("song-\(i).wav"), title: "歌曲 \(i) · Controlled Artwork", artist: "Sono performance sample", album: "Sample", duration: 120, coverURL: i % 11 == 0 ? nil : covers[i % 24], playable: true) }
            let browser = MusicBrowser(); browser.setLayout(.wall)
            let size = CGSize(width: 1440, height: 900)
            BrowseDiagnostics.shared.begin(metadata: ["scenario": "fresh-canvas-local-bitmap-cold", "round": String(round), "tracks": "1376", "cache": "unique image URLs and a fresh canvas each round; OS disk cache not purged; default SVG warm after round one"])
            let before = cpu(), start = CACurrentMediaTime()
            let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: size))
            let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 30, y: 30), size: size), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.title = "Sono — fresh canvas cold covers"
            window.contentView = scene; window.makeKeyAndOrderFront(nil); app.activate()
            browser.prepare(tracks: tracks, viewport: size)
            scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
            var observedFirst = false
            repeat {
                let snapshot = BrowseDiagnostics.shared.report(stop: false)
                if !observedFirst, let counts = snapshot["counts"] as? [String: Int], counts["artwork.layerAssignment", default: 0] > 0 {
                    observedFirst = true; BrowseDiagnostics.shared.record("cold.firstObservedCover", (CACurrentMediaTime() - start) * 1000)
                }
                if BrowseArtworkStore.shared.validationPendingRequests == 0 { break }
                if CACurrentMediaTime() - start > 15 { throw CocoaError(.coderReadCorrupt) }
                try await Task.sleep(for: .milliseconds(8))
            } while true
            BrowseDiagnostics.shared.record("cold.allCoversAssignedCPU", (CACurrentMediaTime() - start) * 1000)
            try await Task.sleep(for: .milliseconds(150))
            let after = cpu(), budget = (window.screen?.minimumRefreshInterval ?? 1 / 60) * 1000
            var report = BrowseDiagnostics.shared.report(frameBudgetMs: budget)
            report["cpuSeconds"] = after.seconds - before.seconds
            report["peakRSSMiBProcessSoFar"] = after.rss
            reports.append(report)
            scene.dispose(); window.close()
            FileHandle.standardOutput.write(Data("COLD_PROBE \(round) complete\n".utf8))
        }
        let data = try JSONSerialization.data(withJSONObject: ["runs": reports, "boundary": "Includes prepare, configure and bitmap assignment in a real fresh window; first-cover observation has 8ms polling granularity. Not GPU presentation. RSS peak is cumulative per process."], options: [.sortedKeys, .prettyPrinted])
        try data.write(to: output, options: .atomic)
    }
}
