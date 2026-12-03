import Foundation

struct QueueEntry: Identifiable, Codable {
    var id = UUID()
    let track: LocalTrack
}

enum PlayMode: String, Codable, CaseIterable {
    case sequential, shuffle, repeatOne
    var title: String { switch self { case .sequential: "顺序播放"; case .shuffle: "随机播放"; case .repeatOne: "单曲循环" } }
}
struct ListeningRecord: Identifiable, Codable {
    var id = UUID()
    let playedAt: Date
    let track: LocalTrack
}
struct SessionDocument: Codable {
    var version = 1
    var queue: [QueueEntry] = []
    var active: UUID?
    var history: [QueueEntry] = []
    var cursor: Int = -1
    var mode: PlayMode = .sequential
    // Optional additions preserve existing v1 documents and their entry identities.
    var sourceOrder: [QueueEntry]?
    var listeningRecords: [ListeningRecord]?
    var persistHistory: Bool?
    var historyLimit: Int?
    var enabledFolders: [UUID]?
    var queueTitle: String?
    var queueSourceKind: OnlinePageKind?
    var manuallyQueued: [UUID]?
    var referenceResumeTrack: String?
    var referenceOrder: [String]?
    var referencePlayOrder: [String]?
    var personalFMSelection: PersonalFMSelection?
}
struct SessionStore {
    let url: URL
    func load() throws -> SessionDocument {
        guard FileManager.default.fileExists(atPath: url.path) else { return SessionDocument() }
        let state = try JSONDecoder().decode(SessionDocument.self, from: RecommendationPersistenceMigration.data(Data(contentsOf: url), cache: false))
        guard state.version == 1 else { throw LibraryError.unsupportedVersion }
        guard state.cursor >= -1, state.cursor < state.history.count,
              Set(state.queue.map(\.id)).count == state.queue.count else { throw CocoaError(.fileReadCorruptFile) }
        return state
    }
    func save(_ state: SessionDocument) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
    }
}
