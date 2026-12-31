import XCTest
@testable import MacResourceBarCore

final class AppRankingTests: XCTestCase {
    @MainActor
    func testRankingIsExplicitAndDoesNotSaveItsSort() throws {
        let suite = "AppRankingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MenuBarPreferences(defaults: defaults)
        let model = MenuBarViewModel(preferences: preferences, startMonitoring: false)

        model.setAppSortOrder(.name)
        model.setActiveAppsOnly(true)
        model.selectRankingResource(.memory)
        XCTAssertNil(model.rankingResource)
        XCTAssertEqual(model.displayedAppSortOrder, .name)

        model.toggleResourceRanking()
        XCTAssertEqual(model.rankingResource, .cpu)
        XCTAssertEqual(model.displayedAppSortOrder, .cpuRate)
        XCTAssertTrue(model.usesActivityFilter)
        model.selectRankingResource(.memory)
        XCTAssertEqual(model.displayedAppSortOrder, .memoryRate)
        XCTAssertFalse(model.usesActivityFilter)
        XCTAssertEqual(preferences.appSortOrderRawValue, MenuBarViewModel.AppSortOrder.name.rawValue)

        model.toggleResourceRanking()
        XCTAssertNil(model.rankingResource)
        XCTAssertEqual(model.displayedAppSortOrder, .name)
        XCTAssertTrue(model.usesActivityFilter)
        XCTAssertTrue(model.activeAppsOnly)
    }

    @MainActor
    func testRankingUsesSelectedColumnAndClosesWithPanel() throws {
        let suite = "AppRankingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = MenuBarViewModel(preferences: MenuBarPreferences(defaults: defaults), startMonitoring: false)

        model.setAppSortOrder(.diskRate)
        model.setAppSearchText("Safari")
        model.toggleResourceRanking()
        XCTAssertEqual(model.rankingResource, .disk)
        model.selectRankingResource(.network)
        XCTAssertEqual(model.displayedAppSortOrder, .networkRate)
        model.setPopoverVisible(false)
        XCTAssertNil(model.rankingResource)
        XCTAssertEqual(model.displayedAppSortOrder, .diskRate)
        XCTAssertEqual(model.appSearchText, "Safari")
    }
}
