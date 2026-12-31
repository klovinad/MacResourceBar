import Foundation

struct LoadReading: Sendable {
    let id: String
    let name: String
    let cpu: Double?
    let memory: UInt64?
    let disk: Double?
    let network: Double?
}

enum LoadMetric: String, CaseIterable, Sendable {
    case cpu, memory, disk, network
}

struct LoadGain: Equatable, Sendable {
    let id: String
    let name: String
    let metric: LoadMetric
    let delta: Double
    let elapsed: TimeInterval
}

struct LoadTracker {
    private static let maximumGap: TimeInterval = 16

    // Each stream has its own clock. Only the current sample needs a name
    // and identity. Older checkpoints retain just the time and measurements.
    private struct Point {
        let time: TimeInterval
        let cpu: Double?
        let memory: UInt64?
        let rate: Double? // disk for local samples, network for nettop

        init(_ reading: LoadReading, at time: TimeInterval, networkOnly: Bool) {
            func measured(_ value: Double?) -> Double? {
                guard let value, value.isFinite, value >= 0 else { return nil }
                return value
            }
            self.time = time
            cpu = networkOnly ? nil : measured(reading.cpu)
            memory = networkOnly ? nil : reading.memory
            rate = measured(networkOnly ? reading.network : reading.disk)
        }

        func increase(from old: Point, metric: LoadMetric) -> Double? {
            if metric == .memory {
                guard let memory, let previous = old.memory, memory > previous else { return nil }
                return Double(memory - previous)
            }
            guard let value = metric == .cpu ? cpu : rate,
                  let previous = metric == .cpu ? old.cpu : old.rate,
                  value > previous else { return nil }
            return value - previous
        }
    }

    // A long loss of one counter must not invalidate the other counters.
    private struct Run {
        var start = -Double.infinity
        var last = -Double.infinity

        mutating func observe(at time: TimeInterval) {
            if time - last > maximumGap { start = time }
            last = time
        }
    }

    private struct Track {
        var name: String
        var latest: Point
        var checkpoints: [Point] = []
        var cpu = Run()
        var memory = Run()
        var rate = Run()

        mutating func record(_ point: Point, name: String) {
            self.name = name
            // Keep the last real sample across a cadence change. Otherwise two
            // sparse checkpoints can straddle the entire 15-second tolerance.
            if let last = checkpoints.last, latest.time > last.time, point.time - last.time > 15 {
                checkpoints.append(latest)
            }
            latest = point
            if point.cpu != nil { cpu.observe(at: point.time) }
            if point.memory != nil { memory.observe(at: point.time) }
            if point.rate != nil { rate.observe(at: point.time) }
            // Allow timer jitter without skipping alternate five-second samples.
            if let last = checkpoints.last, point.time - last.time < 4.5 { return }
            while let first = checkpoints.first, point.time - first.time > 910 {
                checkpoints.removeFirst()
            }
            checkpoints.append(point)
        }

        func baseline(over interval: TimeInterval, metric: LoadMetric) -> Point? {
            let run = metric == .cpu ? cpu : (metric == .memory ? memory : rate)
            guard run.last == latest.time, latest.time - run.start >= interval - 5 else { return nil }
            // Choose by time first. A missing measurement at the selected
            // endpoint must not silently fall back to another value.
            var best: Point?
            var error = Double.infinity
            for point in checkpoints.reversed() {
                let elapsed = latest.time - point.time
                if elapsed > interval + 10 { break }
                if elapsed >= interval - 5, abs(elapsed - interval) < error {
                    best = point
                    error = abs(elapsed - interval)
                    if error == 0 { break }
                }
            }
            guard let best, best.time >= run.start else { return nil }
            return best
        }
    }

    var memoryJump: LoadGain? { local.jump }

    private struct Stream {
        var time: TimeInterval?
        var tracks: [String: Track] = [:]
        var jump: LoadGain?

        mutating func record(_ readings: [LoadReading], at now: TimeInterval, networkOnly: Bool) {
            guard now.isFinite else { return }
            if let time {
                guard now > time else { return }
                if now - time > maximumGap { tracks.removeAll(keepingCapacity: true) }
            }
            time = now
            jump = nil
            for row in readings.prefix(256) {
                let point = Point(row, at: now, networkOnly: networkOnly)
                if let memory = point.memory, let last = tracks[row.id]?.latest, let old = last.memory,
                   memory > old, memory - old >= 512 * 1_048_576,
                   Double(memory - old) > (jump?.delta ?? 0) {
                    jump = LoadGain(id: row.id, name: row.name, metric: .memory,
                                    delta: Double(memory - old), elapsed: now - last.time)
                }
                tracks[row.id, default: Track(name: row.name, latest: point)].record(point, name: row.name)
            }
            // Disappearance between two sparse checkpoints also ends a run.
            for (id, track) in tracks where track.latest.time != now {
                tracks.removeValue(forKey: id)
            }
        }
    }

    private var local = Stream()
    private var network = Stream()

    mutating func resetNetwork() { network = Stream() }

    mutating func record(_ readings: [LoadReading], at time: TimeInterval, networkOnly: Bool) {
        if networkOnly {
            network.record(readings, at: time, networkOnly: true)
        } else {
            local.record(readings, at: time, networkOnly: false)
        }
    }

    func gains(over seconds: Int, metric: LoadMetric, limit: Int) -> [LoadGain] {
        guard limit > 0, seconds == 60 || seconds == 300 || seconds == 900 else { return [] }
        let stream = metric == .network ? network : local
        var gains: [LoadGain] = []
        for (id, track) in stream.tracks {
            guard let old = track.baseline(over: Double(seconds), metric: metric),
                  let delta = track.latest.increase(from: old, metric: metric) else { continue }
            let index = gains.firstIndex { delta > $0.delta || (delta == $0.delta && id < $0.id) } ?? gains.count
            guard index < limit else { continue }
            gains.insert(LoadGain(id: id, name: track.name, metric: metric, delta: delta,
                                  elapsed: track.latest.time - old.time), at: index)
            if gains.count > limit { gains.removeLast() }
        }
        return gains
    }
}
