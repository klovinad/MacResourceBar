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
                let fixedRange = metric == .cpu || metric == .memory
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
    let returnLabel: String
    let dismiss: () -> Void

    var body: some View {
        let metric = selection.metric
        let points = history.series[metric] ?? []
        let end = HistoryClock.now
        let time = selection.point.time
        let selected = points.last { $0.time == time } ?? selection.point
        let displayTime = selected.wallTime
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("\(metric.title) history").font(.headline)
                    Spacer()
                    Button(returnLabel, action: dismiss)
                        .controlSize(.small)
                }
                HistoryChart(metric: metric, points: points, end: end, color: color, selection: time) {
                    onSelect(HistorySelection(metric: metric, point: $0))
                }
                .frame(height: 85)
                // A native time control also lets keyboard and VoiceOver users
                // seek directly across a graph containing hundreds of samples.
                Slider(value: Binding(
                    get: { min(max(time.timeIntervalSince(end) + ResourceHistory.duration, 0), ResourceHistory.duration) },
                    set: { seconds in
                        let target = end.addingTimeInterval(seconds - ResourceHistory.duration)
                        let plot = HistoryPlot(points: points, end: end)
                        let point = plot.pick(x: seconds, width: ResourceHistory.duration)
                            ?? HistoryPoint(time: target, cadence: 1, reading: .unavailable,
                                            wallTime: Date().addingTimeInterval(target.timeIntervalSince(end)))
                        onSelect(HistorySelection(metric: metric, point: point))
                    }
                ), in: 0...ResourceHistory.duration, step: 1) {
                    Text("Sample time")
                }
                .labelsHidden()
                .accessibilityLabel("Sample time")
                .accessibilityValue(displayTime.formatted(date: .omitted, time: .standard))
                HStack {
                    Text("−15 min")
                    Spacer()
                    Text("Now")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if time <= end && end.timeIntervalSince(time) <= ResourceHistory.duration {
                    HStack {
                        Text(displayTime, format: .dateTime.hour().minute().second())
                            .font(.title3.weight(.semibold).monospacedDigit())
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
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                        ForEach(MenuBarViewModel.TrayMetric.allCases) { item in
                            GridRow {
                                Text(item.title)
                                let reading = item == metric ? selected.reading : history.reading(for: item, at: time)
                                Text(Self.format(reading, metric: item))
                                    .monospacedDigit().fontWeight(item == metric ? .semibold : .regular)
                            }
                        }
                    }
                    Divider()
                    Text(attribution).font(.callout).textSelection(.enabled)
                } else {
                    Text("This sample has left the 15-minute window. Select another point.")
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func stepButton(_ points: [HistoryPoint], earlier: Bool) -> some View {
        let time = selection.point.time
        let next = earlier ? points.last(where: { $0.time < time }) : points.first(where: { $0.time > time })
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
        guard metric != .cpuTemp && metric != .externalDisk else { return "Per-application measurements are unavailable for this resource." }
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
            case .cpu, .memory: return String(format: "%.1f%%", value)
            case .cpuTemp: return String(format: "%.1f °C", value)
            case .network, .disk, .externalDisk: return ByteRateFormatter.string(for: value)
            }
        }
    }
}
