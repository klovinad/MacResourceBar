import Foundation
import AppKit
import Darwin
import IOKit
import IOKit.hidsystem
import IOKit.storage

struct ExternalDiskActivity: Identifiable {
    let bsdName: String
    let persistentID: String
    let displayName: String
    let readBytesPerSecond: Double
    let writeBytesPerSecond: Double
    let activityIsAvailable: Bool
    let isMemoryCard: Bool
    let capacityBytes: UInt64?
    let availableBytes: UInt64?
    var activityIsWarmingUp = false
    var id: String { persistentID }
    var systemImageName: String { isMemoryCard ? "sdcard" : "externaldrive" }
}

struct SystemMetricsSample: Sendable {
    enum MemoryPressure: String, Sendable {
        case normal
        case warning
        case critical
    }

    var wallTime = Date()
    var cadence: TimeInterval? = nil
    let timestamp: Date
    let cpuUsagePercent: Double?
    var gpuUsagePercent: Double? = nil
    let memoryUsagePercent: Double?
    let compressedMemoryBytes: UInt64?
    let swapUsedBytes: UInt64?
    let memoryPressure: MemoryPressure
    let diskActivityMBPerSecond: Double?
    let cpuTemperatureCelsius: Double?
    let temperatureWasPolled: Bool
    let cpuIsWarmingUp: Bool
    let diskIsWarmingUp: Bool
    let externalActivities: [ExternalDiskActivity]?
}

private typealias IOHIDEventRef = OpaquePointer

@_silgen_name("IOHIDEventSystemClientCreate")
private func IOHIDEventSystemClientCreatePrivate(_ allocator: CFAllocator?) -> IOHIDEventSystemClient

@_silgen_name("IOHIDServiceClientCopyEvent")
private func IOHIDServiceClientCopyEventPrivate(
    _ service: IOHIDServiceClient,
    _ eventType: Int64,
    _ options: Int32,
    _ timestamp: Int64
) -> IOHIDEventRef?

@_silgen_name("IOHIDEventGetFloatValue")
private func IOHIDEventGetFloatValuePrivate(_ event: IOHIDEventRef, _ field: Int32) -> Double

final class SystemMetricsMonitor: @unchecked Sendable {
    struct CollectionOptions: OptionSet, Sendable {
        let rawValue: Int

        static let cpu = CollectionOptions(rawValue: 1 << 0)
        static let memory = CollectionOptions(rawValue: 1 << 1)
        static let disk = CollectionOptions(rawValue: 1 << 2)
        static let temperature = CollectionOptions(rawValue: 1 << 3)
        static let externalDisks = CollectionOptions(rawValue: 1 << 4)
        static let gpu = CollectionOptions(rawValue: 1 << 6)
        static let all: CollectionOptions = [.cpu, .gpu, .memory, .disk, .temperature, .externalDisks]
    }

    struct DiskCounters {
        let registryID: UInt64
        let readBytes: UInt64
        let writeBytes: UInt64
        let timestamp: CFAbsoluteTime

        func rates(since previous: Self?, maximumAge: TimeInterval) -> (read: Double, write: Double)? {
            guard let previous, previous.registryID == registryID else { return nil }
            let elapsed = timestamp - previous.timestamp
            guard let read = CounterRatePolicy.rate(current: readBytes, previous: previous.readBytes,
                                                   elapsed: elapsed, maximumAge: maximumAge),
                  let write = CounterRatePolicy.rate(current: writeBytes, previous: previous.writeBytes,
                                                    elapsed: elapsed, maximumAge: maximumAge) else { return nil }
            return (read, write)
        }
    }

    private enum CPUState {
        static let user = 0
        static let system = 1
        static let idle = 2
        static let nice = 3
        static let max = 4
    }

    var onSample: (@MainActor (SystemMetricsSample) -> Void)?

    private let queue = DispatchQueue(label: "NetworkMenuMonitor.SystemMetricsMonitor", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var lastPoll: TimeInterval?
    private let gpuReader = GPUUsageReader()
    private var previousCPUInfo: processor_info_array_t?
    private var previousCPUInfoCount: mach_msg_type_number_t = 0
    private var diskNames: [String] = []
    private var internalDiskNames: [String] = []
    private final class DiskDriver {
        let service: io_service_t
        let registryID: UInt64
        init(service: io_service_t, registryID: UInt64) {
            self.service = service
            self.registryID = registryID
        }
        deinit { IOObjectRelease(service) }
    }
    private var drivers: [String: DiskDriver] = [:]
    private var previousDiskCounters: [String: DiskCounters] = [:]
    private var pollingInterval: TimeInterval = 1
    private var collectionOptions: CollectionOptions = .all
    private var lastDiskResolutionTime: CFAbsoluteTime = 0
    private let diskResolutionInterval: CFTimeInterval = 30
    private let inventoryQueue = DispatchQueue(label: "MacResourceBar.DiskInventory", qos: .utility)
    private var inventoryRefreshInProgress = false
    private var volumeObservers: [NSObjectProtocol] = []
    private let diskListReader: @Sendable (String) -> [[String: Any]]?
    // These three properties are owned by inventoryQueue.
    private var inventoryMediaIDs: Set<UInt64>?
    private var cachedExternalEntries: [[String: Any]] = []
    private var cachedInternalEntries: [[String: Any]] = []
    private lazy var temperatureClient = IOHIDEventSystemClientCreatePrivate(kCFAllocatorDefault)
    private var temperatureSensorKinds: [UInt64: Bool] = [:]
    private var cachedCPUTemperature: Double?
    private var lastTemperaturePollTime: CFAbsoluteTime = 0
    private let temperaturePollingInterval: CFTimeInterval = 5

    private struct ExternalDiskInfo: Sendable {
        let persistentID: String
        let displayName: String
        let isMemoryCard: Bool
        let capacityBytes: UInt64?
        let availableBytes: UInt64?
    }

    private var cachedExternalDiskInfo: [String: ExternalDiskInfo] = [:]
    private var previousExternalDiskCounters: [String: DiskCounters] = [:]
    private var memoryPressureLevel: SystemMetricsSample.MemoryPressure = .normal
    private var memoryPressureSource: DispatchSourceMemoryPressure?

    init(diskListReader: @escaping @Sendable (String) -> [[String: Any]]? = { SystemMetricsMonitor.fetchPhysicalDiskListEntries(location: $0) }) {
        self.diskListReader = diskListReader
        let center = NSWorkspace.shared.notificationCenter
        volumeObservers = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.queue.async { self.lastDiskResolutionTime = 0 }
            }
        }
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical],
            queue: queue
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            let event = source.data
            if event.contains(.critical) {
                self.memoryPressureLevel = .critical
            } else if event.contains(.warning) {
                self.memoryPressureLevel = .warning
            } else if event.contains(.normal) {
                self.memoryPressureLevel = .normal
            }
        }
        source.resume()
        memoryPressureSource = source
    }

    func start() {
        queue.async { [weak self] in
            self?.startLocked()
        }
    }

    private func startLocked() {
        guard timer == nil else { return }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now(),
            repeating: pollingInterval,
            leeway: .milliseconds(Int(min(max(pollingInterval * 100, 100), 1_000)))
        )
        timer.setEventHandler { [weak self] in
            self?.poll()
        }
        timer.resume()
        self.timer = timer
    }

    deinit {
        volumeObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        timer?.cancel()
        memoryPressureSource?.cancel()
        if let previousCPUInfo {
            let previousSize = vm_size_t(previousCPUInfoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: previousCPUInfo), previousSize)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopLocked()
        }
    }

    private func stopLocked() {
        timer?.cancel()
        timer = nil
        // Preserve CPU baseline across mode switches so the next sample is useful.
    }

    func setPollingInterval(_ interval: TimeInterval) {
        let normalizedInterval = max(interval, 1)
        queue.async { [weak self] in
            guard let self else { return }
            guard abs(normalizedInterval - self.pollingInterval) > 0.01 else { return }
            self.pollingInterval = normalizedInterval

            if self.timer != nil {
                self.stopLocked()
                self.startLocked()
            }
        }
    }

    func setCollectionOptions(_ options: CollectionOptions) {
        queue.async { [weak self] in
            guard let self, self.collectionOptions != options else { return }
            let previousOptions = self.collectionOptions
            self.collectionOptions = options

            if previousOptions.contains(.cpu) != options.contains(.cpu) {
                self.resetCPUBaseline()
            }
            if previousOptions.contains(.disk) != options.contains(.disk) {
                self.previousDiskCounters.removeAll()
            }
            if previousOptions.contains(.externalDisks) != options.contains(.externalDisks) {
                self.previousExternalDiskCounters.removeAll()
            }
            if options.contains(.temperature), !previousOptions.contains(.temperature) {
                self.lastTemperaturePollTime = 0
            }

            if self.timer != nil {
                self.poll()
            }
        }
    }

    private func poll() {
        guard !collectionOptions.isEmpty else { return }

        let now = HistoryClock.seconds
        if let lastPoll, !SamplingFreshnessPolicy.canReuseBaseline(age: now - lastPoll, regularInterval: pollingInterval) {
            resetCPUBaseline()
            previousDiskCounters.removeAll()
            previousExternalDiskCounters.removeAll()
        }
        lastPoll = now
        let needsDiskInventory = collectionOptions.contains(.disk)
            || collectionOptions.contains(.externalDisks)
        if needsDiskInventory,
           !inventoryRefreshInProgress,
           (lastDiskResolutionTime == 0 || now - lastDiskResolutionTime >= diskResolutionInterval) {
            refreshDiskInventory(at: now)
        }

        let externalActivities = collectionOptions.contains(.externalDisks)
            ? readExternalDiskActivities()
            : nil
        let pollTemperature = collectionOptions.contains(.temperature) && (lastTemperaturePollTime == 0 || now - lastTemperaturePollTime >= temperaturePollingInterval)
        if pollTemperature {
            cachedCPUTemperature = readCPUTemperature()
            lastTemperaturePollTime = now
        }

        let memory = collectionOptions.contains(.memory) ? readMemoryUsage() : nil
        let hadCPU = previousCPUInfo != nil
        let previousDrivers = previousDiskCounters.mapValues(\.registryID)
        let cpu = collectionOptions.contains(.cpu) ? readCPUUsage() : nil
        let disk = collectionOptions.contains(.disk) ? readDiskActivity() : nil
        let sample = SystemMetricsSample(
            cadence: pollingInterval, timestamp: HistoryClock.now,
            cpuUsagePercent: cpu,
            gpuUsagePercent: collectionOptions.contains(.gpu) ? gpuReader.read() : nil,
            memoryUsagePercent: memory?.usagePercent,
            compressedMemoryBytes: memory?.compressedBytes,
            swapUsedBytes: collectionOptions.contains(.memory) ? readSwapUsedBytes() : nil,
            memoryPressure: memoryPressureLevel,
            diskActivityMBPerSecond: disk,
            cpuTemperatureCelsius: collectionOptions.contains(.temperature) ? cachedCPUTemperature : nil,
            temperatureWasPolled: pollTemperature,
            cpuIsWarmingUp: !hadCPU && previousCPUInfo != nil,
            diskIsWarmingUp: disk == nil && previousDiskCounters.contains { previousDrivers[$0.key] != $0.value.registryID },
            externalActivities: externalActivities
        )

        Task { @MainActor in
            onSample?(sample)
        }
    }

    private func resetCPUBaseline() {
        if let previousCPUInfo {
            let previousSize = vm_size_t(previousCPUInfoCount)
                * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(
                mach_task_self_,
                vm_address_t(bitPattern: previousCPUInfo),
                previousSize
            )
        }
        previousCPUInfo = nil
        previousCPUInfoCount = 0
    }

    private func readCPUUsage() -> Double? {
        var cpuCount: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var cpuInfoCount: mach_msg_type_number_t = 0

        let result = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &cpuInfo,
            &cpuInfoCount
        )

        guard result == KERN_SUCCESS, let cpuInfo else {
            resetCPUBaseline()
            return nil
        }

        guard let previousCPUInfo else {
            self.previousCPUInfo = cpuInfo
            self.previousCPUInfoCount = cpuInfoCount
            return nil
        }

        guard previousCPUInfoCount == cpuInfoCount else {
            let previousSize = vm_size_t(previousCPUInfoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: previousCPUInfo), previousSize)
            self.previousCPUInfo = cpuInfo
            self.previousCPUInfoCount = cpuInfoCount
            return nil
        }

        var totalTicksUsed: UInt64 = 0
        var totalTicks: UInt64 = 0

        for cpu in 0 ..< Int(cpuCount) {
            let offset = CPUState.max * cpu

            let user = tickDelta(
                current: cpuInfo[offset + CPUState.user],
                previous: previousCPUInfo[offset + CPUState.user]
            )
            let system = tickDelta(
                current: cpuInfo[offset + CPUState.system],
                previous: previousCPUInfo[offset + CPUState.system]
            )
            let nice = tickDelta(
                current: cpuInfo[offset + CPUState.nice],
                previous: previousCPUInfo[offset + CPUState.nice]
            )
            let idle = tickDelta(
                current: cpuInfo[offset + CPUState.idle],
                previous: previousCPUInfo[offset + CPUState.idle]
            )

            totalTicksUsed += user + system + nice
            totalTicks += user + system + nice + idle
        }

        let previousSize = vm_size_t(previousCPUInfoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: previousCPUInfo), previousSize)

        self.previousCPUInfo = cpuInfo
        self.previousCPUInfoCount = cpuInfoCount

        guard totalTicks > 0 else { return nil }
        return min(max((Double(totalTicksUsed) / Double(totalTicks)) * 100, 0), 100)
    }

    private func tickDelta(current: integer_t, previous: integer_t) -> UInt64 {
        let currentBits = UInt32(bitPattern: current)
        let previousBits = UInt32(bitPattern: previous)
        return UInt64(currentBits &- previousBits)
    }

    private struct MemorySnapshot {
        let usagePercent: Double
        let compressedBytes: UInt64
    }

    private func readMemoryUsage() -> MemorySnapshot? {
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)

        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.size)

        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }

        guard result == KERN_SUCCESS else {
            return nil
        }

        let totalMemory = ProcessInfo.processInfo.physicalMemory
        let usedPages =
            UInt64(stats.active_count) +
            UInt64(stats.wire_count) +
            UInt64(stats.compressor_page_count)
        let usedMemory = usedPages * UInt64(pageSize)

        guard totalMemory > 0 else { return nil }
        return MemorySnapshot(
            usagePercent: min(max((Double(usedMemory) / Double(totalMemory)) * 100, 0), 100),
            compressedBytes: UInt64(stats.compressor_page_count) * UInt64(pageSize)
        )
    }

    private func readSwapUsedBytes() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else {
            return nil
        }
        return usage.xsu_used
    }

    private func readDiskActivity() -> Double? {
        guard !internalDiskNames.isEmpty else { return nil }
        let now = HistoryClock.seconds
        var currentCounters: [String: DiskCounters] = [:]
        var totalBytesPerSecond = 0.0
        var measuredDisks = 0

        for diskName in internalDiskNames {
            guard let counters = diskCounters(for: diskName, timestamp: now) else { continue }
            currentCounters[diskName] = counters

            guard let rates = counters.rates(since: previousDiskCounters[diskName],
                                             maximumAge: max(8, pollingInterval * 1.5)) else { continue }
            totalBytesPerSecond += rates.read + rates.write
            measuredDisks += 1
        }

        previousDiskCounters = currentCounters
        return measuredDisks == internalDiskNames.count ? totalBytesPerSecond / (1024 * 1024) : nil
    }

    private func detectExternalDisks(among names: [String], entries: [[String: Any]]) -> [String: ExternalDiskInfo] {
        var result: [String: ExternalDiskInfo] = [:]
        let metadataByDisk = externalMetadataByWholeDisk(entries: entries)

        for name in names {
            guard let media = serviceForBSDName(name) else { continue }
            defer { IOObjectRelease(media) }

            guard
                let protocolChars = IORegistryEntrySearchCFProperty(
                    media,
                    kIOServicePlane,
                    "Protocol Characteristics" as CFString,
                    kCFAllocatorDefault,
                    IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively)
                ) as? [String: Any],
                let location = protocolChars["Physical Interconnect Location"] as? String,
                location == "External"
            else { continue }

            let interconnect = (protocolChars["Physical Interconnect"] as? String) ?? ""

            let displayName: String
            let productName: String
            if let deviceChars = IORegistryEntrySearchCFProperty(
                media,
                kIOServicePlane,
                "Device Characteristics" as CFString,
                kCFAllocatorDefault,
                IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively)
            ) as? [String: Any],
            let product = deviceChars["Product Name"] as? String,
            !product.trimmingCharacters(in: .whitespaces).isEmpty {
                productName = product.trimmingCharacters(in: .whitespaces)
                displayName = metadataByDisk[name]?.displayName ?? productName
            } else {
                productName = ""
                displayName = metadataByDisk[name]?.displayName ?? name
            }

            let isMemoryCard = interconnect.localizedCaseInsensitiveContains("SD") ||
                               productName.localizedCaseInsensitiveContains("SD")

            let metadata = metadataByDisk[name]
            result[name] = ExternalDiskInfo(
                persistentID: metadata?.persistentID ?? "bsd:\(name)",
                displayName: displayName,
                isMemoryCard: isMemoryCard,
                capacityBytes: metadata?.capacityBytes,
                availableBytes: metadata?.availableBytes
            )
        }
        return result
    }

    private func readExternalDiskActivities() -> [ExternalDiskActivity] {
        guard !cachedExternalDiskInfo.isEmpty else { return [] }

        let now = HistoryClock.seconds
        var freshCounters: [String: DiskCounters] = [:]
        var activities: [ExternalDiskActivity] = []

        for (bsdName, info) in cachedExternalDiskInfo {
            let counters = diskCounters(for: bsdName, timestamp: now)
            freshCounters[bsdName] = counters

            let rates = counters?.rates(since: previousExternalDiskCounters[bsdName],
                                        maximumAge: max(8, pollingInterval * 1.5))
            activities.append(ExternalDiskActivity(
                bsdName: bsdName,
                persistentID: info.persistentID,
                displayName: info.displayName,
                readBytesPerSecond: rates?.read ?? 0,
                writeBytesPerSecond: rates?.write ?? 0,
                activityIsAvailable: rates != nil,
                isMemoryCard: info.isMemoryCard,
                capacityBytes: info.capacityBytes,
                availableBytes: info.availableBytes,
                activityIsWarmingUp: counters != nil && previousExternalDiskCounters[bsdName]?.registryID != counters?.registryID
            ))
        }

        previousExternalDiskCounters = freshCounters
        return activities.sorted { $0.bsdName < $1.bsdName }
    }

    private func diskCounters(for diskName: String, timestamp: CFAbsoluteTime) -> DiskCounters? {
        guard let driver = drivers[diskName] ?? openDiskDriver(diskName) else { return nil }
        drivers[diskName] = driver
        guard let statistics = IORegistryEntryCreateCFProperty(driver.service, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSDictionary,
              let read = statistics["Bytes (Read)"] as? NSNumber,
              let written = statistics["Bytes (Write)"] as? NSNumber else {
            drivers[diskName] = nil
            return nil
        }
        return DiskCounters(registryID: driver.registryID, readBytes: read.uint64Value,
                            writeBytes: written.uint64Value, timestamp: timestamp)
    }

    private func openDiskDriver(_ name: String) -> DiskDriver? {
        guard let media = serviceForBSDName(name) else { return nil }
        guard let driver = parentBlockStorageDriver(of: media) else {
            IOObjectRelease(media)
            return nil
        }
        if driver != media { IOObjectRelease(media) }
        var id: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(driver, &id) == KERN_SUCCESS else {
            IOObjectRelease(driver)
            return nil
        }
        return DiskDriver(service: driver, registryID: id)
    }

    private func serviceForBSDName(_ bsdName: String) -> io_service_t? {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else { return nil }
        var iterator: io_iterator_t = 0
        let result = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard result == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }

        let service = IOIteratorNext(iterator)
        return service == 0 ? nil : service
    }

    private func parentBlockStorageDriver(of service: io_service_t) -> io_service_t? {
        var current = service

        while current != 0 {
            if let className = IOObjectCopyClass(current)?.takeRetainedValue() as String?,
               className == kIOBlockStorageDriverClass {
                return current
            }

            var parent: io_registry_entry_t = 0
            let result = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            if current != service {
                IOObjectRelease(current)
            }
            guard result == KERN_SUCCESS, parent != 0 else { return nil }
            current = parent
        }

        return nil
    }

    private func readCPUTemperature() -> Double? {
        let services = IOHIDEventSystemClientCopyServices(temperatureClient) as? [IOHIDServiceClient] ?? []
        let temperatureEventType: Int64 = 15
        let temperatureField = Int32(temperatureEventType) << 16

        let dieValues = services.compactMap { service -> Double? in
            let id = (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value
            if let id, let matches = temperatureSensorKinds[id] {
                guard matches else { return nil }
            } else {
                let conforms = IOHIDServiceClientConformsTo(service, 0xff00, 5) != 0
                let product = conforms ? IOHIDServiceClientCopyProperty(service, "Product" as CFString) as? String : nil
                let matches = product?.hasPrefix("PMU tdie") == true
                if let id, !conforms || product != nil { temperatureSensorKinds[id] = matches }
                guard matches else { return nil }
            }
            guard let event = IOHIDServiceClientCopyEventPrivate(service, temperatureEventType, 0, 0) else {
                return nil
            }

            // CopyEvent returns a retained CF object; the opaque pointer is
            // not managed by Swift ARC.
            defer { Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(event)).release() }
            let value = IOHIDEventGetFloatValuePrivate(event, temperatureField)
            guard value.isFinite, value > 0, value < 150 else { return nil }
            return value
        }

        return dieValues.max()
    }

    private struct DiskInventory: Sendable {
        let names: [String]
        let internalNames: [String]
        let externalInfo: [String: ExternalDiskInfo]
    }

    private func refreshDiskInventory(at now: CFAbsoluteTime) {
        let force = lastDiskResolutionTime == 0
        inventoryRefreshInProgress = true
        lastDiskResolutionTime = now
        // diskutil and mounted-volume metadata may wait on a busy drive. Keep
        // those waits off the sampling queue so CPU/RAM/network stay current.
        inventoryQueue.async { [weak self] in
            guard let self else { return }
            let inventory = self.resolveDiskInventory(force: force)
            self.queue.async {
                self.inventoryRefreshInProgress = false
                guard let inventory else { return }
                self.drivers.removeAll()
                self.diskNames = inventory.names
                self.internalDiskNames = inventory.internalNames
                self.cachedExternalDiskInfo = inventory.externalInfo
                let names = Set(inventory.names)
                self.previousDiskCounters = self.previousDiskCounters.filter { names.contains($0.key) }
                self.previousExternalDiskCounters = self.previousExternalDiskCounters.filter { names.contains($0.key) }
            }
        }
    }

    private func resolveDiskInventory(force: Bool) -> DiskInventory? {
        // Check registry identity even for unmounted media or BSD name reuse.
        // Mount, unmount and rename notifications also invalidate volume metadata.
        let ids = Self.mediaRegistryIDs()
        if force || ids == nil || ids != inventoryMediaIDs {
            guard let external = diskListReader("external"),
                  let internalDisks = diskListReader("internal") else {
                inventoryMediaIDs = nil
                return nil
            }
            cachedExternalEntries = external
            cachedInternalEntries = internalDisks
            inventoryMediaIDs = ids
        }
        let externalEntries = cachedExternalEntries
        let internalEntries = cachedInternalEntries
        let externalNames = Set(externalEntries.compactMap {
            ($0["DeviceIdentifier"] as? String).flatMap(wholeDiskIdentifier(from:))
        })
        let internalNames = Set(internalEntries.compactMap {
            ($0["DeviceIdentifier"] as? String).flatMap(wholeDiskIdentifier(from:))
        })
        return DiskInventory(
            names: internalNames.union(externalNames).sorted(),
            internalNames: internalNames.sorted(),
            externalInfo: detectExternalDisks(among: externalNames.sorted(), entries: externalEntries)
        )
    }

    private static func mediaRegistryIDs() -> Set<UInt64>? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMedia"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var ids: Set<UInt64> = []
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS else { return nil }
            ids.insert(id)
        }
        return IOIteratorIsValid(iterator) != 0 ? ids : nil
    }

    static func fetchPhysicalDiskListEntries(location: String) -> [[String: Any]]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = ["list", "-plist", location, "physical"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }

        do {
            try process.run()
        } catch {
            return nil
        }

        guard finished.wait(timeout: .now() + 3) == .success else {
            process.terminate()
            if finished.wait(timeout: .now() + 0.25) == .timedOut {
                Darwin.kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 0.25)
            }
            return nil
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard
            process.terminationStatus == 0,
            let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
            let dictionary = plist as? [String: Any],
            let disks = dictionary["AllDisksAndPartitions"] as? [[String: Any]]
        else {
            return nil
        }

        return disks
    }

    private struct ExternalDiskMetadata {
        let persistentID: String
        let displayName: String?
        let capacityBytes: UInt64?
        let availableBytes: UInt64?
    }

    private func externalMetadataByWholeDisk(entries: [[String: Any]]) -> [String: ExternalDiskMetadata] {
        var metadataByDisk: [String: ExternalDiskMetadata] = [:]
        for disk in entries {
            guard let identifier = disk["DeviceIdentifier"] as? String else { continue }
            guard let wholeDisk = wholeDiskIdentifier(from: identifier) else { continue }
            let partitions = disk["Partitions"] as? [[String: Any]] ?? []
            let preferredPartition = partitions.first { volumeName(from: $0) != nil }

            let uuid = (preferredPartition?["VolumeUUID"] as? String)
                ?? (preferredPartition?["DiskUUID"] as? String)
                ?? (disk["DiskUUID"] as? String)
                ?? identifier
            let capacity = (disk["Size"] as? NSNumber)?.uint64Value

            let available: UInt64?
            if let mountPoint = preferredPartition?["MountPoint"] as? String,
               let attributes = try? FileManager.default.attributesOfFileSystem(forPath: mountPoint),
               let free = attributes[.systemFreeSize] as? NSNumber {
                available = free.uint64Value
            } else {
                available = nil
            }

            metadataByDisk[wholeDisk] = ExternalDiskMetadata(
                persistentID: "volume:\(uuid.lowercased())",
                displayName: preferredPartition.flatMap(volumeName(from:)),
                capacityBytes: capacity,
                availableBytes: available
            )
        }

        return metadataByDisk
    }

    private func volumeName(from partition: [String: Any]) -> String? {
        guard
            let name = partition["VolumeName"] as? String,
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            name.localizedCaseInsensitiveCompare("EFI") != .orderedSame
        else {
            return nil
        }

        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func wholeDiskIdentifier(from identifier: String) -> String? {
        PhysicalDiskPolicy.wholeDiskIdentifier(from: identifier)
    }
}

final class GPUUsageReader {
    private let readStatistics: () -> [NSDictionary]

    init(readStatistics: @escaping () -> [NSDictionary] = GPUUsageReader.acceleratorStatistics) {
        self.readStatistics = readStatistics
    }

    func read() -> Double? {
        readStatistics().lazy.compactMap { statistics -> Double? in
            guard let number = statistics["Device Utilization %"] as? NSNumber,
                  CFGetTypeID(number) == CFNumberGetTypeID() else { return nil }
            let percent = number.doubleValue
            return (0...100).contains(percent) ? percent : nil
        }.max()
    }

    private static func acceleratorStatistics() -> [NSDictionary] {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS,
              iterator != 0 else { return [] }
        defer { IOObjectRelease(iterator) }

        var statistics: [NSDictionary] = []
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }

            if let counters = IORegistryEntryCreateCFProperty(
                service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? NSDictionary {
                statistics.append(counters)
            }
        }
        return IOIteratorIsValid(iterator) != 0 ? statistics : []
    }
}
