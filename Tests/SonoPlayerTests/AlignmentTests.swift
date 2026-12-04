import Foundation
import AppKit

private struct Reference: Decodable {
    struct Track: Decodable { let mediaId: String; let title: String; let artist: String }
    struct Point: Decodable { let x: Double; let y: Double }
    struct Box: Decodable { let left: Double; let top: Double; let right: Double; let bottom: Double }
    struct Expansion: Decodable { let index: Int; let rects: [[Double]] }
    struct Camera: Decodable { let input: Point; let output: Point }
    struct Case: Decodable {
        let count: Int; let width: Double; let height: Double; let search: Bool
        let tracks: [Track]; let side: Double; let anchor: Point; let bounds: Box
        let cameras: [Camera]; let assignment: [Int]; let rects: [[Double]]; let expansions: [Expansion]
    }
    struct RowFrame: Decodable { let x: Double; let v: Double; let button: Double; let height: Double; let opacity: Double; let mode: String }
    struct RowTrace: Decodable { let deltas: [Double]; let frames: [RowFrame] }
    struct Reading: Decodable { let width: Double; let measured: Double; let active: Bool; let duration: Double; let easing: String }
    let commit: String; let cases: [Case]; let rowTraces: [RowTrace]; let reading: [Reading]; let sortNames: [String]; let filter: [String]
}

@MainActor
func browseAssignmentAndSearchContract() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/alignment-mainline.json")
    let reference = try JSONDecoder().decode(Reference.self, from: Data(contentsOf: url))
    try check(reference.commit == "a0ebccce1a5e5cc2ad6ecb40d1628975e4a6377d")
    let names = ["阿2.wav", "阿10.wav", "a2.wav", "a10.wav", "沈.wav", "迷.wav", "B.wav", "b.wav"]
    try check(names.sorted { $0.compare($1, options: [.numeric], locale: Locale(identifier: "zh_CN")) == .orderedAscending } == reference.sortNames)
    let folder = UUID()
    let filterTracks = [LocalTrack(id: "filter-1", folderID: folder, url: url, title: "ＬＯＶＥ A", artist: "歌手", album: "", duration: 0, coverURL: nil, playable: true), LocalTrack(id: "filter-2", folderID: folder, url: url, title: "Love B", artist: "Other", album: "歌手", duration: 0, coverURL: nil, playable: true)]
    let browser = MusicBrowser(); browser.search("love 歌手", in: filterTracks)
    try check(browser.filtered(filterTracks).map(\.title) == reference.filter)
    for sample in reference.cases where sample.count > 0 {
        let tracks = sample.tracks.map { LocalTrack(id: $0.mediaId, folderID: folder, url: url, title: $0.title, artist: $0.artist, album: "", duration: 0, coverURL: nil, playable: true) }
        let assignment = WallAssignment.indices(tracks)
        try check(Set(assignment) == Set(0..<tracks.count))
        try check(assignment == WallAssignment.indices(tracks))
        guard sample.search else { continue }
        let size = CGSize(width: sample.width, height: sample.height)
        let field = WallGeometry(count: sample.count, viewport: size, search: true)
        let metrics = field.metrics
        for camera in sample.cameras {
            let input = CGPoint(x: camera.input.x, y: camera.input.y)
            let clamped = field.clamp(input)
            let repeated = field.clamp(clamped)
            try check(hypot(clamped.x - repeated.x, clamped.y - repeated.y) < 0.0001)
        }
        for expansion in sample.expansions {
            let expanded = WallGeometry(count: sample.count, viewport: size, expanded: expansion.index, search: true)
            let camera = expanded.centered(on: expansion.index)
            let focus = expanded.rect(expansion.index)
            try check(abs(focus.width - metrics.side) < 0.001 && abs(focus.height - metrics.side) < 0.001)
            try check(hypot(focus.midX + camera.x - metrics.anchor.x, focus.midY + camera.y - metrics.anchor.y) < 0.001)
        }
    }
}

@MainActor
func nativeSourceAssets() throws {
    // Electron DevTools Computed/Rendered Fonts, 1440×900, title at 16px/600:
    // PingFangSC-Semibold + system SF, CSS measured width 101.03125px.
    try check(abs(SonoTypography.width("沈园外 (DJ版)", size: 16, weight: .semibold) - 101.03125) < 0.01)
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/alignment-mainline.json")
    let reference = try JSONDecoder().decode(Reference.self, from: Data(contentsOf: url))
    let numbers = try NSRegularExpression(pattern: #"\d+(?:\.\d+)?"#)
    for sample in reference.reading {
        let layer = CATextLayer()
        SonoTextReading.update(layer, width: sample.width, measured: sample.measured, active: true)
        guard sample.active else { try check(layer.animation(forKey: "reading") == nil); continue }
        guard let animation = layer.animation(forKey: "reading") as? CAKeyframeAnimation else { throw CheckFailure.failed("Missing overflow reading animation") }
        try check(abs(animation.duration - sample.duration) < 0.000001)
        let values = numbers.matches(in: sample.easing, range: NSRange(sample.easing.startIndex..., in: sample.easing)).map { Double((sample.easing as NSString).substring(with: $0.range))! }
        let expected = [0, values[2] / 100, 0.5, values[6] / 100, 1]
        try check(animation.keyTimes?.count == expected.count)
        try check(zip(animation.keyTimes ?? [], expected).allSatisfy { abs($0.doubleValue - $1) < 0.0000001 })
        SonoTextReading.update(layer, width: sample.width, measured: sample.measured, active: false)
        try check(layer.animation(forKey: "reading") == nil && layer.bounds.width == sample.width && layer.truncationMode == .end)
    }
    for name in ["local-default", "be667", "a3ddd", "icon-carousel", "icon-folder"] {
        guard SonoAssets.image(name) != nil, SonoAssets.bitmap(name) != nil else { throw CheckFailure.failed("Source SVG failed to decode: \(name)") }
    }
}

@MainActor
func queueInteractionTests() throws {
    var compact = QueueRowMotion(width: 240, cover: 32, rowHeight: 52)
    compact.side = -1
    compact.x = -compact.distance
    let moreButtonCenter = compact.width - QueueRowMotion.chromeLeadingMargin - SonoDesktopTokens.Component.control / 2
    try check(abs(compact.deleteCapsuleFrame.midX - moreButtonCenter) < 0.01)
    for width in [300.0,650.0] {
        for direction in [-1.0,1.0] {
            var m = QueueRowMotion(width:width,cover:44,rowHeight:72)
            _ = m.begin(0); m.update(direction*100,at:0.1)
            m.end(0.3)
            for _ in 0..<300 { m.advance(1.0/120) }
            try check(m.mode == .open && abs(m.x-direction*58) < 0.01)
            let leading = direction > 0 ? QueueRowMotion.chromeLeadingMargin : 0
            let trailing = direction < 0 ? QueueRowMotion.chromeLeadingMargin + (SonoDesktopTokens.Component.control - m.cover) / 2 : 0
            let openFrame = m.deleteCapsuleFrame
            try check(abs(openFrame.width - 44) < 0.01)
            try check(direction < 0 ? abs(openFrame.maxX - (width - trailing)) < 0.01 : abs(openFrame.minX - leading) < 0.01)
            let restingGap = abs(m.x) - openFrame.width
            var tapped = m
            tapped.commit()
            for _ in 0..<20 {
                tapped.advance(1.0/120)
                let capsule = tapped.deleteCapsuleFrame
                let gap = direction < 0 ? capsule.minX - (width + tapped.x) : tapped.x + leading - capsule.maxX
                let expectedGap = direction > 0 ? max(restingGap, tapped.x + leading - width) : max(restingGap - trailing, -width - tapped.x)
                try check(abs(gap - expectedGap) < 0.01)
            }
            try check(abs(tapped.deleteCapsuleFrame.minX - leading) < 0.01 && abs(tapped.deleteCapsuleFrame.maxX - (width - trailing)) < 0.01)
            var shortReverse = m
            _ = shortReverse.begin(1); shortReverse.update(-direction*100,at:1.1)
            try check(abs(shortReverse.x-direction*28) < 0.01)
            _ = m.begin(1); m.update(-direction*1000,at:1.1); m.end(1.2)
            for _ in 0..<300 { m.advance(1.0/120) }
            try check(m.mode == .closed) // Reverse closes without deleting or opening the other edge.
            _ = m.begin(2); m.update(direction*width*2,at:2.1)
            for _ in 0..<120 { m.advance(1.0/120) }
            try check(m.mode == .dragging) // Holding beyond the threshold never commits.
            try check(abs(m.deleteCapsuleFrame.minX - leading) < 0.01 && abs(m.deleteCapsuleFrame.maxX - (width - trailing)) < 0.01)
            m.end(3)
            try check(m.mode == .deleting)
            for _ in 0..<120 { m.advance(1.0/120) }
            try check(m.mode == .removed && m.height <= 1.01 && m.opacity == 0)
        }
    }
    let driver = QueueSwipeDriver(), other = QueueSwipeDriver(), input = QueueInputCoordinator()
    var feedback = 0, removed = 0
    driver.feedback = { feedback += 1 }; driver.remove = { removed += 1 }
    driver.reduced = true
    try check(!input.scroll(dx:0,dy:0,phase:.began,start:driver))
    try check(input.scroll(dx:-400,dy:1,phase:.changed,start:driver))
    try check(driver.motion.mode == .dragging && feedback == 1)
    _ = input.scroll(dx:-400,dy:0,phase:.changed,start:other)
    try check(other.motion.x == 0 && feedback == 1) // Pointer crossing does not transfer ownership.
    _ = input.scroll(dx:0,dy:0,phase:.ended)
    try check(removed == 1 && !input.swiping) // No inertia event is required to release ownership.
    let released = driver.motion.x
    _ = input.scroll(dx:-800,dy:0,phase:[],momentum:.changed,start:other)
    try check(driver.motion.x == released && feedback == 1 && removed == 1)
    driver.commit(); try check(removed == 1)
    input.cancel()
    _ = input.scroll(dx:1,dy:40,phase:.began,start:other)
    _ = input.scroll(dx:80,dy:2,phase:.changed,start:other)
    try check(other.motion.x == 0) // A vertical gesture stays scrolling.
    input.cancel()
    other.begin(at:0); other.update(-100,at:0.1); other.end(cancelled:true,at:0.2)
    for _ in 0..<300 { other.motion.advance(1.0/120) }
    try check(other.motion.mode == .closed)
    let right = QueueSwipeDriver()
    var promoted = 0, rightRemoved = 0
    right.reduced = true
    right.moveToFront = { promoted += 1 }
    right.remove = { rightRemoved += 1 }
    // A short right swipe reveals the action; tapping it promotes without deletion.
    right.begin(at: 0); right.update(100, at: 0.1); right.end(at: 0.3)
    try check(right.motion.mode == .open && promoted == 0)
    right.commit()
    try check(promoted == 1 && rightRemoved == 0 && right.motion.mode == .closed)
    // Crossing the full swipe threshold invokes the same action once on release.
    right.begin(at: 1); right.update(800, at: 1.1)
    try check(promoted == 1)
    right.end(at: 1.3)
    try check(promoted == 2 && rightRemoved == 0 && right.motion.height == 72)
    right.begin(at: 2); right.update(800, at: 2.1); right.end(cancelled: true, at: 2.3)
    try check(promoted == 2 && rightRemoved == 0)
    let canvas = LyricsCanvas(frame:CGRect(x:0,y:0,width:400,height:500))
    canvas.setPresented(false); try check(canvas.isHidden)
    canvas.setPresented(true); try check(!canvas.isHidden)
}

@MainActor func queuePresentationTests() throws {
    let panels = WindowPanelPresentation()
    panels.toggleSidebar(width: 899)
    panels.toggleQueue(width: 899, allowed: true)
    try check(!panels.sidebarOpen && panels.queueOpen)
    panels.toggleSidebar(width: 900)
    try check(panels.sidebarOpen && panels.queueOpen)
    panels.resize(width: 899)
    try check(!panels.sidebarOpen && panels.queueOpen)
    panels.toggleQueue(width: 900, allowed: false)
    try check(!panels.queueOpen)
    let root = try temporaryDirectory()
    let session = PlayerSession(store:FolderStore(url:root.appendingPathComponent("folders.json")))
    defer { session.shutdown() }
    session.queueOpen = true; session.toggleLyrics()
    try check(session.lyricsOpen && !session.queueOpen)
    session.toggleQueue(); try check(session.queueOpen && session.lyricsOpen)
    session.toggleLyrics(); try check(!session.queueOpen && session.lyricsOpen)
    session.toggleQueue(); session.closeLyrics()
    try check(!session.queueOpen && !session.lyricsOpen)
    session.toggleLyrics(); try check(session.lyricsOpen && !session.queueOpen)
}

@MainActor
func directoryConfirmationAndHistorySettings() async throws {
    let root = try temporaryDirectory()
    try writeWave(root.appendingPathComponent("song.wav"), seconds: 3)
    let empty = root.appendingPathComponent("empty")
    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
    let store = FolderStore(url: root.appendingPathComponent("state/folders.json"))
    let session = PlayerSession(store: store); defer { session.shutdown() }
    try session.importDirectories([root]); try await waitUntil { !session.scanning }
    let original = session.tracks.map(\.id), active = session.activeFolderIDs
    try session.importDirectories([empty], activate: false)
    try check(session.tracks.map(\.id) == original && session.activeFolderIDs == active)
    session.directoryManagerOpen = true
    session.activateFolders([session.folders.last!.id])
    try check(session.scanning)
    session.cancelScan()
    try check(!session.scanning && session.directoryManagerOpen)
    try check(session.tracks.map(\.id) == original && session.activeFolderIDs == active)
    session.activateFolders([session.folders.last!.id])
    try check(session.directoryManagerOpen)
    try await waitUntil { !session.scanning }
    try check(session.directoryManagerOpen && session.tracks.map(\.id) == original && session.activeFolderIDs == active)
    session.audio.volume = 0; session.playLibrary(session.tracks[0]); try await waitUntil { session.audio.isPlaying }
    try check(session.listeningRecords.count == 1)
    session.configureHistory(persist: false, limit: 100)
    try check(session.listeningRecords.count == 1)
    let saved = try SessionStore(url: store.url.deletingLastPathComponent().appendingPathComponent("session-v1.json")).load()
    try check(saved.listeningRecords?.isEmpty == true)
    session.activateFolders([])
    try check(!session.directoryManagerOpen && session.tracks.isEmpty && session.activeFolderIDs.isEmpty)
}

@MainActor
func rapidPlaybackAndEditedNavigation() async throws {
    let root = try temporaryDirectory()
    for name in ["a", "b", "c", "d"] { try writeWave(root.appendingPathComponent(name + ".wav"), seconds: 4) }
    let session = PlayerSession(store: FolderStore(url: root.appendingPathComponent("state/folders.json")))
    defer { session.shutdown() }; session.audio.volume = 0
    try session.importDirectories([root]); try await waitUntil { !session.scanning }
    let tracks = session.tracks
    session.playLibrary(tracks[0]); session.step(1); session.step(1)
    try await waitUntil { session.audio.current?.id == tracks[2].id }
    try check(session.history.count == 1 && session.listeningRecords.count == 1)
    session.playQueue(session.queue[3]); session.audio.seek(0)
    try await Task.sleep(for: .milliseconds(150))
    try check(session.audio.current?.id == tracks[2].id)
    session.playLibrary(tracks[0]); try await waitUntil { session.audio.current?.id == tracks[0].id }
    let entries = session.queue
    session.playQueue(entries[1]); try await waitUntil { session.activeEntry == entries[1].id }
    session.playQueue(entries[2]); try await waitUntil { session.activeEntry == entries[2].id }
    session.step(-1); try await waitUntil { session.activeEntry == entries[1].id }
    session.moveEntry(entries[3].id, before: entries[2].id)
    session.step(1); try await waitUntil { session.activeEntry == entries[3].id }
    session.clearQueue(); try check(session.canUndoClear)
    session.step(-1); try await waitUntil { session.activeEntry == entries[1].id }
    try check(session.canUndoClear)
    session.undoClear(); try check(session.queue.count == 4)
    let historyCount = session.listeningRecords.count
    let repeatedTrack = entries[1].track.id
    let previousRecord = try session.listeningRecords.first.unwrap("Missing history record before repeat")
    try check(previousRecord.track.id == repeatedTrack)
    session.setMode(.repeatOne); session.step(1, automatic: true)
    try await waitUntil {
        session.listeningRecords.first.map { $0.track.id == repeatedTrack && $0.id != previousRecord.id } == true
    }
    try check(session.activeEntry == entries[1].id && session.audio.current?.id == repeatedTrack)
    try check(session.listeningRecords.count == historyCount)
    try check(session.listeningRecords.filter { $0.track.id == repeatedTrack }.count == 1)
}

@MainActor
func browseClassicBaseline() throws {
    let size = CGSize(width: 1440, height: 900)
    let metrics = BrowseMetrics(viewport: size)
    try check(abs(metrics.side - 429.2670807453416) < 0.00001)
    try check(abs(metrics.anchor.y - 448.4223602484472) < 0.00001)
    for viewport in [size, CGSize(width: 1280, height: 800), CGSize(width: 1024, height: 720), CGSize(width: 800, height: 650), CGSize(width: 1440, height: 720)] {
        try check(BrowseViewport(viewport).valid)
        for count in [1, 18, 19, 20, 38, 100] {
            let rectangle = WallGeometry(count: count, viewport: viewport)
            let round = WallGeometry(count: count, viewport: viewport, search: true)
            let carousel = CarouselGeometry(count: count, viewport: viewport, position: 0)
            try check(rectangle.metrics == round.metrics && round.metrics == carousel.metrics)
            try check(rectangle.metrics.dimensionScale == BrowseMetrics(viewport: viewport, count: count).dimensionScale)
        }
    }
    for invalid in [CGSize(width: 800, height: 600), CGSize(width: 1440, height: 600), ] {
        try check(!BrowseViewport(invalid).valid)
        let adjusted = BrowseViewport.constrain(invalid, within: CGSize(width: 3000, height: 2000))!
        try check(BrowseViewport(adjusted).valid)
    }
    let compact = BrowseMetrics(viewport: CGSize(width: 800, height: 650))
    let portrait = BrowseMetrics(viewport: CGSize(width: 800, height: 1050))
    try check(compact.side == portrait.side)
    try check(abs(portrait.centerRect.minY - compact.centerRect.minY - 200) < 0.001)
    let artist = BrowseMetrics(viewport: compact.viewport, source: "artist/id")
    try check(artist.categoryCenterY - 18 * artist.scale >= BrowseMetrics.collectionTitleBottom + 8)
    for viewport in [size, compact.viewport, portrait.viewport, CGSize(width: 3000, height: 650), CGSize(width: 800, height: 1800)] {
        let daily = BrowseMetrics(viewport: viewport, source: "daily-recommendations")
        for source in ["artist/id", "artist/id/albums", "album/id", "search/songs/test", "daily-recommendations/style",
                       "playlist/id", "local", "playback", "personal-fm"] {
            let layout = BrowseMetrics(viewport: viewport, count: 710, source: source)
            try check(layout.centerRect == daily.centerRect)
            try check(layout.carouselCategoryCenterY == daily.carouselCategoryCenterY)
            try check(abs(layout.carouselCounterTop - (layout.carouselCategoryCenterY + 18 * layout.scale) - 24) < 0.001)
            try check(abs(layout.centerRect.minY - (layout.carouselCounterTop + 18) - 16) < 0.001)
        }
        try check(daily.centerRect.maxY + BrowseMetrics.carouselCaptionDepth + 12 <= daily.consoleTop + 0.001)
    }
    let corrected = BrowseViewport.constrain(CGSize(width: 1440, height: 600), within: CGSize(width: 3000, height: 2000))!
    try check(corrected == CGSize(width: 1440, height: 650))
    for size in [CGSize(width: 800, height: 1800), CGSize(width: 3000, height: 650)] {
        try check(BrowseViewport(size).valid)
        try check(BrowseViewport.constrain(size, within: CGSize(width: 3000, height: 2000)) == size)
    }
    try check(BrowseViewport.constrain(CGSize(width: 3000, height: 2000), within: CGSize(width: 1440, height: 900)) == CGSize(width: 1440, height: 900))
    try check(BrowseViewport.constrain(size, within: CGSize(width: 799, height: 900)) == nil)
}
