import Darwin
import XCTest
@testable import MacResourceBarCore

final class ResourceHistoryTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_700_000_000)
    private func time(_ second: Int) -> Date { origin.addingTimeInterval(Double(second)) }

    @MainActor
    func testIdenticalTrayDigitsKeepDistinctFullPrecisionSamplesWhileClosed() throws {
        let suite = "MacResourceBar.precision.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MenuBarPreferences(defaults: defaults)
        preferences.trayMetricRawValues = ["cpu"]
        let model = MenuBarViewModel(preferences: preferences, startMonitoring: false)
        model.setMenuBarLabelStyle(.twoLinesIcons)
        let values = [21.125, 21.375, 21.125]
        var titles: [String] = []
        for (index, value) in values.enumerated() {
            model.receive(SystemMetricsSample(wallTime: time(3600 + index), cadence: 1, timestamp: time(index),
                cpuUsagePercent: value, memoryUsagePercent: 45, compressedMemoryBytes: nil, swapUsedBytes: nil,
                memoryPressure: .normal, diskActivityMBPerSecond: 0, cpuTemperatureCelsius: nil,
                temperatureWasPolled: false, cpuIsWarmingUp: false, diskIsWarmingUp: false, externalActivities: nil))
            titles.append(model.menuBarTitle)
        }
        XCTAssertEqual(Set(titles).count, 1)
        XCTAssertTrue(titles[0].contains("21%"))
        let points = try XCTUnwrap(model.history.series[.cpu])
        XCTAssertEqual(points.map(\.reading), values.map(HistoryReading.measured))
        XCTAssertEqual(points.map(\.wallTime), (3600...3602).map(time))
        XCTAssertEqual(HistoryPlot(points: points, end: time(2)).peak?.time, time(1))
        XCTAssertFalse(model.history.wasOpen(at: time(1)))
    }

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

    private func cpuMeasurement(from start: Int, to end: Int, value: Double) -> AppMeasurement {
        AppMeasurement(
            interval: DateInterval(start: time(start), end: time(end)),
            leaders: [.cpu: HistoryLeader(name: "Encoder", value: value)]
        )
    }

    func testRepeatedOpenPreservesStartAndInFlightMeasurement() {
        var history = ResourceHistory()
        history.setAppsOpen(true, at: time(0))
        history.setAppsOpen(true, at: time(2))
        history.recordApps(cpuMeasurement(from: 1, to: 3, value: 120), metrics: [.cpu])

        XCTAssertEqual(history.openedAt, time(0))
        XCTAssertTrue(history.wasOpen(at: time(1)))
        XCTAssertEqual(history.attribution(for: .cpu, at: time(1))?.leaders[.cpu]?.value, 120)
    }

    func testSharedBoundaryBelongsToReopenedPanelEvenAfterItCloses() {
        var history = ResourceHistory()
        history.setAppsOpen(true, at: time(0))
        history.recordApps(cpuMeasurement(from: 0, to: 5, value: 12), metrics: [.cpu])
        history.setAppsOpen(false, at: time(5))
        history.setAppsOpen(true, at: time(5))

        XCTAssertTrue(history.wasOpen(at: time(5)))
        XCTAssertNil(history.attribution(for: .cpu, at: time(5)))
        history.setAppsOpen(false, at: time(7))
        XCTAssertNil(history.attribution(for: .cpu, at: time(5)))
        XCTAssertEqual(history.attribution(for: .cpu, at: time(4))?.leaders[.cpu]?.value, 12)
    }

    func testInstantaneousSessionCannotSupplyTheNextSessionsReading() {
        var history = ResourceHistory()
        history.setAppsOpen(true, at: time(3))
        history.recordApps(cpuMeasurement(from: 3, to: 3, value: 18), metrics: [.cpu])
        history.setAppsOpen(false, at: time(3))
        history.setAppsOpen(true, at: time(3))

        XCTAssertNil(history.attribution(for: .cpu, at: time(3)))
        history.recordApps(cpuMeasurement(from: 3, to: 4, value: 0), metrics: [.cpu])
        XCTAssertEqual(history.attribution(for: .cpu, at: time(3))?.leaders[.cpu]?.value, 0)
    }

    func testHundredReopensIsolateBoundariesAndRetainEarlierReadings() {
        var history = ResourceHistory()
        history.setAppsOpen(true, at: time(0))
        for index in 0..<100 {
            let start = 2 * index
            let boundary = time(start + 2)
            history.recordApps(cpuMeasurement(from: start, to: start + 2, value: Double(index)), metrics: [.cpu])
            history.setAppsOpen(false, at: boundary)
            history.setAppsOpen(true, at: boundary)
            XCTAssertNil(history.attribution(for: .cpu, at: boundary))
        }
        for index in 0..<100 {
            let reading = history.attribution(for: .cpu, at: time(2 * index + 1))
            XCTAssertEqual(reading?.leaders[.cpu]?.value, Double(index))
        }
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
