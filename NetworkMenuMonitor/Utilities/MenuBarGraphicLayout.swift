import AppKit
import CoreText

struct MenuBarGraphicEntry: Equatable {
    let id: String
    let label: String
    let value: String
    let widthTemplate: String
    let symbolName: String?
    var showsLabelWithIcon = false
    var pairID: String?
}

/// Draws inside the native status button, preserving its click, menu and
/// accessibility behavior. The preview uses the same measured columns.
@MainActor
enum MenuBarGraphicRenderer {
    private static let horizontalInset: CGFloat = 2

    enum Style {
        case twoLines, twoLinesCompact, twoLinesIcons, letters, icons

        var isTwoLines: Bool { self != .icons && self != .letters }
        var columnGap: CGFloat {
            switch self {
            case .twoLinesIcons: 3
            case .letters: 5
            case .twoLinesCompact: 6
            default: 10
            }
        }
        var labelGap: CGFloat { self == .twoLinesIcons ? 2 : 3 }
    }

    struct Column: Equatable {
        let entries: [MenuBarGraphicEntry]
        let x: CGFloat
        let width: CGFloat
        let labelWidth: CGFloat
        let stacksLabel: Bool
    }

    struct Layout: Equatable {
        let style: Style
        let columns: [Column]
        let size: NSSize
        let hiddenCount: Int

        fileprivate func hasSameLabels(as other: Layout) -> Bool {
            guard style == other.style, size == other.size else { return false }
            return columns.elementsEqual(other.columns) { a, b in
                a.x == b.x && a.width == b.width && a.labelWidth == b.labelWidth && a.stacksLabel == b.stacksLabel
                    && a.entries.elementsEqual(b.entries) { left, right in
                        left.label == right.label && left.symbolName == right.symbolName
                            && left.showsLabelWithIcon == right.showsLabelWithIcon
                            && left.pairID == right.pairID
                    }
            }
        }
    }

    static func groups(for entries: [MenuBarGraphicEntry], style: Style) -> [[MenuBarGraphicEntry]] {
        var groups: [[MenuBarGraphicEntry]] = []
        for entry in entries {
            if let last = groups.last, last.count == 1,
               (entry.pairID != nil && last[0].pairID == entry.pairID)
                || ((style == .twoLines || style == .twoLinesCompact) && entry.pairID == nil && last[0].pairID == nil) {
                groups[groups.count - 1].append(entry)
            } else {
                groups.append([entry])
            }
        }
        return groups
    }

    static func layout(entries: [MenuBarGraphicEntry], style: Style, maximumWidth: CGFloat = 720) -> Layout {
        let groups = groups(for: entries, style: style)
        let natural = measure(groups, style: style, hiddenCount: 0)
        if natural.size.width <= maximumWidth { return natural }

        // Drop complete columns; never leave only one network direction.
        for count in stride(from: groups.count - 1, through: 0, by: -1) {
            let hidden = groups.dropFirst(count).reduce(0) { $0 + $1.count }
            let overflow = MenuBarGraphicEntry(
                id: "overflow", label: "", value: "+\(hidden)",
                widthTemplate: "+\(hidden)", symbolName: nil
            )
            let candidate = measure(Array(groups.prefix(count)) + [[overflow]], style: style, hiddenCount: hidden)
            if candidate.size.width <= maximumWidth { return candidate }
        }
        return measure([[MenuBarGraphicEntry(
            id: "overflow", label: "", value: "…", widthTemplate: "…", symbolName: nil
        )]], style: style, hiddenCount: entries.count)
    }

    /// Settings can wrap whole columns instead of dropping values like a constrained status item.
    static func previewRows(entries: [MenuBarGraphicEntry], style: Style, width: CGFloat) -> [Layout] {
        let groups = groups(for: entries, style: style)
        let full = measure(groups, style: style, hiddenCount: 0)
        guard full.size.width > width else { return [full] }

        var rows: [Layout] = []
        var start = 0
        for index in full.columns.indices.dropFirst() {
            let column = full.columns[index]
            let extent = column.x + column.width - full.columns[start].x + 2 * horizontalInset
            if extent > width {
                rows.append(measure(Array(groups[start..<index]), style: style, hiddenCount: 0))
                start = index
            }
        }
        rows.append(measure(Array(groups[start...]), style: style, hiddenCount: 0))
        return rows
    }

    static func image(for layout: Layout) -> NSImage {
        let image = NSImage(size: layout.size)
        // Render the glyphs once at Retina density. The 1x representation
        // uses the same layout and avoids a second pass over every symbol.
        var retina: CGImage?
        for scale in [2, 1] {
            let width = Int(ceil(layout.size.width)) * scale
            let height = Int(ceil(layout.size.height)) * scale
            guard let context = CGContext(data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            if let retina {
                context.interpolationQuality = .high
                context.draw(retina, in: CGRect(origin: .zero, size: layout.size))
            } else {
                context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                draw(layout, color: .black, in: context)
                NSGraphicsContext.restoreGraphicsState()
            }
            if let bitmap = context.makeImage() {
                if scale == 2 { retina = bitmap }
                let rep = NSBitmapImageRep(cgImage: bitmap)
                rep.size = layout.size
                image.addRepresentation(rep)
            }
        }
        image.isTemplate = true
        return image
    }

    // Only the values change on most ticks. Keep one transparent backing
    // image for two-line labels, including disk names, geometry and overflow.
    private static var labels: (layout: Layout, image: CGImage)?

    private static func draw(_ layout: Layout, color: NSColor, in context: CGContext) {
        if layout.style.isTwoLines {
            if let labels, layout.hasSameLabels(as: labels.layout) {
                context.draw(labels.image, in: CGRect(origin: .zero, size: layout.size))
            } else {
                for column in layout.columns {
                    for (index, entry) in column.entries.enumerated() {
                        let rowY = column.stacksLabel ? 11 : rowOrigin(index, in: column)
                        let stacked = layout.style == .twoLinesIcons
                        let x = labelOrigin(in: column, style: layout.style)
                        let font = stacked ? headingFont : smallFont
                        let label = stacked ? caption(for: entry) : entry.label
                        context.setAlpha(column.stacksLabel ? 0.9 : 1)
                        draw(label, font: font, x: x, rowY: rowY, rowHeight: 11, context: context)
                    }
                }
                context.setAlpha(1)
                labels = context.makeImage().map { (layout, $0) }
            }
        }
        let font = font(for: layout.style)
        for column in layout.columns {
            if layout.style.isTwoLines {
                for (index, entry) in column.entries.enumerated() {
                    let rowY = column.stacksLabel ? 0 : rowOrigin(index, in: column)
                    let end = valueEnd(in: column, style: layout.style)
                    if layout.style == .twoLinesIcons {
                        drawReading(entry, end: end, rowY: rowY, context: context)
                    } else {
                        draw(entry.value, font: font, x: end - textWidth(entry.value, font: font),
                             rowY: rowY, rowHeight: 11, context: context)
                    }
                }
            } else if layout.style == .letters {
                var x = column.x
                for entry in column.entries {
                    let prefix = letterPrefixWidth(entry)
                    context.setAlpha(0.82)
                    draw(entry.label, font: letterFont, x: x, rowY: -0.5, rowHeight: 22, context: context)
                    context.setAlpha(1)
                    draw(entry.value, font: inlineValueFont, x: x + prefix, rowY: 0, rowHeight: 22, context: context)
                    x += prefix + valueWidth(for: entry, font: inlineValueFont, fixed: true) + layout.style.columnGap
                }
            } else {
                var x = column.x
                for entry in column.entries {
                    let reservedValueWidth = valueWidth(for: entry, font: font)
                    draw(entry.value, font: font, x: x + reservedValueWidth - textWidth(entry.value, font: font),
                         rowY: 0, rowHeight: 22, context: context)
                    x += reservedValueWidth
                    if entry.showsLabelWithIcon {
                        draw(entry.label, font: font, x: x + 3, rowY: 0, rowHeight: 22, context: context)
                        x += 3 + textWidth(entry.label, font: font)
                    }
                    if let name = entry.symbolName {
                        let box = NSRect(x: x + 3, y: 4.5, width: 13, height: 13)
                        if let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium)
                            .applying(.init(paletteColors: [color]))) {
                            draw(symbol, in: box)
                        } else {
                            draw(entry.label, font: font, x: x + 3, rowY: 0, rowHeight: 22, context: context)
                        }
                        x += iconWidth(for: entry, font: font)
                    }
                    x += 6
                }
            }
        }
    }

    private static func rowOrigin(_ index: Int, in column: Column) -> CGFloat {
        column.entries.count == 1 ? 5.5 : (index == 0 ? 11 : 0)
    }

    private static func caption(for entry: MenuBarGraphicEntry) -> String {
        entry.symbolName == "internaldrive" ? "MAC" : entry.label.uppercased()
    }

    static func labelOrigin(in column: Column, style: Style) -> CGFloat {
        guard style == .twoLinesIcons else { return column.x }
        let space = column.width - column.labelWidth
        // Bias headings towards the right-aligned reading. Snap once at Retina scale.
        let inset = column.stacksLabel ? (space * 2 / 3).rounded() / 2 : 0
        return column.x + space - inset
    }

    static func valueEnd(in column: Column, style: Style) -> CGFloat {
        let trailing = style == .twoLinesIcons && !column.stacksLabel && column.labelWidth > 0
        return column.x + column.width - (trailing ? column.labelWidth + style.labelGap : 0)
    }

    // Use fixed advances in every sample, even across a change of rate unit.
    // Only 100%/100° and rates from 1000 to 1024 need the narrower leading 1.
    private static let digitSlot: CGFloat = 6.25
    private static let leadingOneSlot: CGFloat = 4.5
    private static let decimalSlot: CGFloat = 3.25
    private static let unitSlot: CGFloat = 8.5

    private static func readingWidth(_ entry: MenuBarGraphicEntry) -> CGFloat {
        switch entry.widthTemplate {
        case ByteRateFormatter.iconRateTemplate:
            return leadingOneSlot + 3 * digitSlot + unitSlot
        case "100%", "100°":
            let suffix = String(entry.widthTemplate.suffix(1))
            return leadingOneSlot + 2 * digitSlot + glyphRun(suffix, font: readingFont).advance
        case "30000": return 5 * digitSlot
        default: return valueWidth(for: entry, font: readingFont, fixed: true)
        }
    }

    private static func drawReading(_ entry: MenuBarGraphicEntry, end: CGFloat, rowY: CGFloat, context: CGContext) {
        let rate = entry.widthTemplate == ByteRateFormatter.iconRateTemplate
        let gauge = entry.widthTemplate == "100%" || entry.widthTemplate == "100°"
        var digits = entry.value[...]
        var cursor = end
        func put(_ text: String, at x: CGFloat) {
            draw(text, font: readingFont, x: x, rowY: rowY, rowHeight: 11, context: context)
        }
        guard entry.value != "N/A", rate || gauge || entry.widthTemplate == "30000" else {
            put(entry.value, at: end - glyphRun(entry.value, font: readingFont).advance)
            return
        }
        if (rate || gauge), let suffix = digits.popLast() {
            let unit = String(suffix)
            cursor -= rate ? unitSlot : glyphRun(unit, font: readingFont).advance
            put(unit, at: cursor)
        }
        for (index, character) in digits.reversed().enumerated() {
            let glyph = String(character)
            let advance = glyphRun(glyph, font: readingFont).advance
            let slot: CGFloat
            switch character {
            case ".": slot = decimalSlot
            case "1" where (rate && index == 3) || (gauge && index == 2): slot = leadingOneSlot
            default: slot = character.isNumber ? digitSlot : advance
            }
            cursor -= slot
            put(glyph, at: cursor + (slot - advance) / 2)
        }
    }

    private static func measure(_ groups: [[MenuBarGraphicEntry]], style: Style, hiddenCount: Int) -> Layout {
        let font = font(for: style)
        var x = horizontalInset
        let columns = groups.map { entries -> Column in
            let stacked = style == .twoLinesIcons
            let stacksLabel = stacked && entries.count == 1 && !entries[0].label.isEmpty
            if stacked && x > horizontalInset && (entries[0].id == "disk" || entries[0].pairID == "network") {
                x += 2
            }
            let labelWidth: CGFloat
            let width: CGFloat
            if style.isTwoLines {
                labelWidth = entries.map {
                    stacked ? textWidth(caption(for: $0), font: headingFont) : textWidth($0.label, font: font)
                }.max() ?? 0
                let reserved = entries.map {
                    stacked ? readingWidth($0) : valueWidth(for: $0, font: font, fixed: true)
                }.max() ?? 0
                width = stacksLabel ? max(labelWidth, reserved)
                    : labelWidth + (labelWidth > 0 ? style.labelGap : 0) + reserved
            } else if style == .letters {
                labelWidth = 0
                width = entries.reduce(CGFloat.zero) { total, entry in
                    total + letterPrefixWidth(entry) + valueWidth(for: entry, font: inlineValueFont, fixed: true)
                } + CGFloat(entries.count - 1) * style.columnGap
            } else {
                labelWidth = 0
                width = entries.reduce(0) { result, entry in
                    result + iconWidth(for: entry, font: font)
                        + valueWidth(for: entry, font: font)
                        + (entry.showsLabelWithIcon ? 3 + textWidth(entry.label, font: font) : 0)
                } + CGFloat(max(0, entries.count - 1)) * 6
            }
            let column = Column(entries: entries, x: x, width: ceil(width),
                                labelWidth: labelWidth, stacksLabel: stacksLabel)
            x += ceil(width) + style.columnGap
            return column
        }
        return Layout(style: style, columns: columns,
                      size: NSSize(width: max(22, x - style.columnGap + horizontalInset), height: 22), hiddenCount: hiddenCount)
    }

    private static let letterFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let inlineValueFont = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .medium)

    private static func letterPrefixWidth(_ entry: MenuBarGraphicEntry) -> CGFloat {
        entry.label.isEmpty ? 0 : textWidth(entry.label, font: letterFont) + 2
    }

    private static let smallFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
    private static let readingFont = NSFont.systemFont(ofSize: 10.5, weight: .medium, width: .init(rawValue: -0.1))
    private static let headingFont = NSFont.systemFont(ofSize: 10, weight: .medium)
    private static let largeFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)

    private static func font(for style: Style) -> NSFont {
        style.isTwoLines ? smallFont : largeFont
    }

    private static func draw(_ symbol: NSImage, in box: NSRect) {
        let scale = min(box.width / symbol.size.width, box.height / symbol.size.height)
        let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        symbol.draw(in: NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2,
                               width: size.width, height: size.height))
    }

    private static func iconWidth(for entry: MenuBarGraphicEntry, font: NSFont) -> CGFloat {
        guard let name = entry.symbolName else { return 0 }
        return NSImage(systemSymbolName: name, accessibilityDescription: nil) == nil
            ? textWidth(entry.label, font: font) + 3 : 16
    }

    private static func valueWidth(for entry: MenuBarGraphicEntry, font: NSFont, prefix: String = "", fixed: Bool = false) -> CGFloat {
        let samples = fixed ? [entry.widthTemplate, "N/A"] : [entry.value, entry.widthTemplate, "N/A"]
        return samples.map { textWidth(prefix + $0, font: font) }.max() ?? 0
    }

    private final class GlyphRun {
        let line: CTLine
        let advance: CGFloat
        var width: CGFloat { ceil(advance) }
        init(_ text: String, font: NSFont) {
            let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
            line = CTLineCreateWithAttributedString(string)
            advance = string.size().width
        }
    }

    private static let glyphs: NSCache<NSString, GlyphRun> = {
        let cache = NSCache<NSString, GlyphRun>()
        cache.countLimit = 128
        return cache
    }()

    private static func glyphRun(_ text: String, font: NSFont) -> GlyphRun {
        let key = "\(ObjectIdentifier(font)):\(text)" as NSString
        if let run = glyphs.object(forKey: key) { return run }
        let run = GlyphRun(text, font: font)
        glyphs.setObject(run, forKey: key)
        return run
    }

    private static func textWidth(_ text: String, font: NSFont) -> CGFloat {
        return glyphRun(text, font: font).width
    }

    private static func draw(_ text: String, font: NSFont, x: CGFloat, rowY: CGFloat,
                             rowHeight: CGFloat, context: CGContext) {
        let line = glyphRun(text, font: font).line
        context.textPosition = CGPoint(x: x, y: rowY + (rowHeight - font.ascender - abs(font.descender)) / 2 + abs(font.descender))
        CTLineDraw(line, context)
    }
}
