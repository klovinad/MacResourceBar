import XCTest
@testable import MacResourceBarCore

final class MenuBarEditorTests: XCTestCase {
    @MainActor
    func testReorderingAndHidingMetricsSurvivesReopeningSettings() throws {
        let suite = "MenuBarEditorTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MenuBarPreferences(defaults: defaults)
        preferences.trayMetricOrderRawValues = ["cpu", "memory", "network"]
        preferences.trayMetricRawValues = ["cpu", "memory"]
        let model = MenuBarViewModel(preferences: preferences, startMonitoring: false)

        model.toggleTrayMetric(.cpu)
        model.toggleTrayMetric(.memory)
        XCTAssertEqual(model.orderedVisibleTrayMetrics, [.memory], "Keep the last enabled metric")
        model.toggleTrayMetric(.network)
        model.moveTrayMetric(.network, relativeTo: .memory, insertAfter: false)
        XCTAssertEqual(model.orderedVisibleTrayMetrics, [.network, .memory])
        model.moveTrayMetric(.cpu, relativeTo: .memory, insertAfter: true)
        XCTAssertEqual(model.orderedVisibleTrayMetrics, [.network, .memory])

        let restored = MenuBarViewModel(preferences: preferences, startMonitoring: false)
        XCTAssertEqual(restored.orderedVisibleTrayMetrics, [.network, .memory])
        restored.toggleTrayMetric(.cpu)
        XCTAssertEqual(restored.orderedVisibleTrayMetrics, [.network, .memory, .cpu])
    }

    @MainActor
    func testGPUSelectionAndReadingsAcrossStyles() throws {
        let suite = "MacResourceBar.GPUTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MenuBarPreferences(defaults: defaults)
        preferences.trayMetricOrderRawValues = ["network", "cpu", "memory"]
        preferences.trayMetricRawValues = ["cpu", "memory"]
        let original = MenuBarViewModel(preferences: preferences, startMonitoring: false)
        XCTAssertEqual(original.orderedVisibleTrayMetrics, [.cpu, .memory])
        original.toggleTrayMetric(.gpu)
        let model = MenuBarViewModel(preferences: preferences, startMonitoring: false)
        XCTAssertEqual(model.orderedVisibleTrayMetrics, [.cpu, .gpu, .memory])

        let start = HistoryClock.now.addingTimeInterval(-30)
        var widths: [CGFloat] = []
        for (index, reading) in [0.0, 45.0, 100.0, nil].enumerated() {
            model.receive(SystemMetricsSample(
                timestamp: start.addingTimeInterval(Double(index * 10)), cpuUsagePercent: 21,
                gpuUsagePercent: reading, memoryUsagePercent: 74, compressedMemoryBytes: nil,
                swapUsedBytes: nil, memoryPressure: .normal, diskActivityMBPerSecond: nil,
                cpuTemperatureCelsius: nil, temperatureWasPolled: false, cpuIsWarmingUp: false,
                diskIsWarmingUp: false, externalActivities: []
            ))
            let value = reading.map { "\(Int($0))%" } ?? "N/A"
            let spoken = reading.map { "GPU \(Int($0)) percent" } ?? "GPU unavailable"
            XCTAssertEqual(model.formattedGPUUsage, value)
            XCTAssertTrue(model.menuBarAccessibilityComponents.contains(spoken))
            XCTAssertEqual(model.history.series[.gpu]?.last?.reading, reading.map(HistoryReading.measured) ?? .unavailable)
            for style in MenuBarViewModel.MenuBarLabelStyle.allCases {
                let items = model.menuBarDisplayComponents(for: style)
                XCTAssertEqual(items.count, 3)
                XCTAssertTrue(items[1].contains(value), "\(style) \(items)")
            }
            let entries = model.menuBarGraphicEntries(for: .twoLinesIcons)
            let layout = MenuBarGraphicRenderer.layout(entries: entries, style: .twoLinesIcons)
            widths.append(layout.size.width)
        }
        XCTAssertEqual(Set(widths).count, 1)
        model.toggleTrayMetric(.gpu)
        let reopened = MenuBarViewModel(preferences: preferences, startMonitoring: false)
        XCTAssertEqual(reopened.orderedVisibleTrayMetrics, [.cpu, .memory])
    }
}
