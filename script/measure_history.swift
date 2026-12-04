import Foundation
import Darwin

// Compile with the same optimized core sources on both revisions.
@main
struct MeasureHistory {
    static func percentile(_ values: [UInt64], _ fraction: Double) -> UInt64 {
        values.sorted()[Int(Double(values.count - 1) * fraction)]
    }

    static func cpuSeconds() -> Double {
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF, &usage) == 0)
        return [usage.ru_utime, usage.ru_stime].reduce(0) {
            $0 + Double($1.tv_sec) + Double($1.tv_usec) / 1_000_000
        }
    }

    static func main() throws {
        var history = ResourceHistory()
        let memory = MemoryProcessMonitor()
        let origin = Date(timeIntervalSince1970: 1_700_000_000)
        let metrics: [ResourceHistory.Metric] = [.cpu, .memory, .disk, .network]
        let leader = HistoryLeader(name: "App", value: 42)
        let leaders = Dictionary(uniqueKeysWithValues: metrics.map { ($0, leader) })
        var footprints: [UInt64] = []
        var checksum = 0
        var started = 0.0
        let count = Int(CommandLine.arguments.dropFirst().first ?? "18000")!
        precondition(count > 0)
        var write = Array(repeating: UInt64(0), count: min(count, 18000))
        var read = Array(repeating: UInt64(0), count: write.count)
        history.setAppsOpen(true, at: origin)
        for second in 1...(count + 1800) {
            if second == 1801 { started = cpuSeconds() }
            let time = origin.addingTimeInterval(Double(second))
            let query = time.addingTimeInterval(-Double(second % 899))
            let interval = DateInterval(start: time.addingTimeInterval(-1), end: time)
            let sample = AppMeasurement(interval: interval, leaders: leaders)
            let start = DispatchTime.now().uptimeNanoseconds
            for metric in metrics { history.record(metric, .measured(Double(second)), at: time, cadence: 1) }
            history.recordApps(sample, metrics: metrics)
            let middle = DispatchTime.now().uptimeNanoseconds
            let reading = history.reading(for: .cpu, at: query)
            let app = history.attribution(for: .cpu, at: query)
            let end = DispatchTime.now().uptimeNanoseconds
            if second > 1800 {
                precondition(reading == .measured(Double(second - second % 899)))
                precondition(app?.leaders[.cpu] == leader)
                checksum += Int(reading.value!)
                let slot = (second - 1801) % write.count
                write[slot] = middle - start
                read[slot] = end - middle
            }
            if second.isMultiple(of: 900) {
                precondition(history.series[.cpu]?.count == 901 || second == 900)
                footprints.append(memory.sample(activePids: [getpid()])[getpid()]!)
            }
        }
        let cpu = cpuSeconds() - started
        let result: [String: Any] = [
            "secondsSimulated": count, "checksum": checksum, "cpuSeconds": cpu,
            "footprintBytes": footprints, "writeMedianNS": percentile(write, 0.5),
            "writeP95NS": percentile(write, 0.95), "readMedianNS": percentile(read, 0.5),
            "readP95NS": percentile(read, 0.95)
        ]
        print(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
    }
}
