import Darwin
import XCTest
@testable import MacResourceBarCore

final class ResourceHistoryTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_700_000_000)
    private func time(_ second: Int) -> Date { origin.addingTimeInterval(Double(second)) }

    @MainActor
    func testIndependentCounterStatesAndClosedPanelPeakAfterFiveMinutes() throws {
        let suite = "MacResourceBar.history.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = MenuBarViewModel(preferences: .init(defaults: defaults), startMonitoring: false)
        // Use the same system-sample entry point as the live callback. Disk
        // loses access at the CPU spike, primes again, then reads true zero.
        for second in 0...970 {
            model.recordHistory(SystemMetricsSample(timestamp: time(second),
                cpuUsagePercent: second == 667 ? 93.75 : 5, memoryUsagePercent: 41,
                compressedMemoryBytes: nil, swapUsedBytes: nil, memoryPressure: .normal,
                diskActivityMBPerSecond: (667...668).contains(second) ? nil : 0,
                cpuTemperatureCelsius: nil, temperatureWasPolled: second.isMultiple(of: 5),
                cpuIsWarmingUp: false, diskIsWarmingUp: second == 668, externalActivities: nil))
        }
        let history = model.history
        let points = try XCTUnwrap(history.series[.cpu])
        XCTAssertEqual(points.first?.time, time(70))
        XCTAssertEqual(points.last?.time, time(970))
        let plot = HistoryPlot(points: points, end: time(970))
        for width in [87.0, 171.0, 541.0] {
            let clicked = try XCTUnwrap(plot.pick(x: plot.fraction(time(667)) * width, width: width))
            XCTAssertEqual(clicked.time, time(667))
            XCTAssertEqual(clicked.reading, .measured(93.75))
        }
        XCTAssertFalse(history.wasOpen(at: time(667)))
        XCTAssertEqual(history.reading(for: .disk, at: time(667)), .unavailable)
        XCTAssertEqual(history.reading(for: .disk, at: time(668)), .warmingUp)
        XCTAssertEqual(history.reading(for: .disk, at: time(669)), .measured(0))
        XCTAssertEqual(history.reading(for: .memory, at: time(667)), .measured(41))
    }

    func testMixedCadencesAndSleepLeaveGapsOnTimeAxis() {
        var history = ResourceHistory()
        for second in [0, 1, 2, 12, 22, 660] {
            history.record(.network, .measured(Double(second)), at: time(second), cadence: second < 12 ? 1 : 10)
        }
        let plot = HistoryPlot(points: history.series[.network] ?? [], end: time(900))
        XCTAssertNil(plot.pick(x: 200, width: 900))
        XCTAssertEqual(plot.pick(x: 22, width: 900)?.reading, .measured(22))
        XCTAssertEqual(history.reading(for: .network, at: time(400)), .unavailable)
    }

    func testHistoryUsesTheRecordedCadenceAndNeverFillsMissingSamplesWithZero() {
        var history = ResourceHistory()
        history.record(.disk, .measured(0), at: time(0), cadence: 10)
        history.record(.disk, .warmingUp, at: time(20), cadence: 1)
        history.record(.disk, .unavailable, at: time(25), cadence: 1)
        history.record(.disk, .measured(40), at: time(26), cadence: 1)

        XCTAssertEqual(history.reading(for: .disk, at: time(15)), .measured(0))
        XCTAssertEqual(history.reading(for: .disk, at: time(16)), .unavailable)
        XCTAssertEqual(history.reading(for: .disk, at: time(21)), .warmingUp)
        XCTAssertEqual(history.reading(for: .disk, at: time(22)), .unavailable)
        XCTAssertEqual(history.reading(for: .disk, at: time(25)), .unavailable)
        XCTAssertEqual(history.reading(for: .disk, at: time(26)), .measured(40))
    }

    func testAttributionRequiresMatchingSessionAndSourceInterval() {
        var history = ResourceHistory()
        history.setAppsOpen(true, at: time(100))
        let cpu = HistoryLeader(name: "Encoder", value: 160)
        let network = HistoryLeader(name: "Transfer", value: 1234)
        history.recordApps(.init(interval: DateInterval(start: time(100), end: time(101)), leaders: [.cpu: cpu]), metrics: [.cpu])
        history.recordApps(.init(interval: DateInterval(start: time(100), end: time(105)), leaders: [.network: network]), metrics: [.network])
        history.setAppsOpen(false, at: time(106))
        history.setAppsOpen(true, at: time(120))
        history.recordApps(.init(interval: DateInterval(start: time(105), end: time(121)), leaders: [.cpu: cpu]), metrics: [.cpu])
        XCTAssertEqual(history.attribution(for: .cpu, at: time(101))?.leaders[.cpu], cpu)
        XCTAssertEqual(history.attribution(for: .network, at: time(104))?.leaders[.network], network)
        XCTAssertNil(history.attribution(for: .cpu, at: time(104)))
        XCTAssertFalse(history.wasOpen(at: time(113)))
        XCTAssertNil(history.attribution(for: .cpu, at: time(120)))
    }

    func testMemoryPulseBetweenOneSecondReadingsIsInvisible() throws {
        let monitor = MemoryProcessMonitor()
        let pid = getpid()
        func bytes() throws -> UInt64 { try XCTUnwrap(monitor.sample(activePids: [pid])[pid]) }
        let start = Date()
        let before = try bytes()
        let size = 16 * 1024 * 1024
        let buffer = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)
        guard let buffer, buffer != MAP_FAILED else { return XCTFail("mmap failed") }
        memset(buffer, 0x5a, size)
        let during = try bytes()
        Thread.sleep(forTimeInterval: 0.10)
        XCTAssertEqual(munmap(buffer, size), 0)
        let pulse = Date().timeIntervalSince(start)
        Thread.sleep(until: start.addingTimeInterval(1))
        let after = try bytes()
        XCTAssertGreaterThan(during, max(before, after) + UInt64(size / 2))
        print("Memory pulse: \(size) bytes, \(String(format: "%.3f", pulse)) s; endpoint readings \(before), \(after); inside \(during) bytes")
    }
}
