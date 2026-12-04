import AppKit
import Foundation
import Darwin

final class AppResourceMonitor: @unchecked Sendable {
    struct Update {
        let sessionID: UUID
        let wallEnd: Date
        let snapshots: [AppResourceSnapshot]
        let interval: DateInterval?
        let networkOnly: Bool
    }

    var onUpdate: ((Update) -> Void)?
    private var lastTick: Date?
    var onStatusChange: ((UUID, String?) -> Void)?

    private let queue = DispatchQueue(label: "NetworkMenuMonitor.AppResourceMonitor")
    private var networkMonitor: NetworkProcessMonitor?
    private var idleNetwork: [pid_t: ProcessIdentity] = [:]
    private var sampledStarts: [pid_t: UInt64] = [:]
    private let cpuMonitor = CPUProcessMonitor()
    private let memoryMonitor = MemoryProcessMonitor()
    private let diskMonitor = DiskProcessMonitor()

    private var timer: DispatchSourceTimer?
    private var pollingInterval: TimeInterval = 1
    private var latestNetwork: [pid_t: NetworkProcessSample] = [:]
    private var latestNetworkSampleAt: TimeInterval?
    private var latestCPU: [pid_t: Double] = [:]
    private var latestMemory: [pid_t: UInt64] = [:]
    private var latestDisk: [pid_t: DiskProcessSample] = [:]
    private var latestProcessMetadataByPid: [pid_t: ProcessMetadata] = [:]
    private var sessionID: UUID?
    private var completedSampleCount = 0
    private var cachedRunningApplicationMetadata: [pid_t: ProcessMetadata] = [:]
    private var inventoryChanged = true
    private var inventoryObservation: NSKeyValueObservation?

    init() {
        // The launch/terminate notifications omit some accessory applications.
        // Observe the actual process list; resolve app metadata only on an
        // active sampling tick, coalescing inventory churn between ticks.
        inventoryObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            guard let self else { return }
            self.queue.async { self.inventoryChanged = true }
        }
    }

    private func startNetwork(sessionID: UUID) {
        let networkMonitor = NetworkProcessMonitor()
        self.networkMonitor = networkMonitor
        networkMonitor.onUpdate = { [weak self] samples, idle, interval, wallEnd in
            guard let monitor = self else { return }
            monitor.queue.async { [monitor] in
                guard monitor.sessionID == sessionID else { return }
                let byPid = Dictionary(samples.map { ($0.pid, $0) }, uniquingKeysWith: { _, last in last })
                monitor.latestNetwork = byPid
                monitor.idleNetwork = idle
                monitor.latestNetworkSampleAt = interval.end.timeIntervalSinceReferenceDate
                monitor.publishIfNeeded(networkInterval: interval, wallEnd: wallEnd)
            }
        }

        networkMonitor.onStatusChange = { [weak self] message in
            guard let monitor = self else { return }
            monitor.queue.async {
                guard monitor.sessionID == sessionID else { return }
                if message != nil {
                    monitor.latestNetwork.removeAll(keepingCapacity: true)
                    monitor.idleNetwork.removeAll()
                    monitor.latestNetworkSampleAt = nil
                    monitor.publishIfNeeded()
                }
                monitor.publishStatus(message)
            }
        }
        networkMonitor.setPollingInterval(pollingInterval)
        networkMonitor.start()
    }

    func start(sessionID: UUID) {
        queue.async { [weak self] in
            self?.startLocked(sessionID: sessionID)
        }
    }

    func stop() {
        // Finish teardown on the sampling queue even if the panel releases its monitor.
        queue.async { self.stopLocked() }
    }

    func setPollingInterval(_ interval: TimeInterval) {
        let normalizedInterval = max(interval, 1)
        queue.async {
            guard abs(normalizedInterval - self.pollingInterval) > 0.01 else { return }
            self.pollingInterval = normalizedInterval
            self.networkMonitor?.setPollingInterval(normalizedInterval)
            if self.timer != nil {
                self.timer?.cancel()
                let nextDelay = self.completedSampleCount < 2
                    ? min(normalizedInterval, 1)
                    : normalizedInterval
                self.scheduleTimer(deadline: .now() + nextDelay)
            }
        }
    }

    private func startLocked(sessionID: UUID) {
        guard self.sessionID == nil else { return }
        self.sessionID = sessionID
        completedSampleCount = 0
        inventoryChanged = true
        publishStatus(nil)
        startNetwork(sessionID: sessionID)
        // Prime cumulative CPU/disk counters immediately, then take a usable
        // second sample after one second even in the 10-second refresh mode.
        tick()
        scheduleTimer(deadline: .now() + min(pollingInterval, 1))
    }

    private func stopLocked() {
        timer?.cancel()
        timer = nil
        sessionID = nil
        idleNetwork.removeAll()
        sampledStarts.removeAll()
        completedSampleCount = 0
        latestNetwork.removeAll(keepingCapacity: false)
        latestNetworkSampleAt = nil
        latestCPU.removeAll(keepingCapacity: false)
        latestMemory.removeAll(keepingCapacity: false)
        latestDisk.removeAll(keepingCapacity: false)
        latestProcessMetadataByPid.removeAll(keepingCapacity: false)
        lastTick = nil
        cpuMonitor.reset()
        diskMonitor.reset()
        networkMonitor?.stop()
        networkMonitor = nil
        // Keep the last published snapshot while the popover is closed. Clearing
        // it made every reopen flash an incorrect empty table before the first
        // fresh sample arrived.
    }

    private func scheduleTimer(deadline: DispatchTime) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: deadline, repeating: pollingInterval)
        timer.setEventHandler { [weak self] in
            self?.tick()
        }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        guard let sessionID else { return }
        if inventoryChanged {
            cachedRunningApplicationMetadata = Self.readRunningApplicationMetadataByPid()
            inventoryChanged = false
        }
        let metadataByPid = Self.metadataIncludingDescendants(
            of: cachedRunningApplicationMetadata, starts: &sampledStarts
        )
        latestProcessMetadataByPid = metadataByPid
        // Include descendants so renderer/helper CPU, memory and disk activity
        // does not disappear simply because it has no current network traffic.
        // Unrelated daemons remain out of scope.
        let activePids = Set(metadataByPid.keys).union(latestNetwork.keys)

        // Apply the same sampling rules to our own process as every other app.
        let maximumAge = max(8, pollingInterval * 1.5)
        latestCPU = cpuMonitor.sample(activePids: activePids, maximumAge: maximumAge)
        latestMemory = memoryMonitor.sample(activePids: activePids)
        latestDisk = diskMonitor.sample(activePids: activePids, maximumAge: maximumAge)
        completedSampleCount += 1
        let end = HistoryClock.now
        defer { lastTick = end }
        if let start = lastTick, end >= start {
            let interval = end.timeIntervalSince(start) <= maximumAge ? DateInterval(start: start, end: end) : nil
            onUpdate?(Update(sessionID: sessionID, wallEnd: Date(), snapshots: collectSnapshots(metadataByPid: metadataByPid), interval: interval, networkOnly: false))
        }
    }

    private func publishStatus(_ message: String?) {
        if let sessionID { onStatusChange?(sessionID, message) }
    }

    private func publishIfNeeded(networkInterval: DateInterval? = nil, wallEnd: Date = Date()) {
        guard let sessionID, completedSampleCount >= 1 else { return }
        let snapshots = collectSnapshots(
            metadataByPid: latestProcessMetadataByPid.isEmpty
                ? cachedRunningApplicationMetadata
                : latestProcessMetadataByPid
        )
        onUpdate?(Update(sessionID: sessionID, wallEnd: wallEnd, snapshots: snapshots, interval: networkInterval, networkOnly: true))
    }

    private func collectSnapshots(metadataByPid: [pid_t: ProcessMetadata]) -> [AppResourceSnapshot] {
        var result: [AppResourceSnapshot] = []
        let allPids = Set(latestNetwork.keys)
            .union(latestCPU.keys)
            .union(latestMemory.keys)
            .union(latestDisk.keys)

        let networkIsFresh = latestNetworkSampleAt.map {
            SamplingFreshnessPolicy.canReuseBaseline(age: HistoryClock.seconds - $0, regularInterval: max(5, pollingInterval))
        } ?? false
        for pid in allPids {
            guard let identity = ProcessIdentity.capture(for: pid),
                  let metadata = metadata(for: identity, metadataByPid: metadataByPid) else {
                continue
            }
            let localMatches = identity.matchesSample(start: sampledStarts[pid])
            let cpu = localMatches ? latestCPU[pid] : nil
            let ram = localMatches ? latestMemory[pid] : nil
            let disk = localMatches ? latestDisk[pid] : nil
            let network = latestNetwork[pid].flatMap { networkIsFresh && $0.identity == identity ? $0 : nil }
            guard localMatches || network != nil else { continue }
            var available: AppResourceSnapshot.Metrics = []
            if cpu != nil { available.insert(.cpu) }
            if ram != nil { available.insert(.memory) }
            if disk != nil { available.insert(.disk) }
            if network != nil || (networkIsFresh && idleNetwork[pid] == identity) { available.insert(.network) }

            result.append(AppResourceSnapshot(
                processName: metadata.displayName,
                pid: pid,
                pids: [pid],
                bundleIdentifier: metadata.bundleIdentifier,
                icon: metadata.icon,
                cpuUsagePercent: cpu ?? 0,
                ramBytes: ram ?? 0,
                diskReadBytesPerSecond: disk?.readBytesPerSecond ?? 0,
                diskWriteBytesPerSecond: disk?.writeBytesPerSecond ?? 0,
                downloadBytesPerSecond: network?.downloadBytesPerSecond ?? 0,
                uploadBytesPerSecond: network?.uploadBytesPerSecond ?? 0,
                isApproximation: network != nil || !latestNetwork.isEmpty,
                childProcessCount: 1,
                processIdentities: [pid: identity],
                availableMetrics: available,
                owningAppName: metadata.owningAppName
            ))
        }

        return result
    }

    private static func readRunningApplicationMetadataByPid() -> [pid_t: ProcessMetadata] {
        var metadataByPid: [pid_t: ProcessMetadata] = [:]

        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            guard let identity = ProcessIdentity.capture(for: pid), !app.isTerminated else { continue }

            metadataByPid[pid] = ProcessMetadata(
                displayName: app.localizedName ?? "PID \(pid)",
                bundleIdentifier: app.bundleIdentifier,
                icon: app.icon, start: identity.startTimeMicroseconds
            )
        }

        return metadataByPid
    }

    private static func metadataIncludingDescendants(
        of rootMetadata: [pid_t: ProcessMetadata], starts: inout [pid_t: UInt64]
    ) -> [pid_t: ProcessMetadata] {
        starts.removeAll(keepingCapacity: true)

        let parentByPid = processParentMap(starts: &starts)
        let roots = rootMetadata.filter { starts[$0.key] == $0.value.start && $0.value.start != nil }
        let rootPids = Set(roots.keys)
        var result = roots

        for pid in parentByPid.keys where !rootPids.contains(pid) {
            var cursor = pid
            var visited: Set<pid_t> = [pid]
            var owningRoot: pid_t?

            while let parent = parentByPid[cursor], parent > 0 {
                if rootPids.contains(parent) {
                    owningRoot = parent
                    break
                }
                guard visited.insert(parent).inserted else { break }
                cursor = parent
            }

            guard
                let owningRoot,
                let owner = roots[owningRoot],
                let displayName = processName(for: pid) ?? executableName(for: pid)
            else {
                continue
            }

            result[pid] = ProcessMetadata(
                displayName: displayName,
                bundleIdentifier: owner.bundleIdentifier,
                icon: owner.icon, start: starts[pid],
                owningAppName: owner.owningAppName ?? owner.displayName
            )
        }

        return result
    }

    private static func processParentMap(starts: inout [pid_t: UInt64]) -> [pid_t: pid_t] {
        let estimatedCount = max(proc_listallpids(nil, 0), 0)
        guard estimatedCount > 0 else { return [:] }

        var pids = [pid_t](
            repeating: 0,
            count: Int(estimatedCount) + 64
        )
        let count = pids.withUnsafeMutableBufferPointer { buffer in
            proc_listallpids(
                buffer.baseAddress,
                Int32(buffer.count * MemoryLayout<pid_t>.stride)
            )
        }
        guard count > 0 else { return [:] }

        var result: [pid_t: pid_t] = [:]
        for pid in pids.prefix(Int(count)) where pid > 0 {
            var info = proc_bsdinfo()
            let expectedSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
            let readSize = withUnsafeMutablePointer(to: &info) { pointer in
                proc_pidinfo(
                    pid,
                    PROC_PIDTBSDINFO,
                    0,
                    pointer,
                    expectedSize
                )
            }
            guard readSize == expectedSize else { continue }
            starts[pid] = UInt64(info.pbi_start_tvsec) * 1_000_000 + UInt64(info.pbi_start_tvusec)
            result[pid] = pid_t(info.pbi_ppid)
        }
        return result
    }

    private func metadata(
        for identity: ProcessIdentity,
        metadataByPid: [pid_t: ProcessMetadata]
    ) -> ProcessMetadata? {
        let pid = identity.pid
        if let metadata = metadataByPid[pid], identity.matchesSample(start: metadata.start) {
            return metadata
        }

        if let network = latestNetwork[pid], identity == network.identity {
            return ProcessMetadata(
                displayName: network.processName,
                bundleIdentifier: network.bundleIdentifier,
                icon: network.icon
            )
        }

        if let processName = Self.processName(for: pid) ?? Self.executableName(for: pid) {
            return ProcessMetadata(
                displayName: processName,
                bundleIdentifier: nil,
                icon: NSWorkspace.shared.icon(for: .application)
            )
        }

        return nil
    }

    private static func processName(for pid: pid_t) -> String? {
        var nameBuffer = [CChar](repeating: 0, count: Int(MAXCOMLEN) + 1)
        let result = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
        guard result > 0 else { return nil }
        let nameLength = nameBuffer.firstIndex(of: 0) ?? nameBuffer.count
        return String(decoding: nameBuffer.prefix(nameLength).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
    }

    private static func executableName(for pid: pid_t) -> String? {
        var pathBuffer = [CChar](repeating: 0, count: 4096)
        let result = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        guard result > 0 else { return nil }

        let pathLength = pathBuffer.firstIndex(of: 0) ?? pathBuffer.count
        let path = String(decoding: pathBuffer.prefix(pathLength).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(fileURLWithPath: path).lastPathComponent.nilIfEmpty
    }

    private struct ProcessMetadata {
        let displayName: String
        let bundleIdentifier: String?
        let icon: NSImage?
        var start: UInt64? = nil
        var owningAppName: String? = nil
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
