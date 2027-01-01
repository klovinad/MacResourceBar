import SwiftUI

struct HistorySelection {
    let metric: MenuBarViewModel.TrayMetric
    let point: HistoryPoint
}

struct HistoryChart: View {
    let metric: MenuBarViewModel.TrayMetric
    let points: [HistoryPoint]
    let end: Date
    let color: Color
    let selection: Date?
    var showsArea: Bool = false
    let onSelect: (HistoryPoint) -> Void

    var body: some View {
        let plot = HistoryPlot(points: points, end: end)
        Button {
            if let peak = plot.peak ?? points.last(where: { $0.time >= plot.start && $0.time <= end }) { onSelect(peak) }
        } label: {
            Canvas { context, size in
                let fixedRange = metric == .cpu || metric == .gpu || metric == .memory
                let upper = fixedRange ? 100 : max(plot.peak?.reading.value ?? 0, 1)
                let height = max(size.height - 4, 1)
                var trace = Path()
                var dots = Path()
                var area = Path()
                var lastX: Double?
                var lastY: Double?
                func seal() {
                    guard let endX = lastX else { return }
                    area.addLine(to: CGPoint(x: endX, y: size.height))
                    area.closeSubpath()
                    lastX = nil
                    lastY = nil
                }
                var previous: HistoryPoint?
                for point in points where point.time >= plot.start && point.time <= end {
                    guard let value = point.reading.value else {
                        if showsArea { seal() }
                        previous = nil
                        continue
                    }
                    let x = plot.fraction(point.time) * size.width
                    let y = 2 + height * (1 - min(max(value / upper, 0), 1))
                    let location = CGPoint(x: x, y: y)
                    if let previous, point.time.timeIntervalSince(previous.time) <= max(point.cadence, previous.cadence) * 1.6 {
                        if showsArea { area.addLine(to: location) }
                        trace.addLine(to: location)
                    } else {
                        if showsArea {
                            seal()
                            area.move(to: CGPoint(x: x, y: size.height))
                            area.addLine(to: location)
                        }
                        trace.move(to: location)
                        dots.addEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                    }
                    if showsArea { lastX = x; lastY = y }
                    previous = point
                }
                if showsArea {
                    let x = lastX, y = lastY
                    seal()
                    context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.27),color.opacity(0.025)]),
                        startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                    if let x, let y, let previous, end.timeIntervalSince(previous.time) <= previous.cadence * 1.6 {
                        dots.addEllipse(in: CGRect(x:x-2.2, y:y-2.2, width:4.4, height:4.4))
                    }
                }
                context.stroke(trace, with: .color(color), style: StrokeStyle(lineWidth: showsArea ? 1.75 : 1.5, lineJoin: .round))
                context.fill(dots, with: .color(color))
                if let selection, selection >= plot.start, selection <= end {
                    let x = plot.fraction(selection) * size.width
                    var cursor = Path()
                    cursor.move(to: CGPoint(x: x, y: 0))
                    cursor.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(cursor, with: .color(.primary), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(showsArea ? 0 : 0.04), in: RoundedRectangle(cornerRadius: 3))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Inspect \(metric.title) history")
        .accessibilityHint("Selects the highest measured value in the last 15 minutes")
        .help("Click a point to inspect \(metric.title) over the last 15 minutes")
        .overlay {
            GeometryReader { geometry in
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { location in
                        if let point = plot.pick(x: location.x, width: geometry.size.width) { onSelect(point) }
                    }
                    .accessibilityHidden(true)
            }
        }
    }
}

struct HistoryInspector: View {
    let history: ResourceHistory
    let selection: HistorySelection
    let color: Color
    let onSelect: (HistorySelection) -> Void
    var body: some View {
        let metric = selection.metric
        let points = history.series[metric] ?? []
        let end = HistoryClock.now
        let time = selection.point.time
        let selected = points.last { $0.time == time } ?? selection.point
        let inWindow = time <= end && end.timeIntervalSince(time) <= ResourceHistory.duration
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("\(metric.title) history")
                        .font(.headline)
                    if inWindow {
                        Text(Self.format(selected.reading, metric: metric))
                            .font(.system(size: 17, weight: .semibold).monospacedDigit())
                        Text(selected.wallTime, format: .dateTime.hour().minute().second())
                            .monospacedDigit()
                            .foregroundStyle(Color.accessibleSecondaryText)
                    }
                    Spacer()
                    Button("Peak") {
                        if let peak = HistoryPlot(points: points, end: end).peak {
                            onSelect(HistorySelection(metric: metric, point: peak))
                        }
                    }
                    stepButton(points, earlier: true)
                    stepButton(points, earlier: false)
                }
                .controlSize(.small)
                HistoryChart(metric: metric, points: points, end: end, color: color,
                             selection: time, showsArea: true) {
                    onSelect(HistorySelection(metric: metric, point: $0))
                }
                .frame(height: 92)
                timeline(points, end: end, selected: selected)
                Divider()
                if inWindow {
                    HStack(alignment: .top, spacing: 24) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("System at this time").font(.headline)
                            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 5) {
                                ForEach(MenuBarViewModel.TrayMetric.allCases) { item in
                                    if item != metric {
                                        GridRow {
                                            Text(item.title).foregroundStyle(Color.accessibleSecondaryText)
                                            Text(Self.format(history.reading(for: item, at: time), metric: item))
                                                .monospacedDigit().gridColumnAlignment(.trailing)
                                        }
                                    }
                                }
                            }
                            .font(.callout)
                        }
                        .frame(minWidth: 204, alignment: .leading)
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            Text(showsApps ? "Application activity" : "Measurement").font(.headline)
                            Text(attribution).font(.callout).lineSpacing(5).textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    Text("This sample has left the 15-minute window. Select another point.")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var showsApps: Bool {
        LoadMetric.allCases.contains { $0.graph == selection.metric }
    }

    private func timeline(_ points: [HistoryPoint], end: Date, selected: HistoryPoint) -> some View {
        let duration = ResourceHistory.duration
        return VStack(spacing: 2) {
            Slider(value: Binding(
                get: { min(max(selected.time.timeIntervalSince(end) + duration, 0), duration) },
                set: { seconds in
                    let target = end.addingTimeInterval(seconds - duration)
                    let point = HistoryPlot(points: points, end: end).pick(x: seconds, width: duration)
                        ?? HistoryPoint(time: target, cadence: 1, reading: .unavailable,
                                        wallTime: Date().addingTimeInterval(target.timeIntervalSince(end)))
                    onSelect(HistorySelection(metric: selection.metric, point: point))
                }
            ), in: 0...duration) {
                Text("Sample time")
            }
            .labelsHidden()
            .tint(color)
            .accessibilityLabel("Sample time")
            .accessibilityValue(selected.wallTime.formatted(date: .omitted, time: .standard))
            .accessibilityAdjustableAction { direction in
                if let point = adjacentSample(points, earlier: direction == .decrement) {
                    onSelect(HistorySelection(metric: selection.metric, point: point))
                }
            }
            HStack {
                Text("−15 min")
                Spacer()
                Text("Now")
            }
        }
        .font(.caption)
        .foregroundStyle(Color.accessibleSecondaryText)
    }

    private func adjacentSample(_ points: [HistoryPoint], earlier: Bool) -> HistoryPoint? {
        let time = selection.point.time
        return earlier ? points.last(where: { $0.time < time }) : points.first(where: { $0.time > time })
    }

    private func stepButton(_ points: [HistoryPoint], earlier: Bool) -> some View {
        let next = adjacentSample(points, earlier: earlier)
        return Button {
            if let next { onSelect(HistorySelection(metric: selection.metric, point: next)) }
        } label: {
            Image(systemName: earlier ? "chevron.left" : "chevron.right")
        }
        .accessibilityLabel(earlier ? "Previous sample" : "Next sample")
        .disabled(next == nil)
    }

    private var attribution: String {
        let metric = selection.metric
        let time = selection.point.time
        guard history.wasOpen(at: time) else { return "Application data was not collected while the panel was closed." }
        guard metric != .gpu && metric != .cpuTemp && metric != .externalDisk else { return "Per-application measurements are unavailable for this resource." }
        guard let measurement = history.attribution(for: metric, at: time),
              let leader = measurement.leaders[metric] else { return "No application measurement for this interval." }
        let label = measurement.wallEnd.formatted(date: .omitted, time: .standard)
        let duration = measurement.interval.duration.formatted(.number.precision(.fractionLength(1)))
        let value = metric == .memory
            ? ByteCountFormatter.string(fromByteCount: Int64(leader.value), countStyle: .memory)
            : Self.format(.measured(leader.value), metric: metric)
        let basis: String
        switch metric {
        case .cpu: basis = "100% = one core"
        case .network: basis = leader.partial ? "estimated traffic for measured processes only" : "estimated traffic"
        case .disk: basis = "all disks"
        case .memory: basis = "memory footprint"
        default: basis = ""
        }
        let window = metric == .memory ? label : "\(duration) s ending \(label)"
        if leader.value == 0 { return "No measured application activity · \(value) · \(window)" }
        return "Top measured app · \(leader.name) · \(value)\n\(window) · \(basis)"
    }

    private static func format(_ reading: HistoryReading, metric: MenuBarViewModel.TrayMetric) -> String {
        switch reading {
        case .unavailable: return "No sample"
        case .warmingUp: return "Warming up"
        case .measured(let value):
            switch metric {
            case .cpu, .gpu, .memory: return value.formatted(.number.precision(.fractionLength(1))) + "%"
            case .cpuTemp: return String(format: "%.1f °C", value)
            case .network, .disk, .externalDisk: return ByteRateFormatter.string(for: value)
            }
        }
    }
}
