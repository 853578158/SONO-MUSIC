import AppKit
import Foundation
import QuartzCore
import ImageIO

@MainActor
func wallDarkMaskCoversResizingCard() async throws {
    let viewport = CGSize(width: 1024, height: 720)
    let tracks = (0..<72).map { i in
        LocalTrack(id: "mask-\(i)", folderID: UUID(), url: URL(fileURLWithPath: "/mask-\(i).wav"),
                   title: "Mask \(i)", artist: "Artist", album: "", duration: 0, coverURL: nil, playable: true)
    }
    let browser = MusicBrowser(), previous = browser.layout
    defer { browser.setLayout(previous) }
    browser.setLayout(.wall); browser.sourceTotal = tracks.count
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: viewport), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport))
    window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    func configure() { scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in }) }
    configure()
    try await waitUntil { scene.validationSnapshot().phase == "idle" }
    let previousCenter = tracks[30].id
    browser.expand(previousCenter, tracks: tracks, viewport: viewport); configure()
    try await waitUntil { scene.validationSnapshot().activeAnimations == 0 }
    browser.expand(tracks[31].id, tracks: tracks, viewport: viewport); configure()
    CATransaction.flush()
    var sampledShrinkingCard = false
    for _ in 0..<5 {
        guard let coverage = scene.validationDarkCoverage(previousCenter) else { throw CheckFailure.failed("Missing previous center") }
        if coverage.cover.width > coverage.target.width + 1 {
            sampledShrinkingCard = true
        }
        if coverage.black.minX > coverage.cover.minX + 0.5 || coverage.black.maxX < coverage.cover.maxX - 0.5 ||
           coverage.black.minY > coverage.cover.minY + 0.5 || coverage.black.maxY < coverage.cover.maxY - 0.5 {
            throw CheckFailure.failed("Dark mask leaves an uncovered strip: cover \(coverage.cover), black \(coverage.black)")
        }
        try await Task.sleep(for: .milliseconds(60))
    }
    try check(sampledShrinkingCard)
}

@MainActor
func browseLayoutVisibilityAndOcclusion(evidence: URL? = nil) async throws {
    let fixture = try temporaryDirectory()
    let coverURLs = try (0..<72).map { i -> URL in
        let context = CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(NSColor(calibratedHue: CGFloat(i % 12) / 12, saturation: 0.8, brightness: 0.85, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 512, height: 512))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 512, height: 12)); context.fill(CGRect(x: 0, y: 500, width: 512, height: 12))
        let url = fixture.appendingPathComponent("cover-\(i).png")
        let writer = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, context.makeImage()!, nil); try check(CGImageDestinationFinalize(writer))
        return url
    }
    let cases = [(CGSize(width: 1440, height: 900), "local"), (CGSize(width: 1024, height: 720), "local"),
                 (CGSize(width: 800, height: 650), "local"), (CGSize(width: 1440, height: 720), "local"),
                 (CGSize(width: 1440, height: 900), "playlist/fold"), (CGSize(width: 800, height: 650), "playlist/fold")]
    for (viewport, source) in cases {
        let tracks = (0..<72).map { i in LocalTrack(id: "fold-\(i)", folderID: UUID(), url: URL(fileURLWithPath: "/fold/\(i).wav"), title: "Fold \(i)", artist: "Artist", album: "", duration: 0, coverURL: coverURLs[i], playable: true) }
        let browser = MusicBrowser(), previous = browser.layout
        defer { browser.setLayout(previous) }
        browser.setLayout(.wall); browser.sourceTotal = tracks.count
        browser.switchSource(source, intent: .root)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: viewport), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport))
        window.contentView = scene; window.makeKeyAndOrderFront(nil)
        defer { scene.dispose(); window.close() }
        var evidenceIndex = 0
        func capture(_ stage: String) async throws {
            guard let evidence else { return }
            try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
            let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l", String(window.windowNumber), evidence.appendingPathComponent("\(Int(viewport.width))-\(evidenceIndex)-\(stage).png").path]
            evidenceIndex += 1
            try process.run(); try await waitUntil { !process.isRunning }; try check(process.terminationStatus == 0)
        }
        func configure() { scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in }) }
        let expectedCenter = BrowseMetrics(viewport: viewport, count: tracks.count, source: source).anchor
        func checkCenter(_ frame: CGRect?) throws {
            guard let frame, abs(frame.midX - expectedCenter.x) < 0.01, abs(frame.midY - expectedCenter.y) < 0.01 else {
                throw CheckFailure.failed("Layout center drift: viewport \(viewport), frame \(String(describing: frame)), expected \(expectedCenter)")
            }
            let side = BrowseMetrics(viewport: viewport, count: tracks.count, source: source).side
            guard abs(frame.width - side) < 0.01 && abs(frame.height - side) < 0.01 else {
                throw CheckFailure.failed("Central cover resized during layout switch: \(frame), expected side \(side)")
            }
        }
        configure()
        try await waitUntil { scene.validationSnapshot().phase == "idle" && scene.validationSnapshot().activeAnimations == 0 }
        browser.collapse(); configure()
        try await waitUntil { scene.validationSnapshot().activeAnimations == 0 }
        // Start from an off-center small card. Moving, growing, wall departure
        // and carousel expansion must all begin in the same handoff.
        let field = browser.geometry(tracks: tracks, viewport: viewport)
        let smallCandidates = (0..<tracks.count).filter { index in
            guard field.rect(index).width < field.metrics.side * 0.6 else { return false }
            var camera = field.centered(on: index); camera.x += 20
            camera = field.clamp(camera)
            return abs(field.rect(index).midX + camera.x - field.metrics.anchor.x) > 5 &&
                field.nearest(to: CGPoint(x: field.metrics.anchor.x - camera.x, y: field.metrics.anchor.y - camera.y)) == index
        }
        let small = smallCandidates.first { abs(field.rect($0).width - field.rect($0).height) > 1 } ?? smallCandidates.first!
        var smallCamera = field.centered(on: small); smallCamera.x += 20
        browser.pan(to: smallCamera, tracks: tracks, viewport: viewport); configure()
        try await waitUntil {
            let state = scene.validationSnapshot()
            return state.activeAnimations == 0 && state.loadedPixels[tracks[small].id, default: 0] > 0
        }
        let initialFrame = scene.validationPresentedFrames()[tracks[small].id]!
        let preparationPhaseStart = scene.validationSnapshot().phases.count
        browser.setLayout(.carousel); configure()
        let nearest = browser.location.anchor!
        let preparing = scene.validationSnapshot()
        guard preparing.phase == "sidesIn" && preparing.layout == .carousel && preparing.sharedCenterID == nearest else {
            throw CheckFailure.failed("Missing concurrent carousel handoff at \(viewport), \(source): \(preparing.phase), \(String(describing: preparing.layout))")
        }
        try check(nearest == tracks[small].id)
        let reflectionHeight = scene.validationReflections()[nearest]?.fullHeight
        try check(reflectionHeight.map { abs($0 - field.metrics.side * 0.4) < 0.01 } == true)
        let centerStarts = scene.validationSharedCenterAnimationStarts
        guard centerStarts.count == 2 else {
            throw CheckFailure.failed("Missing simultaneous move/scale at \(viewport), \(source): starts \(centerStarts), source \(initialFrame), shared \(String(describing: scene.validationSharedCenterFrame))")
        }
        let start = centerStarts["position"]!
        try check(abs(centerStarts["transform"]! - start) < 0.01)
        try check(scene.validationDepartureStart.map { abs($0 - start) < 0.02 } == true)
        let movingSideStarts = preparing.positionAnimationStarts.filter { $0.key != nearest }.map(\.value)
        try check(movingSideStarts.min().map { abs($0 - start) < 0.02 } == true)
        try await Task.sleep(for: .milliseconds(80))
        guard let moving = scene.validationSharedCenterFrame else {
            throw CheckFailure.failed("Missing moving shared cover at \(viewport), \(source): elapsed \(CACurrentMediaTime() - start), state \(scene.validationSnapshot().phase), phases \(scene.validationSnapshot().phases)")
        }
        try check(moving.width > initialFrame.width && moving.width < field.metrics.side)
        try check(abs(moving.midX - expectedCenter.x) < abs(initialFrame.midX - expectedCenter.x))
        try check(scene.validationFoldEdgeErrors().allSatisfy { abs($0) < 1 })
        try await waitUntil { !scene.validationSnapshot().transitioning && scene.validationSnapshot().activeAnimations == 0 }
        try check(scene.validationSnapshot().layout == .carousel)
        try checkCenter(scene.validationPresentedFrames()[nearest])
        let preparationPhases = scene.validationSnapshot().phases.dropFirst(preparationPhaseStart)
        try check(!preparationPhases.contains("cameraMoving") && preparationPhases.contains("sidesIn"))
        try check(!preparationPhases.contains("sidesOut") && !preparationPhases.contains("centerOut"))
        browser.setLayout(.wall); configure()
        try await waitUntil { !scene.validationSnapshot().transitioning && scene.validationSnapshot().activeAnimations == 0 }
        browser.expand(tracks[30].id, tracks: tracks, viewport: viewport); configure()
        try await waitUntil {
            let state = scene.validationSnapshot()
            return state.phase == "idle" && state.activeAnimations == 0 &&
                state.loadedPixels[tracks[30].id, default: 0] > 0 && state.hidden[tracks[30].id] == false
        }
        try checkCenter(scene.validationPresentedFrames()[tracks[30].id])
        let wallSide = BrowseMetrics(viewport: viewport, count: tracks.count).side
        let carouselSide = CarouselGeometry(count: tracks.count, viewport: viewport, position: 30).metrics.side
        try check(wallSide == carouselSide)
        let switchPhaseStart = scene.validationSnapshot().phases.count
        browser.setLayout(.carousel); configure()
        do { try await waitUntil { scene.validationSnapshot().phase == "sidesIn" } }
        catch { throw CheckFailure.failed("Missing entrance at \(viewport): \(scene.validationSnapshot().phases), shared \(String(describing: scene.validationSnapshot().sharedCenterID)), masks \(scene.validationFoldMaskCount)") }
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(20))
        try check(scene.validationDepartureOpacity.isEmpty)
        try check(scene.validationSnapshot().sharedCaptionAnimations == 0)
        try checkCenter(scene.validationSharedCenterFrame)
        // Sample from the center entrance onward: side covers can join later.
        let enteringReflections = scene.validationReflections()
        let centerReflection = enteringReflections[tracks[30].id]
        try check(centerReflection?.revealFrom == 0 && centerReflection?.revealTo == centerReflection?.fullHeight)
        try check(centerReflection?.startsWithCaption == true)
        try check(!enteringReflections.isEmpty && enteringReflections.values.allSatisfy { $0.followsCard })
        var sampledFrames = 0
        func entranceComplete() -> Bool {
            let state = scene.validationSnapshot()
            return !state.transitioning && state.activeAnimations == 0 && state.frames.allSatisfy { id, rect in
                !rect.intersects(scene.bounds) || (state.loadedPixels[id, default: 0] > 0 && state.hidden[id] == false)
            }
        }
        let entranceDeadline = Date().addingTimeInterval(8)
        // Direct entrance allows late covers to animate after the central handoff.
        while !entranceComplete() && Date() < entranceDeadline {
            try checkCenter(scene.validationSharedCenterFrame ?? scene.validationPresentedFrames()[tracks[30].id])
            let errors = scene.validationFoldEdgeErrors()
            guard errors.allSatisfy({ abs($0) < 1 }) else { throw CheckFailure.failed("Fold edges disagree with animated covers at \(viewport), \(source): \(errors), shared \(String(describing: scene.validationSharedCenterFrame)), center \(String(describing: scene.validationPresentedFrames()[tracks[30].id]))") }
            for (id, clip) in scene.validationFoldClips() {
                if clip.isNull { continue }
                let side = carouselSide
                guard clip.minX >= -0.001 && clip.maxX <= side + 0.001 else { throw CheckFailure.failed("Fold clip outside card: \(id), \(clip), side \(side)") }
            }
            if sampledFrames % 6 == 0 { try await capture("carousel-entering") }
            sampledFrames += 1
            try await Task.sleep(for: .milliseconds(16))
        }
        try check(entranceComplete())
        try check(scene.validationFoldMaskCount == 0)
        try check(abs(scene.validationSnapshot().frames[tracks[30].id]!.width - carouselSide) < 0.1)
        try checkCenter(scene.validationPresentedFrames()[tracks[30].id])
        try check(scene.validationReflections().values.allSatisfy { abs($0.height - $0.fullHeight) < 0.01 })
        // Geometry buffering no longer downloads every offscreen cover. The
        // visible result must be decoded and follow the adopted side fade.
        let resting = scene.validationSnapshot()
        let visible = resting.frames.filter { $0.value.intersects(scene.bounds) }.map(\.key)
        try check(!visible.isEmpty)
        let restingGeometry = CarouselGeometry(count: tracks.count, viewport: viewport, position: 30)
        try check(visible.allSatisfy { id in
            guard let index = tracks.firstIndex(where: { $0.id == id }) else { return false }
            return resting.loadedPixels[id, default: 0] > 0 &&
                abs(resting.opacities[id, default: 0] - restingGeometry.opacity(index)) < 0.001 && resting.hidden[id] == false
        })
        try await capture("carousel-rest")
        // A late bitmap fills the already unfolded card without replaying the entrance.
        let late = tracks[31].id
        scene.validationHoldArtwork(late); scene.validationArtworkArrival(late)
        try check(scene.validationFoldMaskCount == 0)
        try check(scene.validationSnapshot().positionAnimationStarts[late] == nil)
        try check(scene.validationSnapshot().hidden[late] == false)
        try check(scene.validationReflections()[late]?.followsCard == true)
        browser.setLayout(.wall); configure()
        try await waitUntil { scene.validationSnapshot().phase == "sidesIn" }
        try check(scene.validationDepartureOpacity.isEmpty)
        try check(scene.validationReflections(departing: true).isEmpty)
        try check(scene.validationFoldMaskCount == 0)
        try checkCenter(scene.validationSharedCenterFrame)
        // Incoming wall labels must use their visible target state, rather than
        // freezing the carousel's opacity-zero presentation until handoff ends.
        try check(scene.validationSharedCaptionLineOpacities == [1, 1])
        guard let captionStart = scene.validationSharedCaptionStart else { throw CheckFailure.failed("Missing incoming wall caption") }
        let sideStarts = scene.validationSnapshot().entranceStarts.filter { $0.key != tracks[30].id }.map(\.value)
        try check(sideStarts.min().map { captionStart <= $0 + 0.01 } == true)
        try await waitUntil { !scene.validationSnapshot().transitioning }
        try checkCenter(scene.validationPresentedFrames()[tracks[30].id])
        // Reverse during entrance; only the target entrance may survive.
        browser.setLayout(.carousel); configure()
        try await waitUntil { scene.validationSnapshot().phase == "sidesIn" }
        try await Task.sleep(for: .milliseconds(100))
        browser.setLayout(.wall); configure()
        try check(scene.validationSnapshot().sharedCenterID == tracks[30].id)
        try check(scene.validationDepartureOpacity.isEmpty)
        for layout in [BrowserLayout.carousel, .wall, .carousel, .wall] {
            try await Task.sleep(for: .milliseconds(35))
            browser.setLayout(layout); configure()
            scene.validationRefreshScene()
            try check(scene.validationDepartureOpacity.isEmpty)
            try check(scene.validationSnapshot().sharedCenterID == tracks[30].id)
            try checkCenter(scene.validationSharedCenterFrame)
        }
        try await waitUntil { !scene.validationSnapshot().transitioning }
        try check(scene.validationSnapshot().opacities[tracks[30].id] == 1)
        browser.setLayout(.carousel); configure()
        try await waitUntil { scene.validationSnapshot().phase == "sidesIn" }
        try await Task.sleep(for: .milliseconds(100))
        guard let interruptedFrame = scene.validationSharedCenterFrame ?? scene.validationPresentedFrames()[tracks[30].id] else {
            throw CheckFailure.failed("Missing center before reversal")
        }
        browser.setLayout(.wall); configure()
        guard let resumedFrame = scene.validationSharedCenterFrame ?? scene.validationPresentedFrames()[tracks[30].id] else {
            throw CheckFailure.failed("Missing center after reversal")
        }
        try check(abs(resumedFrame.width - interruptedFrame.width) < 0.15)
        try await waitUntil { !scene.validationSnapshot().transitioning }
        try check(scene.validationFoldMaskCount == 0 && scene.validationSnapshot().layout == .wall)
        try check(abs(scene.validationSnapshot().frames[tracks[30].id]!.width - wallSide) < 0.1)
        try checkCenter(scene.validationPresentedFrames()[tracks[30].id])
        let switchPhases = scene.validationSnapshot().phases.dropFirst(switchPhaseStart)
        try check(!switchPhases.contains("sidesOut") && !switchPhases.contains("centerOut"))
        browser.setLayout(.carousel)
        scene.configure(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in })
        try check(!scene.validationSnapshot().transitioning && scene.validationFoldMaskCount == 0)
        try check(!scene.validationReflections().isEmpty)
        try check(scene.validationReflections().values.allSatisfy { $0.revealFrom == nil })
        // The reflection reveal reaches the compositor on its next frame.
        try await waitUntil { scene.validationReflections().values.allSatisfy { abs($0.height - $0.fullHeight) < 0.01 } }
    }
}

private struct InteractionReference: Decodable {
    struct Progressive: Decodable { let loaded: Int; let slots: [Int] }
    struct RemoteCase: Decodable { let count: Int; let width: Double; let height: Double; let rects: [[Double]] }
    struct Visit: Decodable { let name: String; let source: String; let back: Int; let expanded: String? }
    struct CarouselDelay: Decodable { let distance: Int; let enter: Double; let exit: Double }
    struct Late: Decodable { let started: Double; let delay: Double }
    let commit: String
    let camera: [Double]
    let mask: [Double]
    let progressive: [Progressive]
    let remoteCases: [RemoteCase]
    let navigation: [Visit]
    let carouselDelays: [CarouselDelay]
    let late: Late
}

@MainActor
func pinnedProgressiveAssignmentsAndNavigation() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/browse-interaction-mainline.json")
    let expected = try JSONDecoder().decode(InteractionReference.self, from: Data(contentsOf: url))
    try check(expected.commit == "a0ebccce1a5e5cc2ad6ecb40d1628975e4a6377d")
    try check(abs(BrowseEntranceTiming.remainingDelay(distance: 250, elapsed: 0.1) - 0.2) < 0.000001)
    try check(BrowseEntranceTiming.remainingDelay(distance: 250, elapsed: 0.9) == max(0, (expected.late.started + expected.late.delay - 900) / 1000))
    for (index, value) in expected.camera.enumerated() { try check(abs(BrowseCameraMotion.progress(Double(index) / 60) - value) < 0.0000001) }
    try check(zip(SonoCoverMask.values(showing: false), expected.mask).allSatisfy { abs(Double($0) - $1) < 0.0000001 })
    try check(zip(SonoCoverMask.values(showing: true), expected.mask.reversed()).allSatisfy { abs(Double($0) - $1) < 0.0000001 })
    let tracks = (0..<180).map { i in
        LocalTrack(id: "netease/\(i + 1)", folderID: UUID(), url: url, title: i % 3 == 0 ? "很长的标题 \(i)" : "Song \(i)", artist: "Artist", album: "", duration: 0, coverURL: nil, playable: true, online: OnlineTrackInfo(songID: String(i + 1), albumID: "B", artistID: "C"))
    }
    let browser = MusicBrowser()
    let oldLayout = browser.layout
    defer { browser.setLayout(oldLayout) }
    browser.setLayout(.wall); browser.sourceOwner = "fixture"; browser.sourceTotal = 180
    browser.switchSource("playlist/p", intent: .root)
    var previousSlots: [Int]?, previousLoaded = 0
    for loaded in [1, 5, 18, 19, 20, 38, 61, 180] {
        let data = browser.data(for: Array(tracks.prefix(loaded)))
        try check(Set(data.assignment) == Set(0..<180))
        if let previousSlots {
            for index in 0..<previousLoaded { try check(data.assignment.firstIndex(of: index) == previousSlots.firstIndex(of: index)) }
        }
        previousSlots = data.assignment; previousLoaded = loaded
    }
    // Online sources preserve distinct, nonoverlapping seats at every size.
    browser.sourceOwner = "900"
    browser.switchSource("playlist/301", intent: .root)
    for row in expected.remoteCases {
        browser.sourceTotal = row.count
        let values = (0..<row.count).map { i in
            LocalTrack(id: "netease/\(i + 1)", folderID: UUID(), url: url, title: i % 3 == 0 ? "很长的标题 \(i)" : "Song \(i)", artist: "Artist", album: "", duration: 0, coverURL: nil, playable: true, online: OnlineTrackInfo(songID: String(i + 1), albumID: "B", artistID: "C"))
        }
        let size = CGSize(width: row.width, height: row.height)
        let field = browser.geometry(tracks: values, viewport: size)
        try check(Set(field.assignment ?? []) == Set(values.indices))
        for index in values.indices {
            let rect = field.rect(index)
            try check(!rect.isEmpty && field.bounds.contains(rect))
            for other in 0..<index {
                try check(!rect.intersects(field.rect(other)))
            }
        }
        let last = values.count - 1
        let expanded = browser.geometry(tracks: values, viewport: size, expanded: last)
        let camera = expanded.centered(on: last), focus = expanded.rect(last).offsetBy(dx: camera.x, dy: camera.y)
        try check(hypot(focus.midX - expanded.metrics.anchor.x, focus.midY - expanded.metrics.anchor.y) < 0.0001)
        for index in values.indices where index != last {
            try check(!expanded.rect(last).intersects(expanded.rect(index)))
        }
    }
    browser.sourceOwner = "fixture"; browser.sourceTotal = 180
    browser.switchSource("playlist/A", intent: .root)
    browser.location.expanded = tracks[4].id; browser.location.anchor = tracks[4].id
    browser.location.camera = CGPoint(x: 80, y: -45); browser.location.positioned = true
    var index = 0
    func compare() throws {
        let sample = expected.navigation[index]; index += 1
        try check(browser.sourceKey == sample.source && browser.backStack.count == sample.back)
        try check(browser.location.expanded?.replacingOccurrences(of: "netease/", with: "") == sample.expanded)
    }
    try compare()
    browser.switchSource("album/B", intent: .catalog, focus: tracks[0].id); try compare()
    browser.switchSource("artist/C", intent: .catalog, focus: tracks[0].id); try compare()
    browser.back(); try compare(); browser.back(); try compare()
    try check(browser.location.camera == CGPoint(x: 80, y: -45))
    browser.switchSource("album/B", intent: .catalog)
    browser.switchSource("artist/C", intent: .catalog)
    browser.switchSource("playlist/A", intent: .catalog); try compare()
    browser.switchSource("album/B", intent: .root); try compare()
    browser.search("Song", in: tracks)
    browser.switchSource("artist/C", intent: .catalog)
    browser.back()
    try check(browser.searching && browser.location.submittedQuery == "Song")
    browser.back()
    try check(!browser.searching && browser.sourceKey == "album/B")
}

@MainActor
func browseEntranceCompletionAndAppend() async throws {
    let viewport = CGSize(width: 1024, height: 720)
    let tracks = (0..<61).map { i in LocalTrack(id: "entrance-\(i)", folderID: UUID(), url: URL(fileURLWithPath: "/entrance-\(i).wav"), title: "Entrance \(i) long overflowing title for hover", artist: "Artist long overflowing name", album: "", duration: 0, coverURL: nil, playable: true) }
    let browser = MusicBrowser(); let previous = browser.layout
    defer { browser.setLayout(previous) }
    browser.setLayout(.wall); browser.sourceTotal = 61
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: viewport), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport))
    window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    func configure(_ values: [LocalTrack]) { scene.configure(tracks: values, browser: browser, reduceMotion: false, play: { _ in }) }
    configure(tracks)
    try await waitUntil { scene.validationSnapshot().phase == "idle" && scene.validationSnapshot().entranceStarts.isEmpty }
    let snapshot = scene.validationSnapshot()
    try check(snapshot.revealed.values.contains(true))
    let first = browser.location.anchor!
    if let small = snapshot.frames.first(where: { $0.value.height < 158 && $0.value.height >= 65 && $0.value.width >= 80 && $0.value.minX > 0 && $0.value.minY > 0 && $0.value.maxY < viewport.height }) {
        scene.validationPointer(CGPoint(x: small.value.minX + 15, y: small.value.minY + 45))
        let artist = scene.validationSnapshot()
        guard artist.hover == small.key && artist.reading[small.key] == 1 else { throw CheckFailure.failed("Hover expected \(small.key) at \(small.value), got \(artist.hover ?? "nil"), reading \(artist.reading[small.key] ?? -9)") }
        try check(abs((artist.controlOpacity[small.key] ?? 0) - 2.0 / 3) < 0.0001)
        scene.validationPointer(CGPoint(x: small.value.midX, y: small.value.midY))
        scene.validationPointer(CGPoint(x: -10, y: -10))
        try check(scene.validationSnapshot().reading[small.key] == -1 && scene.validationSnapshot().controlOpacity[small.key] == 0)
    } else { throw CheckFailure.failed("No visible small card for physical hit testing") }
    browser.expand(first, tracks: tracks, viewport: viewport); configure(tracks)
    try await Task.sleep(for: .milliseconds(650))
    browser.setLayout(.carousel); configure(tracks)
    try await waitUntil { !scene.validationSnapshot().transitioning }
    let states = scene.validationSnapshot().phases
    try check(states.contains("preparing") && !states.contains("sidesOut") && !states.contains("centerOut") && states.contains("sidesIn"))
    try check(scene.validationSnapshot().identities[first] == snapshot.identities[first])
    browser.setLayout(.wall); configure(tracks)
    try await waitUntil { !scene.validationSnapshot().transitioning }
    browser.switchSource("playlist/second", intent: .root)
    browser.sourceTotal = 61
    configure(Array(tracks.prefix(36)))
    let visit = browser.visit
    configure(tracks)
    try check(browser.visit == visit)
    try await waitUntil { !scene.validationSnapshot().transitioning }
    browser.setLayout(.carousel); configure(tracks)
    browser.setLayout(.wall); configure(tracks)
    scene.validationInterruptLayout()
    try check(!scene.validationSnapshot().transitioning)
}

@MainActor
private func checkEntranceCropsVisible(_ scene: BrowseCanvas, context: String) throws {
    let sides = (scene.validationContentLayer.sublayers ?? []).filter {
        !$0.isHidden && $0.opacity > 0 && $0.frame.intersects(scene.bounds) && $0.animation(forKey: "position") != nil
    }
    guard !sides.isEmpty else { throw CheckFailure.failed("No unfolding side covers: \(context)") }
    for tile in sides {
        guard let mask = tile.mask as? CAShapeLayer,
              let animation = mask.animation(forKey: "fold-edge") as? CAKeyframeAnimation,
              let paths = animation.values as? [CGPath], let final = mask.path else {
            throw CheckFailure.failed("Missing animated side crop: \(context), x=\(tile.position.x)")
        }
        // A registered animation is insufficient: an inverted crop can hide the
        // entire cover until the mask is removed at the end of the entrance.
        guard final.boundingBoxOfPath.width > 1,
              paths.dropFirst(paths.count / 3).contains(where: { $0.boundingBoxOfPath.width > 1 }) else {
            throw CheckFailure.failed("Side cover stays clipped throughout entrance: \(context), x=\(tile.position.x)")
        }
    }
}

@MainActor
func browseEntranceCropsAcrossPages() async throws {
    let browser = MusicBrowser(), previous = browser.layout
    defer { browser.setLayout(previous) }
    browser.setLayout(.carousel)
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.makeKeyAndOrderFront(nil)
    defer { window.close() }
    for size in [CGSize(width: 1440, height: 900), CGSize(width: 1024, height: 720)] {
        let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: size))
        window.setContentSize(size); window.contentView = scene
        for (source, center) in [("local", 0), ("playlist/crop-audit", 12), ("album/crop-audit", 23),
                                 ("artist/crop-audit", 12), ("artist/crop-audit/albums", 12), ("playback", 23),
                                 ("playlist/sparse-crop-audit", 12)] {
            let all = (0..<24).map { index in
                LocalTrack(id: "\(source)-\(index)", folderID: UUID(), url: URL(fileURLWithPath: "/crop/\(index).wav"),
                           title: "Cover \(index)", artist: "Artist", album: "Album", duration: 0, coverURL: nil, playable: true)
            }
            let items: [BrowseItem]
            if source.hasSuffix("/albums") {
                items = try (0..<24).map { index in
                    .entity(BrowseEntity(try OnlineJSON(data: Data("{\"id\":\(index),\"name\":\"Album \(index)\"}".utf8)), kind: .album))
                }
            } else { items = all.map(BrowseItem.song) }
            let sparse = source.contains("sparse")
            let shown = sparse ? items.enumerated().filter { [0, 6, 12, 18, 23].contains($0.offset) }.map(\.element) : items
            browser.switchSource(source, intent: .root, focus: items[center].id)
            browser.sourceTotal = items.count
            browser.sourceOrdinals = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, $0.offset) })
            scene.configureItems(tracks: shown, browser: browser, reduceMotion: false, orderedIDs: items.map(\.id), play: { _ in })
            // Unresolved playlist slots are layers too; they are intentionally
            // absent from the snapshot keyed by loaded song metadata.
            do { try await waitUntil { scene.validationContentLayer.sublayers?.contains { $0.animation(forKey: "position") != nil } == true } }
            catch { throw CheckFailure.failed("No side entrance on \(source), \(size): \(scene.validationSnapshot().phases)") }
            try checkEntranceCropsVisible(scene, context: "\(source), center \(center), \(size)")
            try await waitUntil { !scene.validationSnapshot().transitioning && scene.validationSnapshot().activeAnimations == 0 }
            try check(scene.validationFoldMaskCount == 0 && !scene.validationCenterHasFoldMask)
            if sparse {
                browser.setLayout(.wall)
                scene.configureItems(tracks: items, browser: browser, reduceMotion: false, play: { _ in })
                try await waitUntil { !scene.validationSnapshot().transitioning && scene.validationSnapshot().activeAnimations == 0 }
                browser.setLayout(.carousel)
                scene.configureItems(tracks: items, browser: browser, reduceMotion: false, play: { _ in })
                try await waitUntil { !scene.validationSnapshot().positionAnimationStarts.isEmpty }
                try checkEntranceCropsVisible(scene, context: "photo wall to carousel, \(size)")
                try await waitUntil { !scene.validationSnapshot().transitioning && scene.validationSnapshot().activeAnimations == 0 }
                try check(scene.validationFoldMaskCount == 0)
            }
        }
        scene.dispose()
    }
    print("PASS visible entrance crops on local, playlist, album, artist, artist albums, playback and sparse playlist pages")
}







@MainActor
func browseSourceChoreography() async throws {
    let viewport = CGSize(width: 1440, height: 900)
    let tracks = (1...48).map { id in LocalTrack(id: "netease/\(id)", folderID: UUID(), url: URL(fileURLWithPath: "/fixture/\(id)"), title: "歌曲 \(id)", artist: "歌手甲", album: "专辑甲", duration: 0, coverURL: nil, playable: true, online: OnlineTrackInfo(songID: String(id), albumID: "201", artistID: "101")) }
    let browser = MusicBrowser(), previous = MusicBrowser().layout
    defer { browser.setLayout(previous) }
    browser.sourceOwner = "900"; browser.sourceTotal = 48; browser.setLayout(.wall)
    browser.switchSource("playlist/choreography-A", intent: .root)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: viewport), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport))
    window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    func configure() { scene.configure(tracks: browser.filtered(tracks), browser: browser, reduceMotion: false, play: { _ in }) }
    configure()
    try await waitUntil { scene.validationSnapshot().entranceStarts.isEmpty && scene.validationSnapshot().phase == "idle" }
    browser.expand(tracks[5].id, tracks: tracks, viewport: viewport); configure()
    try await Task.sleep(for: .milliseconds(650))
    browser.switchSource("album/choreography-B", intent: .catalog, focus: tracks[5].id); configure()
    let retained = scene.validationSnapshot()
    try check(retained.sharedCenterID == tracks[5].id)
    try check(retained.sharedCaptionAnimations == 0)
    try await waitUntil { !scene.validationSnapshot().transitioning }
    // Forced-carousel pages do not change the ordinary page layout preference.
    // Set that preference on the playlist before testing carousel-only navigation.
    browser.back(); configure()
    try await waitUntil { !scene.validationSnapshot().transitioning }
    browser.setLayout(.carousel); configure()
    try await waitUntil { !scene.validationSnapshot().transitioning }
    browser.switchSource("album/choreography-B", intent: .catalog, focus: tracks[5].id); configure()
    try await waitUntil { !scene.validationSnapshot().transitioning }
    func checkEntrance(_ action: () -> Void) async throws {
        let phaseStart = scene.validationSnapshot().phases.count
        let previousCenter = browser.location.anchor
        action(); configure()
        let entering = scene.validationSnapshot()
        try check(scene.validationDepartureOpacity.isEmpty && entering.departingAnimationStarts.isEmpty)
        try check(["waiting", "sidesIn", "idle"].contains(entering.phase))
        let continuous = previousCenter != nil && entering.sharedCenterID == previousCenter
        if continuous {
            guard scene.validationCaptionEntranceCount == 0 else {
                throw CheckFailure.failed("Retained caption replayed on \(browser.sourceKey), starts=\(scene.validationCaptionEntranceStarts), opacity=\(scene.validationCaptionOpacities), phases=\(entering.phases), active=\(scene.validationCaptionEntranceCount)")
            }
            try check(scene.validationCaptionOpacities.allSatisfy { $0 == 1 })
            let mirror = scene.validationReflections()[previousCenter!]
            try check(mirror != nil && mirror?.revealFrom == nil)
            try check(abs(mirror!.height - mirror!.fullHeight) < 0.01)
        }
        if let id = browser.location.anchor, let centerStart = entering.entranceStarts[id] {
            guard let mirror = scene.validationReflections()[id] else {
                throw CheckFailure.failed("Missing reflection while new center is scaling in")
            }
            try check(mirror.startsWithCenter && mirror.followsCard)
            try check(mirror.revealFrom == 0 && mirror.revealTo == mirror.fullHeight)
            let captions = scene.validationCaptionEntranceStarts
            guard captions.count == 2 && captions.allSatisfy({ $0.map { abs($0 - centerStart) < 0.01 } == true }) else {
                throw CheckFailure.failed("Caption clocks differ on \(browser.sourceKey): center=\(centerStart), captions=\(captions)")
            }
            let counter = scene.validationCounterState
            guard counter.visible && !counter.animated else {
                throw CheckFailure.failed("Counter during entrance on \(browser.sourceKey): \(counter)")
            }
            let sides = entering.positionAnimationStarts.filter { $0.key != id }.map(\.value)
            try check(sides.min().map { abs($0 - centerStart) < 0.01 } == true)
        }
        let deadline = Date().addingTimeInterval(8)
        while scene.validationSnapshot().transitioning && Date() < deadline {
            let errors = scene.validationFoldEdgeErrors()
            guard errors.allSatisfy({ abs($0) < 1 }) else {
                throw CheckFailure.failed("Simultaneous entrance leaves a crop gap: \(errors)")
            }
            try await Task.sleep(for: .milliseconds(16))
        }
        try await waitUntil { !scene.validationSnapshot().transitioning }
        let phases = scene.validationSnapshot().phases.dropFirst(phaseStart)
        try check(phases.contains("sidesIn") && !phases.contains("sidesOut") && !phases.contains("centerOut"))
        try check(scene.validationSnapshot().source == browser.sourceKey)
        if continuous {
            try check(scene.validationCaptionEntranceCount == 0)
            try check(scene.validationCaptionOpacities.allSatisfy { $0 == 1 })
        }
    }
    try await checkEntrance { browser.switchSource("album/choreography-title", intent: .catalog, focus: tracks[5].id) }
    try check(browser.location.anchor == tracks[5].id)
    try await checkEntrance { browser.switchSource("artist/choreography-artist", intent: .catalog) }
    try await checkEntrance { browser.back() }
    try check(browser.sourceKey == "album/choreography-title" && browser.location.anchor == tracks[5].id)
    try await checkEntrance { browser.back() }
    try await checkEntrance { browser.back() }
    try check(browser.sourceKey == "playlist/choreography-A" && browser.location.anchor == tracks[5].id)
    try await checkEntrance { browser.switchSource("playlist/choreography-C", intent: .root) }
    try await checkEntrance { browser.switchSource("search/歌曲", intent: .push) }
    try await checkEntrance { browser.back() }
    try await checkEntrance { browser.search("歌曲 1", in: tracks) }
    try await checkEntrance { browser.clearSearch(in: tracks) }
    try await checkEntrance { browser.switchSource("playback", intent: .push, focus: tracks[5].id) }
    try await checkEntrance { browser.back() }
    try await checkEntrance { browser.switchSource("local", intent: .root) }
}

@MainActor
func browseSceneEvidence(_ output: URL) async throws {
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let browser = MusicBrowser(), previous = MusicBrowser().layout
    browser.sourceOwner = "900"; browser.sourceTotal = 48; browser.setLayout(.wall)
    browser.switchSource("playlist/301", intent: .root)
    func tracks(_ start: Int, _ count: Int) -> [LocalTrack] {
        (start..<start + count).map { id in LocalTrack(id: "netease/\(id)", folderID: UUID(), url: URL(fileURLWithPath: "/fixture/\(id)"), title: "歌曲 \(id)", artist: "歌手甲", album: id <= 18 ? "专辑甲" : "专辑乙", duration: 0, coverURL: nil, playable: true, online: OnlineTrackInfo(songID: String(id), albumID: id <= 18 ? "201" : "202", artistID: "101")) }
    }
    let a = tracks(1, 48), b = tracks(101, 5)
    let viewport = CGSize(width: 1440, height: 900)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: viewport), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.title = "Sono — native reference fixture"
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport))
    window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close(); browser.setLayout(previous) }
    var rows: [[String: Any]] = []
    func configure(_ values: [LocalTrack]) { scene.configure(tracks: values, browser: browser, reduceMotion: false, play: { _ in }) }
    func capture(_ name: String) async throws {
        try await waitUntil(seconds: 12) { !scene.validationSnapshot().transitioning && scene.validationSnapshot().phase == "idle" && scene.validationSnapshot().entranceStarts.isEmpty }
        try await Task.sleep(for: .milliseconds(80))
        let snapshot = scene.validationSnapshot()
        let frames = snapshot.frames.mapValues { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] }
        rows.append(["name": name, "layout": browser.layout.rawValue, "anchor": browser.location.anchor ?? "", "expanded": browser.location.expanded ?? "", "camera": [Double(browser.location.camera.x), Double(browser.location.camera.y)], "frames": frames, "phases": snapshot.phases])
        if let bitmap = scene.bitmapImageRepForCachingDisplay(in: scene.bounds) {
            scene.cacheDisplay(in: scene.bounds, to: bitmap)
            if let png = bitmap.representation(using: .png, properties: [:]) { try png.write(to: output.appendingPathComponent(name + ".png")) }
        }
        print("NATIVE_REFERENCE \(name)")
    }
    configure(a); try await capture("01-wall-rest")
    browser.expand(a[5].id, tracks: a, viewport: viewport); configure(a)
    try await Task.sleep(for: .milliseconds(650)); try await capture("02-wall-selected")
    browser.setLayout(.carousel); configure(a); try await capture("03-carousel-selected")
    browser.sourceTotal = 5; browser.switchSource("playlist/302", intent: .root); configure(b); try await capture("04-carousel-other")
    browser.sourceTotal = 48; browser.switchSource("playlist/301", intent: .root); configure(a); try await capture("05-carousel-return")
    try check(browser.location.expanded == a[5].id)
    browser.setLayout(.wall); configure(a); try await capture("06-wall-return")
    try JSONSerialization.data(withJSONObject: ["commit": "a0ebccce1a5e5cc2ad6ecb40d1628975e4a6377d", "boundary": "Production canvas, isolated metadata, AppKit bitmap capture; not a screen recording", "states": rows], options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("states.json"))
}

@MainActor
func wallCameraCoalescingAndPresentation() async throws {
    let size = CGSize(width: 1440, height: 900)
    let tracks = (0..<1376).map { i in LocalTrack(id: "camera-\(i)", folderID: UUID(), url: URL(fileURLWithPath: "/camera/\(i).wav"), title: "Camera \(i)", artist: "Artist", album: "", duration: 0, coverURL: nil, playable: true) }
    let browser = MusicBrowser(), previous = browser.layout
    defer { browser.setLayout(previous) }
    browser.setLayout(.wall)
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: size))
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    func configure(_ reduced: Bool = false) { scene.configure(tracks: tracks, browser: browser, reduceMotion: reduced, play: { _ in }) }
    configure(true); configure()
    try await Task.sleep(for: .milliseconds(30))
    var invalidations = 0
    let observer = browser.objectWillChange.sink { invalidations += 1 }
    defer { observer.cancel() }
    let start = browser.location.camera
    let before = scene.validationSnapshot()
    for _ in 0..<100 { scene.validationWallPan(dx: -0.5, dy: -0.25) }
    try check(invalidations == 0) // Complete input burst, one compositor submission.
    let captured = browser.captureView!()
    try check(captured.camera == CGPoint(x: start.x - 50, y: start.y - 25))
    try check(browser.location.camera == captured.camera && invalidations == 1)
    configure()
    let after = scene.validationSnapshot()
    for (id, frame) in before.frames where after.frames[id] != nil {
        try check(after.identities[id] == before.identities[id])
        try check(abs(after.frames[id]!.minX - frame.minX + 50) < 0.001)
        try check(abs(after.frames[id]!.minY - frame.minY + 25) < 0.001)
    }
    for i in 0..<40 {
        scene.validationWallPan(dx: i < 20 ? -80 : 80, dy: i < 20 ? -40 : 40, ended: true)
        configure()
        let field = browser.geometry(tracks: tracks, viewport: size)
        let actual = scene.validationSnapshot()
        for index in field.visibleIndices(camera: browser.location.camera, margin: 0) {
            let id = tracks[index].id
            let expected = field.rect(index).offsetBy(dx: browser.location.camera.x, dy: browser.location.camera.y)
            // CALayer reconstructs the frame origin from its position and bounds.
            guard let frame = actual.frames[id],
                  abs(frame.minX - expected.minX) < 0.001,
                  abs(frame.minY - expected.minY) < 0.001,
                  abs(frame.width - expected.width) < 0.001,
                  abs(frame.height - expected.height) < 0.001 else {
                throw CheckFailure.failed("Wall pan step \(i), \(id), camera \(browser.location.camera): expected \(expected), got \(String(describing: actual.frames[id]))")
            }
            try check(actual.opacities[id] == 1)
        }
    }
    let resting = scene.validationSnapshot()
    let target = resting.frames.sorted { $0.key < $1.key }.first { $0.value.minX > 0 && $0.value.maxX < size.width && $0.value.minY > 0 && $0.value.maxY < size.height }!
    let targetCenter = CGPoint(x: target.value.midX, y: target.value.midY)
    // A pending reveal may have no presentation layer yet, so the model frame
    // and opacity alone do not establish that the card has finished revealing.
    try await waitUntil {
        let snapshot = scene.validationSnapshot()
        guard snapshot.hidden[target.key] == false, snapshot.opacities[target.key] == 1,
              snapshot.entranceStarts[target.key] == nil,
              let presented = scene.validationPresentedFrames()[target.key] else { return false }
        return abs(presented.minX - target.value.minX) < 0.001 &&
            abs(presented.minY - target.value.minY) < 0.001 &&
            abs(presented.width - target.value.width) < 0.001 &&
            abs(presented.height - target.value.height) < 0.001
    }
    scene.validationPointer(targetCenter)
    try check(scene.validationSnapshot().hover == target.key)
    let oldRect = target.value
    let oldCamera = browser.location.camera
    browser.expand(target.key, tracks: tracks, viewport: size); configure()
    let animation = scene.validationSnapshot(), final = animation.frames[target.key]!
    let cameraDelta = CGPoint(x: browser.location.camera.x - oldCamera.x, y: browser.location.camera.y - oldCamera.y)
    let cardStart = animation.positionAnimationStarts[target.key] ?? CACurrentMediaTime()
    let cameraStart = animation.cameraAnimationStart ?? cardStart
    CATransaction.flush()
    for _ in 0..<3 {
        try await Task.sleep(for: .milliseconds(70))
        let now = CACurrentMediaTime()
        let p = BrowseCameraMotion.progress(min(1, (now - cardStart) / 0.56))
        let cameraProgress = BrowseCameraMotion.progress(min(1, (now - cameraStart) / 0.56))
        let presented = scene.validationPresentedFrames()[target.key]!
        let expected = CGPoint(x: oldRect.midX + (final.midX - oldRect.midX - cameraDelta.x) * p + cameraDelta.x * cameraProgress,
                               y: oldRect.midY + (final.midY - oldRect.midY - cameraDelta.y) * p + cameraDelta.y * cameraProgress)
        let error = hypot(presented.midX - expected.x, presented.midY - expected.y)
        guard error < 12 else {
            throw CheckFailure.failed("Wall expand \(target.key): center error \(error) pt, actual frame \(presented), expected center \(expected), card age \(now - cardStart), camera age \(now - cameraStart)")
        }
    }
    // Interrupt a real in-flight camera; continuity uses presentation, not its target.
    let presented = browser.captureView!().camera
    scene.validationWallPan(dx: -5, dy: 2, ended: true)
    try check(hypot(browser.location.camera.x - presented.x + 5, browser.location.camera.y - presented.y - 2) < 3)
    configure()
    scene.validationWallPan(dx: -17, dy: -9)
    let pending = browser.captureView!()
    browser.switchSource("album/camera-return", intent: .catalog)
    configure(true)
    browser.back(); configure(true)
    try check(browser.location.camera == pending.camera)
    scene.dispose()
    try await Task.sleep(for: .milliseconds(30))
    try check(scene.validationSnapshot().identities.isEmpty)
}


@MainActor
func wallTextDragPreservesClick() async throws {
    let size = CGSize(width: 1440, height: 900)
    let tracks = (0..<180).map { i in
        LocalTrack(id: "link-drag-\(i)", folderID: UUID(), url: URL(fileURLWithPath: "/\(i).wav"), title: "Title", artist: "Artist", album: "Album", duration: 0, coverURL: nil, playable: true,
                   online: OnlineTrackInfo(songID: String(i), albumID: "album", artistID: "artist"))
    }
    let browser = MusicBrowser(), previous = browser.layout
    defer { browser.setLayout(previous) }
    browser.setLayout(.wall)
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: size))
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    var albums = 0, artists = 0, plays = 0
    func configure() { scene.configure(tracks: tracks, browser: browser, reduceMotion: true, catalog: { _, album in if album { albums += 1 } else { artists += 1 } }, play: { _ in plays += 1 }) }
    configure()
    func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: scene.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func point(artist: Bool) -> CGPoint {
        let frame = scene.validationSnapshot().frames.values.first { $0.minX > 0 && $0.maxX < size.width && $0.minY > 0 && $0.maxY < size.height }!
        return CGPoint(x: frame.minX + 20, y: frame.minY + (artist ? 46 : 20))
    }
    browser.expand(tracks[0].id, tracks: tracks, viewport: size); configure()
    let expandedFrame = scene.validationSnapshot().frames[tracks[0].id]!
    for offset: CGFloat in [30, 56] {
        let blank = CGPoint(x: expandedFrame.midX, y: expandedFrame.minY + offset)
        scene.validationPointer(blank)
        scene.mouseDown(with: event(.leftMouseDown, blank)); scene.mouseUp(with: event(.leftMouseUp, blank)); configure()
        try check(albums == 0 && artists == 0)
    }
    let album = point(artist: false)
    scene.mouseDown(with: event(.leftMouseDown, album)); scene.mouseUp(with: event(.leftMouseUp, album))
    try check(albums == 1 && artists == 0 && plays == 0)
    for artist in [false, true] {
        let start = point(artist: artist), before = browser.captureView!().camera
        let end = CGPoint(x: start.x - 40, y: start.y - 20)
        scene.mouseDown(with: event(.leftMouseDown, start)); scene.mouseDragged(with: event(.leftMouseDragged, end)); scene.mouseUp(with: event(.leftMouseUp, end)); configure()
        let after = browser.captureView!().camera
        try check(abs(after.x - before.x + 40) < 0.01 && abs(after.y - before.y + 20) < 0.01)
        try check(albums == 1 && artists == 0 && plays == 0)
    }
}

@MainActor
func wallRapidSelectionCentersLatest() async throws {
    let size = CGSize(width: 1440, height: 900), folder = UUID()
    let tracks = (0..<180).map { i in LocalTrack(id: "rapid-\(i)", folderID: folder, url: URL(fileURLWithPath: "/rapid/\(i).wav"), title: "Track \(i)", artist: "Artist", album: "", duration: 0, coverURL: nil, playable: true) }
    let browser = MusicBrowser(), previous = browser.layout
    defer { browser.setLayout(previous) }
    browser.setLayout(.wall)
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: size))
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    func configure(_ reduced: Bool = false) { scene.configure(tracks: tracks, browser: browser, reduceMotion: reduced, play: { _ in }) }
    configure(true); configure()
    for _ in 0..<3 {
        let current = browser.location.expanded
        let candidate = scene.validationSnapshot().frames.sorted { $0.key < $1.key }.first {
            $0.key != current && scene.bounds.insetBy(dx: 30, dy: 30).contains($0.value)
        }!
        browser.expand(candidate.key, tracks: tracks, viewport: size); configure()
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(60))
        let shown = try scene.validationPresentedFrames()[candidate.key].unwrap("Missing animated card")
        let click = CGPoint(x: shown.midX, y: shown.midY)
        let mouseDown = NSEvent.mouseEvent(with: .leftMouseDown, location: scene.convert(click, to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        scene.mouseDown(with: mouseDown)
        try check(scene.validationSnapshot().keyboardFocus?.hasPrefix(candidate.key + "/") == true)
        let mouseUp = NSEvent.mouseEvent(with: .leftMouseUp, location: scene.convert(click, to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
        scene.mouseUp(with: mouseUp)
        scene.validationInterruptLayout()
        let next = tracks[(tracks.firstIndex { $0.id == candidate.key }! + 1) % tracks.count]
        browser.expand(next.id, tracks: tracks, viewport: size); configure()
        let snapshot = scene.validationSnapshot()
        try check(snapshot.expanded == next.id)
        let target = snapshot.frames[next.id]!, center = browser.geometry(tracks: tracks, viewport: size).metrics.centerRect
        try check(abs(target.midX - center.midX) < 0.001 && abs(target.midY - center.midY) < 0.001)
        try await Task.sleep(for: .milliseconds(650))
        let presented = scene.validationSnapshot().frames[next.id]!
        try check(abs(presented.midX - center.midX) < 1 && abs(presented.midY - center.midY) < 1)
    }
}

@MainActor
func browseResizeContinuity() async throws {
    let tracks = (0..<39).map { i in LocalTrack(id: "resize-\(i)", folderID: UUID(), url: URL(fileURLWithPath: "/resize-\(i)"), title: "Resize \(i)", artist: "Artist", album: "", duration: 0, coverURL: nil, playable: true) }
    let browser = MusicBrowser(), previous = browser.layout
    browser.setLayout(.wall)
    defer { browser.setLayout(previous) }
    let window = SonoWindow(session: PlayerSession(), contentRect: CGRect(x: 0, y: 0, width: 1024, height: 720), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.delegate = window
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1024, height: 720))
    window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    func configure() { scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in }) }
    configure()
    try await waitUntil { scene.validationSnapshot().phase == "idle" }
    browser.expand(tracks[38].id, tracks: tracks, viewport: scene.bounds.size); configure()
    try await waitUntil { scene.validationSnapshot().activeAnimations == 0 }
    func checkCenter() async throws {
        let expected = BrowseMetrics(viewport: scene.bounds.size)
        CATransaction.flush()
        do { try await waitUntil {
            guard let frame = scene.validationPresentedFrames()[tracks[38].id] else { return false }
            return abs(frame.midX - expected.anchor.x) < 0.1 && abs(frame.midY - expected.anchor.y) < 0.1 && abs(frame.width - expected.side) < 0.1
        } } catch { throw CheckFailure.failed("Resize center: actual \(String(describing: scene.validationPresentedFrames()[tracks[38].id])), expected \(expected.centerRect), camera \(browser.location.camera), phase \(scene.validationSnapshot().phase)") }
        guard let frame = scene.validationPresentedFrames()[tracks[38].id] else { throw CheckFailure.failed("Missing resized center") }
        try check(abs(frame.midX - expected.anchor.x) < 0.1 && abs(frame.midY - expected.anchor.y) < 0.1)
        try check(abs(frame.width - expected.side) < 0.1)
        try check(browser.location.anchor == tracks[38].id)
    }
    for size in [CGSize(width: 800, height: 650), CGSize(width: 1200, height: 650), CGSize(width: 800, height: 850), CGSize(width: 1024, height: 720)] {
        window.resize(to: size)
        try await waitUntil { scene.bounds.size == size }
        configure(); try await waitUntil { scene.validationSnapshot().activeAnimations == 0 }
        try await checkCenter()
    }
    browser.setLayout(.carousel); configure()
    try await Task.sleep(for: .milliseconds(120))
    window.resize(to: CGSize(width: 800, height: 650))
    try await waitUntil { scene.bounds.size == CGSize(width: 800, height: 650) }
    configure(); try await waitUntil { scene.validationSnapshot().phase == "idle" && scene.validationSnapshot().activeAnimations == 0 }
    try await checkCenter()
    browser.setLayout(.wall); configure()
    try await Task.sleep(for: .milliseconds(120))
    window.resize(to: CGSize(width: 1024, height: 720))
    try await waitUntil { scene.bounds.size == CGSize(width: 1024, height: 720) }
    configure(); try await waitUntil { scene.validationSnapshot().phase == "idle" && scene.validationSnapshot().activeAnimations == 0 }
    try await checkCenter()
    for invalid in [CGSize(width: 800, height: 600), CGSize(width: 1440, height: 600), CGSize(width: 800, height: 1800)] {
        window.setFrame(CGRect(origin: window.frame.origin, size: invalid), display: true)
        try await Task.sleep(for: .milliseconds(40))
        try check(BrowseViewport(scene.bounds.size).valid)
    }
}

@MainActor
func quickListVirtualizationAndExit() async throws {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let view = QuickListView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    window.contentView = view; window.makeKeyAndOrderFront(nil)
    defer { view.dispose(); window.close() }
    var center = "", chosen = "", played = false
    let visibleSong = LocalTrack(id: "song/8000", folderID: UUID(), url: URL(fileURLWithPath: "/fixture/quick-list.wav"),
                                 title: "Song", artist: "Artist", album: "", duration: 0, coverURL: nil, playable: true)
    let entries = (0..<100_000).map { QuickListEntry(id: "song/\($0)", track: $0 == 8000 ? visibleSong : nil) }
    view.update(entries, initial: "song/8000", centerChanged: { center = $0 }, demand: { _ in }, select: { chosen = $0; played = $1 })
    view.layoutSubtreeIfNeeded()
    func findTable(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews { if let found = findTable(in: child) { return found } }
        return nil
    }
    guard let table = findTable(in: view) else { throw CheckFailure.failed("Missing native list") }
    try check(table.numberOfRows == 100_000)
    guard table.row(at: NSPoint(x: 1, y: table.visibleRect.minY + 1)) == 8000 else { throw CheckFailure.failed("Top row mismatch: visible=\(table.visibleRect), clip=\(table.enclosingScrollView!.contentView.bounds), center=\(center)") }
    try check(table.subviews.count < 100)
    let firstCell = table.view(atColumn: 0, row: 8000, makeIfNecessary: true)!
    let secondCell = table.view(atColumn: 0, row: 8001, makeIfNecessary: true)!
    firstCell.layoutSubtreeIfNeeded()
    let cover = firstCell.subviews.compactMap { $0 as? NSImageView }.first!
    let texts = firstCell.subviews.compactMap { $0 as? NSTextField }
    let textBounds = texts.map(\.frame).reduce(CGRect.null) { $0.union($1) }
    try check(cover.frame.size == NSSize(width: 44, height: 44))
    try check(cover.frame.midY == textBounds.midY)
    let playButton = firstCell.subviews.compactMap { $0 as? NSButton }.first!
    let hover = NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
    let scrim = SonoGeneratedColors.quickPlayScrim.sonoCGColor(in: playButton.effectiveAppearance)
    firstCell.mouseEntered(with: hover)
    try check(!playButton.isHidden && playButton.alphaValue == 1)
    try check(playButton.layer?.backgroundColor == scrim)
    playButton.mouseEntered(with: hover)
    try check(playButton.layer?.backgroundColor == scrim)
    playButton.mouseExited(with: hover)
    try check(playButton.layer?.backgroundColor == scrim)
    secondCell.mouseEntered(with: hover)
    try check(firstCell.layer?.backgroundColor?.alpha == 0)
    try check(playButton.alphaValue == 0 && playButton.layer?.backgroundColor?.alpha == 0)
    try check((secondCell.layer?.backgroundColor?.alpha ?? 0) > 0)
    let clip = table.enclosingScrollView!.contentView
    clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY + 128))
    try await waitUntil { secondCell.layer?.backgroundColor?.alpha == 0 }
    try check(center == "song/8002")
    let alignedOffset = clip.bounds.minY
    // Clipping only the outer padding preserves the same song. Clipping its
    // cover/metadata moves the exit destination to the next complete song.
    clip.scroll(to: NSPoint(x: 0, y: alignedOffset + 8))
    try check(center == "song/8002")
    clip.scroll(to: NSPoint(x: 0, y: alignedOffset + 32))
    try check(center == "song/8003")
    clip.scroll(to: NSPoint(x: 0, y: alignedOffset + 64))
    try check(center == "song/8003")
    guard let rail = view.subviews.first(where: { $0.identifier?.rawValue == "quick-list-scrollbar" }) as? QuickListRail,
          let scroll = table.enclosingScrollView else { throw CheckFailure.failed("Missing scrollbar") }
    try check(rail.frame.minX - scroll.frame.maxX == 24 && rail.frame.width == 32)
    try check(QuickListScrollbarStyle.width == 8 && QuickListScrollbarStyle.trackWidth == QuickListScrollbarStyle.width && QuickListScrollbarStyle.minimumThumbHeight == 36)
    let consoleWidth = BrowseMetrics(viewport: view.bounds.size).consoleWidth
    try check(scroll.frame.width == consoleWidth)
    let coverLeadingEdge = scroll.frame.minX + SonoDesktopTokens.Spacing.s8
    let thumbTrailingEdge = rail.frame.midX + QuickListScrollbarStyle.width / 2
    try check(abs((coverLeadingEdge + thumbTrailingEdge) / 2 - view.bounds.midX) < 0.01)
    func clickEvent(_ type: NSEvent.EventType, point: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    let gapPoint = view.convert(NSPoint(x: scroll.frame.maxX + 12, y: scroll.frame.midY), to: nil)
    view.mouseDown(with: clickEvent(.leftMouseDown, point: gapPoint))
    view.mouseUp(with: clickEvent(.leftMouseUp, point: gapPoint))
    try check(chosen.isEmpty)
    let remote = NSPoint(x: rail.bounds.midX, y: rail.bounds.height * 0.8)
    rail.indicatorVisible = false
    try check(view.hitTest(rail.convert(remote, to: view.superview)) === rail)
    let remotePoint = rail.convert(remote, to: nil)
    rail.mouseDown(with: clickEvent(.leftMouseDown, point: remotePoint))
    try check(NSCursor.current == NSCursor.closedHand)
    rail.mouseUp(with: clickEvent(.leftMouseUp, point: remotePoint))
    try check(NSCursor.current == NSCursor.pointingHand)
    rail.mouseMoved(with: hover)
    try check(NSCursor.current == NSCursor.pointingHand)
    let firstVisible = table.row(at: NSPoint(x: 1, y: table.visibleRect.minY + 1))
    try check(firstVisible > 70_000 && firstVisible < 90_000 && chosen.isEmpty && !played)
    try check(rail.indicatorVisible)
    rail.mouseEntered(with: hover)
    try await waitUntil(seconds: 5) { !rail.indicatorVisible }
    let rows = table.rows(in: table.visibleRect)
    let firstComplete = (rows.location..<NSMaxRange(rows)).first { row in
        guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true),
              let cover = cell.subviews.compactMap({ $0 as? NSImageView }).first else { return false }
        cell.layoutSubtreeIfNeeded()
        return table.visibleRect.contains(cover.convert(cover.bounds, to: table))
    }!
    let exitCenter = "song/\(firstComplete)"
    try check(center == exitCenter)
    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else { throw CheckFailure.failed("Missing key event") }
    view.keyDown(with: event)
    try await waitUntil { chosen == exitCenter }
    try check(!played)
    let shortList = QuickListView(frame: view.frame)
    window.contentView = shortList
    shortList.update(Array(entries.prefix(3)), initial: "song/0", centerChanged: { _ in }, demand: { _ in }, select: { _, _ in })
    shortList.layoutSubtreeIfNeeded()
    guard let shortTable = findTable(in: shortList) else { throw CheckFailure.failed("Missing short list") }
    try check(shortTable.frame.minY == 0 && shortTable.visibleRect.minY == 0)
    shortList.dispose()
    let browser = MusicBrowser(), saved = browser.layout
    defer { browser.setLayout(saved) }
    browser.setLayout(.carousel); browser.location.anchor = "song/8000"
    browser.enterQuickList(); try check(browser.quickListOpen)
    browser.switchSource("playlist/other")
    try check(!browser.quickListOpen)
}

@MainActor
func quickListTopSnapping() async throws {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let view = QuickListView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    window.contentView = view; window.makeKeyAndOrderFront(nil)
    defer { view.dispose(); window.close() }
    var center = ""
    view.update((0..<1000).map { QuickListEntry(id: "snap/\($0)", track: nil) }, initial: "snap/10", centerChanged: { center = $0 }, demand: { _ in }, select: { _, _ in })
    view.layoutSubtreeIfNeeded()
    let scroll = view.subviews.compactMap { $0 as? NSScrollView }.first!
    let table = scroll.documentView!.subviews.compactMap { $0 as? NSTableView }.first!
    let clip = scroll.contentView
    let notifications = NotificationCenter.default
    func setOffset(_ y: CGFloat) { clip.scroll(to: CGPoint(x: 0, y: y)); scroll.reflectScrolledClipView(clip) }
    func release(at offset: CGFloat, to row: Int) async throws {
        notifications.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        setOffset(offset)
        notifications.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        try await Task.sleep(for: .milliseconds(230))
        try check(abs(clip.bounds.minY - offset) < 0.01)
        notifications.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await waitUntil { abs(clip.bounds.minY - CGFloat(row) * 64) < 0.01 }
        try check(center == "snap/\(row)")
    }
    try await release(at: 10 * 64 + 16, to: 10) // Most of the cover is visible.
    try await release(at: 10 * 64 + 48, to: 11) // Only the bottom remains.
    try await release(at: 10 * 64 + 32, to: 10) // Exactly half keeps the current row.
    // A new gesture owns the viewport immediately, even during a snap.
    setOffset(20 * 64 + 48)
    notifications.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    try await Task.sleep(for: .milliseconds(40))
    notifications.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    setOffset(24 * 64 + 16)
    try await Task.sleep(for: .milliseconds(230))
    try check(abs(clip.bounds.minY - (24 * 64 + 16)) < 0.01)
    notifications.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    try await waitUntil { abs(clip.bounds.minY - 24 * 64) < 0.01 }
    // Legacy wheel events use their idle boundary instead of a gesture-end event.
    setOffset(30 * 64 + 48)
    notifications.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
    try await waitUntil { abs(clip.bounds.minY - 31 * 64) < 0.01 }
    let end = scroll.documentView!.bounds.height - clip.bounds.height
    notifications.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    setOffset(end)
    notifications.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    try await waitUntil { abs(clip.bounds.minY - end) < 0.01 }
    try check(end.truncatingRemainder(dividingBy: 64) == 0 && table.visibleRect.maxY >= table.bounds.maxY)
}



@MainActor
func carouselRailSparseNavigation() async throws {
    let browser = MusicBrowser(), previous = browser.layout
    defer { browser.setLayout(previous) }
    browser.setLayout(.carousel); browser.switchSource("playlist/sparse-carousel", intent: .root)
    let ids = (0..<100_000).map { "sparse/\($0)" }
    browser.sourceOrderedIDs = ids
    browser.sourceOrdinals = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
    let folder = UUID()
    func track(_ index: Int) -> LocalTrack {
        LocalTrack(id: ids[index], folderID: folder, url: URL(fileURLWithPath: "/sparse/\(index).wav"),
                   title: "Song \(index)", artist: "Artist", album: "", duration: 10, coverURL: nil, playable: true)
    }
    let viewport = CGSize(width: 1440, height: 900)
    // Directly delivered fixture events own the pointer in this scenario.
    final class RailFixtureWindow: NSWindow {
        override var mouseLocationOutsideOfEventStream: NSPoint { NSPoint(x: -100, y: -100) }
    }
    let window = RailFixtureWindow(contentRect: CGRect(origin: .zero, size: viewport), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.ignoresMouseEvents = true
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport))
    window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    var demands: [[String]] = [], plays = 0
    scene.setCarouselCallbacks(demand: { demands.append($0) }, play: { _ in plays += 1 })
    scene.configure(tracks: [], browser: browser, reduceMotion: true, orderedIDs: ids, play: { _ in plays += 1 })
    guard let rail = scene.subviews.compactMap({ $0 as? CarouselRail }).first else { throw CheckFailure.failed("Missing carousel rail") }
    try check(rail.count == 100_000 && rail.knob.width == 36)
    func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: rail.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    let remote = CGPoint(x: rail.knob.width / 2 + (rail.bounds.width - rail.knob.width) * 0.8, y: rail.knob.midY)
    // Neither pointer movement nor a click may wake a hidden rail.
    try check(!rail.indicatorVisible)
    rail.mouseMoved(with: event(.mouseMoved, remote))
    rail.mouseDown(with: event(.leftMouseDown, remote)); rail.mouseUp(with: event(.leftMouseUp, remote))
    scene.validationCarouselTick()
    try check(scene.validationCarouselOrdinal == 0 && !rail.indicatorVisible)
    rail.scrollActivity()
    let ink = rail.layer!
    let requests = demands.count
    rail.mouseDown(with: event(.leftMouseDown, remote)); scene.validationCarouselTick()
    try check(rail.dragging && scene.validationCarouselOrdinal == 79_999)
    try check(demands.count == requests && scene.validationUnknownCarouselCount < 40 && plays == 0)
    try check(scene.validationSnapshot().captionText == "正在读取歌曲信息")
    let position = scene.validationSnapshot().motion!.position
    rail.mouseUp(with: event(.leftMouseUp, remote)); scene.validationCarouselTick(); scene.validationCarouselTick()
    try check(!rail.dragging && scene.validationCarouselOrdinal == 79_999)
    try check(demands.last?.contains(ids[79_999]) == true && browser.location.anchor == ids[79_999])
    scene.configure(tracks: [track(0), track(79_999)], browser: browser, reduceMotion: true, orderedIDs: ids, play: { _ in plays += 1 })
    try check(scene.validationCarouselOrdinal == 79_999 && scene.validationSnapshot().captionText == "Song 79999")
    try check(abs(scene.validationSnapshot().motion!.position - position.rounded()) < 0.001)
    try check(scene.validationSnapshot().counterText == "80000/100000" && plays == 0)
    // A focused rail still fades after 2.5 seconds; moving the pointer cannot
    // extend the deadline, and actual scrolling cancels an in-progress fade.
    rail.scrollActivity()
    try await Task.sleep(for: .milliseconds(650))
    rail.mouseMoved(with: event(.mouseMoved, remote))
    try await waitUntil(seconds: 2.25) {
        rail.indicatorVisible && ink.opacity == 0 && ink.animation(forKey: "rail-fade") != nil
    }
    rail.scrollActivity()
    try check(ink.opacity == 1 && ink.animation(forKey: "rail-fade") == nil)
    try await Task.sleep(for: .milliseconds(650))
    rail.mouseMoved(with: event(.mouseMoved, remote))
    try await waitUntil(seconds: 2.35) { !rail.indicatorVisible }
    _ = rail.accessibilityPerformIncrement(); scene.validationCarouselTick(); scene.validationCarouselTick()
    try check(scene.validationCarouselOrdinal == 80_000 && plays == 0)
    scene.validationNavigateCarousel(to: 99_999); scene.validationCarouselTick()
    try check(scene.validationCarouselOrdinal == 99_999)
    browser.enterQuickList()
    try check(browser.quickListCenter == ids[99_999])
    scene.configure(tracks: [track(0), track(79_999)], browser: browser, reduceMotion: true, orderedIDs: ids, play: { _ in })
    try check(rail.isHidden && !rail.dragging)
}

@MainActor
func carouselCaptionDuringNavigation() async throws {
    let browser = MusicBrowser(), previous = browser.layout
    defer { browser.setLayout(previous) }
    browser.setLayout(.carousel); browser.switchSource("playlist/caption-navigation", intent: .root)
    let folder = UUID()
    let tracks = ["续集", "失恋 (Live)", "Young and Beautiful"].enumerated().map { i, title in
        LocalTrack(id: "caption/\(i)", folderID: folder, url: URL(fileURLWithPath: "/caption/\(i).wav"), title: title, artist: "容祖儿", album: "", duration: 10, coverURL: nil, playable: true)
    }
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
    try await waitUntil { scene.validationSnapshot().phase == "idle" }
    for index in tracks.indices {
        scene.validationCarouselJump(to: index)
        let ink = scene.validationCaptionTitleInk()
        guard CGFloat(ink.columns) > SonoTypography.width(tracks[index].title, size: 16, weight: .semibold) * 1.4 else {
            throw CheckFailure.failed("Clipped caption \(tracks[index].title): ink=\(ink.columns), \(ink.layout)")
        }
    }
}

@MainActor
func carouselCompactPreviewLifecycle() async throws {
    let browser = MusicBrowser(), old = browser.layout
    defer { browser.setLayout(old) }
    browser.setLayout(.carousel)
    let folder = UUID()
    let tracks = (0..<100).map { i in LocalTrack(id: "compact/\(i)", folderID: folder, url: URL(fileURLWithPath: "/\(i).wav"), title: "Song \(i)", artist: "Artist", album: "", duration: 1, coverURL: nil, playable: true) }
    let scene = BrowseCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    var played = false
    scene.configure(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in played = true })
    let rail = scene.subviews.compactMap { $0 as? CarouselRail }.first!
    func event(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent { NSEvent.mouseEvent(with: type, location: rail.convert(CGPoint(x: x, y: rail.knob.midY), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
    // The first thumb must be fully reachable beside the overlaid source capsule.
    try check(scene.validationCarouselOrdinal == 0)
    let firstThumb = rail.convert(rail.knob, to: scene)
    try check(firstThumb.minX >= SonoChromeMetrics.horizontalInset + SonoChromeMetrics.buttonSize + 16)
    try check(rail.frame.maxX == scene.bounds.maxX - 24)
    rail.scrollActivity()
    let start = rail.knob.midX
    rail.mouseDown(with: event(.leftMouseDown, start))
    try check(scene.validationPreviewPhase == "moving" && scene.validationPreviewContentHidden)
    let identities = scene.validationSnapshot().identities
    rail.mouseDragged(with: event(.leftMouseDragged, start + 600)); scene.validationCarouselTick()
    try check(scene.validationPreviewPhase == "moving" && scene.validationSnapshot().identities == identities)
    rail.mouseUp(with: event(.leftMouseUp, start + 600))
    try await waitUntil { scene.validationPreviewPhase == "off" }
    try check(!scene.validationPreviewContentHidden && browser.location.anchor != tracks[0].id && !played)
    rail.scrollActivity(); rail.mouseDown(with: event(.leftMouseDown, rail.knob.midX)); rail.mouseUp(with: event(.leftMouseUp, rail.knob.midX))
    try await waitUntil { scene.validationPreviewPhase == "off" }
    try check(!played)

    // Cached artwork and its label keep their layer identity while moving between columns.
    let preview = CarouselPreview()
    let bitmap = SonoAssets.bitmap("local-default", pixels: 192)
    func updatePreview(_ position: CGFloat) {
        preview.update(CarouselGeometry(count: tracks.count, viewport: scene.bounds.size, position: position), ids: tracks.map(\.id), track: { tracks[$0] }, image: { _ in bitmap }, scale: 2, reduced: true, settling: false)
    }
    updatePreview(50)
    let tile = preview.sublayers!.first { root in root.sublayers!.contains { (($0 as? CATextLayer)?.string as? NSAttributedString)?.string == "Song 50" } }!
    let cover = tile.sublayers!.first!, startX = tile.position.x
    try check(cover.contents != nil)
    updatePreview(50.5)
    try check(tile.superlayer === preview && tile.position.x < startX && cover === tile.sublayers!.first)
    updatePreview(90)
    try check((preview.sublayers?.count ?? 0) <= 7)
    for (viewport, expected) in [(CGSize(width: 1440, height: 900), 5),
                                 (CGSize(width: 1852, height: 650), 9),
                                 (CGSize(width: 3440, height: 900), 13)] {
        let geometry = CarouselGeometry(count: tracks.count, viewport: viewport, position: 50)
        let visible = preview.visibleIndices(geometry)
        try check(visible.count == expected && visible.first == 50)
        preview.update(geometry, ids: tracks.map(\.id), track: { tracks[$0] }, image: { _ in bitmap }, scale: 2, reduced: true, settling: false)
        try check(preview.sublayers?.count == preview.tileIndices(geometry).count)
        try check(preview.coverRect(50, geometry: geometry).midX == viewport.width / 2)
    }
    preview.reset()
}
