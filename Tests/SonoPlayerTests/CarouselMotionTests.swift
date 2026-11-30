import Foundation
import QuartzCore

@MainActor
func referenceCarouselGeometryAndTiming() throws {
    for viewport in [CGSize(width: 800, height: 600), CGSize(width: 1440, height: 900), CGSize(width: 1920, height: 1080)] {
        let g = CarouselGeometry(count: 1376, viewport: viewport, position: 100)
        let native = BrowseMetrics(viewport: viewport, count: 1376).centerRect
        try check(g.rect(100) == native)
        let center = g.transform(100)
        try check(abs(center.m11 - 1) < 1e-9 && abs(center.m22 - 1) < 1e-9 && center.m14 == 0)
        let unit = native.width / 1.06
        try check(abs(g.rect(101).midX - g.rect(100).midX - unit * 0.70) < 1e-8)
        try check(abs(g.rect(102).midX - g.rect(101).midX - unit * 0.38) < 1e-8)
        try check(abs(g.transform(101).m22 - 0.90 / 1.06) < 1e-8)
        try check(abs(g.transform(109).m22 - 0.58 / 1.06) < 1e-8)
        for step in 0...100 {
            let moving = CarouselGeometry(count: 1376, viewport: viewport, position: 100 + CGFloat(step) / 100)
            for index in moving.indices {
                let m = moving.transform(index)
                try check(m.m13 == 0 && m.m23 == 0 && m.m43 == 0)
                try check(moving.opacity(index) == 0 || moving.opacity(index) == 1)
                try check(moving.brightness(index) >= 0 && moving.brightness(index) <= 1)
            }
            try check(moving.opacity(moving.center) == 1)
            try check(moving.brightness(moving.center) == 1)
        }
    }
    let motion = CarouselMotion(position: 10, count: 100, side: 424)
    motion.navigate(11, now: 0)
    motion.tick(at: 0.175)
    try check(abs(motion.position - 10.875) < 1e-9 && motion.phase == .snapping)
    motion.tick(at: 0.35)
    try check(motion.position == 11 && motion.phase == .idle)
    motion.navigate(10, now: 1); motion.tick(at: 1.175)
    try check(abs(motion.position - 10.125) < 1e-9)
    motion.tick(at: 1.35); motion.close()
    try check(motion.position == 10 && !motion.needsTick)
}

private struct MotionOracle: Decodable {
    let commit: String
    let cases: [Case]
    struct Case: Decodable { let name: String; let actions: [Action] }
    struct Action: Decodable {
        let type: String, at: Double, snapshot: CarouselMotion.Snapshot
        let input: CarouselMotion.Input?
        let hit: Bool?
        let args: [Argument]?
        let commits: [Double]
    }
    enum Argument: Decodable {
        case number(Double), flag(Bool)
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let flag = try? value.decode(Bool.self) { self = .flag(flag) }
            else { self = .number(try value.decode(Double.self)) }
        }
        var number: Double { if case .number(let number) = self { return number }; return 0 }
        var flag: Bool { if case .flag(let flag) = self { return flag }; return false }
    }
}

@MainActor
func pinnedCarouselControllerReplay() throws {
    let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/carousel-motion-mainline.json")
    let oracle = try JSONDecoder().decode(MotionOracle.self, from: Data(contentsOf: path))
    try check(oracle.commit == "a0ebccce1a5e5cc2ad6ecb40d1628975e4a6377d" && oracle.cases.count == 20)
    for row in oracle.cases {
        let controller = CarouselMotion(position: 10.2, count: 100, side: 400)
        var commits: [Double] = []
        // These historical events retain the 240ms quintic snapshots. Check
        // exact input ownership until interpolation starts, then replay their
        // bounds/lifecycle contracts; the new 350ms cubic is checked above.
        var referenceTimingChanged = false
        var count = 100
        controller.paint = { state, settled in if settled { commits.append(state.position) } }
        for (index, action) in row.actions.enumerated() {
            let args = action.args ?? []
            if action.type == "navigate" || (action.type == "tick" && (controller.phase == .snapping || action.snapshot.phase == .snapping)) { referenceTimingChanged = true }
            if action.type == "configure" { count = Int(args[0].number) }
            switch action.type {
            case "native": controller.native(action.input!, hit: action.hit!, now: action.at)
            case "tick": controller.tick(at: action.at)
            case "expire": controller.expire(at: action.at)
            case "configure": controller.configure(count: Int(args[0].number), side: args[1].number, reduced: args[2].flag)
            case "navigate": controller.navigate(args[0].number, now: action.at, animated: args.count < 2 || args[1].flag)
            case "beginDrag": controller.beginDrag()
            case "drag": controller.drag(args[0].number)
            case "endDrag": controller.endDrag()
            case "close": controller.close()
            case "blur": controller.blur()
            default: throw CheckFailure.failed("Unexpected oracle action \(action.type)")
            }
            let actual = controller.snapshot, expected = action.snapshot
            try check(actual.position.isFinite && actual.position >= 0 && actual.position <= Double(max(0, count - 1)))
            if referenceTimingChanged { continue }
            guard abs(actual.position - expected.position) < 0.0000001,
                  actual.phase == expected.phase, actual.gesture == expected.gesture, actual.snaps == expected.snaps,
                  actual.target == expected.target, commits == action.commits else {
                throw CheckFailure.failed("\(row.name) action \(index) \(action.type) at \(action.at): \(actual) expected \(expected); commits \(commits) expected \(action.commits)")
            }
        }
        controller.close(); try check(!controller.needsTick)
    }
}

@MainActor
func carouselNavigationIgnoresArtworkReadiness() throws {
    let controller = CarouselMotion(position: 4, count: 100_000, side: 400)
    controller.wheel(dx: 16800, dy: 0, now: 1); controller.tick(at: 1)
    try check(controller.position == 104 && controller.phase == .wheel)
    controller.wheel(dx: -168, dy: 0, now: 1.01); controller.tick(at: 1.01)
    try check(controller.position == 103)
    controller.beginDrag(); controller.scrub(to: 80_000.4); controller.scrub(to: 80_024.2)
    controller.tick(at: 2)
    try check(abs(controller.position - 80_024.2) < 0.000001)
    // Old gesture/momentum cannot resume after absolute scrubbing takes over.
    try check(!controller.native(.init(gesture: 0, sequence: 1, timestamp: 2, trackpad: true, finger: .none, momentum: .update, dx: 1000, dy: 0), hit: true, now: 2))
    controller.endDrag(); controller.tick(at: 2); controller.tick(at: 3)
    try check(controller.position == 80_024 && controller.phase == .idle)
    controller.navigate(99_999, now: 4, animated: false); controller.tick(at: 4)
    try check(controller.position == 99_999)
    controller.wheel(dx: 168, dy: 0, now: 5); controller.tick(at: 5)
    controller.wheel(dx: -168, dy: 0, now: 5.01); controller.tick(at: 5.01)
    try check(controller.position == 99_998)
    controller.close()
}
