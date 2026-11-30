import Foundation

@MainActor
let stage2BoundaryTests: [(String, @MainActor () async throws -> Void)] = [
    ("multiple roots, duplicate selection and duplicate reauthorization", multipleRootsAndDuplicates),
    ("invalid bookmark recovery preserves source identity", invalidBookmarkRecovery),
    ("directory move resolves bookmark without restart", movedDirectoryRefresh),
    ("filesystem permission denial and restoration clears unavailable state", permissionDenialAndRestoration),
    ("rescan prunes pending queue without replacing current audio", pendingQueuePrunedByScan),
    ("rescan cancels removed candidate and ignores late start", removedPendingCandidate),
    ("reauthorization replaces URL scope without rebinding active audio", replacingDirectoryKeepsActiveLease),
    ("natural end advances and stops at final queue entry", queueNaturalEnd),
    ("missing file rescan keeps active audio and prunes queue", fileMoveDuringPlayback),
    ("old natural end cannot supersede a user-selected candidate", oldEndDoesNotReplacePendingSelection),
]

@MainActor
private func makeSession(_ root: URL) -> PlayerSession {
    let session = PlayerSession(store: FolderStore(url: root.appendingPathComponent("state/folders.json")))
    session.audio.volume = 0
    return session
}

@MainActor
func multipleRootsAndDuplicates() async throws {
    let root = try temporaryDirectory()
    let first = root.appendingPathComponent("A")
    let second = root.appendingPathComponent("B")
    try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
    try writeWave(first.appendingPathComponent("10.wav")); try writeWave(first.appendingPathComponent("2.wav"))
    try writeWave(second.appendingPathComponent("1.wav"))
    let session = makeSession(root)
    defer { session.shutdown() }
    try session.importDirectories([first, first, second])
    try await waitUntil { !session.scanning }
    try check(session.folders.count == 2)
    try check(session.tracks.map { $0.url.lastPathComponent } == ["2.wav", "10.wav", "1.wav"])
    let initial = session.folders
    do { try session.importDirectories([second], replacing: initial[0].id); throw CheckFailure.failed("Duplicate reauthorization accepted") }
    catch LibraryError.duplicateDirectory { }
    try check(session.folders == initial)
    session.removeFolder(initial[0].id)
    try await waitUntil { !session.scanning }
    try check(session.tracks.count == 1)
    try check(session.tracks[0].folderID == initial[1].id)
}

@MainActor
func invalidBookmarkRecovery() async throws {
    let root = try temporaryDirectory()
    try writeWave(root.appendingPathComponent("one.wav"))
    let store = FolderStore(url: root.appendingPathComponent("state/folders.json"))
    let broken = FolderRecord(id: UUID(), name: "Lost", bookmark: Data([0, 1, 2]))
    try store.save([broken])
    let session = PlayerSession(store: store)
    defer { session.shutdown() }
    session.restore()
    try check(session.unavailable.contains(broken.id))
    try check(session.tracks.isEmpty)
    try session.importDirectories([root], replacing: broken.id)
    try await waitUntil { !session.scanning }
    try check(session.unavailable.isEmpty)
    try check(session.folders[0].id == broken.id)
    try check(session.tracks.count == 1)
    let restored = PlayerSession(store: store)
    defer { restored.shutdown() }
    restored.restore()
    try await waitUntil { !restored.scanning }
    try check(restored.tracks.count == 1)
    try check(restored.audio.current == nil && !restored.audio.isPlaying)
    try check(restored.queue.isEmpty)
}

@MainActor
func movedDirectoryRefresh() async throws {
    let root = try temporaryDirectory()
    let original = root.appendingPathComponent("Original")
    let moved = root.appendingPathComponent("Moved")
    try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
    try writeWave(original.appendingPathComponent("one.wav"))
    let session = makeSession(root)
    defer { session.shutdown() }
    try session.importDirectories([original])
    try await waitUntil { !session.scanning }
    let id = session.folders[0].id
    try FileManager.default.moveItem(at: original, to: moved)
    session.rescan()
    try await waitUntil { !session.scanning }
    try check(session.unavailable.isEmpty)
    try check(session.tracks.count == 1)
    try check(session.tracks[0].folderID == id)
    try check(session.tracks[0].url.deletingLastPathComponent().lastPathComponent == "Moved")
    // Resolving the persisted (possibly refreshed) bookmark must find the new URL.
    let stored = try FolderStore(url: root.appendingPathComponent("state/folders.json")).load()[0]
    let resolved = try FolderStore.resolve(stored)
    try check(resolved.url.lastPathComponent == "Moved")
}

@MainActor
func permissionDenialAndRestoration() async throws {
    let root = try temporaryDirectory()
    let protected = root.appendingPathComponent("Protected")
    let readable = root.appendingPathComponent("Readable")
    try FileManager.default.createDirectory(at: protected, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: readable, withIntermediateDirectories: true)
    try writeWave(protected.appendingPathComponent("one.wav"))
    try writeWave(readable.appendingPathComponent("two.wav"))
    let session = makeSession(root)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: protected.path)
        session.shutdown()
    }
    try session.importDirectories([protected, readable])
    try await waitUntil { !session.scanning }
    let protectedID = session.folders[0].id
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: protected.path)
    session.rescan()
    try await waitUntil { !session.scanning }
    try check(session.unavailable.contains(protectedID))
    try check(session.tracks.count == 1)
    try check(session.tracks[0].title == "two")
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: protected.path)
    session.rescan()
    try await waitUntil { !session.scanning }
    try check(session.unavailable.isEmpty)
    try check(session.tracks.count == 2)
}

@MainActor
func pendingQueuePrunedByScan() async throws {
    let root = try temporaryDirectory()
    try writeWave(root.appendingPathComponent("a.wav"), seconds: 3)
    try writeWave(root.appendingPathComponent("b.wav"), seconds: 3)
    let session = makeSession(root)
    defer { session.shutdown() }
    try session.importDirectories([root])
    try await waitUntil { !session.scanning }
    let first = session.tracks[0]
    session.playLibrary(first)
    session.applyScanResult(ScanResult(tracks: [first]))
    try await waitUntil { session.audio.current?.id == first.id }
    try check(session.queue.count == 1)
    try check(session.queue[0].track.id == first.id)
}

@MainActor
func removedPendingCandidate() async throws {
    let root = try temporaryDirectory()
    try writeWave(root.appendingPathComponent("a.wav"), seconds: 10)
    try writeWave(root.appendingPathComponent("b.wav"), seconds: 3)
    let session = makeSession(root)
    defer { session.shutdown() }
    try session.importDirectories([root])
    try await waitUntil { !session.scanning }
    let first = session.tracks[0], second = session.tracks[1]
    session.playLibrary(first)
    try await waitUntil { session.audio.current?.id == first.id && session.audio.isPlaying }
    let activeEntry = session.activeEntry
    session.playLibrary(second)
    try check(session.audio.isLoading && session.audio.pendingID == second.id)
    session.applyScanResult(ScanResult(tracks: [first]))
    try check(!session.audio.isLoading && session.audio.pendingID == nil)
    let position = session.audio.preciseTime()
    try await waitUntil { session.audio.preciseTime() > position + 0.2 }
    try check(session.audio.current?.id == first.id && session.audio.isPlaying)
    try check(session.activeEntry == activeEntry && session.queue.map(\.track.id) == [first.id])
    try check(session.listeningRecords.map(\.track.id) == [first.id])
}

@MainActor
func replacingDirectoryKeepsActiveLease() async throws {
    let root = try temporaryDirectory()
    let a = root.appendingPathComponent("A"), b = root.appendingPathComponent("B")
    try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
    try writeWave(a.appendingPathComponent("a.wav"), seconds: 5)
    try writeWave(b.appendingPathComponent("b.wav"), seconds: 5)
    let session = makeSession(root)
    defer { session.shutdown() }
    try session.importDirectories([a])
    try await waitUntil { !session.scanning }
    let first = session.tracks[0], id = session.folders[0].id
    session.playLibrary(first)
    try await waitUntil { session.audio.current?.id == first.id }
    try session.importDirectories([b], replacing: id)
    try check(session.queue.isEmpty)
    try await waitUntil { !session.scanning }
    try check(session.audio.current?.url == first.url)
    try check(session.audio.isPlaying)
    try check(session.tracks.count == 1 && session.tracks[0].folderID == id)
    let next = session.tracks[0]
    session.playLibrary(next)
    try await waitUntil { session.audio.current?.id == next.id }
    try check(session.audio.current?.url.lastPathComponent == "b.wav")
}

@MainActor
func queueNaturalEnd() async throws {
    let root = try temporaryDirectory()
    try writeWave(root.appendingPathComponent("a.wav"), seconds: 0.3)
    try writeWave(root.appendingPathComponent("b.wav"), seconds: 0.3)
    let session = makeSession(root)
    defer { session.shutdown() }
    try session.importDirectories([root])
    try await waitUntil { !session.scanning }
    session.playLibrary(session.tracks[0])
    try await waitUntil { session.notice == "已播放到队列末尾" }
    try check(session.audio.current?.title == "b")
    try check(!session.audio.isPlaying)
    try check(session.activeEntry == session.queue.last?.id)
}

@MainActor
func fileMoveDuringPlayback() async throws {
    let root = try temporaryDirectory()
    let library = root.appendingPathComponent("library", isDirectory: true)
    try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    try writeWave(library.appendingPathComponent("a.wav"), seconds: 10)
    try writeWave(library.appendingPathComponent("b.wav"), seconds: 5)
    let moved = root.appendingPathComponent("outside-library", isDirectory: true)
    try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
    let session = makeSession(root)
    defer { session.shutdown() }
    try session.importDirectories([library])
    try await waitUntil { !session.scanning }
    let first = session.tracks[0], second = session.tracks[1]
    session.playLibrary(first)
    try await waitUntil { session.audio.current?.id == first.id && session.audio.isPlaying }
    try await waitUntil { session.audio.validationWarmID == second.id && session.audio.validationWarmReady }
    try FileManager.default.moveItem(at: second.url, to: moved.appendingPathComponent("b.wav"))
    session.playLibrary(second)
    try check(session.audio.current?.id == first.id)
    try check(session.audio.failures[second.id] == "文件不存在或无读取权限：\(second.title)")
    try check(session.audio.validationWarmID == nil && !session.audio.isLoading)
    session.rescan()
    try await waitUntil { !session.scanning }
    try check(session.queue.count == 1 && session.tracks.count == 1)
    try check(session.queue.map(\.track.id) == [first.id] && session.tracks.map(\.id) == [first.id])
    let position = session.audio.preciseTime()
    try await waitUntil { session.audio.preciseTime() > position + 0.2 }
    try check(session.audio.current?.id == first.id && session.audio.isPlaying)
}


@MainActor
func oldEndDoesNotReplacePendingSelection() async throws {
    let root = try temporaryDirectory()
    for name in ["a.wav", "b.wav", "c.wav"] { try writeWave(root.appendingPathComponent(name), seconds: 5) }
    let session = makeSession(root)
    defer { session.shutdown() }
    try session.importDirectories([root])
    try await waitUntil { !session.scanning }
    let a = session.tracks[0], c = session.tracks[2]
    session.playLibrary(a)
    try await waitUntil { session.audio.current?.id == a.id }
    session.playLibrary(c)
    try check(session.recovery?.running == true)
    // Deliver the old player's natural-end callback before the new AVPlayer has
    // started. This order must not replace c with the old queue's next item b.
    session.audio.onEnded?()
    try await waitUntil { session.recovery == nil && !session.audio.isLoading }
    try check(session.audio.current?.id == c.id)
}
