import XCTest
@testable import MacResourceBarCore

final class HistoryInvariantTests: XCTestCase {
    private func time(_ seconds: Int) -> Date { Date(timeIntervalSince1970: Double(seconds)) }

    func testDelayedPointAndCorrectionKeepChronologicalOrder() {
        var history = ResourceHistory()
        history.record(.cpu, .measured(3), at: time(3), cadence: 1)
        history.record(.cpu, .warmingUp, at: time(1), cadence: 1)
        history.record(.cpu, .measured(0), at: time(1), cadence: 1)
        XCTAssertEqual(history.series[.cpu]?.map(\.time), [time(1), time(3)])
        XCTAssertEqual(history.reading(for: .cpu, at: time(1)), .measured(0))
    }

    func testInactiveSourcesAndSessionsExpireAtCommonWindow() {
        var history = ResourceHistory()
        history.setAppsOpen(true, at: time(0))
        history.record(.disk, .measured(1), at: time(0), cadence: 10)
        history.setAppsOpen(false, at: time(1))
        history.record(.cpu, .measured(0), at: time(900), cadence: 1)
        XCTAssertTrue(history.wasOpen(at: time(0)))
        XCTAssertEqual(history.reading(for: .disk, at: time(0)), .measured(1))
        history.record(.cpu, .measured(0), at: time(901), cadence: 1)
        XCTAssertFalse(history.wasOpen(at: time(0)))
        XCTAssertTrue(history.series[.disk]?.isEmpty ?? true)
        XCTAssertEqual(history.reading(for: .disk, at: time(1)), .unavailable)
    }

    func testInvalidReadingsCannotBecomePeaksOrZero() {
        var history = ResourceHistory()
        for value in [Double.nan, .infinity, -1] {
            history.record(.disk, .measured(value), at: time(1), cadence: 1)
            XCTAssertEqual(history.reading(for: .disk, at: time(1)), .unavailable)
        }
    }

    func testLaterIntervalWinsRegardlessOfArrivalOrder() {
        var history = ResourceHistory()
        history.setAppsOpen(true, at: time(0))
        for start in [5, 0] {
            let sample = AppMeasurement(interval: DateInterval(start: time(start), end: time(10)),
                                        leaders: [.cpu: .init(name: "App", value: Double(start))])
            history.recordApps(sample, metrics: [.cpu])
        }
        XCTAssertEqual(history.attribution(for: .cpu, at: time(6))?.leaders[.cpu]?.value, 5)
        XCTAssertEqual(history.attribution(for: .cpu, at: time(4))?.leaders[.cpu]?.value, 0)
    }

    func testMeasuredIdleNetworkSurvivesRateConversion() {
        let identity = ProcessIdentity(pid: 42, startTimeMicroseconds: 1, executablePath: nil)
        let row = NetworkProcessMonitor.CumulativeProcessCounters(
            processToken: "App.42", bytesIn: 45, bytesOut: 77, identity: identity)
        let rates = NetworkProcessMonitor.rateSamples(
            previous: .init(timestamp: 1, countersByPID: [42: row]),
            current: .init(timestamp: 2, countersByPID: [42: row]))
        XCTAssertEqual(rates.first?.downloadBytesPerSecond, 0)
        XCTAssertEqual(rates.first?.uploadBytesPerSecond, 0)
    }

    func testDelayedDeliveryReturnsToItsOriginalSessionOnly() throws {
        var history = ResourceHistory()
        history.setAppsOpen(true, at: time(1))
        let first = try XCTUnwrap(history.activeSessionID)
        history.setAppsOpen(false, at: time(4))
        history.setAppsOpen(true, at: time(4))
        let leader = HistoryLeader(name: "Old", value: 45)
        func deliver(_ start: Int, _ end: Int) {
            let interval = DateInterval(start: time(start), end: time(end))
            history.recordApps(.init(interval: interval, leaders: [.cpu: leader]), metrics: [.cpu], sessionID: first)
        }
        deliver(1, 4)
        XCTAssertEqual(history.attribution(for: .cpu, at: time(2))?.leaders[.cpu], leader)
        deliver(4, 5)
        deliver(3, 6)
        XCTAssertNil(history.attribution(for: .cpu, at: time(4)))
        XCTAssertEqual(history.attribution(for: .cpu, at: time(3))?.interval.end, time(4))
    }

    func testCorrectionsReplaceAnIntervalAndDoNotEraseOverlappingHistory() {
        var history = ResourceHistory()
        history.setAppsOpen(true, at: time(0))
        func record(_ start: Int, _ end: Int, _ value: Double) {
            let interval = DateInterval(start: time(start), end: time(end))
            history.recordApps(.init(interval: interval, leaders: [.cpu: .init(name: "A", value: value)]), metrics: [.cpu])
        }
        record(0, 10, 1)
        record(2, 3, 2)
        record(2, 4, 3)
        record(2, 4, 4)
        XCTAssertEqual(history.attribution(for: .cpu, at: time(3))?.leaders[.cpu]?.value, 4)
        XCTAssertEqual(history.attribution(for: .cpu, at: time(5))?.leaders[.cpu]?.value, 1)
        history.record(.memory, .measured(1), at: time(905), cadence: 1)
        XCTAssertFalse(history.wasOpen(at: time(4)))
        XCTAssertEqual(history.attribution(for: .cpu, at: time(5))?.leaders[.cpu]?.value, 1)
        record(1, 4, 99)
        XCTAssertNil(history.attribution(for: .cpu, at: time(4)))
    }

    func testClockRollbackAndSleepPreserveWallLabelsAndElapsedGaps() {
        var history = ResourceHistory()
        history.record(.disk, .measured(5), at: time(0), cadence: 1, wallTime: time(3600))
        history.record(.disk, .measured(0), at: time(1), cadence: 1, wallTime: time(1))
        XCTAssertEqual(history.series[.disk]?.map(\.wallTime), [time(3600), time(1)])
        history.record(.disk, .warmingUp, at: time(3601), cadence: 10, wallTime: time(7201))
        XCTAssertEqual(history.series[.disk]?.count, 1)
        XCTAssertEqual(history.reading(for: .disk, at: time(3601)), .warmingUp)
        history.record(.disk, .measured(2), at: time(1), cadence: 1)
        XCTAssertEqual(history.series[.disk]?.count, 1)
    }

    func testPIDMustStillMatchAtPublication() {
        let identity = ProcessIdentity(pid: 42, startTimeMicroseconds: 2, executablePath: "/app")
        XCTAssertTrue(identity.matchesSample(start: 2))
        XCTAssertFalse(identity.matchesSample(start: 1))
        XCTAssertFalse(identity.matchesSample(start: nil))
    }

    func testEmptyInterfaceSetCannotReportMeasuredZero() {
        let before = NetworkTotalsMonitor.Counters(uptime: 1, interfaces: [:])
        let after = NetworkTotalsMonitor.Counters(uptime: 2, interfaces: [:])
        XCTAssertNil(NetworkTotalsMonitor.rates(previous: before, current: after, maximumAge: 15))
    }

    func testPlotIncludesLeftEdgeAndIgnoresExpiredAndFuturePeaks() {
        let points = [-1, 0, 900, 901].map { second in
            HistoryPoint(time: time(second), cadence: 1, reading: .measured(second == 0 ? 10 : second == 900 ? 1 : 99))
        }
        let plot = HistoryPlot(points: points, end: time(900))
        XCTAssertEqual(plot.pick(x: 0, width: 900)?.time, time(0))
        XCTAssertEqual(plot.pick(x: 900, width: 900)?.time, time(900))
        XCTAssertEqual(plot.peak?.time, time(0))
        XCTAssertNil(plot.pick(x: 400, width: 900))
    }

    func testClosedEndpointAndPreOpeningIntervalsAreExcluded() {
        var history = ResourceHistory()
        history.setAppsOpen(true, at: time(1))
        history.recordApps(.init(interval: DateInterval(start: time(0), end: time(2)), leaders: [:]), metrics: [.cpu])
        XCTAssertNil(history.attribution(for: .cpu, at: time(1)))
        history.setAppsOpen(false, at: time(2))
        XCTAssertFalse(history.wasOpen(at: time(2)))
    }

    func testMissingLeaderIsNotAZeroAndIntervalEndsAreInclusive() {
        var history = ResourceHistory()
        history.setAppsOpen(true, at: time(0))
        history.recordApps(.init(interval: DateInterval(start: time(1), end: time(3)), leaders: [:]), metrics: [.cpu])
        XCTAssertNotNil(history.attribution(for: .cpu, at: time(1)))
        XCTAssertNotNil(history.attribution(for: .cpu, at: time(3)))
        XCTAssertNil(history.attribution(for: .network, at: time(3)))
        XCTAssertNil(history.attribution(for: .cpu, at: time(4)))
    }

    func testSlidingWindowKeepsExactBoundaryWhenEvictingItsPredecessor() {
        var history = ResourceHistory()
        for second in [0, 1, 901] {
            history.record(.cpu, .measured(1), at: time(second), cadence: 1)
        }
        XCTAssertEqual(history.series[.cpu]?.map(\.time), [time(1), time(901)])
    }

    func testDiskRatesRequireSameDeviceTwoValidCountersAndFreshTime() {
        typealias Disk = SystemMetricsMonitor.DiskCounters
        let first = Disk(registryID: 1, readBytes: 50, writeBytes: 90, timestamp: 10)
        for invalid in [
            Disk(registryID: 2, readBytes: 60, writeBytes: 100, timestamp: 11),
            Disk(registryID: 1, readBytes: 60, writeBytes: 80, timestamp: 11),
            Disk(registryID: 1, readBytes: 60, writeBytes: 100, timestamp: 30)
        ] {
            XCTAssertNil(invalid.rates(since: first, maximumAge: 15))
        }
        let next = Disk(registryID: 1, readBytes: 50, writeBytes: 100, timestamp: 12)
        XCTAssertEqual(next.rates(since: first, maximumAge: 15)?.read, 0)
        XCTAssertEqual(next.rates(since: first, maximumAge: 15)?.write, 5)
    }

    func testRepeatedProcessRowsCannotDoubleCountOrCrossIdentities() {
        let identity = ProcessIdentity(pid: 42, startTimeMicroseconds: 1, executablePath: nil)
        let row = NetworkProcessMonitor.CumulativeProcessCounters(
            processToken: "App.42", bytesIn: 45, bytesOut: 77, identity: identity)
        let duplicate = row.repeated(token: "App.42", incoming: 45, outgoing: 77)
        XCTAssertEqual(duplicate.bytesIn, 45)
        XCTAssertEqual(duplicate.identity, identity)
        XCTAssertNil(row.repeated(token: "Other.42", incoming: 45, outgoing: 77).identity)
        XCTAssertNil(row.repeated(token: "App.42", incoming: 46, outgoing: 77).identity)
    }
}
