import Foundation

/// Uses the two existing sampling clocks. No timer, disk store or additional process queries.
final class LoadAnalysis {
    struct Event: Identifiable {
        enum Kind {
            case increase(LoadGain)
            case pressure(SystemMetricsSample.MemoryPressure)
            case swap(UInt64)
            case busyCPU(Double)
            case recoveredCPU
            case disk(Double)
        }
        let id = UUID()
        let time: Date
        let wallTime: Date
        let kind: Kind
    }

    private var tracker = LoadTracker()
    private var localStart: Date?
    private var localEnd: Date?
    private var networkStart: Date?
    private var networkEnd: Date?
    private var lastSystem: Date?
    private var pressure: SystemMetricsSample.MemoryPressure?
    private var swapBase: (time: Date, bytes: UInt64)?
    private var busySince: Date?
    private var cpuAlert = false
    private var diskAlert = false
    private(set) var events: [Event] = []
    private var newest = Date.distantPast

    private func advance(_ time: Date) {
        guard time > newest else { return }
        newest = time
        while let last = events.last, time.timeIntervalSince(last.time) > ResourceHistory.duration {
            events.removeLast()
        }
    }

    private func log(_ kind: Event.Kind, _ time: Date, _ wall: Date) {
        guard newest.timeIntervalSince(time) <= ResourceHistory.duration else { return }
        let position = events.firstIndex { $0.time < time } ?? events.endIndex
        events.insert(Event(time: time, wallTime: wall, kind: kind), at: position)
        if events.count > 60 { events.removeLast() }
    }

    func recordSystem(_ sample: SystemMetricsSample) {
        let now = sample.timestamp
        guard lastSystem.map({ now > $0 }) ?? true else { return }
        if let lastSystem, now.timeIntervalSince(lastSystem) > 16 {
            cpuAlert = false
            busySince = nil
            diskAlert = false
            pressure = nil
            swapBase = nil
        }
        lastSystem = now
        advance(now)
        let wall = sample.wallTime
        if pressure != sample.memoryPressure {
            if pressure != nil || sample.memoryPressure != .normal {
                log(.pressure(sample.memoryPressure), now, wall)
            }
            pressure = sample.memoryPressure
        }

        if let bytes = sample.swapUsedBytes {
            if let base = swapBase, now.timeIntervalSince(base.time) <= 70, bytes >= base.bytes {
                let added = bytes - base.bytes
                if added >= 512 * 1_048_576 {
                    log(.swap(added), now, wall)
                    swapBase = (now, bytes)
                }
            } else {
                swapBase = (now, bytes)
            }
        } else {
            swapBase = nil
        }

        if let cpu = sample.cpuUsagePercent {
            if cpu >= 85 {
                let start = busySince ?? now
                busySince = start
                if !cpuAlert, now.timeIntervalSince(start) >= 10 {
                    log(.busyCPU(cpu), now, wall)
                    cpuAlert = true
                }
            } else {
                busySince = nil
                if cpuAlert && cpu < 70 {
                    cpuAlert = false
                    log(.recoveredCPU, now, wall)
                }
            }
        } else {
            busySince = nil
            cpuAlert = false
        }
        if let disk = sample.diskActivityMBPerSecond {
            if disk >= 250, !diskAlert {
                log(.disk(disk), now, wall)
                diskAlert = true
            } else if disk < 125 {
                diskAlert = false
            }
        } else {
            diskAlert = false
        }
    }

    func pauseApps() {
        tracker = LoadTracker()
        localStart = nil
        localEnd = nil
        networkStart = nil
        networkEnd = nil
    }

    func pauseNetwork() {
        tracker.resetNetwork()
        networkStart = nil
        networkEnd = nil
    }

    func recordApps(_ readings: [LoadReading], at time: Date, wall: Date, networkOnly: Bool) {
        let previous = networkOnly ? networkEnd : localEnd
        guard previous.map({ time > $0 }) ?? true else { return }
        advance(time)
        let restart = previous.map { time.timeIntervalSince($0) > 16 } ?? true
        if networkOnly {
            if restart { networkStart = time }
            networkEnd = time
        } else {
            if restart { localStart = time }
            localEnd = time
        }
        tracker.record(readings, at: time.timeIntervalSinceReferenceDate, networkOnly: networkOnly)
        if !networkOnly, let jump = tracker.memoryJump {
            logIncrease(jump, at: time, wall: wall)
        }
        guard ready(over: 60, metric: networkOnly ? .network : .memory, now: time) else { return }
        for metric in LoadMetric.allCases where (metric == .network) == networkOnly {
            guard let gain = tracker.gains(over: 60, metric: metric, limit: 1).first,
                  gain.delta >= Self.threshold(metric) else { continue }
            logIncrease(gain, at: time, wall: wall)
        }
    }

    private func logIncrease(_ gain: LoadGain, at time: Date, wall: Date) {
        let repeated = events.contains { event in
            guard case .increase(let last) = event.kind else { return false }
            return last.metric == gain.metric && last.id == gain.id && time.timeIntervalSince(event.time) < 60
        }
        if !repeated { log(.increase(gain), time, wall) }
    }

    private static func threshold(_ metric: LoadMetric) -> Double {
        switch metric {
        case .memory: 512 * 1_048_576
        case .cpu: 100
        case .disk: 100 * 1_048_576
        case .network: 10 * 1_048_576
        }
    }

    func ready(over seconds: Int, metric: LoadMetric, now: Date) -> Bool {
        guard let start = metric == .network ? networkStart : localStart,
              let end = metric == .network ? networkEnd : localEnd else { return false }
        return now.timeIntervalSince(end) <= 16 && end.timeIntervalSince(start) >= Double(seconds) - 1
    }

    func gains(over seconds: Int, metric: LoadMetric, now: Date) -> [LoadGain] {
        guard ready(over: seconds, metric: metric, now: now) else { return [] }
        return tracker.gains(over: seconds, metric: metric, limit: 3)
    }
}
