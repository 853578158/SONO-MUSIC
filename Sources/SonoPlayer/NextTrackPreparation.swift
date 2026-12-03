@MainActor
final class NextTrackPreparation {
    private(set) var target: String?
    private var task: Task<Void, Never>?

    func start(for id: String, operation: @escaping @MainActor () async -> Void) {
        target = id
        task = Task {
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    func cancelResolution() {
        task?.cancel()
        task = nil
        target = nil
    }
}
