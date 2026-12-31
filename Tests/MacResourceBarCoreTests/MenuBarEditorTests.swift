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
}
