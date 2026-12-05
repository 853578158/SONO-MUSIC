import AppKit
import AVFoundation
import Foundation
import CoreGraphics
import ImageIO
import MediaPlayer
import Combine



@MainActor
func searchLayoutPreservesOrdinaryPreference() throws {
    let browser = MusicBrowser()
    let previous = browser.layout
    defer { browser.switchSource("local"); browser.setLayout(previous) }
    browser.setLayout(.wall)
    browser.location.anchor = "saved-local"
    for source in ["search/query", "artist/1", "album/2"] {
        browser.switchSource(source, intent: .push)
        try check(browser.carouselOnly && browser.layout == .carousel)
        browser.setLayout(.wall)
        try check(browser.layout == .carousel)
        browser.back()
        try check(browser.sourceKey == "local" && browser.layout == .wall)
        try check(browser.location.anchor == "saved-local")
    }
    browser.switchSource("playlist/3")
    browser.setLayout(.carousel)
    browser.switchSource("search/empty", intent: .push)
    browser.back()
    try check(browser.layout == .carousel && !browser.carouselOnly)
    browser.setLayout(.wall)
    browser.search("filter", in: [])
    try check(!browser.carouselOnly && browser.layout == .wall)
}

func cancelledAndLateCandidatesCannotCommit() throws {
    var gate = PlaybackGate()
    let first = gate.begin()
    let second = gate.begin()
    try check(!gate.commit(first))
    try check(gate.commit(second))
    try check(!gate.commit(second))
    let cancelled = gate.begin()
    gate.cancel()
    try check(!gate.commit(cancelled))
}

func temporaryDirectory() throws -> URL {
    let url = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sono-Player-macOS-Files/temporary/current", isDirectory: true)
        .appendingPathComponent("SonoNativeTests-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func writeWave(_ url: URL, seconds: Double = 0.6) throws {
    let count = Int(seconds * 44100)
    var data = Data()
    func ascii(_ s: String) { data.append(contentsOf: s.utf8) }
    func u32(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
    func u16(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
    ascii("RIFF"); u32(UInt32(36 + count * 2)); ascii("WAVEfmt "); u32(16); u16(1); u16(1); u32(44100); u32(88200); u16(2); u16(16); ascii("data"); u32(UInt32(count * 2))
    data.append(Data(count: count * 2))
    try data.write(to: url)
}

func access(_ directory: URL) -> FolderAccess {
    FolderAccess(record: .init(id: UUID(), name: directory.lastPathComponent, bookmark: Data()), url: directory)
}

func recursiveNaturalOrderAndMissingMetadata() async throws {
    let root = try temporaryDirectory()
    try writeWave(root.appendingPathComponent("10.wav"))
    try writeWave(root.appendingPathComponent("2.wav"))
    try Data("invalid".utf8).write(to: root.appendingPathComponent("3.mp3"))
    let nested = root.appendingPathComponent("nested")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try writeWave(nested.appendingPathComponent("hidden.wav"))
    let result = try await LibraryScanner.scan([access(root)], cache: root.appendingPathComponent("cache"))
    try check(result.tracks.map { $0.url.lastPathComponent } == ["2.wav", "3.mp3", "10.wav", "hidden.wav"])
    try check(result.tracks[0].title == "2")
    try check(result.tracks[0].artist == "本地音频")
    try check(result.tracks[0].duration > 0)
    try check(result.tracks[0].playable)
    try check(!result.tracks[1].playable)
    try check(result.warnings.isEmpty)
}

func cancelledScanDoesNotReturnResults() async throws {
    let root = try temporaryDirectory()
    try writeWave(root.appendingPathComponent("1.wav"))
    let source = access(root)
    let task = Task { try await LibraryScanner.scan([source], cache: root.appendingPathComponent("cache")) }
    task.cancel()
    do { _ = try await task.value; throw CheckFailure.failed("Cancelled scan returned results") }
    catch is CancellationError { }
}

func versionedFolderStoreRoundTripAndUnknownVersion() throws {
    let root = try temporaryDirectory()
    let store = FolderStore(url: root.appendingPathComponent("folders.json"))
    try check(try store.load().isEmpty)
    let record = FolderRecord(id: UUID(), name: "Music", bookmark: Data([1, 2, 3]))
    try store.save([record])
    try check(try store.load().first?.id == record.id)
    try Data("{\"version\":2,\"folders\":[]}".utf8).write(to: store.url)
    do { _ = try store.load(); throw CheckFailure.failed("Unknown store version accepted") }
    catch LibraryError.unsupportedVersion { }
}

func realBookmarkResolvesWithStableIdentity() throws {
    let root = try temporaryDirectory()
    let granted = try FolderStore.authorize(root)
    let restored = try FolderStore.resolve(granted.record)
    try check(restored.record.id == granted.record.id)
    try check(restored.url.standardizedFileURL == root.standardizedFileURL)
}

@MainActor
func waitUntil(seconds: Double = 8, file: String = #filePath, line: Int = #line, _ predicate: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !predicate() && Date() < deadline { try await Task.sleep(for: .milliseconds(25)) }
    try check(predicate(), file: file, line: line)
}

// Serial to avoid competing for the real audio device.
@MainActor
struct AudioIntegration {
    private func fixture(_ root: URL, name: String, duration: Double = 3) throws -> LocalTrack {
        let url = root.appendingPathComponent(name)
        try writeWave(url, seconds: duration)
        return LocalTrack(id: name, folderID: UUID(), url: url, title: name, artist: "test", album: "test", duration: duration, coverURL: nil, playable: true)
    }
    func actualStartPauseSeekAndFailedReplacement() async throws {
        let root = try temporaryDirectory()
        let track = try fixture(root, name: "valid.wav", duration: 6)
        let controller = PlaybackController()
        defer { controller.shutdown() }
        controller.volume = 0
        controller.play(track, access: access(root))
        try await waitUntil { controller.current?.id == track.id && controller.isPlaying }
        controller.seek(1.5)
        try check(controller.elapsed == 1.5)
        controller.toggle()
        try check(!controller.isPlaying)
        controller.toggle()
        try await waitUntil { controller.isPlaying }
        let bad = root.appendingPathComponent("bad.mp3")
        try Data("broken audio".utf8).write(to: bad)
        let invalid = LocalTrack(id: "bad", folderID: UUID(), url: bad, title: "bad", artist: "", album: "", duration: 0, coverURL: nil, playable: false)
        controller.play(invalid, access: access(root))
        try await waitUntil { controller.notice != nil }
        try check(controller.current?.id == track.id)
        try check(controller.isPlaying)
        try check(!controller.isLoading)
    }
    func rapidSwitchAndCancellationRejectOldResults() async throws {
        let root = try temporaryDirectory()
        let a = try fixture(root, name: "a.wav")
        let b = try fixture(root, name: "b.wav")
        let controller = PlaybackController()
        defer { controller.shutdown() }
        controller.volume = 0
        controller.play(a, access: access(root))
        controller.play(b, access: access(root))
        try await waitUntil { controller.current?.id == "b.wav" }
        controller.play(a, access: access(root))
        controller.cancelCandidate()
        try await Task.sleep(for: .milliseconds(250))
        try check(controller.current?.id == "b.wav")
        try check(!controller.isLoading)
    }
    func naturalEndAndMissingFileKeepCommittedTrack() async throws {
        let root = try temporaryDirectory()
        let track = try fixture(root, name: "short.wav", duration: 0.25)
        let controller = PlaybackController()
        defer { controller.shutdown() }
        controller.volume = 0
        var ended = false
        controller.onEnded = { ended = true }
        controller.play(track, access: access(root))
        try await waitUntil { ended }
        try check(controller.current?.id == track.id)
        try check(!controller.isPlaying)
        let missing = LocalTrack(id: "missing", folderID: UUID(), url: root.appendingPathComponent("absent.wav"), title: "missing", artist: "", album: "", duration: 0, coverURL: nil, playable: false)
        controller.play(missing, access: access(root))
        try check(controller.current?.id == track.id)
        try check(controller.notice != nil)
    }
}


enum CheckFailure: Error { case failed(String) }
func check(_ condition: @autoclosure () throws -> Bool, file: String = #filePath, line: Int = #line) throws {
    guard try condition() else { throw CheckFailure.failed("\(file):\(line)") }
}

@MainActor
func performanceIsolationTests() async throws {
    let ordinarySupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SonoPlayerMacOS", isDirectory: true)
    guard let root = PerformanceEnvironment.root else {
        try check(FolderStore().url == ordinarySupport.appendingPathComponent("folders-v1.json"))
        try check(PerformanceEnvironment.defaults === UserDefaults.standard)
        try check(PerformanceEnvironment.networkSession === URLSession.shared)
        print("PASS performance isolation: normal application paths and defaults are unchanged")
        return
    }
    let support = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
    let folders = FolderStore()
    try check(folders.url == support.appendingPathComponent("folders-v1.json"))
    try folders.save([FolderRecord(id: UUID(), name: "Synthetic", bookmark: Data([1, 2, 3]))])
    try check(try folders.load().first?.name == "Synthetic")

    let session = SessionStore(url: folders.url.deletingLastPathComponent().appendingPathComponent("session-v1.json"))
    var state = SessionDocument(); state.mode = .shuffle
    try session.save(state)
    try check(try session.load().mode == .shuffle)

    let online = OnlineCache()
    try check(online.root == root.appendingPathComponent("Caches/Online", isDirectory: true))
    try online.save(OnlineCache.Document(), owner: "synthetic-performance-owner")
    let onlineFiles = try FileManager.default.contentsOfDirectory(atPath: online.root.path)
    try check(!onlineFiles.isEmpty)

    let lyrics = LyricsCacheStorage()
    try await lyrics.setCommunity(.init(date: Date(), data: Data("synthetic lyrics".utf8)), for: "isolation-test")
    let restored = await LyricsCacheStorage().communityRecord("isolation-test")
    try check(restored?.data == Data("synthetic lyrics".utf8))
    try check(FileManager.default.fileExists(atPath: support.appendingPathComponent("lyrics-community-cache-v1.json").path))

    let defaults = PerformanceEnvironment.defaults
    try check(defaults !== UserDefaults.standard)
    defaults.set("root-only", forKey: "validation.performance-isolation")
    try check(defaults.synchronize())
    let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("preferences.plist")), format: nil) as? [String: Any]
    try check(plist?["validation.performance-isolation"] as? String == "root-only")

    let credentials = OnlineCredentialStore()
    try check(try credentials.load().isEmpty)
    do {
        try credentials.save("synthetic-performance-value")
        throw CheckFailure.failed("Performance process accepted a credential write")
    } catch OnlineError.performanceIsolation { }
    try credentials.save("") // Must not delete an ordinary Keychain entry.
    try check(PerformanceEnvironment.networkSession.configuration.httpCookieStorage == nil)
    print("PASS performance isolation: rooted preferences, folders, session, lyrics, online cache and blocked credentials")
}

@main
struct ValidationMain {
    @MainActor
    static func main() {
        let requiresCanvas = CommandLine.arguments.contains("--lyrics-canvas-tests")
            || CommandLine.arguments.contains("--lyrics-reconstruction-tests")
        if requiresCanvas {
            let app = NSApplication.shared
            app.setActivationPolicy(.regular)
            app.finishLaunching()
        }
        Task { @MainActor in
            await run()
            exit(EXIT_SUCCESS)
        }
        // Keep AppKit specializations on the main thread. Only the
        // validation task decides the result if AppKit stops an iteration.
        while true {
            _ = RunLoop.main.run(mode: .default, before: .distantFuture)
        }
    }

    @MainActor
    private static func run() async {
        var passed: [String] = []
        do {
            if CommandLine.arguments.contains("--qr-login-tests") {
                try qqLoginGatewayRedirect()
                try await qrLoginContextAndVerifiedPersistence()
                try await qrExpiredRejectedAndMissingCredentials()
                try await qrCancelledVerificationCannotSaveCredential()
                print("PASS QR verification, one automatic replacement, failure and cancellation")
                return
            }
            if CommandLine.arguments.contains("--chorus-tests") { try await chorusMetadataTests(); return }
            if CommandLine.arguments.contains("--chorus-live-check") {
                let ranges = try await NeteaseClient().chorus("186016")
                try check(!ranges.isEmpty)
                print("PASS live NetEase chorus: \(ranges)")
                return
            }
            if CommandLine.arguments.contains("--fm-recent-tests") { try personalFMRecentPersistence(); return }
            if CommandLine.arguments.contains("--fm-browser-sync-tests") { try await personalFMPlaybackIntegration(); try await personalFMEntryAndLegacyCache(); return }
            if CommandLine.arguments.contains("--console-feedback-tests") { try await recommendationConsoleFeedback(); try await recommendationPageIsolation(); return }
            if CommandLine.arguments.contains("--daily-style-tests") { try await dailyStyleRecommendationTests(); try await dailyRecommendationLateResponseTests(); return }
            if CommandLine.arguments.contains("--recommendation-tests") { try await dailyStyleRecommendationTests(); try await dailyRecommendationLateResponseTests(); try await recommendationTests(); try await recommendationRequestFailures(); try await recommendationPageIsolation(); try await personalFMRequestOwnership(); try personalFMQueueProtection(); try await personalFMPlaybackIntegration(); try await personalFMEntryAndLegacyCache(); try await personalFMInterleavingAndCancellation(); return }
            if CommandLine.arguments.contains("--performance-isolation-tests") { try await performanceIsolationTests(); return }
            if CommandLine.arguments.contains("--playback-locate-tests") { try await playbackLocatePreservesPlaylistOrder(); print("PASS playback locate preserves playlist order"); return }
            if CommandLine.arguments.contains("--metadata-reading-tests") { try lyricsMetadataReadingTests(); return }
            if CommandLine.arguments.contains("--lyrics-cache-tests") { try await lyricsCacheOwnershipTests(); try await lyricsPreparationHandoffTests(); return }
            if CommandLine.arguments.contains("--online-insertion-prewarm-tests") { try await onlineInsertionRejectsLatePrewarm(); return }
            if CommandLine.arguments.contains("--audio-quality-tests") { try await onlineAudioQualityTests(); return }
            if CommandLine.arguments.contains("--session-prewarm-tests") { try await sessionAutomaticPrewarmTests(); return }
            if CommandLine.arguments.contains("--prewarm-tests") { try await prewarmPromotionTests(); return }
            if CommandLine.arguments.contains("--lyrics-artwork-tests") { try await lyricsArtworkPreparationTests(); try await lyricsArtworkBlendTests(); return }
            if CommandLine.arguments.contains("--derived-artwork-failure-tests") { try await artworkDerivedFailureRecovery(); return }
            if CommandLine.arguments.contains("--artwork-encoded-reuse-tests") { try await artworkLargerEncodedReuse(); return }
            if CommandLine.arguments.contains("--online-song-actions-tests") { try playlistPlaybackOrderTests(); try await onlineSongActions(); try await onlineExternalPlaylistSearch(); try await onlineSearchAdditionPublishesPlaylist(); return }
            if CommandLine.arguments.contains("--history-replay-tests") { try await historyReplayStartsFromBeginning(); try personalFMQueueProtection(); print("PASS history replay, play-next, deduplication, persistence and FM queue protection"); return }
            if CommandLine.arguments.count == 4, ["--edit-previous-session", "--verify-previous-session-restart"].contains(CommandLine.arguments[1]) {
                let old = URL(fileURLWithPath: CommandLine.arguments[2])
                let copy = URL(fileURLWithPath: CommandLine.arguments[3])
                try await previousSessionCompatibility(old: old, copy: copy, editing: CommandLine.arguments[1] == "--edit-previous-session")
                return
            }
            if CommandLine.arguments.contains("--cancelled-candidate-tests") {
                try cancelledAndLateCandidatesCannotCommit()
                try await rapidPlaybackAndEditedNavigation()
                print("PASS cancelled candidates, rapid skips and edited queue navigation")
                return
            }
            if CommandLine.arguments.contains("--queue-interaction-tests") { try queueInteractionTests(); try queuePresentationTests(); try await stage3QueuePersistence(); try await queueFooterPaginationTests(); print("PASS shared queue gesture, feedback, presentation and persistence tests"); return }
            if CommandLine.arguments.contains("--lyrics-canvas-tests") { try await lyricsCanvasInterruptionTests(); return }
            if CommandLine.arguments.contains("--lyrics-playback-tests") {
                let audio = AudioIntegration()
                try await audio.actualStartPauseSeekAndFailedReplacement()
                try await audio.rapidSwitchAndCancellationRejectOldResults()
                try await rapidPlaybackAndEditedNavigation()
                try await systemMediaIntegration()
                print("PASS playback regression: actual AVPlayer start/pause/seek, stale candidates, queue navigation and system media")
                return
            }
            if CommandLine.arguments.contains("--quick-list-snap-tests") { try await quickListTopSnapping(); print("PASS quick list majority-visible top snap, momentum boundary, interruption, legacy wheel and final row"); return }
            if CommandLine.arguments.contains("--quick-list-search-tests") { try await quickListSearchCompletesPages(); try await quickListSearchWaitsForPlaylistAndReportsFailure(); return }
            if CommandLine.arguments.contains("--quick-list-tests") { try await quickListVirtualizationAndExit(); try await quickListColdPlaylistDestination(); try await onlineFullPlaylistPublicationAndCancellation(); print("PASS quick list 100k row reuse, center restoration and keyboard exit"); return }
            if CommandLine.arguments.contains("--lyrics-audio-probe") { try await lyricsAudioProbe(); return }
            if CommandLine.arguments.contains("--lyric-request-tests") { try await lyricRequestContractTests(); return }
            if CommandLine.arguments.contains("--multi-source-lyrics-tests") { try await multiSourceLyricsTests(); return }
            if CommandLine.arguments.contains("--lyrics-reconstruction-tests") { try lyricsParsingTests(); try lyricsReconstructionTests(); try lyricsSpectrumTests(); try lyricsBackgroundTests(); try await lyricsCanvasInterruptionTests(); try lyricsStaticTimingTests(); return }
            if CommandLine.arguments.contains("--lyrics-background-tests") { try lyricsSpectrumTests(); try lyricsBackgroundTests(); return }
            if CommandLine.arguments.contains("--lyrics-tests") { try lyricsParsingTests(); return }
            if CommandLine.arguments.contains("--lyrics-community-tests") { try await lyricsCommunityTests(); return }
            if let index = CommandLine.arguments.firstIndex(of: "--cache-budget-comparison") {
                try await artworkCacheBudgetComparison(output: URL(fileURLWithPath: CommandLine.arguments[index + 1])); return
            }
            if CommandLine.arguments.contains("--artwork-memory-pressure-tests") {
                try await artworkMemoryPressureKeepsVisibleOwnership(); print("PASS bounded cache pressure, visible ownership and recovery"); return
            }
            if CommandLine.arguments.contains("--capsule-motion-tests") { try capsuleSelectionMotionTests(); try await capsuleLocalFavoriteRoundTrip(); return }
            if CommandLine.arguments.contains("--carousel-entrance-mask-tests") { try await browseEntranceCropsAcrossPages(); return }
            if CommandLine.arguments.contains("--search-scope-tests") { try searchScopeInteractionTests(); return }
            if CommandLine.arguments.contains("--account-library-boundary-tests") {
                try await savedAccountSwitchRejectsPreviousContent()
                try await mismatchedOwnerKeepsLatestPublicPage()
                try await onlineLogoutRejectsLatePages()
                try await directoryConfirmationAndHistorySettings()
                try await cancelledScanDoesNotReturnResults()
                print("PASS account and library boundaries: owner change, logout, cancelled and empty directory scans")
                return
            }
            if CommandLine.arguments.contains("--cold-continuity-tests") {
                try coldEntrancePolicyBoundaries()
                try await boundCredentialCacheRestoration()
                try await boundCredentialValidationRaces()
                try await boundCredentialWriteFailureInvalidatesSnapshot()
                try await freshBoundCacheReusesSongDetails()
                try await mismatchedOwnerKeepsLatestPublicPage()
                try await onlineCredentialRestorePreservesPausedQueue()
                try await restoredCredentialSurvivesNetworkFailure()
                print("PASS cold preparation deadlines, aspect-fill demands, bound cache restoration and legacy migration")
                return
            }
            if let index = CommandLine.arguments.firstIndex(of: "--layout-transition-scenes") { try await browseLayoutVisibilityAndOcclusion(evidence: URL(fileURLWithPath: CommandLine.arguments[index + 1])); print("PASS layout transition window-server evidence"); return }
            if CommandLine.arguments.contains("--browse-resize-tests") { try await browseResizeContinuity(); print("PASS real AppKit resize constraints and interrupted wall/carousel continuity"); return }
            if CommandLine.arguments.contains("--wall-rapid-click-tests") { try await wallRapidSelectionCentersLatest(); print("PASS interrupted wall selection centers latest cover"); return }
            if CommandLine.arguments.contains("--wall-edge-tests") { try browseClassicBaseline(); try classicWallTailsAndNavigation(); try await classicWallCacheRecovery(); try browseAssignmentAndSearchContract(); try compactPartialWallGeometry(); try pinnedProgressiveAssignmentsAndNavigation(); try wallEdgeGeometry(); try mainlineReflowAndCulling(); print("PASS wall edge bounds, compact partial blocks, restored/progressive assignments, all edge expansions and culling"); return }
            if CommandLine.arguments.contains("--wall-mask-tests") { try await wallDarkMaskCoversResizingCard(); print("PASS wall dark mask covers resizing cards"); return }
            if CommandLine.arguments.contains("--layout-switch-tests") { try await browseLayoutVisibilityAndOcclusion(); print("PASS direct layout entrance, center continuity, reversal and reduced motion"); return }
            if CommandLine.arguments.contains("--layout-transition-tests") { try await browseLayoutVisibilityAndOcclusion(); try await browseEntranceCompletionAndAppend(); try await browseSourceChoreography(); print("PASS layout departure visibility, compositor edge guards, reversal, reduced motion and source choreography"); return }
            if CommandLine.arguments.contains("--search-suggestion-continuity-tests") { try await searchSuggestionsStayVisibleWhileEditing(); return }
            if CommandLine.arguments.contains("--carousel-exit-tests") { try await browseSourceChoreography(); print("PASS direct browse navigation: catalog, back, playlist, search, playback source and local library"); return }
            if CommandLine.arguments.contains("--chrome-input-tests") { try await glassChromeBlocksCoverInput(); print("PASS glass chrome blocks cover hover, click and drag; corners and hidden surfaces release input"); return }
            if CommandLine.arguments.contains("--hover-backdrop-tests") { try await playbackBackdropFollowsHover(); print("PASS playback backdrop clears after hover in wall and carousel"); return }
            if let index = CommandLine.arguments.firstIndex(of: "--interaction-scenes"), CommandLine.arguments.indices.contains(index + 1) { try await browseSceneEvidence(URL(fileURLWithPath: CommandLine.arguments[index + 1])); return }
            if let index = CommandLine.arguments.firstIndex(of: "--replica-matrix") { for (width, height) in [(1440.0,900.0),(1024.0,720.0),(800.0,600.0)] { try await replicaSceneEvidence(URL(fileURLWithPath: CommandLine.arguments[index + 1]).appendingPathComponent("native-\(Int(width))"), width: width, height: height) }; return }
            if let index = CommandLine.arguments.firstIndex(of: "--replica-scenes") { try await replicaSceneEvidence(URL(fileURLWithPath: CommandLine.arguments[index + 1]), width: Double(CommandLine.arguments[index + 2])!, height: Double(CommandLine.arguments[index + 3])!); return }
            if CommandLine.arguments.contains("--replica-tests") { try pinnedCarouselControllerReplay(); try await browseFailureRecoveryAndCancellation(); try await replicaPointerKeyboardAndStatus(); try await nativeSceneRetargetAndContinuity(); print("PASS replica controller and production scene"); return }
            if CommandLine.arguments.contains("--artwork-layer-preparation-tests") { try artworkLayerPreparationPreservesPixels(); try await artworkBackingProfilesRemainIsolated(); try await artworkUpgradeReusesCompactBitmap(); try await artworkCompactPreviewPreservesOrientation(); print("PASS native bitmap profile/pixels, compact reuse, EXIF orientation, alpha and full-size quality"); return }
            if CommandLine.arguments.contains("--artwork-preview-reuse-tests") { try await artworkUpgradeReusesCompactBitmap(); print("PASS upgrade retains exact compact bitmap and full-size quality"); return }
            if CommandLine.arguments.contains("--wall-link-drag-tests") { try await wallTextDragPreservesClick(); print("PASS wall title/artist drag and click isolation"); return }
            if CommandLine.arguments.contains("--wall-repair-tests") { try indexedWallCoverage(); try await artworkWaveAndAdmission(); print("PASS indexed coverage, bounded prefetch, center wave deadline, late covers and deferred native camera commit"); return }
            if CommandLine.arguments.contains("--wall-frontier-tests") { try await artworkWallFrontierScheduling(); print("PASS wall spatial demand, dynamic frontier and camera-only pan"); return }
            if CommandLine.arguments.contains("--artwork-upgrade-tests") { try await artworkExpansionPreservesBestCover(); print("PASS wall expansion retains best decoded cover"); return }
            if CommandLine.arguments.contains("--artwork-tests") {
                let tests: [(String, @MainActor () async throws -> Void)] = [
                    ("memory pressure, visible ownership and recovery", artworkMemoryPressureKeepsVisibleOwnership),
                    ("geometry and size reuse", { try browserGeometryReuse() }),
                    ("network sharing, priority, cancellation and cache budgets", artworkNetworkDemandIsolation),
                    ("pipeline backpressure, cache lane and unstarted cancellation", artworkPipelineBackpressureAndCacheLane),
                    ("expansion retains and reuses best cover", artworkExpansionPreservesBestCover),
                    ("search waits for real or default artwork", searchArtworkWaitsForDisplayableImage),
                    ("pending and failed artwork visibility", pendingArtworkNeverShowsBlackCards),
                    ("pan return after bitmap eviction", artworkPanReturnAfterEviction),
                    ("new-region entrance after wall pan", artworkPanAfterEntranceRevealsNewCards),
                    ("URL replacement and teardown", artworkSceneReplacementAndTeardown),
                    ("decode cancellation and coalescing", artworkQueueCancellation),
                    ("metadata and display downsampling", { try await metadataAndDownsampledArtwork() }),
                ]
                var failed = 0
                for (name, test) in tests {
                    do { try await test(); print("PASS \(name)") }
                    catch { failed += 1; print("FAIL \(name): \(error)") }
                }
                print("Artwork scenarios: \(tests.count - failed) passed, \(failed) failed")
                if failed > 0 { exit(1) }
                return
            }
            if CommandLine.arguments.contains("--wall-reveal-tests") { try await searchArtworkWaitsForDisplayableImage(); print("PASS search pending, real, missing and failed artwork in normal/reduced motion"); try await pendingArtworkNeverShowsBlackCards(); try await artworkPanAfterEntranceRevealsNewCards(); print("PASS long-distance wall reveal and decoded-cover return"); return }
            if CommandLine.arguments.contains("--carousel-caption-navigation-tests") { try await carouselCaptionDuringNavigation(); print("PASS visible caption text during navigation"); return }
            if CommandLine.arguments.contains("--carousel-compact-tests") { try await carouselCompactPreviewLifecycle(); print("PASS compact preview hold, movement, bounded membership and release"); return }
            if CommandLine.arguments.contains("--search-live-check") { try await liveCategorizedSearchCheck(); return }
            if CommandLine.arguments.contains("--carousel-pagination-tests") { try await carouselPaginationUnfoldsOnlyNewCovers(); print("PASS appended covers unfold once on image readiness without moving the current card"); return }
            if CommandLine.arguments.contains("--daily-counter-tests") { try dailyRecommendationCounterSwitchesWithoutEntrance(); print("PASS daily recommendation counter switches directly without entrance animation"); return }
            if CommandLine.arguments.contains("--category-counter-tests") { try await categoryCounterRemainsVisible(); print("PASS category counter stays visible through cold loading and updates without entrance animation"); return }
            if CommandLine.arguments.contains("--search-category-tests") { try await categorizedSearchStateAndRendering(); try await searchCollectionReturnPreservesLocation(); try await categorizedSearchCancellationAndArtistAlbums(); try await entityPaginationUsesItemCount(); try searchLayoutPreservesOrdinaryPreference(); print("PASS typed search ordering, song isolation, category restore and carousel policy"); return }
            if CommandLine.arguments.contains("--search-layout-tests") { try searchLayoutPreservesOrdinaryPreference(); print("PASS search layout restriction and ordinary preference restoration"); return }
            if CommandLine.arguments.contains("--carousel-rail-tests") { try await carouselRailSparseNavigation(); print("PASS scroll-only rail wake, 2.5s idle fade, fade interruption and sparse navigation"); return }
            if CommandLine.arguments.contains("--carousel-navigation-tests") { try carouselNavigationIgnoresArtworkReadiness(); try await carouselRailSparseNavigation(); try await carouselScrubbingSkipsIntermediateArtwork(); try await carouselOutOfOrderCoversFillInPlace(); try await sourceSwitchDoesNotBindPreviousCover(); try await carouselLoadingNeverStopsGesture(); try await carouselFiniteFailureRecovery(); print("PASS absolute scrubbing, 100k sparse navigation, independent cover arrival, input continuity and finite failure recovery"); return }
            if CommandLine.arguments.contains("--reference-carousel-tests") { try referenceCarouselGeometryAndTiming(); try pinnedCarouselControllerReplay(); try carouselNavigationIgnoresArtworkReadiness(); try await carouselInteractiveCenterNeverKeepsFoldMask(); print("PASS fixed center size, reference ratios, flat projection, 350ms cubic, native input boundaries and center mask ownership"); return }
            if CommandLine.arguments.contains("--carousel-loading-tests") { try carouselNavigationIgnoresArtworkReadiness(); try await carouselLoadingNeverStopsGesture(); try await carouselInteractiveCenterNeverKeepsFoldMask(); try await carouselOutOfOrderCoversFillInPlace(); try await carouselProgressiveLoadingLifecycle(); try await carouselFiniteFailureRecovery(); print("PASS unblocked gestures, independent cover arrival, progressive previews and finite failure recovery"); return }
            if CommandLine.arguments.contains("--carousel-cover-tests") { try carouselLongArtistKeepsFullLineHeight(); try await carouselCachedReturnRemainsVisible(); try await carouselDemandFollowsPresentedCenter(); try await carouselColdJumpKeepsVisibleCards(); print("PASS normal-motion cached return and cold carousel coverage"); return }
            if CommandLine.arguments.contains("--browse-performance") { try await browsePerformanceProbe(); return }
            if CommandLine.arguments.contains("--render-benchmark") { try nativeRenderBenchmark(); return }
            if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--make-tagged" {
                try await metadataAndDownsampledArtwork(in: URL(fileURLWithPath: CommandLine.arguments[2])); print("PASS tagged fixture generated"); return
            }
            if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--formats" {
                try await formatReport(root: URL(fileURLWithPath: CommandLine.arguments[2])); return
            }
            try coldEntrancePolicyBoundaries()
            try await boundCredentialCacheRestoration()
            try await boundCredentialValidationRaces()
            try await boundCredentialWriteFailureInvalidatesSnapshot()
            try await freshBoundCacheReusesSongDetails()
            try await mismatchedOwnerKeepsLatestPublicPage()
            passed.append("cold preparation deadlines, aspect-fill, bound restore, write failure, fresh cache and public/local intent isolation")

            try await browseFailureRecoveryAndCancellation(); passed.append("single-candidate playback failure, scoped retry and active audio preservation")
            try await replicaPointerKeyboardAndStatus(); passed.append("production pointer target ownership, control exclusion, drag suppression, keyboard release activation and loading/failure layers")
            try await playbackBackdropFollowsHover(); passed.append("wall and carousel hover backdrop cleanup and rapid re-entry")
            try referenceCarouselGeometryAndTiming(); try pinnedCarouselControllerReplay(); passed.append("native reference geometry and 350ms cubic; historical input traces retain pre-interpolation ownership and bounded replay")
            try await systemMediaIntegration(); passed.append("system media committed metadata, idempotent play/pause, failed candidate and teardown")
            try pinnedProgressiveAssignmentsAndNavigation(); passed.append("pinned progressive assignment stability and unified catalog/filter return path")
            try await browseEntranceCompletionAndAppend(); passed.append("real-window entrance completion, layout reversal, append and interruption")
            try await browseLayoutVisibilityAndOcclusion(); passed.append("layout departure artwork isolation, fold edge masks, reversal and reduced motion")
            try await wallCameraCoalescingAndPresentation(); passed.append("wall input coalescing, buffer coverage, presentation continuity, hit testing and pending navigation")
            try await browseSourceChoreography(); passed.append("source-only carousel guard exit ordering and retained wall caption")
            try browseAssignmentAndSearchContract(); passed.append("90 pinned Electron geometry, assignment, search and expansion reference cases")
            try queueInteractionTests(); try queuePresentationTests(); passed.append("shared queue gestures, release ownership, feedback deduplication and presentation")
            try qqLoginGatewayRedirect(); passed.append("QQ MQTT server redirect uses the QQ Music TLS gateway")
            try qrCookiesAndStableDeviceIdentity(); passed.append("QR combined Set-Cookie parsing, expiry, scope and stable installation identity")
            try await qrLoginContextAndVerifiedPersistence(); passed.append("QR 801/802/803, macOS context, CSRF and verified Keychain commit")
            try await qrExpiredRejectedAndMissingCredentials(); passed.append("QR replaces expired code once and stops on rejection or missing credentials")
            try await qrCancelledVerificationCannotSaveCredential(); passed.append("cancelled QR account verification cannot replace saved credential")
            try await restoredCredentialSurvivesNetworkFailure(); passed.append("restore timeout preserves saved session for later validation")
            try await onlineSongActions()
            try await onlineCryptoVectorsAndErrorStatuses(); passed.append("NIST AES vector, form encoding, expired login and malformed response")
            try await onlineSceneReturnKeepsPresentedCenter(); passed.append("renderer-captured carousel center survives online root switching")
            try await onlineFullPlaylistPublicationAndCancellation(); passed.append("full playlist prefix publication, automatic completion, same-source reuse and late-response cancellation")
            try await onlineSearchPaginationAndNavigation(); passed.append("online pagination deduplication, immutable playback snapshot and source navigation memory")
            try await onlineLateResponsesAndFailureRecovery(); passed.append("online stale response isolation, timeout, retry and empty search")
            try await onlineLogoutRejectsLatePages(); passed.append("logout invalidates in-flight page and account state")
            try await onlineResolutionCancellationAndFailurePreserveCurrent(); passed.append("audio resolution cancellation and permission failure retain current player")
            try onlinePersistenceSurvivesLocalScan(); passed.append("online paused restart, independent duplicate identities and local rescan isolation")
            try await onlineCacheOwnerIsolationAndRevalidation(); passed.append("online cache owner isolation and cached preview replaced by fresh response")
            try await onlineCredentialRestorePreservesPausedQueue(); passed.append("Keychain restore validates identity without clearing paused queue; logout clears test credential")
            try await directoryConfirmationAndHistorySettings(); passed.append("directory confirmation is atomic, empty scan retains library, history preference")
            try await rapidPlaybackAndEditedNavigation(); passed.append("rapid next uses pending target, seek cancels candidate, edited queue controls next, repeat history")
            try nativeSourceAssets(); passed.append("mainline SVG resources decode in AppKit")
            try cancelledAndLateCandidatesCannotCommit(); passed.append("candidate generation and cancellation")
            try await recursiveNaturalOrderAndMissingMetadata(); passed.append("recursive scan, natural sort, silent invalid audio, missing tags")
            try await cancelledScanDoesNotReturnResults(); passed.append("scan cancellation")
            try versionedFolderStoreRoundTripAndUnknownVersion(); passed.append("versioned atomic folder store")
            try realBookmarkResolvesWithStableIdentity(); passed.append("security bookmark round-trip")
            try await stage3QueuePersistence(); passed.append("queue editing, duplicates, undo, history, shuffle and paused restart")
            try await browserPlaybackIsolation(); passed.append("filtered playback snapshot is independent of subsequent browsing")
            try indexedWallCoverage(); passed.append("indexed block coverage equals actual reflowed rectangles for search and playlists")
            try await artworkWaveAndAdmission(); passed.append("prefetch admission, center ripple deadline, late covers and deferred pan publication")
            try browserGeometryReuse(); passed.append("pan reuses assignment/geometry and metadata changes invalidate data")
            try await artworkWallFrontierScheduling(); passed.append("wall schedules nearest loaded covers first and reprioritizes on arrival and buffered pan")
            try await artworkMemoryPressureKeepsVisibleOwnership(); passed.append("artwork memory pressure trims ownership and restores bounded retention")
            try await artworkNetworkDemandIsolation(); passed.append("artwork size buckets, shared consumers, bounded network, cancellation and corrupt data")
            try await artworkExpansionPreservesBestCover(); passed.append("wall expansion never replaces a retained cover with a smaller cached preview")
            try await pendingArtworkNeverShowsBlackCards(); passed.append("pending and failed covers stay hidden; cold and newly visible cards reveal only decoded images")
            try carouselLongArtistKeepsFullLineHeight(); passed.append("long carousel artist remains a full-height single line")
            try await carouselDemandFollowsPresentedCenter(); passed.append("carousel presented-center priority and bounded directional prefetch")
            try await carouselCachedReturnRemainsVisible(); passed.append("normal-motion synchronous cached carousel return")
            try await carouselColdJumpKeepsVisibleCards(); passed.append("cold carousel jumps keep visible cards while artwork loads")
            try await artworkPanReturnAfterEviction(); passed.append("same-playlist wall pan return displays loaded covers synchronously after full bitmap eviction")
            try await artworkPanAfterEntranceRevealsNewCards(); passed.append("long-distance wall pan reveals first viewport entries and preserves completed reveals across culling")
            try await artworkSceneReplacementAndTeardown(); passed.append("scene stale artwork isolation, failure does not retry per frame, and teardown releases canvas")
            try await artworkQueueCancellation(); passed.append("artwork decode bounds, coalescing, subscriber cancellation and cache reuse")
            try await nativeSceneRetargetAndContinuity(); passed.append("native same-layer center handoff, interruption, unrelated updates and teardown")
            try mainlineReflowAndCulling(); passed.append("all mainline reflow gears, cross-block exclusion, bounded culling and shared center")
            try browserMemoryAndGeometry(); passed.append("browser memory and finite mosaic boundaries")
            try await stage3CandidateEdits(); passed.append("queue edits cancel candidates and failed playback preserves history")
            try stage3CorruptStore(); passed.append("corrupt and unknown-version session files preserved")
            let audio = AudioIntegration()
            try await audio.actualStartPauseSeekAndFailedReplacement(); passed.append("AVPlayer start, seek, pause, failed replacement")
            try await audio.rapidSwitchAndCancellationRejectOldResults(); passed.append("AVPlayer rapid switch and cancelled late candidate")
            try await audio.naturalEndAndMissingFileKeepCommittedTrack(); passed.append("AVPlayer natural end and missing file")
            try await removedSourcePreservesAudioButNotQueue(); passed.append("source removal retains active audio and releases library/queue")
            try await metadataAndDownsampledArtwork(); passed.append("real M4A tags, original 1800px artwork preserved and display downsampling")
            for (name, test) in stage2BoundaryTests {
                try await test(); passed.append(name)
            }
            print("PASS: \(passed.count) validation scenarios")
            for name in passed { print("  PASS \(name)") }
        } catch {
            print("FAIL after \(passed.count) scenarios: \(error)")
            exit(1)
        }
    }
}

@MainActor
func removedSourcePreservesAudioButNotQueue() async throws {
    let root = try temporaryDirectory()
    try writeWave(root.appendingPathComponent("one.wav"), seconds: 5)
    let session = PlayerSession(store: FolderStore(url: root.appendingPathComponent("state/folders.json")))
    defer { session.shutdown() }
    session.audio.volume = 0
    try session.importDirectories([root])
    try await waitUntil { !session.scanning && !session.tracks.isEmpty }
    let track = session.tracks[0]
    session.playLibrary(track)
    try await waitUntil { session.audio.current?.id == track.id }
    session.removeFolder(track.folderID)
    try check(session.tracks.isEmpty)
    try check(session.queue.isEmpty)
    try check(session.audio.current?.id == track.id)
    try check(session.audio.isPlaying)
    try check(try FolderStore(url: root.appendingPathComponent("state/folders.json")).load().isEmpty)
}

@MainActor
func metadataAndDownsampledArtwork(in requestedRoot: URL? = nil) async throws {
    let root = try requestedRoot ?? temporaryDirectory()
    let source: URL
    if requestedRoot != nil { source = root.appendingPathComponent("02-soft-tone.wav") }
    else { source = root.appendingPathComponent("source.wav"); try writeWave(source) }
    let output = root.appendingPathComponent("30-tagged.m4a")
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = CGContext(data: nil, width: 1800, height: 1800, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.16, green: 0.4, blue: 0.45, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1800, height: 1800))
    context.setFillColor(CGColor(red: 0.8, green: 0.7, blue: 0.4, alpha: 1)); context.fillEllipse(in: CGRect(x: 400, y: 400, width: 1000, height: 1000))
    let cover = NSMutableData()
    let destination = CGImageDestinationCreateWithData(cover, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    try check(CGImageDestinationFinalize(destination))
    func metadata(_ identifier: AVMetadataIdentifier, _ value: NSCopying & NSObjectProtocol) -> AVMetadataItem {
        let item = AVMutableMetadataItem(); item.identifier = identifier; item.value = value; return item
    }
    let exporter = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetAppleM4A)!
    exporter.metadata = [metadata(.iTunesMetadataSongName, "原生标签测试" as NSString), metadata(.iTunesMetadataArtist, "Sono Test Artist" as NSString), metadata(.iTunesMetadataAlbum, "Native Test Album" as NSString), metadata(.iTunesMetadataCoverArt, cover)]
    try await exporter.export(to: output, as: .m4a)
    let result = try await LibraryScanner.scan([access(root)], cache: root.appendingPathComponent("covers"))
    let track = try result.tracks.first(where: { $0.url.lastPathComponent == output.lastPathComponent }).unwrap("Exported metadata track not found")
    try check(track.title == "原生标签测试")
    try check(track.artist == "Sono Test Artist")
    try check(track.album == "Native Test Album")
    let imageURL = try track.coverURL.unwrap("Embedded cover missing")
    let imageSource = CGImageSourceCreateWithURL(imageURL as CFURL, nil)!
    let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil)! as NSDictionary
    try check((properties[kCGImagePropertyPixelWidth] as? Int ?? 0) == 1800)
    try check((properties[kCGImagePropertyPixelHeight] as? Int ?? 0) == 1800)
    try check(try Data(contentsOf: imageURL) == cover as Data)
    var decoded: ArtworkBitmap?
    _ = BrowseArtworkStore.shared.request(imageURL, pixels: 848, center: true) { decoded = $0 }
    try await waitUntil { decoded != nil }
    try check(decoded?.image.width == 896 && decoded?.image.height == 896)
}

extension Optional {
    func unwrap(_ message: String) throws -> Wrapped {
        guard let value = self else { throw CheckFailure.failed(message) }
        return value
    }
}

@MainActor
func formatReport(root: URL) async throws {
    let result = try await LibraryScanner.scan([access(root)], cache: root.appendingPathComponent("covers"))
    print("FORMAT | asset.isPlayable | actual start | progressed | natural end | seconds | detail")
    for track in result.tracks {
        let player = PlaybackController()
        player.volume = 0
        var ended = false
        player.onEnded = { ended = true }
        player.play(track, access: access(root))
        let deadline = Date().addingTimeInterval(16)
        while player.current == nil && player.notice == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(25)) }
        let started = player.current != nil
        if started {
            let endDeadline = Date().addingTimeInterval(max(5, track.duration + 3))
            while !ended && player.notice == nil && Date() < endDeadline { try await Task.sleep(for: .milliseconds(25)) }
        }
        print("\(track.url.lastPathComponent) | \(track.playable) | \(started) | \(player.elapsed > 0.1) | \(ended) | \(String(format: "%.2f", track.duration)) | \(player.notice ?? (ended ? "OK" : "did not finish"))")
        player.shutdown()
    }
}

@MainActor
func historyReplayStartsFromBeginning() async throws {
    let root = try temporaryDirectory()
    try writeWave(root.appendingPathComponent("first.wav"), seconds: 10)
    try writeWave(root.appendingPathComponent("second.wav"), seconds: 10)
    let session = PlayerSession(store: FolderStore(url: root.appendingPathComponent("state/folders.json")))
    defer { session.shutdown() }
    session.audio.volume = 0
    try session.importDirectories([root]); try await waitUntil { !session.scanning }
    let first = session.tracks[0], second = session.tracks[1]
    session.playLibrary(first); try await waitUntil { session.audio.current?.id == first.id }
    let record = session.listeningRecords.first!
    session.playLibrary(second); try await waitUntil { session.audio.current?.id == second.id }
    let oldQueue = session.queue, title = session.queueTitle, kind = session.queueSourceKind
    let previousActive = session.activeEntry
    session.queueListeningRecordNext(record.id)
    try check(session.activeEntry == previousActive && session.audio.current?.id == second.id)
    let next = session.queue.firstIndex { $0.id == previousActive }! + 1
    try check(session.queue[next].track.id == first.id)
    let queuedIDs = session.queue.map(\.id)
    session.queueListeningRecordNext(record.id)
    try check(session.queue.map(\.id) == queuedIDs)
    session.replayListeningRecord(record.id)
    try await waitUntil { session.audio.current?.id == first.id && session.recovery == nil && session.audio.isPlaying }
    try check(session.audio.elapsed < 1 && session.queueTitle == title && session.queueSourceKind == kind)
    try check(oldQueue.allSatisfy { old in session.queue.contains { $0.id == old.id } })
    try check(session.listeningRecords.filter { $0.track.id == first.id }.count == 1)
    let replayQueue = session.queue.map(\.id)
    let latest = session.listeningRecords.first!
    session.audio.seek(3)
    session.setPlayback(false)
    session.replayListeningRecord(latest.id)
    try await waitUntil { session.recovery == nil && session.audio.isPlaying && session.audio.elapsed < 1 }
    try check(session.queue.map(\.id) == replayQueue && session.audio.current?.id == first.id)
    try check(Set(session.listeningRecords.map { $0.track.id }).count == session.listeningRecords.count)
    session.shutdown()
    let savedStore = SessionStore(url: root.appendingPathComponent("state/session-v1.json"))
    var saved = try savedStore.load()
    let newest = saved.listeningRecords!.first!
    saved.listeningRecords!.append(ListeningRecord(playedAt: newest.playedAt.addingTimeInterval(-60), track: newest.track))
    try savedStore.save(saved)
    let restored = PlayerSession(store: FolderStore(url: root.appendingPathComponent("state/folders.json")))
    defer { restored.shutdown() }
    restored.restore(); try await waitUntil { !restored.scanning }
    try check(Set(restored.listeningRecords.map { $0.track.id }).count == restored.listeningRecords.count)
    try check(restored.queueTitle == title && restored.queue.map(\.id) == replayQueue)
    try check(restored.listeningRecords.first?.id == newest.id)
}

@MainActor
func stage3QueuePersistence() async throws {
    let root = try temporaryDirectory()
    for name in ["a.wav", "b.wav", "c.wav"] { try writeWave(root.appendingPathComponent(name), seconds: 10) }
    let store = FolderStore(url: root.appendingPathComponent("state/folders.json"))
    let session = PlayerSession(store: store)
    defer { session.shutdown() }
    session.audio.volume = 0
    try session.importDirectories([root]); try await waitUntil { !session.scanning }
    session.playLibrary(session.tracks[0]); try await waitUntil { session.activeEntry != nil }
    let first = session.activeEntry!
    let originalIDs = session.queue.map(\.id)
    let historyCount = session.history.count
    session.playLibrary(session.tracks[0]); try check(!session.audio.isPlaying)
    session.playLibrary(session.tracks[0]); try await waitUntil { session.audio.isPlaying }
    try check(session.queue.map(\.id) == originalIDs && session.history.count == historyCount)
    session.appendTrack(session.tracks[0]); let duplicate = session.queue.last!.id
    session.moveEntry(duplicate, before: session.queue[1].id)
    try check(session.queue[1].id == duplicate)
    session.playQueue(session.queue[1]); try await waitUntil { session.activeEntry == duplicate }
    session.removeEntry(duplicate); try check(session.queue.contains { $0.id == duplicate })
    let beforeClear = session.queue.map(\.id)
    session.clearQueue()
    try check(session.upcoming.count == 1 && session.canUndoClear && session.audio.isPlaying)
    session.undoClear(); try check(session.queue.map(\.id) == beforeClear)
    session.step(-1); try await waitUntil { session.activeEntry == first }
    session.step(1); try await waitUntil { session.activeEntry == duplicate }
    session.setMode(.shuffle)
    let shuffledIDs = session.queue.map(\.id)
    session.step(1); try await waitUntil { session.activeEntry == shuffledIDs[2] }
    session.step(-1); try await waitUntil { session.activeEntry == duplicate }
    session.setMode(.repeatOne); session.step(1, automatic: true)
    try await waitUntil { !session.audio.isLoading }
    try check(session.activeEntry == duplicate)
    session.shutdown()
    let restored = PlayerSession(store: store); defer { restored.shutdown() }
    restored.restore(); try await waitUntil { !restored.scanning }
    try check(restored.queue.map(\.id) == session.queue.map(\.id))
    try check(restored.activeEntry == duplicate && restored.mode == .repeatOne)
    try check(restored.history.map(\.id) == session.history.map(\.id))
    try check(restored.listeningRecords.map(\.id) == session.listeningRecords.map(\.id))
    try check(!restored.audio.isPlaying && restored.audio.current == nil)
    restored.audio.volume = 0; restored.togglePlayback(); try await waitUntil { restored.audio.isPlaying }
    try check(restored.activeEntry == duplicate)
}

@MainActor
func stage3CorruptStore() throws {
    let root = try temporaryDirectory()
    let store = FolderStore(url: root.appendingPathComponent("folders.json"))
    let url = root.appendingPathComponent("session-v1.json")
    let corrupt = Data("{broken".utf8)
    try corrupt.write(to: url)
    let session = PlayerSession(store: store)
    session.restore(); session.shutdown()
    try check(try Data(contentsOf: url) == corrupt)
    let future = Data("{\"version\":2,\"queue\":[],\"history\":[],\"cursor\":-1,\"mode\":\"shuffle\"}".utf8)
    try future.write(to: url)
    do { _ = try SessionStore(url: url).load(); throw CheckFailure.failed("Future version accepted") }
    catch LibraryError.unsupportedVersion { }
}

@MainActor
func stage3CandidateEdits() async throws {
    let root = try temporaryDirectory()
    try writeWave(root.appendingPathComponent("a.wav"), seconds: 5)
    try writeWave(root.appendingPathComponent("b.wav"), seconds: 5)
    try Data("broken".utf8).write(to: root.appendingPathComponent("z.mp3"))
    let session = PlayerSession(store: FolderStore(url: root.appendingPathComponent("state/folders.json")))
    defer { session.shutdown() }
    session.audio.volume = 0
    try session.importDirectories([root])
    try await waitUntil { !session.scanning }
    session.playLibrary(session.tracks[0])
    try await waitUntil { session.activeEntry != nil }
    let active = session.activeEntry
    let count = session.history.count
    session.playQueue(session.queue[2])
    try await waitUntil { session.audio.notice != nil }
    try check(session.history.count == count && session.activeEntry == active)
    let candidate = session.queue[1]
    session.playQueue(candidate)
    session.removeEntry(candidate.id)
    try await Task.sleep(for: .milliseconds(250))
    try check(session.history.count == count && session.activeEntry == active)
    try check(!session.queue.contains(where: { $0.id == candidate.id }))
    session.clearQueue()
    session.removeFolder(session.tracks[0].folderID)
    session.undoClear()
    try check(session.queue.isEmpty)
}

@MainActor
func browserMemoryAndGeometry() throws {
    let browser = MusicBrowser()
    browser.location.query = "draft"; browser.location.anchor = "track"; browser.location.expanded = "track"
    browser.search("elsewhere", in: [])
    try check(browser.location.submittedQuery == "elsewhere")
    browser.back()
    try check(browser.location.query == "draft" && browser.location.anchor == "track")
    try check(browser.location.expanded == "track" && browser.location.camera == .zero)
    let geometry = WallGeometry(count: 100, viewport: CGSize(width: 1000, height: 500))
    for index in 0..<100 {
        let rect = geometry.rect(index)
        try check(rect.width > 0 && rect.height > 0)
        for other in (index + 1)..<100 { try check(!rect.intersects(geometry.rect(other))) }
    }
    let edge = geometry.clamp(CGPoint(x: 100000, y: -100000))
    try check(edge == geometry.clamp(edge))
    try check(geometry.nearest(to: CGPoint(x: geometry.rect(20).midX, y: geometry.rect(20).midY)) == 20)
    browser.reconcile([]); try check(browser.location.anchor == nil && browser.location.expanded == nil)
}

@MainActor
func browserPlaybackIsolation() async throws {
    let root = try temporaryDirectory()
    try writeWave(root.appendingPathComponent("Alpha.wav"), seconds: 5)
    try writeWave(root.appendingPathComponent("Beta.wav"), seconds: 5)
    let session = PlayerSession(store: FolderStore(url: root.appendingPathComponent("state/folders.json")))
    defer { session.shutdown() }
    session.audio.volume = 0
    try session.importDirectories([root])
    try await waitUntil { !session.scanning }
    let browser = MusicBrowser()
    browser.editDraft("Alpha", in: session.tracks)
    try check(browser.filtered(session.tracks).count == 2)
    browser.search(browser.location.query, in: session.tracks)
    let filtered = browser.filtered(session.tracks); try check(filtered.count == 1)
    session.playBrowser(filtered[0], tracks: filtered)
    try await waitUntil { session.activeEntry != nil }
    let ids = session.queue.map(\.id), active = session.activeEntry
    try check(ids.count == 2)
    browser.editDraft("Beta", in: session.tracks)
    try check(browser.filtered(session.tracks).first?.title == "Alpha")
    browser.search("Beta", in: session.tracks)
    try check(browser.filtered(session.tracks).first?.title == "Beta")
    try check(session.queue.map(\.id) == ids && session.activeEntry == active)
    browser.clearSearch(in: session.tracks)
    try check(browser.filtered(session.tracks).count == 2)

}

@MainActor
func mainlineReflowAndCulling() throws {
    for column in 0..<4 { for row in 0..<4 { for selected in 0..<12 {
        let slots = WallTemplates.slots(column: column, row: row, expanded: selected)
        var cells = Set<Int>()
        try check(slots.count == 12)
        for tile in slots { for y in tile.y..<(tile.y + tile.rows) { for x in tile.x..<(tile.x + tile.cols) { try check(cells.insert(y * 12 + x).inserted) } } }
        try check(cells.count == 96 && slots[selected].cols == 6 && slots[selected].rows == 6)
    } } }
    let large = WallGeometry(count: 100000, viewport: CGSize(width: 1440, height: 900))
    try check(large.visibleIndices(camera: .zero).count < 150)
    let browser = MusicBrowser()
    browser.location.anchor = "anchor"; browser.location.camera = .zero; browser.location.positioned = true
    browser.search("elsewhere", in: []); browser.back()
    try check(browser.location.positioned && browser.location.camera == .zero)
    let layout = browser.layout
    browser.search("elsewhere", in: [])
    var detachedFollow = false
    browser.onInteraction = { detachedFollow = true }
    browser.setLayout(layout == .wall ? .carousel : .wall)
    try check(!detachedFollow) // mainline restoreBrowseView keeps following through a layout switch.
    browser.back()
    try check(detachedFollow)
    try check(browser.location.centerOnReturn)
    browser.setLayout(layout)
}

@MainActor
func nativeSceneRetargetAndContinuity() async throws {
    let folder = UUID()
    let tracks = (0..<600).map { index in
        LocalTrack(id: "scene-\(index)", folderID: folder, url: URL(fileURLWithPath: "/scene-\(index).wav"),
                   title: "Scene \(index)", artist: "Test", album: "Test", duration: 10, coverURL: nil, playable: true)
    }
    let browser = MusicBrowser()
    let originalLayout = browser.layout
    defer { browser.setLayout(originalLayout) }
    browser.setLayout(.wall)
    let viewport = CGSize(width: 1440, height: 550)
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport))
    let window = NSWindow(contentRect: scene.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = scene; window.makeKeyAndOrderFront(nil)
    defer { scene.dispose(); window.close() }
    browser.prepare(tracks: tracks, viewport: viewport)
    browser.expand(tracks[20].id, tracks: tracks, viewport: viewport)
    scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
    let before = scene.validationSnapshot()
    let center = before.identities[tracks[20].id]
    try check(center != nil)
    browser.setLayout(.carousel)
    scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
    let handoff = scene.validationSnapshot()
    try check(handoff.identities[tracks[20].id] == center)
    let handoffRect = handoff.frames[tracks[20].id]!
    let target = BrowseMetrics(viewport: viewport).centerRect
    try check(abs(handoffRect.midX - target.midX) < 0.001 && abs(handoffRect.midY - target.midY) < 0.001)
    let clock = handoff.positionAnimationStarts[tracks[20].id]
    // Audio progress, volume and panel updates must not restart scene animations.
    scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
    try check(scene.validationSnapshot().positionAnimationStarts[tracks[20].id] == clock)
    scene.validationInterruptLayout()
    try check(scene.validationSnapshot().identities[tracks[20].id] == center)
    // Interruption releases the input lock while retaining current-to-target interpolation.
    try check(!scene.validationSnapshot().transitioning)
    for _ in 0..<20 {
        browser.setLayout(.wall); browser.prepare(tracks: tracks, viewport: viewport)
        scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
        browser.setLayout(.carousel)
        scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
        try check(scene.validationSnapshot().identities[tracks[20].id] == center)
    }
    try await waitUntil { !scene.validationSnapshot().transitioning }
    let settledRect = scene.validationSnapshot().frames[tracks[20].id]!
    try check(abs(settledRect.width - target.width) < 0.001 && abs(settledRect.midY - target.midY) < 0.001)
    let spacing = BrowseMetrics(viewport: viewport).side * 0.42
    scene.validationScroll(delta: 0, precise: true, phase: .began)
    scene.validationScroll(delta: -spacing * 1.1, precise: true, phase: .changed)
    scene.validationScroll(delta: 0, vertical: 100000, precise: true, phase: .changed)
    scene.validationScroll(delta: 0, precise: true, phase: .ended)
    try check(browser.location.anchor == tracks[20].id)
    scene.validationScroll(delta: 0, precise: true, momentum: .began)
    scene.validationScroll(delta: -spacing, precise: true, momentum: .changed)
    scene.validationScroll(delta: 0, precise: true, momentum: .ended)
    try await waitUntil { !scene.validationSnapshot().snapActive }
    guard browser.location.anchor == tracks[22].id else { throw CheckFailure.failed("Native settled anchor \(browser.location.anchor ?? "nil"), motion \(String(describing: scene.validationSnapshot().motion))") }
    scene.validationScroll(delta: 0, precise: true, phase: .began)
    scene.validationScroll(delta: 100000, precise: true, phase: .changed)
    scene.validationScroll(delta: 0, precise: true, phase: .ended)
    scene.validationSettleScroll()
    try await waitUntil { !scene.validationSnapshot().snapActive }
    try check(browser.location.anchor == tracks[0].id)
    scene.validationScroll(delta: spacing, precise: false)
    scene.validationSettleScroll()
    try await waitUntil { !scene.validationSnapshot().snapActive }
    try check(browser.location.anchor == tracks[0].id)
    scene.validationScroll(delta: -spacing, precise: false)
    scene.validationSettleScroll()
    try await waitUntil { !scene.validationSnapshot().snapActive }
    try check(browser.location.anchor == tracks[1].id)
    scene.validationScroll(delta: -spacing, precise: true)
    try await waitUntil { !scene.validationSnapshot().snapActive }
    try check(browser.location.anchor == tracks[2].id)
    scene.validationScroll(delta: 0, precise: true, phase: .began)
    scene.validationScroll(delta: -spacing, precise: true, phase: .changed)
    scene.validationScroll(delta: 0, precise: true, phase: .cancelled)
    try await waitUntil { !scene.validationSnapshot().snapActive }
    try check(browser.location.anchor == tracks[3].id)
    browser.location.anchor = tracks[599].id
    scene.configure(tracks: tracks, browser: browser, reduceMotion: true, play: { _ in })
    try check(scene.validationSnapshot().identities.count < 20)
    try check(scene.validationSnapshot().positionAnimationStarts.isEmpty)
    scene.validationScroll(delta: 0, precise: true, phase: .began)
    scene.validationScroll(delta: spacing * 3, precise: true, phase: .changed)
    scene.validationScroll(delta: 0, precise: true, phase: .ended)
    browser.search("elsewhere", in: [])
    scene.configure(tracks: [], browser: browser, reduceMotion: true, play: { _ in })
    let destination = browser.location.anchor
    try await Task.sleep(for: .milliseconds(130))
    try check(browser.location.anchor == destination && scene.validationSnapshot().identities.isEmpty)
    scene.dispose()
    try check(scene.validationSnapshot().identities.isEmpty)
}

@MainActor
func artworkQueueCancellation() async throws {
    let root = try temporaryDirectory()
    let url = root.appendingPathComponent("cover.png")
    let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(NSColor.systemTeal.cgColor); context.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    try check(CGImageDestinationFinalize(destination))
    let store = BrowseArtworkStore.shared
    try check(store.validationWorkerLimit == 7)
    var cancelledCalled = false
    var result: ArtworkBitmap?
    let first = store.request(url, pixels: 280, center: false) { _ in cancelledCalled = true }
    let second = store.request(url, pixels: 280, center: true) { result = $0 }
    try check(store.validationPendingRequests == 1)
    store.cancel(first)
    try await waitUntil { result != nil }
    try check(!cancelledCalled)
    try check(result!.image.width <= ArtworkPixelSize.bucket(280) && result!.image.height <= ArtworkPixelSize.bucket(280))
    var cached = false
    let token = store.request(url, pixels: 280, center: true) { cached = $0 === result }
    try check(cached && token == nil && store.validationPendingRequests == 0)
    store.cancel(second)
    let late = store.request(url, pixels: 720, center: true) { _ in cancelledCalled = true }
    store.cancel(late)
    try check(store.validationPendingRequests == 0 && !cancelledCalled)
    let browser = MusicBrowser()
    let originalLayout = browser.layout
    defer { browser.setLayout(originalLayout) }
    browser.setLayout(.wall)
    let track = LocalTrack(id: "artwork-scene", folderID: UUID(), url: root.appendingPathComponent("song.wav"),
                           title: "Artwork", artist: "Test", album: "Test", duration: 10, coverURL: url, playable: true)
    let viewport = CGSize(width: 1440, height: 550)
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport))
    defer { scene.dispose() }
    browser.prepare(tracks: [track], viewport: viewport)
    browser.expand(track.id, tracks: [track], viewport: viewport)
    scene.configure(tracks: [track], browser: browser, reduceMotion: false, play: { _ in })
    try await waitUntil { (scene.validationSnapshot().loadedPixels[track.id] ?? 0) > 0 }
    let imageID = scene.validationSnapshot().images[track.id]
    browser.setLayout(.carousel)
    scene.configure(tracks: [track], browser: browser, reduceMotion: false, play: { _ in })
    try check(scene.validationSnapshot().images[track.id] == imageID)
    browser.setLayout(.wall)
    scene.configure(tracks: [track], browser: browser, reduceMotion: false, play: { _ in })
    try check(scene.validationSnapshot().images[track.id] == imageID)
    browser.search("Artwork", in: [track])
    try check(browser.searching && browser.filtered([track]).map(\.id) == [track.id])
}

@MainActor
func systemMediaIntegration() async throws {
    let root = try temporaryDirectory()
    try writeWave(root.appendingPathComponent("system.wav"), seconds: 15)
    let session = PlayerSession(store: FolderStore(url: root.appendingPathComponent("state/folders.json")))
    session.audio.volume = 0
    let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let artwork = SystemMedia.makeArtwork(ArtworkBitmap(context.makeImage()!))
    let returnedSize = await Task.detached { artwork.image(at: CGSize(width: 16, height: 16))?.size ?? .zero }.value
    try check(returnedSize.width > 0)
    let bridge = SystemMedia(session: session)
    defer { bridge.shutdown(); session.shutdown() }
    try check(MPNowPlayingInfoCenter.default().nowPlayingInfo == nil)
    try session.importDirectories([root])
    try await waitUntil { !session.scanning && !session.tracks.isEmpty }
    session.playLibrary(session.tracks[0])
    try await waitUntil { session.audio.isPlaying }
    bridge.refresh()
    let center = MPNowPlayingInfoCenter.default()
    try check(center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == "system")
    try check(center.playbackState == .playing)
    session.setPlayback(true); session.setPlayback(true)
    try await Task.sleep(for: .milliseconds(200))
    var browserInvalidations = 0
    var progressTicks = 0
    let sessionToken = session.objectWillChange.sink { browserInvalidations += 1 }
    var audioInvalidations = 0
    let playbackToken = session.audio.objectWillChange.sink { audioInvalidations += 1 }
    let audioToken = session.audio.progressClock.$elapsed.dropFirst().sink { _ in progressTicks += 1 }
    try await Task.sleep(for: .seconds(1))
    sessionToken.cancel(); audioToken.cancel(); playbackToken.cancel()
    try check(progressTicks >= 2 && browserInvalidations == 0 && audioInvalidations == 0)
    try check(session.audio.isPlaying && !session.audio.isLoading)
    session.setPlayback(false); session.setPlayback(false); bridge.refresh()
    try check(!session.audio.isPlaying && center.playbackState == .paused)
    session.audio.seek(4); bridge.refresh()
    try check(center.nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 4)
    let absent = LocalTrack(id: "missing-system", folderID: UUID(), url: root.appendingPathComponent("absent.wav"), title: "absent", artist: "", album: "", duration: 1, coverURL: nil, playable: false)
    session.audio.play(absent); bridge.refresh()
    try check(center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == "system")
    session.audio.stopCurrent(); bridge.refresh()
    try check(center.nowPlayingInfo == nil && center.playbackState == .stopped)
    bridge.shutdown()
    try check(!MPRemoteCommandCenter.shared().playCommand.isEnabled)
}

@MainActor
func nativeRenderBenchmark() throws {
    let folder = UUID()
    let tracks = (0..<600).map { index in
        LocalTrack(id: "benchmark-\(index)", folderID: folder, url: URL(fileURLWithPath: "/benchmark-\(index).wav"), title: "Benchmark \(index)", artist: "Artist", album: "Album", duration: 120, coverURL: nil, playable: true)
    }
    let browser = MusicBrowser()
    let previous = browser.layout
    defer { browser.setLayout(previous) }
    browser.setLayout(.carousel)
    let viewport = CGSize(width: 1440, height: 900)
    let scene = BrowseCanvas(frame: CGRect(origin: .zero, size: viewport))
    defer { scene.dispose() }
    browser.prepare(tracks: tracks, viewport: viewport)
    browser.location.anchor = tracks[300].id
    scene.configure(tracks: tracks, browser: browser, reduceMotion: false, play: { _ in })
    let accessibility = scene.accessibilityChildren() as? [NSAccessibilityElement] ?? []
    scene.validationScroll(delta: 0, precise: true, phase: .began)
    scene.validationScroll(delta: 0, precise: true, phase: .changed)
    let reused = scene.accessibilityChildren() as? [NSAccessibilityElement] ?? []
    try check(!accessibility.isEmpty && accessibility.count == reused.count)
    try check(zip(accessibility, reused).allSatisfy { $0 === $1 })
    var times: [Double] = []
    for index in 0..<1000 {
        let start = ProcessInfo.processInfo.systemUptime
        scene.validationScroll(delta: index % 100 < 50 ? 2 : -2, precise: true, phase: .changed)
        times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
    }
    let sorted = times.sorted()
    try check(scene.validationSnapshot().identities.count < 20)
    print("RENDER_BENCHMARK " + String(data: try JSONSerialization.data(withJSONObject: ["events": times.count, "tracks": tracks.count, "meanMs": times.reduce(0, +) / Double(times.count), "p95Ms": sorted[Int(Double(sorted.count) * 0.95)], "maxMs": sorted.last!], options: [.sortedKeys]), encoding: .utf8)!)
}

@MainActor
func wallEdgeGeometry() throws {
    let sizes = [CGSize(width: 1440, height: 900), CGSize(width: 1280, height: 800), CGSize(width: 1024, height: 720), CGSize(width: 800, height: 650), CGSize(width: 1440, height: 720)]
    for size in sizes + [CGSize(width: 1706, height: 650), CGSize(width: 800, height: 1050)] {
        let field = WallGeometry(count: 120, viewport: size)
        let frame = field.metrics.wallViewport
        try check(abs(frame.minX - (size.width - frame.maxX)) < 0.001)
        let leading = field.clamp(CGPoint(x: 1e9, y: 1e9))
        let trailing = field.clamp(CGPoint(x: -1e9, y: -1e9))
        try check(abs(field.bounds.minX + leading.x - frame.minX) < 0.001)
        try check(abs(field.bounds.minY + leading.y - frame.minY) < 0.001)
        try check(abs(field.bounds.maxX + trailing.x - frame.maxX) < 0.001)
        try check(abs(field.bounds.maxY + trailing.y - frame.maxY) < 0.001)
    }
    for count in Array(1...20) + [37, 38, 39, 57, 76, 95, 114] {
        for size in sizes {
            let base = WallGeometry(count: count, viewport: size)
            let low = base.clamp(CGPoint(x: -1e9, y: -1e9)), high = base.clamp(CGPoint(x: 1e9, y: 1e9))
            try check(base.clamp(low) == low && base.clamp(high) == high)
            for selected in 0..<count {
                let field = WallGeometry(count: count, viewport: size, expanded: selected)
                let camera = field.centered(on: selected)
                let focus = field.rect(selected).offsetBy(dx: camera.x, dy: camera.y)
                guard abs(focus.midX - field.metrics.anchor.x) < 0.001 && abs(focus.midY - field.metrics.anchor.y) < 0.001 else {
                    throw CheckFailure.failed("Center mismatch: count \(count), selected \(selected), size \(size), focus \(focus)")
                }
                try check(field.clamp(camera, from: camera) == camera)
                for other in 0..<count where other != selected {
                    try check(!field.rect(selected).intersects(field.rect(other)))
                    if other / WallTemplates.capacity != selected / WallTemplates.capacity { try check(field.rect(other) == base.rect(other)) }
                }
                let visible = Set(field.visibleIndices(camera: camera, margin: 0))
                let expected = Set((0..<count).filter { field.rect($0).offsetBy(dx: camera.x, dy: camera.y).intersects(CGRect(origin: .zero, size: size)) })
                try check(visible == expected)
            }
        }
    }
}

@MainActor
func compactPartialWallGeometry() throws {
    let allowed = Set(["2x2", "3x3", "4x4", "3x2", "2x3", "4x2", "2x4", "4x3", "3x4", "5x4"])
    for occupied in 1..<WallTemplates.capacity {
        for selected in [nil] + (0..<occupied).map({ Optional($0) }) {
            let layouts = [WallTemplates.partialSlots(occupied: occupied, expanded: selected)]
            for tiles in layouts {
                try check(tiles.count == occupied)
                var cells = Set<Int>()
                for (index, tile) in tiles.enumerated() {
                    try check(tile.x >= 0 && tile.y >= 0 && tile.x + tile.cols <= 12 && tile.y + tile.rows <= 8)
                    if index == selected { try check(tile.cols == 6 && tile.rows == 6) }
                    else { try check(allowed.contains("\(tile.cols)x\(tile.rows)")) }
                    for y in tile.y..<(tile.y + tile.rows) { for x in tile.x..<(tile.x + tile.cols) { try check(cells.insert(y * 12 + x).inserted) } }
                }
                var connected: Set<Int> = [cells.first!], frontier = Array(connected)
                while let cell = frontier.popLast() {
                    for next in [cell - 12, cell + 12, cell % 12 > 0 ? cell - 1 : -1, cell % 12 < 11 ? cell + 1 : -1] where cells.contains(next) && connected.insert(next).inserted { frontier.append(next) }
                }
                try check(connected == cells)
                if selected == nil {
                    let width = tiles.map { $0.x + $0.cols }.max()!
                    let height = tiles.map { $0.y + $0.rows }.max()!
                    try check(cells.count == width * height)
                }
            }
        }
    }
}

@MainActor
func classicWallTailsAndNavigation() throws {
    let size = CGSize(width: 1440, height: 900)
    let classic = WallGeometry(count: 120, viewport: size)
    let corner = classic.clamp(CGPoint(x: 1e9, y: 1e9))
    try check(abs(corner.x - 68) < 0.00001 && abs(corner.y - 88) < 0.00001)
    try check(abs(classic.metrics.side - 429.2670807453416) < 0.00001)
    try check(abs(classic.metrics.anchor.y - 448.4223602484472) < 0.00001)
    for occupied in 1..<WallTemplates.capacity {
        let tiles = WallTemplates.partialSlots(occupied: occupied, expanded: nil)
        try check(tiles.count == occupied)
        let area = tiles.reduce(0) { $0 + $1.cols * $1.rows }
        try check(area == tiles.map { $0.x + $0.cols }.max()! * tiles.map { $0.y + $0.rows }.max()!)
        for count in [occupied, WallTemplates.capacity + occupied, WallTemplates.capacity * 3 + occupied, WallTemplates.capacity * 6 + occupied] {
            let base = WallGeometry(count: count, viewport: size)
            for selected in 0..<count {
                let field = WallGeometry(count: count, viewport: size, expanded: selected)
                let camera = field.centered(on: selected), rect = field.rect(selected)
                try check(abs(rect.midX + camera.x - field.metrics.anchor.x) < 0.001)
                try check(abs(rect.midY + camera.y - field.metrics.anchor.y) < 0.001)
                try check(abs(rect.width - field.metrics.side) < 0.001 && abs(rect.height - rect.width) < 0.001)
                for other in 0..<count where other != selected {
                    try check(!rect.intersects(field.rect(other)))
                    if other / WallTemplates.capacity != selected / WallTemplates.capacity { try check(field.rect(other) == base.rect(other)) }
                }
            }
        }
    }
    let browser = MusicBrowser()
    let layout = browser.layout
    defer { browser.setLayout(layout) }
    let tracks = (0..<57).map { LocalTrack(id: "classic-\($0)", folderID: UUID(), url: URL(fileURLWithPath: "/classic.wav"), title: "Song \($0)", artist: "Test", album: "", duration: 1, coverURL: nil, playable: true) }
    browser.setLayout(.wall); browser.prepare(tracks: tracks, viewport: size)
    browser.expand(tracks[20].id, tracks: tracks, viewport: size)
    let assignment = browser.data(for: tracks).assignment
    for _ in 0..<2 {
        browser.setLayout(.carousel); browser.setLayout(.wall)
        try check(browser.data(for: tracks).assignment == assignment)
        try check(Set(assignment) == Set(tracks.indices))
        try check(browser.location.anchor == tracks[20].id && browser.location.expanded == tracks[20].id)
        let field = browser.geometry(tracks: tracks, viewport: size, expanded: 20), rect = field.rect(20)
        try check(abs(rect.midX + browser.location.camera.x - field.metrics.anchor.x) < 0.001)
        try check(abs(rect.midY + browser.location.camera.y - field.metrics.anchor.y) < 0.001)
    }
}

@MainActor func prewarmPromotionTests() async throws {
    let folder = try temporaryDirectory(), file = folder.appendingPathComponent("prewarm.wav")
    try writeWave(file,seconds:4)
    let track = LocalTrack(id:"prewarm",folderID:UUID(),url:file,title:"Prewarm",artist:"",album:"",duration:4,coverURL:nil,playable:true)
    let audio = PlaybackController(); audio.volume = 0
    defer { audio.shutdown() }
    audio.prewarm(track)
    try await waitUntil { audio.validationWarmReady }
    try check(audio.current == nil && !audio.isPlaying && audio.validationWarmID == track.id)
    audio.setPlaying(false,preservingPrewarm:true)
    try check(audio.validationWarmID == track.id)
    audio.play(track)
    try await waitUntil { audio.current?.id == track.id }
    try check(audio.validationWarmID == nil && audio.isPlaying && audio.preciseTime() < 1)
    audio.prewarm(track); audio.cancelPrewarm()
    try check(audio.validationWarmID == nil && audio.failures.isEmpty)
    print("PASS prewarm: silent preparation, internal pause preservation, promotion and cancellation")
}


@MainActor
func sessionAutomaticPrewarmTests() async throws {
    let root = try temporaryDirectory()
    try writeWave(root.appendingPathComponent("a.wav"),seconds:30)
    try writeWave(root.appendingPathComponent("b.wav"),seconds:30)
    try writeWave(root.appendingPathComponent("c.wav"),seconds:30)
    let session = PlayerSession(store:FolderStore(url:root.appendingPathComponent("state/folders.json")))
    defer { session.shutdown() }
    session.audio.volume = 0
    try session.importDirectories([root])
    try await waitUntil { !session.scanning && session.tracks.count == 3 }
    BrowseDiagnostics.shared.begin()
    session.playLibrary(session.tracks[0])
    try await waitUntil { session.audio.isPlaying && !session.audio.isLoading }
    try await waitUntil { session.audio.validationWarmID == session.tracks[1].id && session.audio.validationWarmReady }
    session.step(1)
    try check(session.audio.isPlaying && session.audio.current?.id == session.tracks[0].id)
    try await waitUntil { session.audio.current?.id == session.tracks[1].id && session.audio.isPlaying }
    let counts = BrowseDiagnostics.shared.report()["counts"] as? [String:Int]
    try check(counts?["audio.prewarmTakeovers"] == 1)
    session.setMode(.repeatOne)
    let inserted = session.tracks[0]
    session.queueTrackNext(inserted)
    try await waitUntil { session.audio.validationWarmID == inserted.id && session.audio.validationWarmReady }
    session.step(1, automatic: true)
    try await waitUntil { session.audio.current?.id == inserted.id && !session.audio.isLoading }
    session.setMode(.sequential)
    session.step(1, automatic: true)
    try await waitUntil { session.audio.current?.id == session.tracks[2].id && !session.audio.isLoading }
    print("PASS session prewarm: ordinary and manually inserted tracks prepare and advance in order")
}

@MainActor
func previousSessionCompatibility(old: URL, copy: URL, editing: Bool) async throws {
    let original = try SessionStore(url: old).load()
    let store = FolderStore(url: copy.deletingLastPathComponent().appendingPathComponent("folders.json"))
    if editing {
        // The old test executable's bookmark belongs to a different process
        // identity. Authorize the same fixture folder for this executable and
        // retain its ID so the release's queue bytes can be tested unchanged.
        let first = try original.queue.first.unwrap("Missing previous release track")
        let access = try FolderStore.authorize(first.track.url.deletingLastPathComponent(), id: first.track.folderID)
        try store.save([access.record])
    }
    let session = PlayerSession(store: store)
    defer { session.shutdown() }
    session.restore()
    try await waitUntil { !session.scanning }
    let originalIDs = original.queue.map(\.id)
    let title = try original.queue.first.unwrap("Previous release did not save a queue entry").track.title
    var editedIDs = originalIDs
    try check(editedIDs.count >= 4)
    editedIDs.swapAt(editedIDs.count - 2, editedIDs.count - 1)
    try check(session.queue.first?.track.title == title && session.activeEntry == original.active)
    try check(session.history.map(\.id) == original.history.map(\.id) && !session.audio.isPlaying)
    if editing {
        try check(session.queue.map(\.id) == originalIDs && session.mode == original.mode)
        session.moveEntry(originalIDs[originalIDs.count - 1], before: originalIDs[originalIDs.count - 2])
    }
    try check(session.queue.map(\.id) == editedIDs && session.mode == original.mode)
    let saved = try SessionStore(url: copy).load()
    try check(saved.queue.map(\.id) == editedIDs && saved.active == original.active && saved.mode == original.mode)
    print(editing ? "PASS previous release session read and edited" : "PASS edited session restored after a new process starts, paused")
}
