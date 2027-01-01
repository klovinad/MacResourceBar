import AppKit
import XCTest
@testable import MacResourceBarCore

final class MenuBarGraphicLayoutTests: XCTestCase {
    @MainActor
    func testStyleChoicesAndMigrationPreserveRowCountAndMetricOrder() throws {
        let suite = "MacResourceBar.styles.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MenuBarPreferences(defaults: defaults)
        let metrics = ["memory", "cpu", "network"]
        preferences.trayMetricRawValues = metrics
        preferences.trayMetricOrderRawValues = metrics
        typealias Style = MenuBarViewModel.MenuBarLabelStyle
        XCTAssertEqual(Style.allCases.map(\.label), ["Labels above values", "Letters"])
        let cases: [(String?, Style)] = [
            (nil, .twoLinesIcons), ("unknown", .twoLinesIcons),
            ("twoLines", .twoLinesIcons), ("twoLinesCompact", .twoLinesIcons),
            ("icons", .letters), ("full", .letters), ("compact", .letters), ("mini", .letters),
            ("twoLinesIcons", .twoLinesIcons), ("letters", .letters)
        ]
        for (stored, expected) in cases {
            preferences.menuBarLabelStyleRawValue = stored
            let model = MenuBarViewModel(preferences: preferences, startMonitoring: false)
            XCTAssertEqual(model.menuBarLabelStyle, expected, stored ?? "new install")
            XCTAssertEqual(model.orderedVisibleTrayMetrics, [.memory, .cpu, .network])
            if let stored, stored != "unknown" {
                XCTAssertEqual(preferences.menuBarLabelStyleRawValue, expected.rawValue)
            }
        }
        let model = MenuBarViewModel(preferences: preferences, startMonitoring: false)
        model.moveMenuBarLabelStyle(.left)
        model.moveMenuBarLabelStyle(.left)
        XCTAssertEqual(model.menuBarLabelStyle, .twoLinesIcons)
        model.moveMenuBarLabelStyle(.right)
        model.moveMenuBarLabelStyle(.right)
        XCTAssertEqual(model.menuBarLabelStyle, .letters)
        XCTAssertEqual(preferences.menuBarLabelStyleRawValue, "letters")
    }

    @MainActor
    func testLettersUseOneLargeRowWithoutChangingTheSavedMetricsOrOtherStyles() throws {
        let suite = "MacResourceBar.letters.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MenuBarPreferences(defaults: defaults)
        let metrics = ["cpuTemp", "cpu", "gpu", "memory", "disk", "externalDisk", "network"]
        preferences.trayMetricOrderRawValues = metrics
        preferences.trayMetricRawValues = metrics
        preferences.menuBarLabelStyleRawValue = "twoLinesIcons"
        let model = MenuBarViewModel(preferences: preferences, startMonitoring: false)
        func drive(_ number: Int, _ name: String, _ speed: Double) -> ExternalDiskActivity {
            ExternalDiskActivity(bsdName: "disk\(number)", persistentID: "test-\(number)", displayName: name,
                readBytesPerSecond: speed * 1_048_576, writeBytesPerSecond: 0, activityIsAvailable: true,
                isMemoryCard: false, capacityBytes: nil, availableBytes: nil)
        }
        let san = drive(7, "SAN", 0)
        model.applyExternalDiskSample([san])
        let original = model.menuBarGraphicEntries(for: .twoLinesIcons)
        let spoken = model.menuBarAccessibilityComponents
        model.setMenuBarLabelStyle(.letters)
        let entries = model.menuBarGraphicEntries(for: .letters)
        let layout = MenuBarGraphicRenderer.layout(entries: entries, style: .letters)
        XCTAssertEqual(layout.style, .letters)
        XCTAssertEqual(layout.columns.map { $0.entries.map(\.label) },
                       [["T"], ["C"], ["G"], ["R"], ["D"], ["S"], ["↓", "↑"]])
        XCTAssertEqual(entries.map(\.value), original.map(\.value))
        XCTAssertEqual(model.menuBarAccessibilityComponents, spoken)
        XCTAssertEqual(layout.hiddenCount, 0)
        XCTAssertEqual(layout.size.height, 22)
        model.applyExternalDiskSample([drive(7, "SAN", 1023)])
        let peak = MenuBarGraphicRenderer.layout(entries: model.menuBarGraphicEntries(for: .letters), style: .letters)
        XCTAssertEqual(peak.columns.map(\.x), layout.columns.map(\.x))
        XCTAssertEqual(peak.columns[5].entries.last?.value, "1023M")
        model.applyExternalDiskSample([san, drive(8, "SSD", 23.4), drive(9, "Data", 100)])
        let disks = model.menuBarGraphicEntries(for: .letters).filter { $0.symbolName == "externaldrive" }
        XCTAssertEqual(Set(disks.map(\.label)), ["S7", "S8", "D9"])
        model.applyExternalDiskSample([san])
        model.setMenuBarLabelStyle(.twoLinesIcons)
        XCTAssertEqual(model.menuBarGraphicEntries(for: model.menuBarLabelStyle), original)
        XCTAssertEqual(preferences.trayMetricRawValues, metrics)
    }

    @MainActor
    func testLettersRenderLargeOnOneBaselineAtBothDisplayScales() throws {
        let entries = [MenuBarGraphicEntry(id: "cpuTemp", label: "T", value: "71°",
                                           widthTemplate: "100°", symbolName: "thermometer.medium"),
                       MenuBarGraphicEntry(id: "cpu", label: "C", value: "100%",
                                           widthTemplate: "100%", symbolName: "cpu")]
        let layout = MenuBarGraphicRenderer.layout(entries: entries, style: .letters)
        let image = MenuBarGraphicRenderer.image(for: layout)
        let reps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        XCTAssertEqual(Set(reps.map(\.pixelsHigh)), [22, 44])
        for rep in reps {
            let scale = rep.pixelsHigh / 22
            let rows = (0..<rep.pixelsHigh).filter { y in
                (0..<rep.pixelsWide).contains { x in
                    (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3
                }
            }
            let top = try XCTUnwrap(rows.first)
            let bottom = try XCTUnwrap(rows.last)
            XCTAssertGreaterThanOrEqual(bottom - top + 1, 10 * scale)
            XCTAssertGreaterThanOrEqual(top, 3 * scale)
            XCTAssertLessThan(bottom, 19 * scale)
        }
    }

    @MainActor
    func testStackedLabelsKeepSavedStyleAndAllFourDriveNames() throws {
        let suite = "MacResourceBar.stack-tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MenuBarPreferences(defaults: defaults)
        preferences.menuBarLabelStyleRawValue = "twoLinesIcons"
        let model = MenuBarViewModel(preferences: preferences, startMonitoring: false)
        XCTAssertEqual(model.menuBarLabelStyle.label, "Labels above values")
        let disks = ["SAN", "BAC", "SSD", "WOR"].map {
            MenuBarGraphicEntry(id: $0, label: $0, value: "1023M", widthTemplate: ByteRateFormatter.iconRateTemplate,
                                symbolName: "externaldrive")
        }
        let network = ["↓", "↑"].map {
            MenuBarGraphicEntry(id: $0, label: $0, value: "0B", widthTemplate: ByteRateFormatter.iconRateTemplate,
                                symbolName: nil, pairID: "network")
        }
        let entries = [gauge("ram")] + disks + network + [gauge("cpu")]
        let layout = MenuBarGraphicRenderer.layout(entries: entries, style: .twoLinesIcons)
        XCTAssertEqual(layout.columns.map { $0.entries.map(\.label) },
                       [["RAM"], ["SAN"], ["BAC"], ["SSD"], ["WOR"], ["↓", "↑"], ["CPU"]])
        XCTAssertEqual(layout.columns.map(\.stacksLabel), [true, true, true, true, true, false, true])
        XCTAssertEqual(layout.hiddenCount, 0)
        let split = ["SANR", "SANW"].map {
            MenuBarGraphicEntry(id: $0, label: $0, value: "0B", widthTemplate: ByteRateFormatter.iconRateTemplate,
                                symbolName: nil, pairID: "external-1")
        }
        let wrapped = MenuBarGraphicRenderer.previewRows(entries: disks + split + network, style: .twoLinesIcons, width: 72)
        XCTAssertEqual(wrapped.flatMap(\.columns).map(\.entries), disks.map { [$0] } + [split, network])
        XCTAssertTrue(wrapped.allSatisfy { $0.size.width <= 72 && $0.hiddenCount == 0 })
    }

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
        for style in MenuBarViewModel.MenuBarLabelStyle.allCases {
            func entries(_ label: String, _ value: String) -> [MenuBarGraphicEntry] {
                [gauge("cpu", value: value), MenuBarGraphicEntry(
                    id: "disk", label: label, value: "1M", widthTemplate: "999M",
                    symbolName: "externaldrive")]
            }
            func render(_ label: String, _ value: String) throws -> [Data] {
                let layout = MenuBarGraphicRenderer.layout(entries: entries(label, value), style: style)
                return try pixels(MenuBarGraphicRenderer.image(for: layout))
            }
            if style == .twoLinesIcons {
                XCTAssertEqual(try render("San", "100%"), try render("SAN", "100%"))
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
        for style in MenuBarViewModel.MenuBarLabelStyle.allCases {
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
                                symbolName: "externaldrive")
        }
        let entries = [gauge("temp"), gauge("cpu"), gauge("ram")] + disks + network
        for style in MenuBarViewModel.MenuBarLabelStyle.allCases {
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
        let full = MenuBarGraphicRenderer.layout(entries: entries, style: .twoLinesIcons)
        XCTAssertEqual(full.columns.map { $0.entries.map(\.id) }, [["cpu"], ["download", "upload"], ["ram"], ["temp"]])
        for style in MenuBarViewModel.MenuBarLabelStyle.allCases {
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
        for style in MenuBarViewModel.MenuBarLabelStyle.allCases {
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

    func testIconTrayRoundsOnceAndKeepsTenthsBelowOneHundred() {
        let units = ["B", "K", "M", "G", "T"]
        for (index, unit) in units.enumerated() {
            let scale = pow(1024, Double(index))
            for (input, text) in [(9.9, "9.9"), (10, "10.0"), (10.1, "10.1"),
                                  (99.94, "99.9"), (99.95, "100"), (100, "100"),
                                  (100.49, "100"), (100.5, "101"), (326.6, "327"), (999.9, "1000"),
                                  (999.96, "1000"), (1000, "1000"), (1000.49, "1000"),
                                  (1000.5, "1001"), (1020.9, "1021"), (1023.4, "1023")] {
                XCTAssertEqual(ByteRateFormatter.iconMenuRate(for: input * scale), text + unit)
            }
            let next = index == 4 ? "1024T" : "1.0" + units[index + 1]
            XCTAssertEqual(ByteRateFormatter.iconMenuRate(for: 1023.96 * scale), next)
        }
        let petabyte = pow(1024.0, 5.0)
        XCTAssertEqual(ByteRateFormatter.iconMenuRate(for: petabyte.nextDown), "1024T")
        XCTAssertEqual(ByteRateFormatter.iconMenuRate(for: petabyte), "≥1P")
        XCTAssertEqual(ByteRateFormatter.iconMenuRate(for: .greatestFiniteMagnitude), "≥1P")
        for missing in [Double.nan, .infinity, -.infinity] {
            XCTAssertEqual(ByteRateFormatter.iconMenuRate(for: missing), "N/A")
        }
        for idle in [0.0, -1.0] { XCTAssertEqual(ByteRateFormatter.iconMenuRate(for: idle), "0B") }
        XCTAssertEqual(ByteRateFormatter.twoLineMenuRate(for: 326.6 * 1024, shortUnits: true), "326.6K")
        let rate = 1020.9 * 1024 * 1024
        XCTAssertEqual(ByteRateFormatter.twoLineMenuRate(for: rate, shortUnits: true), "1020.9M")
        XCTAssertEqual(ByteRateFormatter.twoLineMenuRate(for: rate, shortUnits: false), "1020.9MB/s")
    }

    @MainActor
    func testIconGaugeSuffixesStayOnTheSamePixelsWhenDigitCountChanges() throws {
        for suffix in ["%", "°"] {
            func suffixPixels(_ digits: String) throws -> Data {
                let entry = MenuBarGraphicEntry(id: "gauge", label: "", value: digits + suffix,
                                                 widthTemplate: "100" + suffix, symbolName: nil)
                let layout = MenuBarGraphicRenderer.layout(entries: [entry], style: .twoLinesIcons)
                let image = MenuBarGraphicRenderer.image(for: layout)
                let rep = try XCTUnwrap(image.representations.compactMap { $0 as? NSBitmapImageRep }
                    .first { $0.pixelsHigh == 44 })
                // Sample only the trailing glyph, excluding the changing digits.
                let end = rep.pixelsWide - 4
                let start = end - (suffix == "%" ? 14 : 8)
                var alpha = Data()
                for y in 0..<rep.pixelsHigh {
                    for x in start..<end {
                        alpha.append(UInt8(255 * (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0)))
                    }
                }
                XCTAssertTrue(alpha.contains { $0 > 128 })
                return alpha
            }
            let reference = try suffixPixels("9")
            for value in ["31", "100"] {
                XCTAssertEqual(try suffixPixels(value), reference, value + suffix)
            }
        }
    }

    @MainActor
    func testIconTrayFitsSevenReadingsAndKeepsUnitAndLabelPositions() throws {
        let suite = "MacResourceBar.tray-tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MenuBarPreferences(defaults: defaults)
        let metrics = ["cpuTemp", "cpu", "memory", "disk", "network"]
        preferences.trayMetricOrderRawValues = metrics
        preferences.trayMetricRawValues = metrics
        let model = MenuBarViewModel(preferences: preferences, startMonitoring: false)
        let initial = model.menuBarGraphicEntries(for: .twoLinesIcons)
        let disk = try XCTUnwrap(initial.first { $0.id == "disk" })
        var anchors: [String: CGFloat] = [:]
        var suffixes: [String: [UInt8]] = [:]
        for rate in ["99.9M", "100M", "327M", "1000M", "1021M", "1023M", "1.0G", "9.0K",
                     "0B", "1024T", "≥1P", "N/A"] {
            var entries = initial.map { entry in
                MenuBarGraphicEntry(id: entry.id, label: entry.label,
                    value: entry.id == "disk" || entry.pairID == "network" ? rate : entry.value,
                    widthTemplate: entry.widthTemplate, symbolName: entry.symbolName, pairID: entry.pairID)
            }
            entries.insert(.init(id: "external", label: "SAN", value: rate, widthTemplate: disk.widthTemplate,
                                 symbolName: "externaldrive"), at: 4)
            let layout = MenuBarGraphicRenderer.layout(entries: entries, style: .twoLinesIcons)
            XCTAssertEqual(layout.size, NSSize(width: 211, height: 22))
            XCTAssertEqual(layout.hiddenCount, 0)
            XCTAssertEqual(layout.columns.flatMap(\.entries).map(\.id), entries.map(\.id))
            XCTAssertEqual(MenuBarGraphicRenderer.previewRows(entries: entries, style: .twoLinesIcons,
                                                              width: 211).map(\.size), [layout.size])
            let rep = try XCTUnwrap(MenuBarGraphicRenderer.image(for: layout).representations
                .compactMap { $0 as? NSBitmapImageRep }.first { $0.pixelsHigh == 44 })
            for column in layout.columns {
                let labelX = MenuBarGraphicRenderer.labelOrigin(in: column, style: .twoLinesIcons)
                let end = MenuBarGraphicRenderer.valueEnd(in: column, style: .twoLinesIcons)
                for (index, entry) in column.entries.enumerated() {
                    XCTAssertEqual(labelX, anchors[entry.id, default: labelX])
                    anchors[entry.id] = labelX
                    guard entry.value == rate, rate != "N/A" else { continue }
                    // Compare the rendered suffix across decimal, integer and four-digit readings.
                    let y = column.stacksLabel || index == 1 ? 22 : 0
                    let x = Int(end * 2)
                    var alpha = [UInt8]()
                    for row in y..<(y + 22) {
                        for pixel in (x - 14)..<x {
                            alpha.append(UInt8(255 * (rep.colorAt(x: pixel, y: row)?.alphaComponent ?? 0)))
                        }
                    }
                    XCTAssertTrue(alpha.contains { $0 > 128 })
                    let key = entry.id + String(rate.suffix(1))
                    XCTAssertEqual(alpha, suffixes[key, default: alpha], rate)
                    suffixes[key] = alpha
                }
            }
        }
    }

    @MainActor
    func testStackedRateUsesWiderDigitsWithoutMovingHeadingsOrClippingAtEitherScale() throws {
        var headers = [Int: [UInt8]]()
        for value in ["0B", "9.9M", "55.2M", "99.9M", "100M", "1023M", "1.0G", "N/A"] {
            let entry = MenuBarGraphicEntry(id: "disk", label: "Disk", value: value,
                widthTemplate: ByteRateFormatter.iconRateTemplate, symbolName: "internaldrive")
            let layout = MenuBarGraphicRenderer.layout(entries: [entry], style: .twoLinesIcons)
            let image = MenuBarGraphicRenderer.image(for: layout)
            for rep in image.representations.compactMap({ $0 as? NSBitmapImageRep }) {
                let scale = rep.pixelsHigh / 22
                let midY = rep.pixelsHigh / 2
                var heading = [UInt8]()
                var ink = [Int]()
                for x in 0..<rep.pixelsWide {
                    for y in 0..<midY {
                        heading.append(UInt8(255 * (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0)))
                        if (rep.colorAt(x: x, y: y + midY)?.alphaComponent ?? 0) > 0.2 { ink.append(x) }
                    }
                }
                XCTAssertEqual(heading, headers[scale, default: heading], value)
                headers[scale] = heading
                let left = try XCTUnwrap(ink.first)
                let right = try XCTUnwrap(ink.last)
                XCTAssertGreaterThanOrEqual(left, scale, value)
                XCTAssertLessThan(right, rep.pixelsWide - scale, value)
                if value == "55.2M" {
                    XCTAssertGreaterThanOrEqual(right - left + 1, 28 * scale)
                }
            }
        }
        XCTAssertEqual(Set(headers.keys), [1, 2])
    }

    @MainActor
    func testBothStylesKeepAllEightValuesAndFixedColumnsAcrossUnits() throws {
        for style in MenuBarViewModel.MenuBarLabelStyle.allCases {
            func entries(bytes: Double, missing: Bool = false, percent: String = "8%") -> [MenuBarGraphicEntry] {
                let rate = missing ? "N/A" : ByteRateFormatter.iconMenuRate(for: bytes)
                let template = ByteRateFormatter.iconRateTemplate
                return [
                    .init(id: "temp", label: "Temp", value: missing ? "N/A" : "100°", widthTemplate: "100°", symbolName: "thermometer.medium"),
                    gauge("cpu", value: missing ? "N/A" : percent),
                    gauge("ram", value: missing ? "N/A" : percent),
                    .init(id: "disk", label: "Disk", value: rate, widthTemplate: template, symbolName: "internaldrive"),
                    .init(id: "backup", label: "BAC", value: rate, widthTemplate: template, symbolName: "externaldrive"),
                    .init(id: "sandisk", label: "SAN", value: rate, widthTemplate: template, symbolName: "externaldrive"),
                    .init(id: "download", label: "↓", value: rate, widthTemplate: template, symbolName: "arrow.down", pairID: "network"),
                    .init(id: "upload", label: "↑", value: rate, widthTemplate: template, symbolName: "arrow.up", pairID: "network")
                ]
            }
            let initial = MenuBarGraphicRenderer.layout(entries: entries(bytes: 0), style: style)
            XCTAssertEqual(initial.columns.map { $0.entries.map(\.id) },
                [["temp"], ["cpu"], ["ram"], ["disk"], ["backup"], ["sandisk"], ["download", "upload"]])
            XCTAssertEqual(initial.hiddenCount, 0)
            let rates = (0...4).flatMap { unit in
                [0.0, 9.6, 99.9, 100, 326.6, 1023, 1023.94, 1023.96].map { $0 * pow(1024, Double(unit)) }
            } + [Double.greatestFiniteMagnitude, .nan]
            for bytes in rates {
                let updated = MenuBarGraphicRenderer.layout(entries: entries(bytes: bytes, percent: "100%"), style: style)
                XCTAssertEqual(updated.size, initial.size)
                XCTAssertEqual(updated.columns.map(\.x), initial.columns.map(\.x))
                XCTAssertEqual(updated.columns.map(\.width), initial.columns.map(\.width))
                if style == .twoLinesIcons {
                    let rep = try XCTUnwrap(MenuBarGraphicRenderer.image(for: updated).representations
                        .compactMap { $0 as? NSBitmapImageRep }.first { $0.pixelsHigh == 44 })
                    for column in updated.columns {
                        let labelX = MenuBarGraphicRenderer.labelOrigin(in: column, style: style)
                        let end = MenuBarGraphicRenderer.valueEnd(in: column, style: style)
                        XCTAssertGreaterThanOrEqual(labelX, column.x)
                        XCTAssertLessThanOrEqual(labelX + column.labelWidth, column.x + column.width)
                        if !column.stacksLabel { XCTAssertEqual(labelX - end, 2) }
                        // Check real ink, including the space before the value and the network arrow.
                        let borders = [Int(column.x * 2) - 2, Int(end * 2) + 1]
                        for x in borders {
                            let ink = (0..<rep.pixelsHigh).contains { (rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.1 }
                            XCTAssertFalse(ink, "Ink outside column at \(x) for \(bytes)")
                        }
                    }
                }
            }
            let unavailable = MenuBarGraphicRenderer.layout(entries: entries(bytes: 0, missing: true), style: style)
            XCTAssertEqual(unavailable.size, initial.size)
            XCTAssertEqual(unavailable.columns.map(\.x), initial.columns.map(\.x))
        }
    }
}
