import Foundation

enum HistoryReading: Equatable {
    case measured(Double)
    case warmingUp
    case unavailable

    var value: Double? {
        if case .measured(let value) = self { return value }
        return nil
    }
}

struct HistoryPoint: Equatable {
    let time: Date
    let cadence: TimeInterval
    let reading: HistoryReading
}

struct HistoryLeader: Equatable {
    let name: String
    let value: Double
}

struct AppMeasurement {
    let interval: DateInterval
    let leaders: [MenuBarViewModel.TrayMetric: HistoryLeader]

    static func leaders(in groups: [AppResourceSnapshot], networkOnly: Bool) -> [MenuBarViewModel.TrayMetric: HistoryLeader] {
        var result: [MenuBarViewModel.TrayMetric: HistoryLeader] = [:]
        for group in groups {
            func consider(_ metric: MenuBarViewModel.TrayMetric, _ flag: AppResourceSnapshot.Metrics, _ value: Double) {
                guard group.availableMetrics.contains(flag), value.isFinite, value >= 0,
                      result[metric].map({ value > $0.value }) ?? true else { return }
                result[metric] = HistoryLeader(name: group.displayName, value: value)
            }
            if networkOnly {
                consider(.network, .network, group.networkBytesPerSecond)
            } else {
                consider(.cpu, .cpu, group.cpuUsagePercent)
                consider(.memory, .memory, Double(group.ramBytes))
                consider(.disk, .disk, group.diskBytesPerSecond)
            }
        }
        return result
    }
}

// System sources and nettop have independent clocks. Keep their original
// timestamps, including explicit failed reads, until a point is inspected.
struct ResourceHistory {
    typealias Metric = MenuBarViewModel.TrayMetric
    static let duration: TimeInterval = 15 * 60
    private(set) var series: [Metric: [HistoryPoint]] = [:]

    private struct AppSession {
        let start: Date
        var end: Date?
        var readings: [Metric: [AppMeasurement]] = [:]

        func contains(_ time: Date) -> Bool {
            guard time >= start else { return false }
            guard let end else { return true }
            return time < end
        }

        mutating func record(_ measurement: AppMeasurement, metrics: [Metric]) {
            let cutoff = measurement.interval.end.addingTimeInterval(-ResourceHistory.duration)
            for metric in metrics {
                readings[metric, default: []].append(measurement)
                if let first = readings[metric]?.first, first.interval.end < cutoff {
                    readings[metric]?.removeAll { $0.interval.end < cutoff }
                }
            }
        }
    }

    private var sessions: [AppSession] = []

    var openedAt: Date? {
        guard let session = sessions.last, session.end == nil else { return nil }
        return session.start
    }

    mutating func record(_ metric: Metric, _ reading: HistoryReading, at time: Date, cadence: TimeInterval) {
        let point = HistoryPoint(time: time, cadence: cadence, reading: reading)
        guard series[metric]?.last.map({ $0.time <= time }) ?? true else { return }
        if series[metric]?.last?.time == time { series[metric]?.removeLast() }
        series[metric, default: []].append(point)
        let cutoff = time.addingTimeInterval(-Self.duration)
        if let first = series[metric]?.first, first.time < cutoff {
            series[metric]?.removeAll { $0.time < cutoff }
        }
    }

    mutating func setAppsOpen(_ open: Bool, at time: Date) {
        guard open != (openedAt != nil) else { return }
        let cutoff = time.addingTimeInterval(-Self.duration)
        sessions.removeAll { session in
            guard let end = session.end else { return false }
            return end <= cutoff
        }
        if open {
            sessions.append(AppSession(start: time))
        } else if let start = openedAt, time > start {
            sessions[sessions.count - 1].end = time
        } else {
            sessions.removeLast()
        }
    }

    mutating func recordApps(_ measurement: AppMeasurement, metrics: [Metric]) {
        guard let openedAt, measurement.interval.start >= openedAt else { return }
        sessions[sessions.count - 1].record(measurement, metrics: metrics)
    }

    func wasOpen(at time: Date) -> Bool {
        sessions.contains { $0.contains(time) }
    }

    func attribution(for metric: Metric, at time: Date) -> AppMeasurement? {
        // A shared boundary belongs to the new session. Within it, a sample
        // still includes its end timestamp.
        let session = sessions.last { $0.contains(time) }
        return session?.readings[metric]?.last { $0.interval.start <= time && time <= $0.interval.end }
    }

    func reading(for metric: Metric, at time: Date) -> HistoryReading {
        guard let point = series[metric]?.last(where: { $0.time <= time }),
              time.timeIntervalSince(point.time) <= point.cadence * 1.5 else { return .unavailable }
        return point.reading
    }
}

// The chart draws the original points at wall-clock positions. Hit testing a
// compressed column returns its loudest *original* reading, including its time.
struct HistoryPlot {
    let points: [HistoryPoint]
    let end: Date
    var start: Date { end.addingTimeInterval(-ResourceHistory.duration) }

    func fraction(_ time: Date) -> Double {
        time.timeIntervalSince(start) / ResourceHistory.duration
    }

    func pick(x: Double, width: Double) -> HistoryPoint? {
        guard width > 0 else { return nil }
        let target = min(max(x, 0), width)
        let column = min(floor(target), max(ceil(width) - 1, 0))
        var best: HistoryPoint?
        var closest: HistoryPoint?
        var distance = Double.infinity
        for point in points where point.time >= start && point.time <= end {
            let position = fraction(point.time) * width
            if min(floor(position), ceil(width) - 1) == column,
               best == nil || (point.reading.value ?? -.infinity) > (best?.reading.value ?? -.infinity) {
                best = point
            }
            let delta = abs(position - target)
            if delta < distance {
                distance = delta
                closest = point
            }
        }
        if let best { return best }
        guard let closest, distance <= max(1, closest.cadence * width / ResourceHistory.duration / 2) else { return nil }
        return closest
    }

    var peak: HistoryPoint? {
        points.lazy.filter { $0.time >= start && $0.time <= end && $0.reading.value != nil }
            .max { ($0.reading.value ?? 0) < ($1.reading.value ?? 0) }
    }
}
