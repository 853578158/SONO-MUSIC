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

@MainActor
final class FMRecentPlayback {
    private var records: [String: [String: Date]] = [:]
    private var pending: (URL, [String: [String: Date]])?
    private var saveTask: Task<Void, Never>?
    private let disk = DispatchQueue(label: "Sono.FMRecentPlayback")

    func load(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        records = try JSONDecoder().decode([String: [String: Date]].self, from: Data(contentsOf: url))
        prune()
    }

    func recent(account: String) -> [String: Date] {
        prune()
        return records[account] ?? [:]
    }

    func record(_ id: String, account: String, url: URL, persistent: Bool) {
        prune()
        records[account, default: [:]][id] = Date()
        if persistent { schedule(url) }
    }

    func setPersistence(_ enabled: Bool, url: URL) {
        if enabled {
            prune()
            schedule(url)
        } else {
            saveTask?.cancel()
            pending = nil
            disk.sync {
                if FileManager.default.fileExists(atPath: url.path) {
                    do { try FileManager.default.removeItem(at: url) }
                    catch { NSLog("Unable to clear FM history: %@", error.localizedDescription) }
                }
            }
        }
    }

    private func prune() {
        let cutoff = Date().addingTimeInterval(-7 * 24 * 3600)
        records = records.mapValues { $0.filter { $0.value > cutoff } }.filter { !$0.value.isEmpty }
    }

    private func schedule(_ url: URL) {
        pending = (url, records)
        guard saveTask == nil || saveTask?.isCancelled == true else { return }
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            guard let self else { return }
            self.saveTask = nil
            self.enqueueWrite()
        }
    }

    private func enqueueWrite() {
        guard let (url, snapshot) = pending else { return }
        pending = nil
        disk.async {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
            } catch { NSLog("Unable to save FM history: %@", error.localizedDescription) }
        }
    }

    func flush() {
        saveTask?.cancel()
        enqueueWrite()
        disk.sync {}
    }
}
