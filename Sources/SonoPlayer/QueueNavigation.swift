import Foundation

enum QueueNavigation {
    static func next(in entries: [QueueEntry], after selected: UUID?) -> Int? {
        let index = (entries.firstIndex { $0.id == selected } ?? -1) + 1
        return entries.indices.contains(index) ? index : nil
    }

    static func inserted(in entries: [QueueEntry], requested: [UUID],
                         unavailable: (LocalTrack) -> Bool) -> (request: Int, index: Int)? {
        for (request, id) in requested.enumerated() {
            if let index = entries.firstIndex(where: { $0.id == id }), !unavailable(entries[index].track) {
                return (request, index)
            }
        }
        return nil
    }

    static func referenceStart(canonical: [String], order: [String], current: String,
                               resume: String?, direction: Int, repeats: Bool) -> Int? {
        let origin = (repeats ? nil : resume) ?? (canonical.contains(current) ? current : nil)
        guard let origin else { return nil }
        return order.firstIndex(of: origin).map { repeats ? $0 : $0 + direction } ?? order.endIndex
    }

    static func forward(in entries: [QueueEntry], selected: UUID?, repeats: Bool) -> Int? {
        if repeats { return entries.firstIndex { $0.id == selected } }
        return next(in: entries, after: selected)
    }

    static func previous(in entries: [QueueEntry], history: [QueueEntry], from cursor: Int,
                         unavailable: (LocalTrack) -> Bool) -> (index: Int, cursor: Int)? {
        var cursor = cursor
        while cursor >= 0 {
            if let index = entries.firstIndex(where: { $0.id == history[cursor].id }),
               !unavailable(entries[index].track) {
                return (index, cursor)
            }
            cursor -= 1
        }
        return nil
    }
}
