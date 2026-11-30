import Foundation

@MainActor
func browseFailureRecoveryAndCancellation() async throws {
    let root = try temporaryDirectory()
    for index in 1...7 { try Data("broken audio".utf8).write(to: root.appendingPathComponent("\(index).mp3")) }
    try writeWave(root.appendingPathComponent("8.wav"), seconds: 6)
    let session = PlayerSession(store: FolderStore(url: root.appendingPathComponent("state/folders.json")))
    defer { session.shutdown() }
    session.audio.volume = 0
    try session.importDirectories([root])
    try await waitUntil { !session.scanning && session.tracks.count == 8 }

    let first = session.tracks[0], second = session.tracks[1], playable = session.tracks[7]
    session.playLibrary(first)
    try await waitUntil { session.playbackBlocked }
    try check(session.audio.current == nil && Set(session.audio.failures.keys) == [first.id])
    try check(session.targetedTrack?.id == first.id)

    session.step(1)
    try await waitUntil { session.audio.failures[second.id] != nil && session.playbackBlocked }
    try check(Set(session.audio.failures.keys) == [first.id, second.id])
    session.retryStoppedTrack()
    try await waitUntil { session.audio.failures[second.id] != nil && session.playbackBlocked }
    try check(session.audio.failures[first.id] != nil)

    session.playLibrary(playable)
    try await waitUntil { session.audio.current?.id == playable.id && session.audio.isPlaying }
    let queue = session.queue.map(\.id)
    session.playLibrary(first)
    try await waitUntil { !session.audio.isLoading }
    try check(session.audio.current?.id == playable.id && session.audio.isPlaying && session.queue.map(\.id) == queue)
}
