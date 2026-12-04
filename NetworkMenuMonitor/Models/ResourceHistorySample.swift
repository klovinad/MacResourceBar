import Foundation
import Darwin

// CLOCK_MONOTONIC on Darwin includes sleep. Only display timestamps use civil time.
enum HistoryClock {
    static var seconds: TimeInterval {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }

    static var now: Date { Date(timeIntervalSinceReferenceDate: seconds) }
}

private extension Array {
    func lowerBound(where matches: (Element) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = low + (high - low) / 2
            if matches(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    mutating func store<Key: Comparable>(_ element: Element, by key: (Element) -> Key) {
        // Dense streams normally reach one point per second. Avoid doubling
        // past a full window, without preallocating for short-lived sessions.
        let window = Int(ResourceHistory.duration)
        if count == window / 2 {
            reserveCapacity(window + 2) // Both endpoints and one insertion before eviction.
        }
        let coordinate = key(element)
        guard let last, key(last) >= coordinate else {
            append(element)
            return
        }
        let index = lowerBound { key($0) >= coordinate }
        if key(self[index]) == coordinate {
            self[index] = element
        } else {
            insert(element, at: index)
        }
    }
}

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
    let wallTime: Date

    init(time: Date, cadence: TimeInterval, reading: HistoryReading, wallTime: Date? = nil) {
        self.time = time
        self.cadence = cadence
        self.reading = reading
        self.wallTime = wallTime ?? time
    }
}

struct HistoryLeader: Equatable {
    let name: String
    let value: Double
    var partial = false
}

// Several metric timelines index the same immutable measurement.
final class AppMeasurement {
    let interval: DateInterval
    let leaders: [MenuBarViewModel.TrayMetric: HistoryLeader]
    let wallEnd: Date

    init(interval: DateInterval, leaders: [MenuBarViewModel.TrayMetric: HistoryLeader], wallEnd: Date? = nil) {
        self.interval = interval
        self.leaders = leaders
        self.wallEnd = wallEnd ?? interval.end
    }

    static func leaders(in groups: [AppResourceSnapshot], networkOnly: Bool) -> [MenuBarViewModel.TrayMetric: HistoryLeader] {
        var result: [MenuBarViewModel.TrayMetric: HistoryLeader] = [:]
        for group in groups {
            func consider(_ metric: MenuBarViewModel.TrayMetric, _ flag: AppResourceSnapshot.Metrics, _ value: Double) {
                let partial = flag == .network && group.hasPartialNetwork
                guard group.availableMetrics.contains(flag) || partial, value.isFinite, value >= 0,
                      result[metric].map({ value > $0.value }) ?? true else { return }
                result[metric] = HistoryLeader(name: group.displayName, value: value, partial: partial)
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

    private struct Measurements {
        var values: [AppMeasurement] = []
        private var orderedEnds = true

        mutating func record(_ sample: AppMeasurement) {
            if let last = values.last, sample.interval < last.interval || sample.interval.end < last.interval.end {
                orderedEnds = false
            }
            values.store(sample) { $0.interval }
        }

        mutating func expire(before cutoff: Date) {
            // Normal sampler intervals have ordered ends. Late or nested
            // intervals may expire in the middle of the array.
            guard orderedEnds else {
                values.removeAll { $0.interval.end < cutoff }
                return
            }
            guard let first = values.first, first.interval.end < cutoff else { return }
            let expired = values.lowerBound { $0.interval.end >= cutoff }
            values.removeFirst(expired)
        }
    }

    private struct AppSession {
        let id = UUID()
        let start: Date
        var end: Date?
        var readings: [Metric: Measurements] = [:]

        mutating func record(_ measurement: AppMeasurement, metrics: [Metric]) {
            for metric in metrics {
                readings[metric, default: Measurements()].record(measurement)
            }
        }

        mutating func expire(before cutoff: Date) {
            for metric in Array(readings.keys) {
                readings[metric]?.expire(before: cutoff)
            }
        }
    }

    private var sessions: [AppSession] = []
    private var cutoff = Date.distantPast

    var openedAt: Date? {
        guard let session = sessions.last, session.end == nil else { return nil }
        return session.start
    }

    var activeSessionID: UUID? { openedAt == nil ? nil : sessions.last?.id }

    private mutating func advance(to time: Date) {
        let next = time.addingTimeInterval(-Self.duration)
        guard next > cutoff else { return }
        cutoff = next
        for metric in Array(series.keys) {
            guard let first = series[metric]?.first, first.time < cutoff else { continue }
            let expired = series[metric, default: []].lowerBound { $0.time >= cutoff }
            series[metric]?.removeFirst(expired)
        }
        if let end = sessions.first?.end, end <= cutoff {
            let expired = sessions.lowerBound { ($0.end ?? .distantFuture) > cutoff }
            sessions.removeFirst(expired)
        }
        // Only the oldest remaining session can straddle the cutoff.
        if let start = sessions.first?.start, start < cutoff {
            sessions[0].expire(before: cutoff)
        }
    }

    mutating func record(_ metric: Metric, _ reading: HistoryReading, at time: Date,
                         cadence: TimeInterval, wallTime: Date? = nil) {
        guard time.timeIntervalSinceReferenceDate.isFinite, cadence.isFinite, cadence > 0 else { return }
        advance(to: time)
        guard time >= cutoff else { return }
        let valid = reading.value.map { $0.isFinite && $0 >= 0 } ?? true
        let point = HistoryPoint(time: time, cadence: cadence, reading: valid ? reading : .unavailable, wallTime: wallTime)
        series[metric, default: []].store(point) { $0.time }
    }

    mutating func setAppsOpen(_ open: Bool, at time: Date) {
        advance(to: time)
        if open {
            guard openedAt == nil, time >= (sessions.last?.end ?? cutoff) else { return }
            sessions.append(AppSession(start: time))
        } else if let start = openedAt, time >= start {
            if time == start {
                sessions.removeLast()
            } else {
                sessions[sessions.count - 1].end = time
            }
        }
    }

    mutating func recordApps(_ measurement: AppMeasurement, metrics: [Metric], sessionID: UUID? = nil) {
        let interval = measurement.interval
        guard let id = sessionID ?? activeSessionID, interval.end >= cutoff,
              let index = sessions.lastIndex(where: { $0.id == id }),
              interval.start >= sessions[index].start,
              interval.end <= (sessions[index].end ?? .distantFuture) else { return }
        sessions[index].record(measurement, metrics: metrics)
        advance(to: interval.end)
    }

    private func session(at time: Date) -> AppSession? {
        guard time >= cutoff else { return nil }
        let index = sessions.lowerBound { $0.start > time }
        guard index > 0 else { return nil }
        let session = sessions[index - 1]
        if let end = session.end, time >= end { return nil }
        return session
    }

    func wasOpen(at time: Date) -> Bool { session(at: time) != nil }

    func attribution(for metric: Metric, at time: Date) -> AppMeasurement? {
        guard let readings = session(at: time)?.readings[metric]?.values else { return nil }
        let limit = readings.lowerBound { $0.interval.start > time }
        return readings[..<limit].last { time <= $0.interval.end }
    }

    func reading(for metric: Metric, at time: Date) -> HistoryReading {
        guard let points = series[metric] else { return .unavailable }
        let limit = points.lowerBound { $0.time > time }
        guard limit > 0 else { return .unavailable }
        let point = points[limit - 1]
        return time.timeIntervalSince(point.time) <= point.cadence * 1.5 ? point.reading : .unavailable
    }
}

// The chart draws the original points at elapsed-time positions. Hit testing a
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
