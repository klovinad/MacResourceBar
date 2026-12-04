import XCTest
@testable import MacResourceBarCore

// The oracle keeps the full event log. At query time it replays visibility
// transitions and selects measurements by their original coordinates.
private enum Event: CustomStringConvertible {
    case open, close, advance(Int), wallJump(Int)
    case point(Int, Int, Int, Bool)
    case app(Int, Int, Int, Bool, Bool)

    var description: String {
        switch self {
        case .open: return "open"
        case .close: return "close"
        case .advance(let n): return "+\(n)"
        case .wallJump(let n): return "clock(\(n))"
        case let .point(lag, cadence, value, net): return "point(\(lag),\(cadence),\(value),\(net))"
        case let .app(lag, length, value, net, old): return "app(\(lag),\(length),\(value),\(net),\(old))"
        }
    }
}

private struct Generator {
    var state: UInt64

    mutating func number(_ limit: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int(state >> 32) % limit
    }

    mutating func event() -> Event {
        switch number(12) {
        case 0: return .open
        case 1: return .close
        case 2...5: return .advance([0, 1, 1, 2, 10, 899, 900, 901, 3600][number(9)])
        case 6: return .wallJump(number(2) == 0 ? -3600 : 7200)
        case 7...8: return .point(number(4), number(2) == 0 ? 1 : 10, number(6), number(2) == 0)
        default: return .app(number(3), number(6), number(8), number(2) == 0, number(5) == 0)
        }
    }
}

private struct Replay {
    typealias Metric = ResourceHistory.Metric
    private var history = ResourceHistory()
    private var now = 0
    private var wallOffset = 0
    private var transitions: [(time: Int, session: Int?)] = []
    private var tokens: [UUID] = []
    private var points: [Metric: [Int: HistoryPoint]] = [:]
    private var samples: [(session: Int, metric: Metric, start: Int, end: Int, value: Int)] = []

    private func date(_ second: Int) -> Date { Date(timeIntervalSince1970: Double(second)) }

    mutating func apply(_ event: Event, step: Int) -> String? {
        switch event {
        case .open:
            history.setAppsOpen(true, at: date(now))
            if transitions.last?.session == nil {
                guard let token = history.activeSessionID else { return "missing open token" }
                transitions.append((now, tokens.count))
                tokens.append(token)
            }
        case .close:
            history.setAppsOpen(false, at: date(now))
            if transitions.last?.session != nil { transitions.append((now, nil)) }
        case .advance(let seconds):
            now += seconds
            history.record(.memory, .measured(1), at: date(now), cadence: 1)
        case .wallJump(let seconds):
            wallOffset += seconds
        case let .point(lag, cadence, value, network):
            let metric: Metric = network ? .network : .cpu
            let time = now - lag
            let reading: HistoryReading = value == 4 ? .warmingUp : value == 5 ? .unavailable : .measured(Double(value))
            let wall = date(time + wallOffset)
            history.record(metric, reading, at: date(time), cadence: Double(cadence), wallTime: wall)
            points[metric, default: [:]][time] = HistoryPoint(time: date(time), cadence: Double(cadence),
                                                             reading: reading, wallTime: wall)
        case let .app(lag, length, value, network, old):
            let metric: Metric = network ? .network : .cpu
            let end = now - lag
            let start = end - length
            let owner = tokens.count - (old ? 2 : 1)
            let token = tokens.indices.contains(owner) ? tokens[owner] : nil
            let interval = DateInterval(start: date(start), end: date(end))
            let leader = HistoryLeader(name: "App", value: Double(value))
            if let token {
                history.recordApps(.init(interval: interval, leaders: [metric: leader]), metrics: [metric], sessionID: token)
                samples.append((owner, metric, start, end, value))
            }
        }

        let expectedStart = transitions.last.flatMap { $0.session == nil ? nil : date($0.time) }
        guard history.openedAt == expectedStart else { return "opening" }
        let boundary = now - 900
        for metric in [Metric.cpu, .network] {
            let retained = (points[metric] ?? [:]).filter { $0.key >= boundary }
            let expected = retained.sorted { $0.key < $1.key }.map(\.value)
            guard (history.series[metric] ?? []) == expected else { return "ordered series" }
            for query in [now, now - step % 7, boundary, boundary - 1] {
                let time = date(query)
                let point = expected.last { $0.time <= time }
                let reading = point.flatMap { time.timeIntervalSince($0.time) <= 1.5 * $0.cadence ? $0.reading : nil }
                guard history.reading(for: metric, at: time) == (reading ?? .unavailable) else { return "freshness" }
                let owner = query < boundary ? nil : transitions.last { $0.time <= query }?.session
                guard history.wasOpen(at: time) == (owner != nil) else { return "visibility" }
                let actual = history.attribution(for: metric, at: time)
                var best: (start: Int, end: Int, value: Int)?
                for sample in samples where sample.session == owner && sample.metric == metric
                    && sample.start <= query && query <= sample.end {
                    guard transitions.last(where: { $0.time <= sample.start })?.session == owner else { continue }
                    if let close = transitions.first(where: { $0.time > sample.start && $0.session == nil }),
                       sample.end > close.time { continue }
                    if let best, (sample.start, sample.end) < (best.start, best.end) { continue }
                    best = (sample.start, sample.end, sample.value)
                }
                guard actual?.leaders[metric]?.value == best.map({ Double($0.value) }),
                      actual?.interval.start == best.map({ date($0.start) }),
                      actual?.interval.end == best.map({ date($0.end) }) else { return "attribution" }
            }
        }
        return nil
    }
}

final class HistoryModelTests: XCTestCase {
    private func failure(_ events: [Event]) -> String? {
        var replay = Replay()
        for (step, event) in events.enumerated() {
            if let reason = replay.apply(event, step: step) { return reason }
        }
        return nil
    }

    private func check(_ events: [Event], seed: Int) throws {
        guard let reason = failure(events) else { return }
        var minimal = events
        var index = 0
        while index < minimal.count {
            var shorter = minimal
            shorter.remove(at: index)
            if failure(shorter) == reason {
                minimal = shorter
                index = 0
            } else {
                index += 1
            }
        }
        throw NSError(domain: "HistoryModel", code: seed, userInfo: [
            NSLocalizedDescriptionKey: "\(reason), seed \(seed), deletion-minimal trace \(minimal)"
        ])
    }

    func testSeededReplay() throws {
        let count = ProcessInfo.processInfo.environment["HISTORY_FULL"] == "1" ? 10_000 : 100
        for seed in 1...count {
            var generator = Generator(state: UInt64(seed))
            try check((0..<100).map { _ in generator.event() }, seed: seed)
        }
        print("Compared \(count) seeds, \(count * 100) events")
    }

    func testExhaustiveShortTraces() throws {
        let alphabet: [Event] = [.open, .close, .advance(1), .point(0, 1, 0, false), .app(0, 1, 1, false, false)]
        var count = 0
        func visit(_ prefix: [Event]) throws {
            count += 1
            try check(prefix, seed: 0)
            if prefix.count < 6 {
                for event in alphabet { try visit(prefix + [event]) }
            }
        }
        try visit([])
        XCTAssertEqual(count, 19_531)
    }

    func testHundredThousandSessions() {
        var history = ResourceHistory()
        let origin = Date(timeIntervalSince1970: 0)
        for index in 0..<100_000 {
            let start = origin.addingTimeInterval(Double(index))
            let end = start.addingTimeInterval(1)
            history.setAppsOpen(true, at: start)
            XCTAssertNil(history.attribution(for: .cpu, at: start))
            let leader = HistoryLeader(name: "App", value: Double(index))
            history.recordApps(.init(interval: DateInterval(start: start, end: end), leaders: [.cpu: leader]), metrics: [.cpu])
            history.setAppsOpen(false, at: end)
            XCTAssertEqual(history.attribution(for: .cpu, at: start)?.leaders[.cpu], leader)
            XCTAssertFalse(history.wasOpen(at: end.addingTimeInterval(-901)))
        }
    }
}
