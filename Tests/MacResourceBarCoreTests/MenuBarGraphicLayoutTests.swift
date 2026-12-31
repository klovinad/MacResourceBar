import AppKit
import XCTest
@testable import MacResourceBarCore

final class MenuBarGraphicLayoutTests: XCTestCase {
    @MainActor
    func testNativeStatusImageHasVisibleInkAtBothDisplayDensities() throws {
        let layout = MenuBarGraphicRenderer.layout(entries: [gauge("cpu"), gauge("ram")], style: .twoLinesIcons)
        let image = MenuBarGraphicRenderer.image(for: layout)
        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(image.size, layout.size)
        let reps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        XCTAssertEqual(reps.map(\.pixelsHigh).sorted(), [22, 44])
        for rep in reps {
            let colors = (0..<rep.pixelsHigh).flatMap { y in
                (0..<rep.pixelsWide).compactMap { rep.colorAt(x: $0, y: y)?.alphaComponent }
            }
            XCTAssertGreaterThan(colors.max() ?? 0, 0.8)
            XCTAssertEqual(colors.min(), 0)
        }
    }

    @MainActor
    private func pixels(_ image: NSImage) throws -> [Data] {
        try image.representations.map {
            let rep = try XCTUnwrap($0 as? NSBitmapImageRep)
            return Data(bytes: try XCTUnwrap(rep.bitmapData), count: rep.bytesPerRow * rep.pixelsHigh)
        }
    }

    @MainActor
    func testChangingDigitsAndLabelsMatchFreshRenderingAtBothScales() throws {
        for style in [MenuBarGraphicRenderer.Style.twoLines, .twoLinesCompact, .twoLinesIcons] {
            func entries(_ label: String, _ value: String) -> [MenuBarGraphicEntry] {
                [gauge("cpu", value: value), MenuBarGraphicEntry(
                    id: "disk", label: label, value: "1M", widthTemplate: "999M",
                    symbolName: "externaldrive", showsLabelWithIcon: true)]
            }
            func render(_ label: String, _ value: String) throws -> [Data] {
                let layout = MenuBarGraphicRenderer.layout(entries: entries(label, value), style: style)
                return try pixels(MenuBarGraphicRenderer.image(for: layout))
            }
            let initial = try render("A", "100%")
            let updated = try render("A", "0%")
            let renamed = try render("B", "0%")
            XCTAssertNotEqual(initial, updated)
            XCTAssertNotEqual(renamed, updated)
            XCTAssertEqual(try render("A", "0%"), updated)
            XCTAssertEqual(try render("A", "100%"), initial)
        }
    }

    private func gauge(_ id: String, value: String = "48%") -> MenuBarGraphicEntry {
        .init(id: id, label: id.uppercased(), value: value, widthTemplate: "100%", symbolName: "cpu")
    }

    @MainActor
    func testLiveDigitsAndUnavailableValuesKeepColumnPositions() {
        for style in [MenuBarGraphicRenderer.Style.twoLines, .twoLinesCompact, .twoLinesIcons, .icons] {
            let initial = MenuBarGraphicRenderer.layout(entries: [gauge("cpu"), gauge("ram"), gauge("temp")], style: style)
            for value in ["0%", "100%", "N/A"] {
                let changed = MenuBarGraphicRenderer.layout(entries: [gauge("cpu", value: value), gauge("ram"), gauge("temp")], style: style)
                XCTAssertEqual(changed.size, initial.size)
                XCTAssertEqual(changed.columns.map(\.x), initial.columns.map(\.x))
            }
        }
    }

    @MainActor
    func testSettingsPreviewKeepsAllColumnsAndBothNetworkDirectionsWhenWrapping() {
        let network = ["download", "upload"].map {
            MenuBarGraphicEntry(id: $0, label: $0 == "download" ? "↓" : "↑", value: "39.8M",
                                widthTemplate: "1023.9M", symbolName: nil, pairID: "network")
        }
        let disks = (0..<12).map {
            MenuBarGraphicEntry(id: "disk-\($0)", label: "SAN", value: "0B", widthTemplate: "1023.9M",
                                symbolName: "externaldrive", showsLabelWithIcon: true)
        }
        let entries = [gauge("temp"), gauge("cpu"), gauge("ram")] + disks + network
        for style in [MenuBarGraphicRenderer.Style.twoLines, .twoLinesCompact, .twoLinesIcons, .icons] {
            let full = MenuBarGraphicRenderer.layout(entries: entries, style: style, maximumWidth: .greatestFiniteMagnitude)
            let exact = MenuBarGraphicRenderer.previewRows(entries: entries, style: style, width: full.size.width)
            XCTAssertEqual(exact, [full])
            for width in [245, 260, full.size.width - 1] {
                let rows = MenuBarGraphicRenderer.previewRows(entries: entries, style: style, width: width)
                XCTAssertGreaterThan(rows.count, 1)
                XCTAssertTrue(rows.allSatisfy { $0.size.width <= width && $0.hiddenCount == 0 })
                XCTAssertEqual(rows.flatMap(\.columns).map(\.entries), full.columns.map(\.entries))
                XCTAssertEqual(rows.last?.columns.last?.entries, network)
            }
        }
    }

    @MainActor
    func testOddMetricCountAndOverflowKeepNetworkDirectionsTogether() {
        let network = ["download", "upload"].map {
            MenuBarGraphicEntry(id: $0, label: $0 == "download" ? "↓" : "↑", value: "28 MB/s",
                                widthTemplate: "999+ MB/s", symbolName: "arrow.down", pairID: "network")
        }
        let entries = [gauge("cpu")] + network + [gauge("ram"), gauge("temp")]
        let full = MenuBarGraphicRenderer.layout(entries: entries, style: .twoLines)
        XCTAssertEqual(full.columns.map { $0.entries.map(\.id) }, [["cpu"], ["download", "upload"], ["ram", "temp"]])
        for style in [MenuBarGraphicRenderer.Style.twoLines, .twoLinesCompact, .twoLinesIcons, .icons] {
            for width in [28.0, 80, 140, 240] {
                let layout = MenuBarGraphicRenderer.layout(entries: entries, style: style, maximumWidth: width)
                let shown = layout.columns.flatMap(\.entries).filter { $0.id != "overflow" }
                XCTAssertLessThanOrEqual(layout.size.width, width)
                XCTAssertEqual(shown.contains { $0.id == "download" }, shown.contains { $0.id == "upload" })
                XCTAssertEqual(shown.count + layout.hiddenCount, entries.count)
                XCTAssertEqual(shown.map(\.id), Array(entries.prefix(shown.count)).map(\.id))
            }
        }
    }

    @MainActor
    func testGraphicStylesReloadAndKeepWarmupDistinctFromZero() throws {
        let suite = "MacResourceBar.graphic-tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MenuBarPreferences(defaults: defaults)
        preferences.trayMetricRawValues = ["cpu", "memory", "network"]
        preferences.trayMetricOrderRawValues = ["cpu", "memory", "network"]
        for style in [MenuBarViewModel.MenuBarLabelStyle.twoLines, .twoLinesCompact, .twoLinesIcons, .icons] {
            MenuBarViewModel(preferences: preferences, startMonitoring: false).setMenuBarLabelStyle(style)
            let reloaded = MenuBarViewModel(preferences: preferences, startMonitoring: false)
            XCTAssertEqual(reloaded.menuBarLabelStyle, style)
            let entries = reloaded.menuBarGraphicEntries(for: style)
            XCTAssertEqual(entries.map(\.id), ["cpu", "memory", "network-download", "network-upload"])
            XCTAssertTrue(entries.allSatisfy { $0.value == "N/A" })
            XCTAssertTrue(reloaded.menuBarAccessibilityComponents.allSatisfy { $0.contains("unavailable") })
        }
    }

    func testBothTrayFormatsDistinguishMissingFromIdleAcrossUnitBoundaries() {
        for short in [false, true] {
            for missing in [Double.nan, .infinity, -.infinity] {
                XCTAssertEqual(ByteRateFormatter.twoLineMenuRate(for: missing, shortUnits: short), "N/A")
            }
            XCTAssertEqual(ByteRateFormatter.twoLineMenuRate(for: 0, shortUnits: short), short ? "0B" : "0.0B/s")
            let suffixes = short ? ["K", "M", "G", "T"] : ["KB/s", "MB/s", "GB/s", "TB/s"]
            var scale = 1.0
            for suffix in suffixes {
                let text = ByteRateFormatter.twoLineMenuRate(for: 1023.96 * scale, shortUnits: short)
                XCTAssertEqual(text, (short ? "1" : "1.0") + suffix)
                scale *= 1024
            }
            let cap = 1023.95 * scale
            XCTAssertFalse(ByteRateFormatter.twoLineMenuRate(for: cap.nextDown, shortUnits: short).contains("+"))
            for value in [cap, cap.nextUp, 1024 * scale] {
                XCTAssertEqual(ByteRateFormatter.twoLineMenuRate(for: value, shortUnits: short),
                               short ? "1024+T" : "1024+TB/s")
            }
        }
    }

    func testShortRatesPreserveTenthsAndPromoteRoundedUnits() {
        let mb: Double = 1024 * 1024
        let examples: [(Double, String)] = [(0.0, "0B"), (-1, "0B"), (67.9 * mb, "67.9M"),
            (326.6 * mb, "326.6M"), (1023.94 * 1024, "1023.9K"),
            (1023.96 * 1024, "1M"), (1.2 * mb * 1024, "1.2G"),
            (Double.greatestFiniteMagnitude, "1024+T"), (.infinity, "N/A"), (.nan, "N/A")]
        for (bytes, expected) in examples {
            XCTAssertEqual(ByteRateFormatter.twoLineMenuRate(for: bytes, shortUnits: true), expected)
        }
        XCTAssertEqual(ByteRateFormatter.twoLineMenuRate(for: 326.6 * mb, shortUnits: false), "326.6MB/s")
    }

    @MainActor
    func testTwoLineVariantsKeepAllEightValuesAndFixedColumnsAcrossUnits() {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        func width(_ text: String) -> CGFloat {
            NSAttributedString(string: text, attributes: [.font: font]).size().width
        }
        var widths: [CGFloat] = []
        for style in [MenuBarGraphicRenderer.Style.twoLines, .twoLinesCompact, .twoLinesIcons] {
            let short = style != .twoLines
            func entries(bytes: Double, missing: Bool = false, percent: String = "8%") -> [MenuBarGraphicEntry] {
                let rate = missing ? "N/A" : ByteRateFormatter.twoLineMenuRate(for: bytes, shortUnits: short)
                let template = short ? "1023.9M" : "1023.9MB/s"
                return [
                    .init(id: "temp", label: "Temp", value: missing ? "N/A" : "100°", widthTemplate: "100°", symbolName: "thermometer.medium"),
                    gauge("cpu", value: missing ? "N/A" : percent),
                    gauge("ram", value: missing ? "N/A" : percent),
                    .init(id: "disk", label: "Disk", value: rate, widthTemplate: template, symbolName: "internaldrive"),
                    .init(id: "backup", label: "BAC", value: rate, widthTemplate: template, symbolName: "externaldrive", showsLabelWithIcon: true),
                    .init(id: "sandisk", label: "SAN", value: rate, widthTemplate: template, symbolName: "externaldrive", showsLabelWithIcon: true),
                    .init(id: "download", label: "↓", value: rate, widthTemplate: template, symbolName: "arrow.down", pairID: "network"),
                    .init(id: "upload", label: "↑", value: rate, widthTemplate: template, symbolName: "arrow.up", pairID: "network")
                ]
            }
            let initial = MenuBarGraphicRenderer.layout(entries: entries(bytes: 0), style: style)
            XCTAssertEqual(initial.columns.map { $0.entries.map(\.id) },
                [["temp", "cpu"], ["ram", "disk"], ["backup", "sandisk"], ["download", "upload"]])
            XCTAssertEqual(initial.hiddenCount, 0)
            widths.append(initial.size.width)
            let rates = (0...4).flatMap { unit in
                [0.0, 9.6, 326.6, 1023.94, 1023.96].map { $0 * pow(1024, Double(unit)) }
            } + [Double.greatestFiniteMagnitude, .nan]
            for bytes in rates {
                let updated = MenuBarGraphicRenderer.layout(entries: entries(bytes: bytes, percent: "100%"), style: style)
                XCTAssertEqual(updated.size, initial.size)
                XCTAssertEqual(updated.columns.map(\.x), initial.columns.map(\.x))
                XCTAssertEqual(updated.columns.map(\.width), initial.columns.map(\.width))
                for column in updated.columns {
                    let valueSpace = column.width - column.labelWidth - (column.labelWidth > 0 ? 3 : 0)
                    for entry in column.entries {
                        XCTAssertLessThanOrEqual(width(entry.value), valueSpace)
                        if style == .twoLinesIcons {
                            let frames = MenuBarGraphicRenderer.twoLineFrames(for: entry, column: column, style: style)
                            XCTAssertGreaterThanOrEqual(frames.valueX, column.x)
                            XCTAssertEqual(frames.labelX - (frames.valueX + ceil(width(entry.value))), 3, accuracy: 0.01)
                            XCTAssertLessThanOrEqual(frames.labelX + column.labelWidth, column.x + column.width)
                        }
                    }
                }
            }
            let unavailable = MenuBarGraphicRenderer.layout(entries: entries(bytes: 0, missing: true), style: style)
            XCTAssertEqual(unavailable.size, initial.size)
            XCTAssertEqual(unavailable.columns.map(\.x), initial.columns.map(\.x))
        }
        XCTAssertLessThan(widths[1], widths[0])
        XCTAssertLessThan(widths[2], widths[1])
    }
}
