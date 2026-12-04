/// Uses document order for overlapping vocals and playback time for interval boundaries.
struct LyricTiming {
    private let ends: [Double]
    private let order: [Int]
    private let starts: [Double]
    private let prefixEnds: [Double]

    init(lines: [LyricLine]) {
        let order = lines.indices.sorted { lines[$0].start < lines[$1].start }
        self.order = order
        ends = lines.map(\.end)
        starts = order.map { lines[$0].start }
        var latestEnd = -Double.infinity
        prefixEnds = order.map {
            latestEnd = max(latestEnd, lines[$0].end)
            return latestEnd
        }
    }

    func activeLineIndices(at time: Double) -> [Int] {
        let first = firstGreater(in: prefixEnds, than: time)
        let end = firstGreater(in: starts, than: time)
        guard first < end else { return [] }
        return order[first..<end].filter { time < ends[$0] }.sorted()
    }

    static let interludeDuration = 5.8

    func menuBarLineIndex(at time: Double, lines: [LyricLine]) -> Int? {
        let active = activeLineIndices(at: time)
        if let index = active.first(where: { !lines[$0].background }) ?? active.first { return index }
        let next = firstGreater(in: starts, than: time)
        guard next > 0, next < starts.count else { return nil }
        let lastEnd = prefixEnds[next - 1]
        guard starts[next] - lastEnd < Self.interludeDuration else { return nil }
        return order[..<next].last { ends[$0] == lastEnd }
    }

    static func wordProgress(_ word: LyricWord, at time: Double) -> Double {
        guard word.end > word.start else { return time >= word.start ? 1 : 0 }
        return min(1, max(0, (time - word.start) / (word.end - word.start)))
    }

    private func firstGreater(in values: [Double], than time: Double) -> Int {
        var low = 0
        var high = values.count
        while low < high {
            let middle = (low + high) / 2
            if values[middle] > time {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }
}
