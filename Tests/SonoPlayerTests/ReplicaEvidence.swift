import AppKit
import SwiftUI
import Vision

@MainActor
private final class ReplicaWindow: NSWindow { override var canBecomeKey: Bool { true } }

/// Uses SonoScene and the production browser; only account/page data is seeded.
/// Window-server capture is required: cacheDisplay does not preserve the 3D compositor.
@MainActor
func replicaSceneEvidence(_ output: URL, width: Double, height: Double) async throws {
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let root = try temporaryDirectory()
    let session = PlayerSession(store: FolderStore(url: root.appendingPathComponent("folders.json")))
    let browser = session.online.browser, online = session.online
    let previous = browser.layout
    defer { browser.setLayout(previous); session.shutdown() }
    let playlists = try [301, 302].map { id in
        OnlinePlaylist(try OnlineJSON(data: JSONSerialization.data(withJSONObject: ["id": id, "name": id == 301 ? "用户歌单甲" : "用户歌单乙", "trackCount": 48])))
    }
    online.validationAccount(OnlineAccount(id: "900", name: "隔离测试"), playlists: playlists)
    func tracks(_ start: Int, _ count: Int) -> [LocalTrack] {
        (start..<start + count).map { id in LocalTrack(id: "netease/\(id)", folderID: UUID(), url: URL(fileURLWithPath: "/fixture/\(id)"), title: "歌曲 \(id)", artist: id > 100 ? "歌手乙" : "歌手甲", album: id <= 18 ? "专辑甲" : "专辑乙", duration: 0, coverURL: nil, playable: true, online: OnlineTrackInfo(songID: String(id), albumID: id <= 18 ? "201" : "202", artistID: "101")) }
    }
    let a = tracks(1, 48), b = tracks(101, 5)
    func show(_ values: [LocalTrack], id: String, title: String) {
        online.openPlaybackSnapshot(values, title: title, kind: .playlist(id))
        browser.switchSource("playlist/" + id, intent: .root)
        browser.sourceOwner = "900"; browser.sourceTotal = values.count; session.onlineShowing = true
    }
    browser.setLayout(.wall); show(a, id: "301", title: "用户歌单甲")
    let size = CGSize(width: width, height: height)
    let window = ReplicaWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.title = "Sono native replica fixture"
    let host = NSHostingView(rootView: SonoScene(session: session, browser: browser, online: online))
    window.contentView = host; window.center(); window.makeKeyAndOrderFront(nil); NSApplication.shared.activate()
    defer { window.close() }
    func canvas(_ view: NSView) -> BrowseCanvas? { if let view = view as? BrowseCanvas { return view }; return view.subviews.lazy.compactMap { canvas($0) }.first }
    var states: [[String: Any]] = []
    func capture(_ name: String) async throws {
        try await waitUntil(seconds: 15) {
            guard let scene = canvas(host) else { return false }
            let s = scene.validationSnapshot()
            return s.source == browser.sourceKey && s.layout == browser.layout && s.trackIDs == session.browseTracks.map(\.id)
                && s.anchor == browser.location.anchor && s.expanded == browser.location.expanded && s.camera == browser.location.camera
                && !s.transitioning && !s.snapActive && s.phase == "idle" && s.activeAnimations == 0
        }
        try await Task.sleep(for: .milliseconds(120))
        let scene = canvas(host)!, snapshot = scene.validationSnapshot()
        print("CAPTION \(name) \(snapshot.captionText) / \(snapshot.artistText) / \(snapshot.counterText)")
        states.append(["name": name, "expanded": browser.location.expanded ?? "", "camera": [Double(browser.location.camera.x), Double(browser.location.camera.y)], "viewport": [width,height], "frames": snapshot.frames.mapValues { [Double($0.minX),Double($0.minY),Double($0.width),Double($0.height)] }])
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l", String(window.windowNumber), output.appendingPathComponent(name + ".png").path]
        try process.run(); try await waitUntil { !process.isRunning }
        try check(process.terminationStatus == 0)
        if browser.layout == .carousel {
            // Assert window-server pixels, not just the new model value. This
            // caught stale CATextLayer backing stores in the actual mainline.
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate; request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.minimumTextHeight = 0.005; request.usesLanguageCorrection = false
            try VNImageRequestHandler(url: output.appendingPathComponent(name + ".png")).perform([request])
            func normalized(_ text: String) -> String { text.filter { !$0.isWhitespace } }
            let recognized = normalized((request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n"))
            try check(recognized.contains(normalized(snapshot.captionText)))
            let otherArtist = snapshot.artistText == "歌手甲" ? "歌手乙" : "歌手甲"
            try check(!recognized.contains(otherArtist))
            print("ARTIST_PIXEL_OCR \(name): \(recognized.contains(normalized(snapshot.artistText)) ? "matched" : "unverified; inspect screenshot")")
            // Small, low-contrast counters may not be recognized by Vision.
            // Preserve that as unverified instead of accepting OCR absence.
            print("COUNTER_PIXEL_OCR \(name): \(recognized.contains(normalized(snapshot.counterText)) ? "matched" : "unverified; inspect screenshot")")
            try recognized.write(to: output.appendingPathComponent(name + "-ocr.txt"), atomically: true, encoding: .utf8)
        }
        print("NATIVE_REPLICA \(Int(width))x\(Int(height)) \(name)")
    }
    try await capture("01-wall-rest")
    browser.expand(a[5].id, tracks: a, viewport: size); try await capture("02-wall-selected")
    browser.setLayout(.carousel); try await capture("03-carousel-selected")
    show(b, id: "302", title: "用户歌单乙"); try await capture("04-carousel-other")
    show(a, id: "301", title: "用户歌单甲"); try await capture("05-carousel-return")
    browser.setLayout(.wall); try await capture("06-wall-return")
    session.sidebarOpen = true; session.localSourceView = false
    // SwiftUI display-list animation is separate from the card CA keys. Wait
    // the drawer's specified 300ms transition plus a compositor margin.
    try await Task.sleep(for: .milliseconds(450))
    try await capture("07-source-panel")
    let data = try JSONSerialization.data(withJSONObject: ["commit":"a0ebccce1a5e5cc2ad6ecb40d1628975e4a6377d", "capture":"window-server, full production SonoScene", "states":states], options:[.prettyPrinted,.sortedKeys])
    try data.write(to: output.appendingPathComponent("states.json"))
}
