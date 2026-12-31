import XCTest
@testable import MacResourceBarCore

final class LoadTrackerTests: XCTestCase {
    private func app(_ id: String = "A", cpu: Double? = nil, memory: UInt64? = nil,
                     disk: Double? = nil, network: Double? = nil) -> LoadReading {
        .init(id: id, name: "App", cpu: cpu, memory: memory, disk: disk, network: network)
    }

    func testCadenceChangeKeepsARealEndpointInsideTolerance() {
        var tracker = LoadTracker()
        for t in [0, 1, 2, 3, 4, 16, 26, 36, 46, 56, 66, 70.5] {
            tracker.record([app(cpu: t)], at: t, networkOnly: false)
        }
        XCTAssertEqual(tracker.gains(over: 60, metric: .cpu, limit: 1).first?.delta, 66.5)
    }

    func testFourthLargestAppCanLeadMemoryGrowth() {
        var tracker = LoadTracker()
        let gib: UInt64 = 1 << 30
        for t in stride(from: 0, through: 60, by: 5) {
            tracker.record([app("A", memory: 12 * gib), app("B", memory: 10 * gib),
                            app("C", memory: 9 * gib), app("D", memory: (t == 0 ? 1 : 6) * gib)],
                           at: Double(t), networkOnly: false)
        }
        XCTAssertEqual(tracker.gains(over: 60, metric: .memory, limit: 1), [
            .init(id: "D", name: "App", metric: .memory, delta: Double(5 * gib), elapsed: 60)
        ])
    }

    func testLongRunningStreamUsesTheRequestedWindowAndExpiresTheOriginalPeak() {
        for step in [1, 5, 10] {
            var tracker = LoadTracker()
            for t in stride(from: 0, through: 1_800, by: step) {
                tracker.record([app(cpu: t == 0 ? 5_000 : Double(t))], at: Double(t), networkOnly: false)
            }
            for seconds in [60, 300, 900] {
                let gain = tracker.gains(over: seconds, metric: .cpu, limit: 1).first
                XCTAssertEqual(gain?.elapsed, Double(seconds))
                XCTAssertEqual(gain?.delta, Double(seconds))
            }
        }
    }

    func testInvalidEndpointsDoNotBorrowNearbyReadingsOrMaskOtherMetrics() {
        for bad: Double? in [nil, -.infinity, -1, .nan, .infinity] {
            var tracker = LoadTracker()
            for t in stride(from: 0, through: 65, by: 5) {
                let row = app(cpu: t == 5 ? bad : Double(t), memory: UInt64(t), disk: t == 65 ? bad : Double(t))
                tracker.record([row], at: Double(t), networkOnly: false)
            }
            XCTAssertTrue(tracker.gains(over: 60, metric: .cpu, limit: 1).isEmpty)
            XCTAssertTrue(tracker.gains(over: 60, metric: .disk, limit: 1).isEmpty)
            XCTAssertEqual(tracker.gains(over: 60, metric: .memory, limit: 1).first?.delta, 60)
        }
    }

    func testJitterUsesRealElapsedAndRejectsShortHistory() {
        var tracker = LoadTracker()
        for t in [0.2, 10.1, 20.3, 30, 40.1, 50.2, 55.1] {
            tracker.record([app(disk: t)], at: t, networkOnly: false)
        }
        XCTAssertTrue(tracker.gains(over: 60, metric: .disk, limit: 1).isEmpty)
        tracker.record([app(disk: 61.7)], at: 61.7, networkOnly: false)
        let gain = tracker.gains(over: 60, metric: .disk, limit: 1).first
        XCTAssertEqual(gain?.elapsed, 61.5)
        XCTAssertEqual(gain?.delta, 61.5)
    }

    func testDisappearanceAndPIDReuseEndOnlyTheirOwnRuns() {
        var tracker = LoadTracker()
        for t in 0...60 {
            var rows = [app(t < 12 ? "42-1" : "42-2", cpu: Double(t)), app("steady", cpu: Double(t))]
            if t != 12 { rows.append(app("absent", cpu: Double(t))) }
            tracker.record(rows, at: Double(t), networkOnly: false)
        }
        XCTAssertEqual(tracker.gains(over: 60, metric: .cpu, limit: 3).map(\.id), ["steady"])
    }

    func testSamplingGapRequiresANewBaseline() {
        for gap in [16.0, 16.1] {
            var tracker = LoadTracker()
            for t in [0, gap, 30, 40, 50, 60] {
                tracker.record([app(cpu: t)], at: t, networkOnly: false)
            }
            XCTAssertEqual(tracker.gains(over: 60, metric: .cpu, limit: 1).first?.delta, gap == 16 ? 60 : nil)
        }
    }

    func testMissingMetricForLongerThanSamplingGapRestartsOnlyThatMetric() {
        var tracker = LoadTracker()
        for t in stride(from: 0.0, through: 60, by: 5) {
            tracker.record([app(cpu: (15...25).contains(t) ? nil : t, disk: t == 15 ? nil : t)],
                           at: t, networkOnly: false)
        }
        XCTAssertTrue(tracker.gains(over: 60, metric: .cpu, limit: 1).isEmpty)
        XCTAssertEqual(tracker.gains(over: 60, metric: .disk, limit: 1).first?.delta, 60)
    }

    func testIndependentClocksRejectLateOrDuplicateSamples() {
        var tracker = LoadTracker()
        for t in stride(from: 0.0, through: 60, by: 10) {
            tracker.record([app(cpu: t, network: 1_000)], at: t + 80, networkOnly: false)
            tracker.record([app(cpu: 1_000, network: t * 2)], at: t, networkOnly: true)
        }
        tracker.record([], at: 140, networkOnly: false)
        tracker.record([], at: 30, networkOnly: true)
        XCTAssertEqual(tracker.gains(over: 60, metric: .network, limit: 1).first?.delta, 120)
        XCTAssertEqual(tracker.gains(over: 60, metric: .cpu, limit: 1).first?.delta, 60)
        tracker.record([], at: 70, networkOnly: true)
        XCTAssertTrue(tracker.gains(over: 60, metric: .network, limit: 1).isEmpty)
        XCTAssertEqual(tracker.gains(over: 60, metric: .cpu, limit: 1).first?.delta, 60)
    }

    func testStableTiesAndLimitExcludeFlatAndFallingUsage() {
        var tracker = LoadTracker()
        for t in stride(from: 0.0, through: 60, by: 10) {
            tracker.record([app("C", cpu: t), app("B", cpu: t), app("A", cpu: 2 * t),
                            app("D", cpu: 3), app("E", cpu: 60 - t)], at: t, networkOnly: false)
        }
        XCTAssertEqual(tracker.gains(over: 60, metric: .cpu, limit: 5).map(\.id), ["A", "B", "C"])
        XCTAssertEqual(tracker.gains(over: 60, metric: .cpu, limit: 2).map(\.id), ["A", "B"])
        XCTAssertTrue(tracker.gains(over: 60, metric: .cpu, limit: 0).isEmpty)
    }
}
