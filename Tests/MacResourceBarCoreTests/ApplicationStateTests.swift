import XCTest
@testable import MacResourceBarCore

final class ApplicationStateTests: XCTestCase {
    private func snapshot(name: String, pid: Int32, bundle: String?, cpu: Double = 0, ram: UInt64 = 0, disk: Double = 0, network: Double = 0, owner: String? = nil, available: AppResourceSnapshot.Metrics = .all) -> AppResourceSnapshot {
        AppResourceSnapshot(processName: name, pid: pid, pids: [pid], bundleIdentifier: bundle,
            icon: nil, cpuUsagePercent: cpu, ramBytes: ram, diskReadBytesPerSecond: disk,
            diskWriteBytesPerSecond: 0, downloadBytesPerSecond: network, uploadBytesPerSecond: 0,
            isApproximation: false, childProcessCount: 1,
            processIdentities: [pid: .init(pid: pid, startTimeMicroseconds: 1, executablePath: "/test/\(name)")],
            availableMetrics: available, owningAppName: owner)
    }

    @MainActor
    func testGroupingIncludesProvenDescendantsWithoutDoubleCounting() {
        let app = snapshot(name: "Editor", pid: 42, bundle: "test.editor", cpu: 10, ram: 100)
        let helper = snapshot(name: "renderer", pid: 43, bundle: "test.editor", cpu: 25, ram: 200, owner: "Editor")
        let other = snapshot(name: "Editor Helper", pid: 44, bundle: "test.other", cpu: 50)
        let lists = AppSnapshotFilterState(snapshots: [app, helper, other], searchText: "", resourceFilter: .all,
            threshold: 0, sortOrder: .cpuRate, customOrder: [], activeOnly: false, showHelperProcesses: false).snapshotLists
        XCTAssertEqual(lists.table.count, 2)
        let editor = lists.table.first { $0.bundleIdentifier == "test.editor" }
        XCTAssertEqual(editor?.cpuUsagePercent, 35)
        XCTAssertEqual(editor?.ramBytes, 300)
        XCTAssertEqual(editor?.pids, [42, 43])
        XCTAssertEqual(editor?.childProcessCount, 2)
        XCTAssertEqual(lists.table.reduce(0) { $0 + $1.cpuUsagePercent }, 85)
    }

    @MainActor
    func testHistoricalLeadersUseGroupedMeasurementsAcrossAllApps() {
        let rows = [
            snapshot(name: "Writer", pid: 41, bundle: "test.writer", cpu: 70, disk: 100),
            snapshot(name: "Child", pid: 42, bundle: "test.writer", cpu: 90, disk: 400, owner: "Writer"),
            snapshot(name: "Other", pid: 43, bundle: "test.other", cpu: 110, disk: 999, network: 300, available: [.cpu, .network])
        ]
        let groups = AppSnapshotFilterState(snapshots: rows, searchText: "Other", resourceFilter: .network,
            threshold: 10_000, sortOrder: .name, customOrder: [], activeOnly: true, showHelperProcesses: false).groupedSnapshots()
        let local = AppMeasurement.leaders(in: groups, networkOnly: false)
        XCTAssertEqual(local[.cpu], HistoryLeader(name: "Writer", value: 160))
        XCTAssertEqual(local[.disk], HistoryLeader(name: "Writer", value: 500))
        XCTAssertNil(local[.network])
        let network = AppMeasurement.leaders(in: groups, networkOnly: true)
        XCTAssertEqual(network[.network], HistoryLeader(name: "Other", value: 300))
        XCTAssertNil(network[.cpu])
    }

    @MainActor
    func testLoadSearchAndMemorySortIncludeIdleApplicationsWithoutLosingMinimum() {
        let quiet = snapshot(name: "Idle Editor", pid: 40, bundle: "test.idle", ram: 12 << 30)
        let busy = snapshot(name: "Encoder", pid: 41, bundle: "test.busy", cpu: 800, ram: 1 << 30)
        let other = snapshot(name: "Browser", pid: 42, bundle: "test.reader", cpu: 100, ram: 2 << 30)
        func names(_ order: MenuBarViewModel.AppSortOrder, _ query: String = "", minimum: Double = 0) -> [String] {
            AppSnapshotFilterState(snapshots: [other, quiet, busy], searchText: query,
                resourceFilter: .memory, threshold: minimum, sortOrder: order,
                customOrder: [], activeOnly: true, showHelperProcesses: false).filteredSnapshots.map(\.displayName)
        }
        XCTAssertEqual(names(.totalRate), ["Encoder", "Browser"])
        XCTAssertEqual(names(.memoryRate), ["Idle Editor", "Browser", "Encoder"])
        XCTAssertEqual(names(.totalRate, " edITor "), ["Idle Editor"])
        XCTAssertEqual(names(.totalRate, "   "), ["Encoder", "Browser"])
        XCTAssertTrue(names(.totalRate, "Editor", minimum: 13 * 1_073_741_824).isEmpty)
        XCTAssertEqual(names(.cpuRate), ["Encoder", "Browser"])
    }

    @MainActor
    func testMinimumWorksWithAllAndActiveIgnoresIdleMemory() {
        let quiet = snapshot(name: "Quiet", pid: 42, bundle: "test.quiet", ram: 4_000_000_000)
        let active = snapshot(name: "Active", pid: 43, bundle: "test.active", cpu: 20, ram: 32_000_000)
        func filter(_ metric: MenuBarViewModel.AppResourceFilter, threshold: Double, activeOnly: Bool) -> [AppResourceSnapshot] {
            AppSnapshotFilterState(snapshots: [quiet, active], searchText: "", resourceFilter: metric,
                threshold: threshold, sortOrder: .cpuRate, customOrder: [], activeOnly: activeOnly, showHelperProcesses: true).filteredSnapshots
        }
        XCTAssertEqual(filter(.cpu, threshold: 10, activeOnly: false).map(\.displayName), ["Active"])
        XCTAssertEqual(filter(.memory, threshold: 0, activeOnly: true).map(\.displayName), ["Active"])
    }

    @MainActor
    func testUnavailableGroupMetricDoesNotBecomeAReportedZero() {
        let app = snapshot(name: "Editor", pid: 42, bundle: "test.editor", available: [.memory, .network])
        let helper = snapshot(name: "Helper", pid: 43, bundle: "test.editor", owner: "Editor")
        let group = AppSnapshotFilterState(snapshots: [app, helper], searchText: "", resourceFilter: .all,
            threshold: 0, sortOrder: .name, customOrder: [], activeOnly: false, showHelperProcesses: false).tableSnapshots.first
        XCTAssertEqual(group?.availableMetrics, [.memory, .network])
    }

    func testPartialTrafficKeepsMeasuredBytesAndNeverInventsAnIdleLeader() throws {
        let missing = snapshot(name: "Child", pid: 43, bundle: "test.app", network: 999,
                               owner: "Editor", available: [.memory])
        for rate in [0.0, 250.0] {
            let app = snapshot(name: "Editor", pid: 42, bundle: "test.app", network: rate)
            let state = AppSnapshotFilterState(snapshots: [app, missing], searchText: "", resourceFilter: .all,
                threshold: 0, sortOrder: .name, customOrder: [], activeOnly: false, showHelperProcesses: false)
            let group = try XCTUnwrap(state.groupedSnapshots().first)
            XCTAssertEqual(group.networkBytesPerSecond, rate)
            XCTAssertFalse(group.availableMetrics.contains(.network))
            let leader = AppMeasurement.leaders(in: [group], networkOnly: true)[.network]
            if rate == 0 {
                XCTAssertNil(leader)
            } else {
                XCTAssertEqual(leader?.value, rate)
                XCTAssertEqual(leader?.partial, true)
            }
        }
    }

    @MainActor
    func testSettingsPersistAcrossModelReloadWithIsolatedDefaults() throws {
        let suite = "MacResourceBar.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MenuBarPreferences(defaults: defaults)
        let first = MenuBarViewModel(preferences: preferences, startMonitoring: false)
        first.setMenuBarLabelStyle(.mini)
        first.setAppResourceFilter(.cpu)
        first.setAppDisplayThreshold(25)
        first.setActiveAppsOnly(false)
        first.moveTrayMetricToEnd(.cpu)
        first.setAppSearchText("temporary search")
        let expectedOrder = first.trayMetricOrder
        let reloaded = MenuBarViewModel(preferences: MenuBarPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))), startMonitoring: false)
        XCTAssertEqual(reloaded.menuBarLabelStyle, .mini)
        XCTAssertEqual(reloaded.appResourceFilter, .cpu)
        XCTAssertEqual(reloaded.appDisplayThresholdBytesPerSecond, 25)
        XCTAssertEqual(reloaded.trayMetricOrder, expectedOrder)
        XCTAssertFalse(reloaded.activeAppsOnly)
        XCTAssertEqual(reloaded.appSearchText, "")
    }

    @MainActor
    func testDisconnectedDisksHideAcrossStylesAndReturnWithoutLosingSelection() throws {
        let suite = "MacResourceBar.disk-presence.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MenuBarPreferences(defaults: defaults)
        preferences.trayMetricRawValues = ["cpu", "externalDisk", "network"]
        preferences.trayMetricOrderRawValues = ["cpu", "externalDisk", "network"]
        preferences.externalDiskSelectionModeRawValue = "selected"
        preferences.selectedExternalDiskIDs = ["volume-a", "volume-b"]
        func disk(_ id: String, bsd: String, available: Bool = true) -> ExternalDiskActivity {
            .init(bsdName: bsd, persistentID: id, displayName: id == "volume-a" ? "Backup" : "Media",
                  readBytesPerSecond: 0, writeBytesPerSecond: 0, activityIsAvailable: available,
                  isMemoryCard: false, capacityBytes: nil, availableBytes: nil)
        }
        let model = MenuBarViewModel(preferences: preferences, startMonitoring: false)
        for style in MenuBarViewModel.MenuBarLabelStyle.allCases {
            model.setMenuBarLabelStyle(style)
            // Text styles combine unavailable network directions into one slot.
            let baseCount = style.graphicStyle == nil ? 2 : 3
            model.applyExternalDiskSample([disk("volume-a", bsd: "disk4"), disk("volume-b", bsd: "disk5")])
            XCTAssertEqual(model.menuBarDisplaySlots(for: style).count, baseCount + 2)
            model.applyExternalDiskSample([disk("volume-b", bsd: "disk5")])
            XCTAssertEqual(model.menuBarDisplaySlots(for: style).count, baseCount + 1)
            XCTAssertFalse(model.menuBarAccessibilityComponents.contains { $0.contains("Backup") })
            model.applyExternalDiskSample([])
            XCTAssertEqual(model.menuBarDisplaySlots(for: style).count, baseCount)
            XCTAssertEqual(model.orderedVisibleTrayMetrics, [.cpu, .network])
            XCTAssertFalse(model.menuBarTitle.contains("EXT"))
            XCTAssertEqual(preferences.selectedExternalDiskIDs, ["volume-a", "volume-b"])
            // The same physical selection returns even with a new BSD identifier.
            model.applyExternalDiskSample([disk("volume-a", bsd: "disk9", available: false)])
            XCTAssertEqual(model.orderedVisibleTrayMetrics, [.cpu, .externalDisk, .network])
            XCTAssertEqual(model.menuBarDisplaySlots(for: style).count, baseCount + 1)
            XCTAssertTrue(model.menuBarAccessibilityComponents.contains { $0 == "Backup unavailable" })
            model.applyExternalDiskSample([disk("volume-a", bsd: "disk9")])
            XCTAssertFalse(model.menuBarAccessibilityComponents.contains { $0 == "Backup unavailable" })
        }
        let reloaded = MenuBarViewModel(preferences: preferences, startMonitoring: false)
        reloaded.applyExternalDiskSample([disk("volume-b", bsd: "disk8")])
        XCTAssertEqual(reloaded.externalDiskActivities.map(\.persistentID), ["volume-b"])
        XCTAssertEqual(reloaded.selectedExternalDiskIDs, ["volume-a", "volume-b"])
    }

    @MainActor
    func testOnlyExternalDisksKeepAccessibleFallbackUntilConnected() throws {
        let suite = "MacResourceBar.disk-fallback.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MenuBarPreferences(defaults: defaults)
        preferences.trayMetricRawValues = ["externalDisk"]
        preferences.externalDiskSelectionModeRawValue = "all"
        let model = MenuBarViewModel(preferences: preferences, startMonitoring: false)
        for style in MenuBarViewModel.MenuBarLabelStyle.allCases {
            XCTAssertEqual(model.menuBarDisplaySlots(for: style).map(\.id), ["status-item-fallback"])
        }
        XCTAssertEqual(model.menuBarAccessibilityComponents, ["MacResourceBar, no selected external disks connected"])
        XCTAssertTrue(model.trayMetricEnabled(.externalDisk))
        model.applyExternalDiskSample([.init(bsdName: "disk4", persistentID: "volume-a", displayName: "Backup",
            readBytesPerSecond: 0, writeBytesPerSecond: 0, activityIsAvailable: false,
            isMemoryCard: false, capacityBytes: nil, availableBytes: nil)])
        XCTAssertEqual(model.orderedVisibleTrayMetrics, [.externalDisk])
        model.applyExternalDiskSample([])
        XCTAssertTrue(model.orderedVisibleTrayMetrics.isEmpty)
        XCTAssertTrue(model.trayMetricEnabled(.externalDisk))
    }

    func testSlowDiskInventoryDoesNotBlockSystemSampling() {
        let sampled = expectation(description: "CPU and memory remain live while inventory waits")
        sampled.assertForOverFulfill = false
        let monitor = SystemMetricsMonitor(diskListReader: { _ in
            Thread.sleep(forTimeInterval: 2)
            return []
        })
        monitor.onSample = { sample in
            if sample.cpuUsagePercent != nil, sample.memoryUsagePercent != nil { sampled.fulfill() }
        }
        monitor.start()
        wait(for: [sampled], timeout: 2.8)
        monitor.stop()
    }
}
