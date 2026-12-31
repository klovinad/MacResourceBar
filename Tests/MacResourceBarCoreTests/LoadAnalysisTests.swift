import XCTest
@testable import MacResourceBarCore

final class LoadAnalysisTests: XCTestCase {
    private func time(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }
    private func sample(_ t: Double, cpu: Double? = 0, swap: UInt64? = nil,
                        pressure: SystemMetricsSample.MemoryPressure = .normal,
                        disk: Double? = nil) -> SystemMetricsSample {
        .init(wallTime: time(10_000 + t), timestamp: time(t), cpuUsagePercent: cpu,
              memoryUsagePercent: 91, compressedMemoryBytes: nil, swapUsedBytes: swap,
              memoryPressure: pressure, diskActivityMBPerSecond: disk,
              cpuTemperatureCelsius: nil, temperatureWasPolled: false, cpuIsWarmingUp: false,
              diskIsWarmingUp: false, externalActivities: nil)
    }

    func testPressureSwapAndSustainedCPUHaveSeparateRecoveryRules() {
        let analysis = LoadAnalysis()
        analysis.recordSystem(sample(0, cpu: 88, swap: 0))
        analysis.recordSystem(sample(5, cpu: 89, swap: 10))
        XCTAssertTrue(analysis.events.isEmpty)
        analysis.recordSystem(sample(10, cpu: 90, swap: 1 << 30, pressure: .warning))
        analysis.recordSystem(sample(15, cpu: 91, swap: 1 << 30, pressure: .warning))
        XCTAssertEqual(analysis.events.count, 3)
        analysis.recordSystem(sample(20, cpu: 66))
        XCTAssertEqual(analysis.events.count, 5)
        let recovered = analysis.events.filter { $0.wallTime == time(10_020) }
        XCTAssertEqual(recovered.count, 2)
        XCTAssertTrue(recovered.contains { if case .recoveredCPU = $0.kind { return true }; return false })
        XCTAssertTrue(recovered.contains { if case .pressure(.normal) = $0.kind { return true }; return false })
        analysis.recordSystem(sample(922, cpu: 94))
        XCTAssertTrue(analysis.events.isEmpty)
    }

    func testWarmupAndGapsDoNotCountAsIdleOrSustainedLoad() {
        let analysis = LoadAnalysis()
        analysis.recordSystem(sample(0, cpu: 99, swap: 0))
        analysis.recordSystem(sample(5, cpu: nil, swap: nil))
        analysis.recordSystem(sample(10, cpu: 99, swap: 1 << 30))
        analysis.recordSystem(sample(31, cpu: 99, swap: 2 << 30))
        analysis.recordSystem(sample(30, cpu: 0, disk: 500))
        XCTAssertTrue(analysis.events.isEmpty)
        for t in 32...191 {
            analysis.recordSystem(sample(Double(t), disk: t.isMultiple(of: 2) ? 300 : 0))
        }
        XCTAssertEqual(analysis.events.count, 60)
        XCTAssertEqual(analysis.events.first?.time, time(190))
        XCTAssertEqual(analysis.events.last?.time, time(72))
    }

    func testJumpBelowTopThreeIsRecordedImmediatelyAndDeduplicated() {
        let analysis = LoadAnalysis()
        for t in stride(from: 0, through: 60, by: 5) {
            let when = time(Double(t))
            let rows = [24, 12, 8, t < 10 ? 1 : 6].enumerated().map { i, gb in
                LoadReading(id: "\(i)", name: "App \(i)", cpu: 20, memory: UInt64(gb) << 30, disk: 0, network: nil)
            }
            analysis.recordApps(rows, at: when, wall: when, networkOnly: false)
        }
        XCTAssertEqual(analysis.events.count, 1)
        guard case .increase(let jump) = analysis.events.first?.kind else { return XCTFail("Missing burst") }
        XCTAssertEqual(jump.name, "App 3")
        XCTAssertEqual(jump.delta, 5 * 1_073_741_824)
        XCTAssertEqual(jump.elapsed, 5)
        XCTAssertEqual(analysis.gains(over: 60, metric: .memory, now: time(60)).first?.elapsed, 60)
        analysis.pauseApps()
        XCTAssertTrue(analysis.gains(over: 60, metric: .memory, now: time(60)).isEmpty)
        XCTAssertEqual(analysis.events.count, 1)
    }

    func testNetworkPauseAndLateCallbacksDoNotCorruptLocalComparisons() {
        let analysis = LoadAnalysis()
        for t in stride(from: 0, through: 60, by: 10) {
            let when = time(Double(t))
            let row = LoadReading(id: "A", name: "Editor", cpu: Double(t), memory: nil, disk: nil, network: Double(t))
            for network in [true, false] {
                analysis.recordApps([row], at: when, wall: when, networkOnly: network)
            }
        }
        XCTAssertEqual(analysis.gains(over: 60, metric: .network, now: time(60)).first?.delta, 60)
        analysis.pauseNetwork()
        analysis.recordApps([], at: time(50), wall: time(50), networkOnly: false)
        XCTAssertTrue(analysis.gains(over: 60, metric: .network, now: time(60)).isEmpty)
        XCTAssertEqual(analysis.gains(over: 60, metric: .cpu, now: time(60)).first?.delta, 60)
        XCTAssertTrue(analysis.gains(over: 60, metric: .cpu, now: time(80)).isEmpty)
    }
}
