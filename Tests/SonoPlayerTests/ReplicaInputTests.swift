import AppKit
import SwiftUI

@MainActor
func glassChromeBlocksCoverInput() async throws {
    let size = CGSize(width: 800, height: 600)
    let browser = MusicBrowser(), previous = browser.layout
    defer { browser.setLayout(previous) }
    let tracks = (0..<48).map { i in
        LocalTrack(id: "chrome-\(i)", folderID: UUID(), url: URL(fileURLWithPath: "/chrome-\(i).wav"), title: "Track", artist: "Artist", album: "", duration: 0, coverURL: nil, playable: true)
    }
    browser.setLayout(.wall); browser.prepare(tracks: tracks, viewport: size)
    browser.expand(tracks[0].id, tracks: tracks, viewport: size)
    var plays = 0
    func content(_ visible: Bool) -> some View {
        ZStack {
            NativeBrowseScene(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in plays += 1 })
            if visible { Color.clear.frame(width: 260, height: 160).glass(radius: 28) }
            HStack(spacing: 12) {
                ForEach(["icon-carousel", "slider.horizontal.3", "person.fill"], id: \.self) { icon in
                    Button {} label: {
                        Group {
                            if icon == "icon-carousel" {
                                SonoIcon(name: icon, size: 32.4)
                            } else {
                                Image(systemName: icon).font(.system(size: 18))
                            }
                        }.frame(width: 36, height: 36).chromeSurface()
                    }.buttonStyle(.plain).help(icon)
                }
            }.position(x: size.width - 80, y: 58)
        }
    }
    let root = NSHostingView(rootView: content(true))
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = root; window.makeKeyAndOrderFront(nil)
    defer { window.close() }
    func descendant<T: NSView>(_ view: NSView, _ type: T.Type) -> T? {
        if let result = view as? T { return result }
        return view.subviews.lazy.compactMap { descendant($0, type) }.first
    }
    try await waitUntil { descendant(root, BrowseCanvas.self) != nil }
    let scene = descendant(root, BrowseCanvas.self)!
    try await waitUntil { scene.validationSnapshot().phase == "idle" }
    root.layoutSubtreeIfNeeded()
    let inside = CGPoint(x: size.width / 2, y: size.height / 2)
    try check(!scene.validationOwnsPointer(inside))
    scene.validationPointer(inside)
    try check(scene.validationSnapshot().hover == nil)
    func mouse(_ type: NSEvent.EventType, _ point: CGPoint) {
        let event = NSEvent.mouseEvent(with: type, location: scene.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        switch type {
        case .leftMouseDown: scene.mouseDown(with: event)
        case .leftMouseDragged: scene.mouseDragged(with: event)
        default: scene.mouseUp(with: event)
        }
    }
    let before = browser.captureView!().camera
    mouse(.leftMouseDown, inside); mouse(.leftMouseDragged, CGPoint(x: inside.x + 40, y: inside.y)); mouse(.leftMouseUp, inside)
    try check(plays == 0 && browser.captureView!().camera == before)
    let outside = CGPoint(x: inside.x + 150, y: inside.y)
    try check(scene.validationOwnsPointer(outside))
    mouse(.leftMouseDown, outside); mouse(.leftMouseDragged, inside); mouse(.leftMouseUp, inside)
    // A drag belongs to the surface where it began, even over glass chrome.
    try check(plays == 0 && browser.captureView!().camera != before)
    let corner = CGPoint(x: inside.x - 129, y: inside.y - 79)
    try check(scene.validationOwnsPointer(corner))
    for x in [672.0, 720.0, 768.0] {
        for offset in [CGPoint.zero, CGPoint(x: 16, y: 0), CGPoint(x: -16, y: 0), CGPoint(x: 0, y: 16), CGPoint(x: 0, y: -16)] {
            let point = CGPoint(x: x + offset.x, y: 58 + offset.y)
            try check(!scene.validationOwnsPointer(point))
            scene.validationPointer(outside)
            scene.validationPointer(point)
            try check(scene.validationSnapshot().hover == nil)
        }
        // A flipped hit-test coordinate must not block the mirrored cover area.
        try check(scene.validationOwnsPointer(CGPoint(x: x, y: size.height - 58)))
    }
    // A closed surface must immediately restore the canvas's hit region.
    root.rootView = content(false)
    try await waitUntil { scene.validationOwnsPointer(inside) }
    try check(scene.validationOwnsPointer(inside))
    scene.validationPointer(inside)
    try check(scene.validationSnapshot().hover != nil)
}

@MainActor
func playbackBackdropFollowsHover() async throws {
    let viewport = CGSize(width: 1024, height: 720)
    let track = LocalTrack(id: "hover-backdrop", folderID: UUID(), url: URL(fileURLWithPath: "/hover.wav"), title: "Hover", artist: "Artist", album: "", duration: 0, coverURL: nil, playable: true)
    let browser = MusicBrowser(), previous = browser.layout
    defer { browser.setLayout(previous) }
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport))
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    for layout in [BrowserLayout.wall, .carousel] {
        for reduced in [true, false] {
            browser.setLayout(layout); browser.prepare(tracks: [track], viewport: viewport)
            scene.configure(tracks: [track], browser: browser, reduceMotion: reduced, play: { _ in })
            try await waitUntil {
                let snapshot = scene.validationSnapshot()
                guard snapshot.phase == "idle", let frame = snapshot.frames[track.id] else { return false }
                scene.validationPointer(CGPoint(x: frame.midX, y: frame.midY))
                return scene.validationSnapshot().controlOpacity[track.id] == 1
            }
            let frame = scene.validationSnapshot().frames[track.id]!
            let point = CGPoint(x: frame.midX, y: frame.midY)
            scene.validationPointer(CGPoint(x: -10, y: -10))
            try await waitUntil { scene.validationSnapshot().controlOpacity[track.id] == 0 }
            // A previous fade-out must not hide the newly hovered control.
            scene.validationPointer(point)
            scene.validationPointer(CGPoint(x: -10, y: -10))
            scene.validationPointer(point)
            try await Task.sleep(for: .milliseconds(300))
            try check(scene.validationSnapshot().controlOpacity[track.id] == 1)
            scene.validationPointer(CGPoint(x: -10, y: -10))
            try await waitUntil { scene.validationSnapshot().controlOpacity[track.id] == 0 }
        }
    }
}

@MainActor
func replicaPointerKeyboardAndStatus() async throws {
    let viewport = CGSize(width: 1024, height: 720)
    let tracks = (0..<48).map { index in LocalTrack(id: "input-\(index)", folderID: UUID(), url: URL(fileURLWithPath: "/input-\(index)"), title: "歌曲 \(index)", artist: "歌手", album: "专辑", duration: 0, coverURL: nil, playable: true, online: OnlineTrackInfo(songID: String(index), albumID: "201", artistID: "101")) }
    let browser = MusicBrowser(), previous = browser.layout
    defer { browser.setLayout(previous) }
    browser.setLayout(.wall); browser.prepare(tracks: tracks, viewport: viewport); browser.expand(tracks[0].id, tracks: tracks, viewport: viewport)
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport))
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    var played: [String] = [], catalogs: [Bool] = []
    func configure(pending: String? = nil, failures: [String: String] = [:]) {
        scene.configure(tracks: tracks, browser: browser, reduceMotion: true, pendingID: pending, failures: failures, catalog: { _, album in catalogs.append(album) }, play: { played.append($0.id) })
    }
    configure()
    func mouse(_ type: NSEvent.EventType, _ point: CGPoint) {
        let event = NSEvent.mouseEvent(with: type, location: scene.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        switch type { case .leftMouseDown: scene.mouseDown(with: event); case .leftMouseUp: scene.mouseUp(with: event); default: scene.mouseDragged(with: event) }
    }
    func key(_ code: UInt16, up: Bool = false, repeatKey: Bool = false) {
        let event = NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: code == 49 ? " " : "\t", charactersIgnoringModifiers: code == 49 ? " " : "\t", isARepeat: repeatKey, keyCode: code)!
        if up { scene.keyUp(with: event) } else { scene.keyDown(with: event) }
    }
    let center = scene.validationSnapshot().frames[tracks[0].id]!
    let play = CGPoint(x: center.midX, y: center.midY)
    mouse(.leftMouseDown, play); mouse(.leftMouseUp, play)
    try check(played == [tracks[0].id])
    // Two different controls must never synthesize a click on the release target.
    let body = CGPoint(x: center.midX + 70, y: center.midY)
    mouse(.leftMouseDown, body); mouse(.leftMouseUp, play)
    try check(played.count == 1)
    mouse(.leftMouseDown, body); mouse(.leftMouseDragged, CGPoint(x: body.x + 12, y: body.y)); mouse(.leftMouseUp, play)
    try check(played.count == 1)
    browser.expand(tracks[0].id, tracks: tracks, viewport: viewport); configure()
    let inset = 28 * BrowseMetrics(viewport: viewport).scale
    let title = CGPoint(x: center.minX + inset + 8, y: center.minY + inset + 8)
    mouse(.leftMouseDown, title); mouse(.leftMouseUp, title)
    try check(catalogs == [true])
    key(48); try check(scene.validationSnapshot().keyboardFocus == tracks[0].id + "/artist")
    key(49); key(49, repeatKey: true)
    try check(catalogs == [true]) // Space fires at release, never on repeat key-down.
    key(49, up: true); try check(catalogs == [true, false])
    configure(failures: [tracks[0].id: "不可播放的测试歌曲"])
    scene.validationPointer(play)
    let failed = scene.validationSnapshot()
    try check(failed.failureVisible[tracks[0].id] == false && failed.controlOpacity[tracks[0].id] == 1)
    mouse(.leftMouseDown, play); mouse(.leftMouseUp, play)
    try check(played == [tracks[0].id, tracks[0].id])
    configure()
    try check(scene.validationSnapshot().controlOpacity[tracks[0].id] == 1)
    try check(scene.validationSnapshot().failureVisible[tracks[0].id] == false)
    browser.setLayout(.carousel); configure(pending: tracks[0].id)
    scene.validationPointer(play)
    try check(scene.validationSnapshot().playbackHidden[tracks[0].id] == true)
    configure(failures: [tracks[0].id: "不可播放的测试歌曲"])
    try check(scene.validationSnapshot().failureVisible[tracks[0].id] == false)
    try check(scene.validationSnapshot().playbackHidden[tracks[0].id] == false)
    configure()
    let neighbor = scene.validationSnapshot().frames[tracks[1].id]!
    let edge = CGPoint(x: neighbor.maxX - 4, y: neighbor.midY)
    mouse(.leftMouseDown, edge); mouse(.leftMouseUp, edge)
    try check(browser.location.anchor == tracks[0].id) // Even reduced-motion navigation commits on its display tick.
    try await waitUntil { !scene.validationSnapshot().snapActive }
    try check(browser.location.anchor == tracks[1].id && played.count == 2)
    key(119); try await waitUntil { browser.location.anchor == tracks.last!.id && !scene.validationSnapshot().snapActive }
    try check(browser.location.anchor == tracks.last!.id)
    let labels = (scene.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() }
    try check(labels.contains("查看专辑：" + tracks.last!.title))
    try check(!labels.contains("查看专辑：" + tracks[0].title))
    // A final hydration/status publication during the handoff must not need a
    // later user event in order to reach the incoming scene.
    browser.setLayout(.wall); configure()
    browser.setLayout(.carousel)
    scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { played.append($0.id) })
    try check(scene.validationSnapshot().transitioning)
    var hydrated = tracks
    let last = tracks.last!
    hydrated[hydrated.count - 1] = LocalTrack(id: last.id, folderID: last.folderID, url: last.url, title: "更新后的中心", artist: "更新后的歌手", album: last.album, duration: last.duration, coverURL: last.coverURL, playable: true, online: last.online)
    scene.configure(tracks: hydrated, browser: browser, reduceMotion: false, pendingID: last.id, play: { played.append($0.id) })
    try await waitUntil { !scene.validationSnapshot().transitioning }
    let received = scene.validationSnapshot()
    try check(received.captionText == "更新后的中心" && received.artistText == "更新后的歌手")
    try check(received.playbackHidden[last.id] == true)
    browser.setLayout(.wall)
    scene.configure(tracks: hydrated, browser: browser, reduceMotion: false, play: { played.append($0.id) })
    scene.configure(tracks: tracks, browser: browser, reduceMotion: false, pendingID: last.id, play: { played.append($0.id) })
    browser.switchSource("playlist/fresh", intent: .root); browser.setLayout(.carousel)
    let fresh = Array(tracks.prefix(5))
    scene.configure(tracks: fresh, browser: browser, reduceMotion: true, play: { played.append($0.id) })
    try await Task.sleep(for: .milliseconds(1100))
    let replaced = scene.validationSnapshot()
    try check(replaced.trackIDs == fresh.map(\.id) && replaced.captionText == fresh[0].title)
    try check(!replaced.transitioning && replaced.playbackHidden[last.id] != true)
}
