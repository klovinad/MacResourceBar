import AppKit
import Combine
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class PopoverUpdateRelay: ObservableObject {
    @Published private var revision = 0
    @Published var compactMetricsExpanded = false
    @Published var page = LoadPage.apps
    private let viewModel: MenuBarViewModel
    private var subscription: AnyCancellable?

    init(viewModel: MenuBarViewModel) {
        self.viewModel = viewModel
    }

    func pause() { subscription = nil }

    func resume() {
        revision &+= 1
        subscription = viewModel.objectWillChange
            .debounce(for: .milliseconds(16), scheduler: RunLoop.main)
            .sink { [weak self] in
                guard let self else { return }
                self.revision &+= 1
            }
    }
}

extension Color {
    /// Keeps supporting text visually subordinate without dropping below
    /// normal-text contrast on the app's light or dark surfaces.
    static var accessibleSecondaryText: Color {
        Color.primary.opacity(0.75)
    }
}

private extension UTType {
    static let macResourceBarAppOrder = UTType(
        exportedAs: "com.klovinad.MacResourceBar.app-order"
    )
}

private struct AppOrderDragItem: Codable, Transferable {
    let key: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .macResourceBarAppOrder)
    }
}

private enum TrayMetricDropEdge: Equatable {
    case before
    case after
}

private struct TrayMetricDropPlacement: Equatable {
    let targetMetric: MenuBarViewModel.TrayMetric
    let edge: TrayMetricDropEdge
}

private struct TrayMetricDropDelegate: DropDelegate {
    typealias TrayMetric = MenuBarViewModel.TrayMetric

    let targetMetric: TrayMetric
    let targetHeight: CGFloat
    @Binding var draggedMetric: TrayMetric?
    @Binding var dropPlacement: TrayMetricDropPlacement?
    let animation: Animation?
    let moveMetric: (TrayMetric, TrayMetric, TrayMetricDropEdge) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        draggedMetric != nil
            && info.hasItemsConforming(to: [UTType.utf8PlainText.identifier])
    }

    func dropEntered(info: DropInfo) {
        updateDropPlacement(info: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return nil }
        updateDropPlacement(info: info)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if dropPlacement?.targetMetric == targetMetric {
            dropPlacement = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        guard validateDrop(info: info), let sourceMetric = draggedMetric else {
            clearDragState()
            return false
        }

        let placement = placement(for: info)
        withAnimation(animation) {
            moveMetric(sourceMetric, placement.targetMetric, placement.edge)
        }

        clearDragState()
        return true
    }

    private func updateDropPlacement(info: DropInfo) {
        guard validateDrop(info: info) else { return }
        let proposedPlacement = placement(for: info)
        guard proposedPlacement != dropPlacement else { return }
        dropPlacement = proposedPlacement
    }

    private func placement(for info: DropInfo) -> TrayMetricDropPlacement {
        TrayMetricDropPlacement(
            targetMetric: targetMetric,
            edge: info.location.y < targetHeight / 2 ? .before : .after
        )
    }

    private func clearDragState() {
        draggedMetric = nil
        dropPlacement = nil
    }
}

struct MenuBarPopoverView: View {
    let viewModel: MenuBarViewModel
    @ObservedObject var updates: PopoverUpdateRelay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var draggedTrayMetric: MenuBarViewModel.TrayMetric?
    @State private var trayMetricDropPlacement: TrayMetricDropPlacement?
    @State private var draggedAppKey: String?
    @State private var hoveredTrayMetric: MenuBarViewModel.TrayMetric?
    @State private var lockedAppOrder: [String]?
    @State private var isAppTableHovered = false
    @State private var focusedAppControlKey: String?
    @State private var inspection: HistorySelection?
    @FocusState private var focusedTrayMetric: MenuBarViewModel.TrayMetric?
    @FocusState private var focusedExternalDiskID: String?
    @FocusState private var focusedSortOrder: MenuBarViewModel.AppSortOrder?

    private let tableScrollbarReserve: CGFloat = 14
    private let sidebarWidth: CGFloat = 200
    @State private var editMetrics = false
    @State private var filterOpen = false
    @Environment(\.colorScheme) private var scheme
    @FocusState private var searchFocus: Bool

    private var ranked: Bool { viewModel.rankingResource != nil }
    private var selectedResource: LoadMetric { viewModel.rankingResource ?? .cpu }

    private func resetTableInteraction() {
        lockedAppOrder = nil
        focusedAppControlKey = nil
        draggedAppKey = nil
        isAppTableHovered = false
    }

    private func showPeak(_ item: MenuBarViewModel.TrayMetric) {
        let series = viewModel.history.series[item] ?? []
        if let point = HistoryPlot(points: series, end: HistoryClock.now).peak ?? series.last {
            inspection = HistorySelection(metric: item, point: point)
        }
    }

    private var initialSamplePending: Bool {
        viewModel.appSnapshots.isEmpty && !viewModel.cpuMetricIsAvailable && !viewModel.memoryMetricIsAvailable
            && viewModel.networkTotalsLastUpdatedAt == nil && viewModel.visiblePerAppStatusMessage == nil
            && viewModel.networkTotalsStatusMessage == nil
    }

    private func readout(_ item: LoadMetric) -> (String, String) {
        let value = metricValue(for: item.graph)
        if value == "N/A" { return ("—", "") }
        if value.hasSuffix("%") { return (String(value.dropLast()), "%") }
        let parts = value.split(separator: " ", maxSplits: 1)
        return (String(parts.first ?? ""), parts.count == 2 ? String(parts[1]) : "")
    }

    @ViewBuilder private func summaryDetail(_ item: LoadMetric) -> some View {
        switch item {
        case .cpu:
            HStack(spacing: 12) {
                Button { showPeak(.cpuTemp) } label: {
                    HStack(spacing: 3) { Image(systemName: "thermometer.medium"); Text(viewModel.formattedCPUTemperature) }
                }.help("CPU temperature history")
            }
        case .memory:
            if viewModel.memoryMetricIsAvailable {
                Text("Pressure: " + viewModel.memoryPressureLabel)
            } else { Text("No pressure reading") }
        case .disk:
            Text(viewModel.formattedDiskActivity == "N/A" ? "No disk reading" : "Internal disk")
        case .network:
            if viewModel.networkTotalsLastUpdatedAt != nil {
                HStack(spacing: 12) {
                    Text("↓ " + ByteRateFormatter.string(for: viewModel.totalDownloadBytesPerSecond))
                    Text("↑ " + ByteRateFormatter.string(for: viewModel.totalUploadBytesPerSecond))
                }
            } else { Text("No network reading") }
        }
    }

    private func instrument(_ item: LoadMetric) -> some View {
        let color = item.color(scheme)
        let active = ranked && item == selectedResource
        let stats = readout(item)
        let points = viewModel.history.series[item.graph] ?? []
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if ranked {
                    resetTableInteraction()
                    viewModel.selectRankingResource(item)
                } else {
                    showPeak(item.graph)
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: item.symbol).foregroundStyle(color).frame(width: 16)
                        Text(item.graph.title).font(.body.weight(.medium))
                        Spacer()
                        if active {
                            Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(color)
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: stats.1 == "%" ? 2 : 5) {
                        Text(stats.0).font(.system(size: 26, weight: .semibold)).monospacedDigit()
                        Text(stats.1).font(.system(size: 15, weight: .medium)).foregroundStyle(Color.accessibleSecondaryText)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!ranked && points.isEmpty)
            .help((ranked ? "Rank apps by " : "Show peak for ") + item.graph.title)
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityLabel((ranked ? "Rank by " : "Show peak for ") + item.graph.title)
            .accessibilityValue(metricValue(for: item.graph))
            if points.isEmpty {
                Rectangle().fill(Color.primary.opacity(0.13)).frame(height: 1)
                    .frame(height: 35)
            } else {
                HistoryChart(metric: item.graph, points: points, end: HistoryClock.now, color: color,
                             selection: nil, showsArea: true) { point in
                    inspection = HistorySelection(metric: item.graph, point: point)
                }
                .frame(height: 35)
            }
            summaryDetail(item)
                .opacity(initialSamplePending ? 0 : 1)
                .allowsHitTesting(!initialSamplePending)
                .accessibilityHidden(initialSamplePending)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Color.accessibleSecondaryText)
                .buttonStyle(.plain)
                .lineLimit(1).minimumScaleFactor(0.86)
                .frame(height: 16)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(active ? color.opacity(scheme == .dark ? 0.18 : 0.085) : .clear,
                    in: RoundedRectangle(cornerRadius: 9))
        .overlay(alignment: .bottom) {
            if active { Capsule().fill(color).frame(height: 3).padding(.horizontal, 10) }
        }
    }

    private var instrumentStrip: some View {
        HStack(alignment: .center, spacing: 0) {
            ForEach(LoadMetric.allCases, id: \.self) { item in
                if item != .cpu { Divider().frame(height: 90) }
                instrument(item)
            }
        }
        .background(Color.primary.opacity(scheme == .dark ? 0.047 : 0.025), in: RoundedRectangle(cornerRadius: 11))
    }

    private var chartMenu: some View {
        Menu {
            ForEach(viewModel.orderedTrayMetricsForPopover) { item in
                Button(item.title) { showPeak(item) }.disabled(viewModel.history.series[item]?.isEmpty != false)
            }
        } label: {
            Label("15 min", systemImage: "clock")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Inspect the last 15 minutes")
        .accessibilityLabel("System history, 15 minutes")
    }

    private var summaryFooter: some View {
        HStack(spacing: 13) {
            chartMenu
            Text("100% CPU = 1 core")
            Spacer(minLength: 0)
            if !viewModel.externalDiskActivities.isEmpty {
                Button { showPeak(.externalDisk) } label: {
                    Label(viewModel.formattedExternalDiskActivity, systemImage: "externaldrive")
                }.help("External disks")
            }
            if ranked {
                Text("Full bar = highest measured usage by one app")
            } else {
                HStack(spacing: 5) {
                    Image(systemName: "circle.fill").font(.system(size: 6))
                    Text("Highest in column")
                }
                Divider().frame(height: 12)
                Text("Network estimate  ↓ + ↑")
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 6)
        .font(.callout)
        .foregroundStyle(Color.accessibleSecondaryText)
        .controlSize(.small)
    }

    private func appsLayout(width: CGFloat) -> some View {
        VStack(spacing: 10) {
            instrumentStrip
            appTableControls
            content(width: width)
            Divider()
            summaryFooter
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            if reduceTransparency {
                Color(nsColor: .windowBackgroundColor)
                    .ignoresSafeArea()
            } else {
                Rectangle()
                    .fill(.regularMaterial)
                    .ignoresSafeArea()

                Color(nsColor: .windowBackgroundColor)
                    .opacity(viewModel.backgroundOpacity)
                    .ignoresSafeArea()
            }

            GeometryReader { geometry in
                VStack(alignment: .leading, spacing: 10) {
                    header
                    mainLayout(
                        isCompact: geometry.size.width < 840,
                        availableWidth: max(geometry.size.width - 28, 0)
                    )
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .onDisappear {
            inspection = nil
            viewModel.showOverview()
            editMetrics = false
            filterOpen = false
            updates.page = .apps
            resetTrayMetricDragState()
            hoveredTrayMetric = nil
            resetTableInteraction()
        }
    }

    @ViewBuilder
    private func mainLayout(isCompact: Bool, availableWidth: CGFloat) -> some View {
        if updates.page == .apps && inspection == nil && !editMetrics {
            if availableWidth >= 620 {
                appsLayout(width: availableWidth)
            } else {
                ScrollView(.horizontal) { appsLayout(width: 620).frame(width: 620) }
            }
        } else if isCompact {
            VStack(alignment: .leading, spacing: 8) {
                DisclosureGroup(isExpanded: $updates.compactMetricsExpanded) {
                    sidebar
                        .frame(maxHeight: 190, alignment: .topLeading)
                        .padding(.top, 6)
                } label: {
                    HStack {
                        Text("Menu bar metrics")
                            .font(.callout.weight(.semibold))
                        Spacer()
                        Text(viewModel.selectedTrayMetricsSummary)
                            .font(.caption)
                            .foregroundStyle(Color.accessibleSecondaryText)
                            .lineLimit(1)
                    }
                }
                .accessibilityHint("Shows metric visibility and ordering controls")

                compactAppContent(availableWidth: availableWidth)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            HStack(alignment: .top, spacing: 12) {
                sidebar
                    .frame(width: sidebarWidth, alignment: .topLeading)
                    .frame(maxHeight: .infinity, alignment: .topLeading)

                appContentColumn
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    @ViewBuilder
    private func compactAppContent(availableWidth: CGFloat) -> some View {
        if availableWidth < 620 {
            ScrollView(.horizontal, showsIndicators: true) {
                appContentColumn
                    .frame(width: 620, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            appContentColumn
        }
    }

    private var appContentColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let inspection {
                HistoryInspector(history: viewModel.history, selection: inspection,
                                 color: historyColor(for: inspection.metric),
                                 onSelect: { self.inspection = $0 }, returnLabel: updates.page.title, dismiss: { self.inspection = nil })
            } else {
                switch updates.page {
                case .apps:
                    appTableControls
                    Divider()
                    content(width: 620)
                case .growth, .events:
                    LoadDetailsView(model: viewModel, updates: updates) { inspection = $0 }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.accentColor.gradient)
                Image(systemName: "chart.xyaxis.line")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text("MacResourceBar")
                    .font(.system(size: 14, weight: .semibold))

                HStack(spacing: 5) {
                    Circle()
                        .fill(initialSamplePending ? Color.secondary : (viewModel.monitoringHasIssue ? Color.orange : Color.green))
                        .frame(width: 6, height: 6)
                    Text(initialSamplePending ? "Waiting for readings" : viewModel.monitoringStatusSummary)
                        .font(.caption)
                        .foregroundStyle(Color.accessibleSecondaryText)
                }
                .help(viewModel.monitoringIssueDetails)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(initialSamplePending ? "Waiting for readings" : viewModel.monitoringStatusSummary)
                .accessibilityValue(viewModel.monitoringIssueDetails)
            }

            Spacer(minLength: 0)

            Picker("View", selection: Binding(
                get: { updates.page },
                set: {
                    inspection = nil
                    editMetrics = false
                    resetTableInteraction()
                    viewModel.showOverview()
                    updates.page = $0
                }
            )) {
                ForEach(LoadPage.allCases, id: \.self) { page in
                    Text(page.title).tag(page)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(minWidth: 188, idealWidth: 252, maxWidth: 252)
            .accessibilityLabel("View")

            Spacer(minLength: 0)

            if editMetrics {
                Button("Done") { editMetrics = false }
            } else if updates.page == .apps && inspection == nil {
                Button {
                    resetTableInteraction()
                    viewModel.toggleResourceRanking()
                } label: {
                    Label(ranked ? "Overview" : "By resource",
                          systemImage: ranked ? "tablecells" : "chart.bar.xaxis")
                        .labelStyle(.titleAndIcon)
                        .frame(width: 104)
                }
                .buttonStyle(.bordered)
                .help(ranked ? "Show all four resources" : "Compare apps by one resource")
                Divider().frame(height: 17)
            }
            Menu {
                Picker("Refresh every", selection: Binding(
                    get: { viewModel.highRefreshEnabled }, set: viewModel.setHighRefreshEnabled
                )) { Text("1 second").tag(true); Text("10 seconds").tag(false) }
                .pickerStyle(.inline)
                Divider()
                Picker("Menu bar style", selection: Binding(
                    get: { viewModel.menuBarLabelStyle }, set: viewModel.setMenuBarLabelStyle
                )) {
                    ForEach(MenuBarViewModel.MenuBarLabelStyle.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
                if updates.page == .apps && inspection == nil && !editMetrics {
                    Button("Edit menu bar…") {
                        viewModel.showOverview()
                        resetTableInteraction()
                        updates.compactMetricsExpanded = true
                        editMetrics = true
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.clockwise")
                    Text(viewModel.highRefreshEnabled ? "1 s" : "10 s").monospacedDigit()
                }
            }
            .fixedSize()
            .menuStyle(.borderlessButton)
            .help("Refresh interval and menu bar settings")
            .accessibilityLabel("Refresh interval")
            .accessibilityValue(viewModel.highRefreshEnabled ? "1 second" : "10 seconds")

            Button {
                NotificationCenter.default.post(name: .networkMenuMonitorOpenSettings, object: nil)
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.plain)
            .font(.system(size: 16))
            .frame(width: 27, height: 28)
            .help("Open settings")
            .accessibilityLabel("Open settings")
        }
    }

    private enum SummaryItem: Identifiable {
        case metric(MenuBarViewModel.TrayMetric)
        case externalDisks

        var id: String {
            switch self {
            case .metric(let metric): "metric-\(metric.rawValue)"
            case .externalDisks: "metric-external-disks"
            }
        }
    }

    private var summaryItems: [SummaryItem] {
        viewModel.orderedTrayMetricsForPopover.flatMap { metric -> [SummaryItem] in
            guard metric == .externalDisk else { return [.metric(metric)] }
            return [.externalDisks]
        }
    }

    private var sidebar: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("MENU BAR METRICS")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accessibleSecondaryText)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)

                ForEach(summaryItems) { item in
                    switch item {
                    case .metric(let metric):
                        sidebarMetricRow(
                            color: historyColor(for: metric),
                            label: metricTitle(for: metric),
                            value: metricValue(for: metric),
                            trayMetric: metric
                        )
                    case .externalDisks:
                        externalDisksSection
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.72), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        }
    }

    private var externalDisksSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sidebarMetricRow(
                color: .blue,
                label: "External",
                value: metricValue(for: .externalDisk),
                trayMetric: .externalDisk
            )

            Group {
                if viewModel.availableExternalDiskActivities.isEmpty {
                    Text("No external disks connected")
                        .font(.caption)
                        .foregroundStyle(Color.accessibleSecondaryText)
                        .padding(.leading, 26)
                        .padding(.trailing, 10)
                        .padding(.bottom, 7)
                } else {
                    ForEach(viewModel.availableExternalDiskActivities) { disk in
                        externalDiskCompactRow(disk)
                    }
                }
            }

            Divider()
                .padding(.leading, 22)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sidebarMetricRow(
        color: Color,
        label: String,
        value: String,
        trayMetric: MenuBarViewModel.TrayMetric,
        handlesReordering: Bool = true
    ) -> some View {
        let isEnabled = viewModel.trayMetricEnabled(trayMetric)
        let isRequired = isEnabled && viewModel.selectedTrayMetrics.count == 1
        let isHovered = hoveredTrayMetric == trayMetric
        let isFocused = focusedTrayMetric == trayMetric

        let button = Button {
            viewModel.toggleTrayMetric(trayMetric)
        } label: {
            HStack(alignment: .center, spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Image(systemName: isEnabled ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isEnabled ? color : Color.secondary)
                            .frame(width: 13, height: 24)

                        Text(label)
                            .font(.callout)
                            .foregroundStyle(isEnabled ? Color.primary : Color.accessibleSecondaryText)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text(value)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(isEnabled ? Color.primary : Color.accessibleSecondaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                    }

                }
                .padding(.leading, 9)
                .padding(.trailing, 4)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, minHeight: 43, alignment: .leading)

                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 43)
                    .opacity(
                        isHovered || isFocused || trayMetricDropPlacement?.targetMetric == trayMetric
                            ? 0.78
                            : 0.42
                    )
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 43, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isRequired)
        .focused($focusedTrayMetric, equals: trayMetric)
        .frame(maxWidth: .infinity, minHeight: 43, alignment: .leading)
        .background(
            trayMetricDropPlacement?.targetMetric == trayMetric
                ? Color.accentColor.opacity(0.13)
                : (isHovered ? Color.primary.opacity(0.045) : Color.clear)
        )
        .overlay(alignment: .bottom) {
            Divider()
                .padding(.leading, 22)
        }
        .overlay(alignment: .top) {
            if trayMetricDropPlacement == TrayMetricDropPlacement(
                targetMetric: trayMetric,
                edge: .before
            ) {
                trayMetricDropIndicator
            }
        }
        .overlay(alignment: .bottom) {
            if trayMetricDropPlacement == TrayMetricDropPlacement(
                targetMetric: trayMetric,
                edge: .after
            ) {
                trayMetricDropIndicator
            }
        }
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.accentColor, lineWidth: 2)
                    .padding(2)
                    .allowsHitTesting(false)
            }
        }
        let row = button.help(
            isRequired
                ? "At least one metric must remain shown. Drag or use the menu to reorder."
                : "Show or hide \(trayMetric.title). Drag or use the menu to reorder."
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(trayMetric.title) in menu bar")
        .accessibilityValue("\(value), \(isEnabled ? (isRequired ? "shown and required" : "shown") : "hidden")")
        .accessibilityHint(
            isRequired
                ? "At least one metric must remain shown. Use another metric or its menu to change the order."
                : "Press to show or hide. Use accessibility actions to change its position."
        )
        .accessibilityActions {
            if canMoveTrayMetric(trayMetric, direction: -1) {
                Button("Move up") {
                    moveTrayMetric(trayMetric, direction: -1)
                }
            }
            if canMoveTrayMetric(trayMetric, direction: 1) {
                Button("Move down") {
                    moveTrayMetric(trayMetric, direction: 1)
                }
            }
        }
        .onMoveCommand { (direction: MoveCommandDirection) in
            switch direction {
            case .up:
                moveTrayMetric(trayMetric, direction: -1)
            case .down:
                moveTrayMetric(trayMetric, direction: 1)
            default:
                break
            }
        }
        .contextMenu {
            Button("Move Up") {
                moveTrayMetric(trayMetric, direction: -1)
            }
            .disabled(!canMoveTrayMetric(trayMetric, direction: -1))

            Button("Move Down") {
                moveTrayMetric(trayMetric, direction: 1)
            }
            .disabled(!canMoveTrayMetric(trayMetric, direction: 1))
        }

        return VStack(spacing: 0) {
            trayMetricReorderable(row, metric: trayMetric, enabled: handlesReordering)
            HistoryChart(metric: trayMetric, points: viewModel.history.series[trayMetric] ?? [],
                         end: HistoryClock.now, color: color, selection: nil) { point in
                inspection = HistorySelection(metric: trayMetric, point: point)
                updates.compactMetricsExpanded = false
            }
            .frame(height: 21)
            .padding(.horizontal, 10)
            .padding(.bottom, 3)
        }
    }

    @ViewBuilder
    private func trayMetricReorderable<Content: View>(
        _ content: Content,
        metric: MenuBarViewModel.TrayMetric,
        enabled: Bool
    ) -> some View {
        if enabled {
            content
                .onHover { hovering in
                    updateTrayMetricHover(metric, hovering: hovering)
                }
                .onDrag {
                    beginTrayMetricDrag(metric)
                } preview: {
                    metricChipPreview(metric)
                }
                .onDrop(
                    of: [.utf8PlainText],
                    delegate: trayMetricDropDelegate(for: metric)
                )
        } else {
            content
        }
    }

    private func updateTrayMetricHover(
        _ metric: MenuBarViewModel.TrayMetric,
        hovering: Bool
    ) {
        if hovering {
            hoveredTrayMetric = metric
        } else if hoveredTrayMetric == metric {
            hoveredTrayMetric = nil
        }
    }

    private func beginTrayMetricDrag(
        _ metric: MenuBarViewModel.TrayMetric
    ) -> NSItemProvider {
        draggedTrayMetric = metric
        trayMetricDropPlacement = nil

        return NSItemProvider(object: metric.rawValue as NSString)
    }

    private func trayMetricDropDelegate(
        for targetMetric: MenuBarViewModel.TrayMetric
    ) -> TrayMetricDropDelegate {
        TrayMetricDropDelegate(
            targetMetric: targetMetric,
            targetHeight: 43,
            draggedMetric: $draggedTrayMetric,
            dropPlacement: $trayMetricDropPlacement,
            animation: reduceMotion ? nil : .easeOut(duration: 0.12)
        ) { sourceMetric, destinationMetric, edge in
            viewModel.moveTrayMetric(
                sourceMetric,
                relativeTo: destinationMetric,
                insertAfter: edge == .after
            )
        }
    }

    private func resetTrayMetricDragState() {
        draggedTrayMetric = nil
        trayMetricDropPlacement = nil
    }

    private func canMoveTrayMetric(
        _ metric: MenuBarViewModel.TrayMetric,
        direction: Int
    ) -> Bool {
        guard let index = viewModel.trayMetricOrder.firstIndex(of: metric) else { return false }
        return viewModel.trayMetricOrder.indices.contains(index + direction)
    }

    private func moveTrayMetric(
        _ metric: MenuBarViewModel.TrayMetric,
        direction: Int
    ) {
        guard
            let index = viewModel.trayMetricOrder.firstIndex(of: metric),
            viewModel.trayMetricOrder.indices.contains(index + direction)
        else {
            return
        }

        let target = viewModel.trayMetricOrder[index + direction]
        viewModel.moveTrayMetric(metric, relativeTo: target, insertAfter: direction > 0)
    }

    private var trayMetricDropIndicator: some View {
        Capsule(style: .continuous)
            .fill(Color.accentColor)
            .frame(height: 2)
            .padding(.horizontal, 8)
            .shadow(color: Color.accentColor.opacity(0.3), radius: 1)
            .accessibilityHidden(true)
    }

    private func externalDiskCompactRow(_ disk: ExternalDiskActivity) -> some View {
        let isSelected = viewModel.externalDiskShownInMenuBar(disk)

        return Button {
            viewModel.setExternalDiskShownInMenuBar(disk, shown: !isSelected)
        } label: {
            HStack(spacing: 7) {
                ZStack {
                    Circle()
                        .stroke(
                            isSelected ? Color.blue.opacity(0.28) : Color.secondary.opacity(0.55),
                            lineWidth: 1
                        )
                        .frame(width: 11, height: 11)
                    Circle()
                        .fill(isSelected ? Color.blue : Color.clear)
                        .frame(width: 7, height: 7)
                }
                .frame(width: 13, height: 24)

                Text(externalDiskChipTitle(disk))
                    .font(.caption)
                    .foregroundStyle(isSelected ? Color.primary : Color.accessibleSecondaryText)
                    .lineLimit(1)
                    .layoutPriority(1)

                Spacer(minLength: 0)

                Text(viewModel.externalDiskRateText(for: disk))
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(isSelected ? Color.primary : Color.accessibleSecondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focusedExternalDiskID, equals: disk.id)
        .padding(.leading, 25)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, minHeight: 27)
        .overlay {
            if focusedExternalDiskID == disk.id {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(Color.accentColor, lineWidth: 2)
                    .padding(.horizontal, 22)
                    .allowsHitTesting(false)
            }
        }
        .help("\(isSelected ? "Hide" : "Show") \(externalDiskChipTitle(disk)) in the menu bar")
        .accessibilityLabel("\(externalDiskChipTitle(disk)) in menu bar")
        .accessibilityValue("\(viewModel.externalDiskRateText(for: disk)), \(isSelected ? "shown" : "hidden")")
    }

    private func externalDiskChipTitle(_ disk: ExternalDiskActivity) -> String {
        viewModel.externalDiskDisplayLabel(for: disk)
    }

    private var appTableControls: some View {
        let filtered = viewModel.appResourceFilter != .all || viewModel.showHelperProcesses
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.accessibleSecondaryText)
                    TextField("Search applications", text: Binding(get: { viewModel.appSearchText }, set: viewModel.setAppSearchText))
                        .textFieldStyle(.plain)
                        .focused($searchFocus)
                        .accessibilityLabel("Search applications")
                    if !viewModel.appSearchText.isEmpty {
                        Button { viewModel.setAppSearchText("") } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 8).frame(minWidth: 170, minHeight: 28)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(searchFocus ? Color.accentColor : Color.primary.opacity(0.18), lineWidth: searchFocus ? 2 : 1) }
                Picker("Applications", selection: Binding(
                    get: { viewModel.usesActivityFilter && viewModel.activeAppsOnly }, set: viewModel.setActiveAppsOnly
                )) { Text("All").tag(false); Text("Active").tag(true) }
                .pickerStyle(.segmented).labelsHidden().frame(width: 115)
                .disabled(!viewModel.usesActivityFilter)
                .help(viewModel.usesActivityFilter ? "Show all or active applications" : "Search and memory sorting include idle applications")
                sortControl
                Button { filterOpen.toggle() } label: {
                    Label("Filter", systemImage: filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .foregroundStyle(filtered ? Color.accentColor : Color.primary)
                }
                .accessibilityValue(filterOpen ? "Expanded" : "Collapsed")
            }
            if filterOpen {
                HStack(spacing: 12) {
                    resourceFilterControl
                    if viewModel.appResourceFilter != .all { thresholdControl }
                    Toggle("Show helpers", isOn: Binding(
                        get: { viewModel.showHelperProcesses }, set: viewModel.setShowHelperProcesses
                    ))
                    Spacer(minLength: 0)
                    Button("Reset") { viewModel.resetAppFilters() }.disabled(!hasActiveAppFilters)
                    Button("Done") { filterOpen = false }
                }.controlSize(.small)
            } else if filtered {
                HStack {
                    if viewModel.appResourceFilter != .all {
                        Text(viewModel.appResourceFilter.label)
                        if viewModel.appDisplayThresholdBytesPerSecond > 0 { Text("≥ " + thresholdLabel(for: viewModel.appDisplayThresholdBytesPerSecond)) }
                    }
                    if viewModel.showHelperProcesses { Text("Including helpers") }
                    Spacer()
                    Button("Reset filters") { viewModel.resetAppFilters() }.buttonStyle(.link)
                }.font(.caption)
            }
        }.controlSize(.regular)
    }

    private var resourceFilterControl: some View {
        HStack(spacing: 5) {
            Text("Metric")
                .font(.caption)
                .foregroundStyle(Color.accessibleSecondaryText)

            Picker("Metric", selection: Binding(
                get: { viewModel.appResourceFilter },
                set: { viewModel.setAppResourceFilter($0) }
            )) {
                ForEach(MenuBarViewModel.AppResourceFilter.allCases, id: \.self) { filter in
                    Text(filter.label).tag(filter)
                }
            }
            .labelsHidden()
            .frame(width: 86)
            .help("Choose which resource the minimum filter uses")
        }
    }

    private var sortControl: some View {
        HStack(spacing: 5) {
            Text("Sort")
                .font(.caption)
                .foregroundStyle(Color.accessibleSecondaryText)

            Picker("Sort", selection: Binding(
                get: { viewModel.displayedAppSortOrder },
                set: { order in
                    resetTableInteraction()
                    if !ranked {
                        viewModel.setAppSortOrder(order)
                    } else if let resource = LoadMetric.allCases.first(where: { $0.sort == order }) {
                        viewModel.selectRankingResource(resource)
                    }
                }
            )) {
                if ranked {
                    ForEach(LoadMetric.allCases, id: \.self) { resource in
                        Text(resource.title).tag(resource.sort)
                    }
                } else {
                    ForEach(MenuBarViewModel.AppSortOrder.allCases, id: \.self) { order in
                        Text(order.label).tag(order)
                            .disabled(viewModel.showHelperProcesses && order == .custom)
                    }
                }
            }
            .labelsHidden()
            .frame(width: 94)
            .help("Sort applications")
        }
    }

    private var thresholdControl: some View {
        HStack(spacing: 5) {
            Text("Minimum")
                .font(.caption)
                .foregroundStyle(Color.accessibleSecondaryText)

            Picker("Minimum", selection: Binding(
                get: { viewModel.appDisplayThresholdBytesPerSecond },
                set: { viewModel.setAppDisplayThreshold($0) }
            )) {
                ForEach(viewModel.thresholdOptions, id: \.self) { threshold in
                    Text(thresholdLabel(for: threshold))
                        .tag(threshold)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(width: 90)
            .help("Minimum activity to show")
        }
    }

    private var hasActiveAppFilters: Bool {
        !viewModel.appSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || viewModel.appResourceFilter != .all
            || viewModel.appDisplayThresholdBytesPerSecond > 0
            || viewModel.activeAppsOnly
            || viewModel.showHelperProcesses
    }

    @ViewBuilder
    private func content(width: CGFloat) -> some View {
        let snapshotLists = viewModel.appSnapshotLists
        let liveSnapshots = snapshotLists.filtered
        let snapshots = interactionOrderedSnapshots(
            liveSnapshots: liveSnapshots,
            allSnapshots: snapshotLists.table
        )
        let totalCount = snapshotLists.table.count
        let table = editMetrics ? nil : AppTablePresentation(
            snapshotLists.table, metric: viewModel.rankingResource, width: width - tableScrollbarReserve
        )

        VStack(alignment: .leading, spacing: 3) {
            if editMetrics {
                appResourceTableHeader(visibleCount: snapshots.count, totalCount: totalCount)
            } else if let table, !initialSamplePending {
                overviewHeader(snapshots.count, totalCount, table: table)
            }

            if let message = viewModel.visiblePerAppStatusMessage {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(message)
                        .foregroundStyle(.primary)
                }
                    .font(.caption)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Process monitoring warning: \(message)")
            }

            if !viewModel.appSnapshots.isEmpty, !viewModel.appSnapshotsAreFresh {
                Label("Refreshing process data…", systemImage: "arrow.clockwise")
                    .font(.caption)
                    .foregroundStyle(Color.accessibleSecondaryText)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
            }

            if viewModel.appSnapshots.isEmpty {
                emptyState(
                    title: "Collecting application activity…",
                    systemImage: "clock.arrow.circlepath"
                )
            } else if snapshots.isEmpty {
                emptyState(
                    title: emptyAppTableMessage,
                    systemImage: "line.3.horizontal.decrease.circle"
                )
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        appResourceList(snapshots, scale: table)
                            .padding(.trailing, tableScrollbarReserve)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onAppear {
                        DispatchQueue.main.async {
                            proxy.scrollTo(appListTopAnchorID, anchor: .top)
                        }
                    }
                    .onChange(of: tableScrollResetID) { _ in
                        lockedAppOrder = (isAppTableHovered || focusedAppControlKey != nil)
                            && viewModel.displayedAppSortOrder != .custom
                            ? liveSnapshots.map(\.orderKey)
                            : nil
                        DispatchQueue.main.async {
                            proxy.scrollTo(appListTopAnchorID, anchor: .top)
                        }
                    }
                    .onHover { hovering in
                        isAppTableHovered = hovering
                        if hovering, viewModel.displayedAppSortOrder != .custom {
                            lockedAppOrder = lockedAppOrder ?? liveSnapshots.map(\.orderKey)
                        } else if focusedAppControlKey == nil {
                            lockedAppOrder = nil
                        }
                    }
                    .transaction { transaction in
                        if viewModel.displayedAppSortOrder != .custom {
                            transaction.animation = nil
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func interactionOrderedSnapshots(
        liveSnapshots: [AppResourceSnapshot],
        allSnapshots: [AppResourceSnapshot]
    ) -> [AppResourceSnapshot] {
        guard
            viewModel.displayedAppSortOrder != .custom,
            let lockedAppOrder
        else {
            return liveSnapshots
        }

        var byKey: [String: AppResourceSnapshot] = [:]
        for snapshot in allSnapshots {
            byKey[snapshot.orderKey] = snapshot
        }

        // Keep both order and membership stable while the pointer is inside
        // the table. Values still come from the freshest snapshot, and a
        // process that actually ended disappears because it is no longer in
        // the unfiltered table source.
        return lockedAppOrder.compactMap { byKey[$0] }
    }

    private var appListTopAnchorID: String {
        "app-list-top"
    }

    private var tableScrollResetID: String {
        [
            viewModel.appSearchText,
            viewModel.appResourceFilter.rawValue,
            ranked ? "ranking" : "overview",
            viewModel.displayedAppSortOrder.rawValue,
            String(viewModel.appDisplayThresholdBytesPerSecond),
            viewModel.activeAppsOnly ? "active" : "all",
            viewModel.showHelperProcesses ? "helpers" : "grouped"
        ].joined(separator: "|")
    }

    private func appResourceTableHeader(visibleCount: Int, totalCount: Int) -> some View {
        let countText = visibleCount == totalCount
            ? "\(totalCount)"
            : "\(visibleCount) of \(totalCount)"

        return HStack(spacing: 8) {
            metricHeader(
                "Applications · \(countText)",
                width: AppResourceRow.columnWidths.application,
                alignment: .leading,
                sortOrder: .name
            )

            metricHeader("CPU", width: AppResourceRow.columnWidths.cpu, alignment: .trailing, sortOrder: .cpuRate)
            metricHeader("Memory", width: AppResourceRow.columnWidths.ram, alignment: .trailing, sortOrder: .memoryRate)
            metricHeader("Disk", width: AppResourceRow.columnWidths.disk, alignment: .trailing, sortOrder: .diskRate)
            metricHeader("Network", width: AppResourceRow.columnWidths.network, alignment: .trailing, sortOrder: .networkRate)
            Color.clear
                .frame(width: AppResourceRow.columnWidths.kill, height: 1)
        }
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: 18)
        .padding(.trailing, tableScrollbarReserve)
    }

    private func overviewHeader(_ visible: Int, _ total: Int, table: AppTablePresentation) -> some View {
        let count = visible == total ? String(total) : "\(visible) of \(total)"
        return HStack(spacing: 8) {
            if ranked {
                Text("Applications · " + count)
                    .padding(.leading, 7).frame(width: table.appWidth, alignment: .leading)
                HStack(spacing: 6) {
                    Text("Ranked by " + selectedResource.title)
                    Image(systemName: "arrow.down").font(.caption)
                }
                .foregroundStyle(selectedResource.ink(scheme))
                .frame(maxWidth: .infinity, alignment: .trailing)
                Color.clear.frame(width: 24, height: 1)
            } else {
                metricHeader("Applications · " + count, width: table.appWidth - 7, alignment: .leading, sortOrder: .name).padding(.leading, 7)
                ForEach(LoadMetric.allCases, id: \.self) { lens in
                    metricHeader(lens.title, width: table.metricWidth, alignment: .trailing, sortOrder: lens.sort)
                }
                Color.clear.frame(width: 24, height: 1)
            }
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(Color.accessibleSecondaryText)
        .padding(.trailing, tableScrollbarReserve)
        .frame(maxWidth: .infinity, minHeight: 27)
        .background(Color.primary.opacity(0.047), in: RoundedRectangle(cornerRadius: 6))
    }

    private func appResourceList(_ snapshots: [AppResourceSnapshot], scale: AppTablePresentation?) -> some View {
        let isReordering = viewModel.displayedAppSortOrder == .custom

        // Only build rows in and near the viewport. Hundreds of off-screen
        // rows otherwise relayout on every sample and delay opening the panel.
        return LazyVStack(alignment: .leading, spacing: 0) {
            Color.clear
                .frame(height: 1)
                .id(appListTopAnchorID)

            ForEach(Array(snapshots.enumerated()), id: \.element.id) { index, snapshot in
                AppResourceRow(
                    snapshot: snapshot,
                    scale: scale,
                    showsDragHandle: isReordering,
                    allowsTermination: viewModel.appSnapshotsAreFresh,
                    canMoveUp: isReordering && index > snapshots.startIndex,
                    canMoveDown: isReordering && index < snapshots.index(before: snapshots.endIndex),
                    moveUp: {
                        guard index > snapshots.startIndex else { return }
                        viewModel.moveApp(
                            withKey: snapshot.orderKey,
                            relativeTo: snapshots[snapshots.index(before: index)].orderKey
                        )
                    },
                    moveDown: {
                        guard index < snapshots.index(before: snapshots.endIndex) else { return }
                        viewModel.moveApp(
                            withKey: snapshot.orderKey,
                            relativeTo: snapshots[snapshots.index(after: index)].orderKey
                        )
                    },
                    interactionFocusChanged: { focused in
                        updateAppControlFocus(
                            snapshot.orderKey,
                            focused: focused,
                            visibleOrder: snapshots.map(\.orderKey)
                        )
                    }
                ) {
                    confirmTermination(of: snapshot)
                }
                .frame(minHeight: editMetrics ? 42 : 30)
                .background(
                    draggedAppKey == snapshot.orderKey ? Color.accentColor.opacity(0.12) : Color.clear
                )
                .contentShape(Rectangle())
                .dropDestination(for: AppOrderDragItem.self) { items, _ in
                    guard
                        isReordering,
                        let draggedKey = items.first?.key,
                        draggedKey != snapshot.orderKey
                    else {
                        draggedAppKey = nil
                        return false
                    }

                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                        viewModel.moveApp(withKey: draggedKey, relativeTo: snapshot.orderKey)
                    }
                    draggedAppKey = nil
                    return true
                } isTargeted: { isTargeted in
                    if isTargeted, isReordering {
                        draggedAppKey = snapshot.orderKey
                    } else if draggedAppKey == snapshot.orderKey {
                        draggedAppKey = nil
                    }
                }

                Divider().opacity(0.58)
            }

            if isReordering {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.to.line")
                    Text("Drop here to move to the end")
                }
                .font(.caption)
                .foregroundStyle(draggedAppKey == appListEndTargetID ? Color.accentColor : Color.accessibleSecondaryText)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(
                    draggedAppKey == appListEndTargetID
                        ? Color.accentColor.opacity(0.08)
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .contentShape(Rectangle())
                .dropDestination(for: AppOrderDragItem.self) { items, _ in
                    guard let draggedKey = items.first?.key else {
                        draggedAppKey = nil
                        return false
                    }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                        viewModel.moveAppToEnd(withKey: draggedKey)
                    }
                    draggedAppKey = nil
                    return true
                } isTargeted: { isTargeted in
                    if isTargeted {
                        draggedAppKey = appListEndTargetID
                    } else if draggedAppKey == appListEndTargetID {
                        draggedAppKey = nil
                    }
                }
            }
        }
    }

    private var appListEndTargetID: String {
        "app-list-end-drop-target"
    }

    private func updateAppControlFocus(
        _ key: String,
        focused: Bool,
        visibleOrder: [String]
    ) {
        if focused {
            focusedAppControlKey = key
            if viewModel.displayedAppSortOrder != .custom {
                lockedAppOrder = lockedAppOrder ?? visibleOrder
            }
        } else if focusedAppControlKey == key {
            focusedAppControlKey = nil
            if !isAppTableHovered {
                lockedAppOrder = nil
            }
        }
    }

    private var emptyAppTableMessage: String {
        hasActiveAppFilters
            ? "No applications match the current filters."
            : "No applications to show."
    }

    private func emptyState(title: String, systemImage: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text(title)
                .font(.callout)
                .foregroundStyle(Color.accessibleSecondaryText)
                .multilineTextAlignment(.center)

            if hasActiveAppFilters, !viewModel.appSnapshots.isEmpty {
                Button("Reset filters") {
                    viewModel.resetAppFilters()
                }
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func thresholdLabel(for threshold: Double) -> String {
        switch viewModel.appResourceFilter {
        case .all:
            return threshold <= 0 ? "Off" : "\(Int(threshold)) pts"
        case .cpu:
            return threshold <= 0 ? "Off" : "\(Int(threshold))%"
        case .memory:
            let formatter = ByteCountFormatter()
            formatter.countStyle = .memory
            formatter.isAdaptive = true
            return threshold <= 0 ? "Off" : formatter.string(fromByteCount: Int64(threshold))
        case .disk, .network:
            return ByteRateFormatter.thresholdString(for: threshold)
        }
    }

    private func metricHeader(
        _ title: String,
        width: CGFloat?,
        alignment: Alignment = .leading,
        sortOrder: MenuBarViewModel.AppSortOrder
    ) -> some View {
        let isActive = viewModel.displayedAppSortOrder == sortOrder

        return Button {
            viewModel.setAppSortOrder(sortOrder)
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if isActive {
                    Image(systemName: sortOrder == .name ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
            }
            .font(.callout.weight(isActive ? .semibold : .medium))
            .foregroundStyle(isActive ? Color.accentColor : Color.accessibleSecondaryText)
        }
        .buttonStyle(.plain)
        .focused($focusedSortOrder, equals: sortOrder)
        .frame(width: width, alignment: alignment)
        .overlay {
            if focusedSortOrder == sortOrder {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(Color.accentColor, lineWidth: 2)
                    .padding(.horizontal, -3)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(
            sortOrder == .name ? "Sort by application name" : "Sort by \(title)"
        )
        .accessibilityValue(
            isActive
                ? (sortOrder == .name ? "Selected, ascending" : "Selected, descending")
                : "Not selected"
        )
    }

    private func metricChipPreview(_ metric: MenuBarViewModel.TrayMetric) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(metric.title)
                .font(.caption)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private func metricTitle(for metric: MenuBarViewModel.TrayMetric) -> String {
        switch metric {
        case .network: "Net"
        case .cpu: "CPU"
        case .cpuTemp: "Temp"
        case .memory: "Memory"
        case .disk: "Disk"
        case .externalDisk: "External Disk"
        }
    }

    private func metricValue(for metric: MenuBarViewModel.TrayMetric) -> String {
        switch metric {
        case .network:
            viewModel.networkTotalsLastUpdatedAt == nil ? "N/A" : ByteRateFormatter.networkCardRate(
                for: viewModel.totalDownloadBytesPerSecond + viewModel.totalUploadBytesPerSecond
            )
        case .cpu:
            viewModel.formattedCPUUsage
        case .cpuTemp:
            viewModel.formattedCPUTemperature
        case .memory:
            viewModel.formattedMemoryUsage
        case .disk:
            viewModel.formattedDiskActivity
        case .externalDisk:
            viewModel.formattedExternalDiskActivity
        }
    }

    private func historyColor(for metric: MenuBarViewModel.TrayMetric) -> Color {
        switch metric {
        case .network:
            .cyan
        case .cpu:
            viewModel.cpuUsagePercent >= 85 ? .red : (viewModel.cpuUsagePercent >= 65 ? .orange : .blue)
        case .cpuTemp:
            (viewModel.cpuTemperatureCelsius ?? 0) >= 90 ? .red : ((viewModel.cpuTemperatureCelsius ?? 0) >= 75 ? .orange : .pink)
        case .memory:
            viewModel.memoryUsagePercent >= 90 ? .red : (viewModel.memoryUsagePercent >= 75 ? .orange : .green)
        case .disk:
            .purple
        case .externalDisk:
            .blue
        }
    }

    private func confirmTermination(of snapshot: AppResourceSnapshot) {
        guard viewModel.appSnapshotsAreFresh else { return }
        let alert = NSAlert()
        alert.messageText = "Terminate \(snapshot.displayName)?"
        alert.informativeText = "Unsaved work or active transfers in this application may be interrupted."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Terminate")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.keyEquivalent = ""
        alert.buttons.last?.keyEquivalent = "\r"

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        viewModel.terminateProcess(snapshot)
    }
}

private struct AppResourceRow: View {
    let snapshot: AppResourceSnapshot
    let scale: AppTablePresentation?
    @Environment(\.colorScheme) private var colors
    let showsDragHandle: Bool
    let allowsTermination: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let moveUp: () -> Void
    let moveDown: () -> Void
    let interactionFocusChanged: (Bool) -> Void
    let terminate: () -> Void
    @State private var isHovered = false
    @FocusState private var isTerminateFocused: Bool

    struct ColumnWidths {
        // The table content is 606 pt wide after the popover sidebar and
        // scrollbar reserve. Keeping every column explicit makes the header
        // and rows share one grid even though the rows live in a ScrollView.
        let application: CGFloat = 238
        let cpu: CGFloat = 58
        let ram: CGFloat = 72
        let disk: CGFloat = 80
        let network: CGFloat = 86
        let kill: CGFloat = 32
    }
    static let columnWidths = ColumnWidths()

    private var canTerminate: Bool {
        snapshot.canTerminate && allowsTermination
    }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        formatter.isAdaptive = true
        return formatter
    }()

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            applicationCell
                .frame(width: scale?.appWidth ?? Self.columnWidths.application, alignment: .leading)

            if let scale {
                if let item = scale.metric {
                    amount(item, scale, expanded: true)
                } else {
                    ForEach(LoadMetric.allCases, id: \.self) { item in
                        amount(item, scale, expanded: false).frame(width: scale.metricWidth)
                    }
                }
            } else {
                Text(cpuText)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .lineLimit(1)
                    .frame(width: Self.columnWidths.cpu, alignment: .trailing)
                    .accessibilityLabel("CPU")
                    .accessibilityValue(cpuText == "N/A" ? "Unavailable or warming up" : cpuText == "–" ? "No activity" : cpuText)
                    .help("CPU usage; one fully used core is 100%. N/A means unavailable or warming up.")

                Text(memoryText)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: Self.columnWidths.ram, alignment: .trailing)
                    .accessibilityLabel("Memory")
                    .accessibilityValue(memoryText == "N/A" ? "Unavailable" : memoryText == "–" ? "Zero bytes reported" : memoryText)

                Text(snapshot.availableMetrics.contains(.disk) ? Self.rateText(snapshot.diskBytesPerSecond) : "N/A")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .frame(width: Self.columnWidths.disk, alignment: .trailing)
                    .accessibilityLabel("Disk")
                    .accessibilityValue(
                        !snapshot.availableMetrics.contains(.disk) ? "Unavailable or warming up" : snapshot.diskBytesPerSecond < 0.5
                            ? "No activity"
                            : ByteRateFormatter.string(for: snapshot.diskBytesPerSecond)
                    )

                networkCell
                    .frame(width: Self.columnWidths.network, alignment: .trailing)
            }

            Group {
                if canTerminate {
                    Button {
                        terminate()
                    } label: {
                        Image(systemName: "stop.circle")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(
                                isHovered || isTerminateFocused
                                    ? Color.red
                                    : Color.secondary
                            )
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focused($isTerminateFocused)
                    .opacity((isHovered || isTerminateFocused) ? 1 : 0)
                    .allowsHitTesting(isHovered || isTerminateFocused)
                    .help("Terminate \(snapshot.displayName)")
                    .overlay {
                        if isTerminateFocused {
                            Circle()
                                .stroke(Color.accentColor, lineWidth: 2)
                                .frame(width: 24, height: 24)
                                .allowsHitTesting(false)
                        }
                    }
                    .accessibilityLabel("Terminate \(snapshot.displayName)")
                } else {
                    Color.clear
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: scale == nil ? Self.columnWidths.kill : 24, alignment: .trailing)
        }
        .frame(maxWidth: .infinity)
        .onHover { isHovered = $0 }
        .onChange(of: isTerminateFocused) { focused in
            interactionFocusChanged(focused)
        }
        .onDisappear {
            if isTerminateFocused {
                interactionFocusChanged(false)
            }
        }
        .contextMenu {
            if showsDragHandle {
                Button("Move Up", action: moveUp)
                    .disabled(!canMoveUp)
                Button("Move Down", action: moveDown)
                    .disabled(!canMoveDown)
                Divider()
            }

            Button("Terminate \(snapshot.displayName)…", role: .destructive) {
                terminate()
            }
            .disabled(!canTerminate)
        }
    }

    private func amount(_ item: LoadMetric, _ scale: AppTablePresentation, expanded: Bool) -> some View {
        let n = item.value(snapshot)
        let peak = scale.maximum[item] ?? 0
        let ratio = peak > 0 ? min(max((n ?? 0) / peak, 0), 1) : 0
        let text = item.text(snapshot)
        let tint = item.color(colors)
        let leader = ratio == 1 && text != "–" && !expanded
        return HStack(spacing: 12) {
            if expanded {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.077))
                        if ratio > 0 && text != "–" {
                            Capsule().fill(tint).frame(width: geo.size.width * ratio)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 7)
                .accessibilityHidden(true)
            } else {
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                if leader {
                    Circle().fill(tint).frame(width: 6, height: 6).accessibilityHidden(true)
                }
                Text(text)
                    .font(.body.monospacedDigit().weight(ratio == 1 ? .semibold : .regular))
                    .foregroundStyle(leader ? item.ink(colors) : (text == "–" ? Color.accessibleSecondaryText : Color.primary))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(width: expanded ? 100 : nil, alignment: .trailing)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.graph.title)
        .accessibilityValue(text == "N/A" ? "Unavailable or warming up" :
            text == "–" ? "No activity" : (leader ? "Highest measured, " + text : text))
        .help(item.detail(snapshot))
    }

    @ViewBuilder
    private var applicationCell: some View {
        if showsDragHandle {
            applicationCellContent
                .contentShape(Rectangle())
                .draggable(AppOrderDragItem(key: snapshot.orderKey)) {
                    Label(snapshot.displayName, systemImage: "line.3.horizontal")
                        .font(.caption)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .help("Drag the application row to reorder, or press the handle for move commands")
        } else {
            applicationCellContent
        }
    }

    private var applicationCellContent: some View {
        HStack(alignment: .center, spacing: 8) {
            if showsDragHandle {
                Menu {
                    Button("Move Up", action: moveUp)
                        .disabled(!canMoveUp)
                    Button("Move Down", action: moveDown)
                        .disabled(!canMoveDown)
                } label: {
                    Image(systemName: "line.3.horizontal")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 14, height: 28)
                .contentShape(Rectangle())
                .help("Move \(snapshot.displayName)")
                .accessibilityLabel("Reorder \(snapshot.displayName)")
                .accessibilityHint("Press to move up or down. You can also drag the application row.")
            }

            Image(nsImage: snapshot.icon ?? NSWorkspace.shared.icon(for: .application))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 22, height: 22)
                .cornerRadius(5)
                .accessibilityHidden(true)

            Text(snapshot.displayName)
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(snapshot.displayName)
                .layoutPriority(1)
                .accessibilityLabel("Application")
                .accessibilityValue(snapshot.displayName)

            if snapshot.childProcessCount > 1 {
                Text("\(snapshot.childProcessCount)")
                    .font(.caption2.monospacedDigit())
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(Color.accessibleSecondaryText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
                    .accessibilityLabel("\(snapshot.childProcessCount) related processes")
            }
        }
    }

    private var cpuText: String {
        guard snapshot.availableMetrics.contains(.cpu) else { return "N/A" }
        return snapshot.cpuUsagePercent < 0.05
            ? "–"
            : String(format: "%.1f%%", snapshot.cpuUsagePercent)
    }

    private var memoryText: String {
        guard snapshot.availableMetrics.contains(.memory) else { return "N/A" }
        return snapshot.ramBytes == 0
            ? "–"
            : Self.byteFormatter.string(fromByteCount: Int64(snapshot.ramBytes))
    }

    @ViewBuilder
    private var networkCell: some View {
        if snapshot.hasPartialNetwork {
            Text("≥" + ByteRateFormatter.string(for: snapshot.networkBytesPerSecond))
                .font(.caption.weight(.medium).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .help("Combined traffic for measured processes only")
                .accessibilityLabel("Partial network estimate")
                .accessibilityValue(ByteRateFormatter.string(for: snapshot.networkBytesPerSecond))
        } else if !snapshot.availableMetrics.contains(.network) {
            Text("N/A")
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(Color.accessibleSecondaryText)
                .accessibilityLabel("Network")
                .accessibilityValue("Unavailable or warming up")
        } else if snapshot.networkBytesPerSecond < 0.5 {
            Text("–")
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(Color.accessibleSecondaryText)
                .accessibilityLabel("Network")
                .accessibilityValue("No activity")
        } else {
            VStack(alignment: .trailing, spacing: 1) {
                Text("↓ \(Self.rateText(snapshot.downloadBytesPerSecond))")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                Text("↑ \(Self.rateText(snapshot.uploadBytesPerSecond))")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Network")
            .accessibilityValue(
                "Download \(ByteRateFormatter.string(for: snapshot.downloadBytesPerSecond)), "
                    + "upload \(ByteRateFormatter.string(for: snapshot.uploadBytesPerSecond))"
            )
        }
    }

    private static func rateText(_ bytesPerSecond: Double) -> String {
        bytesPerSecond < 0.5 ? "–" : ByteRateFormatter.string(for: bytesPerSecond)
    }
}

extension LoadMetric {
    func color(_ scheme: ColorScheme) -> Color {
        switch (self, scheme == .dark) {
        case (.cpu, false): Color(red: 0.065, green: 0.385, blue: 0.82)
        case (.cpu, true): Color(red: 0.35, green: 0.69, blue: 1.0)
        case (.memory, false): Color(red: 0.02, green: 0.47, blue: 0.35)
        case (.memory, true): Color(red: 0.32, green: 0.83, blue: 0.64)
        case (.disk, false): Color(red: 0.46, green: 0.305, blue: 0.78)
        case (.disk, true): Color(red: 0.73, green: 0.60, blue: 1.0)
        case (.network, false): Color(red: 0.02, green: 0.425, blue: 0.57)
        case (.network, true): Color(red: 0.32, green: 0.78, blue: 0.90)
        }
    }

    func ink(_ scheme: ColorScheme) -> Color {
        if scheme == .dark { return color(scheme) }
        switch self {
        case .cpu: return Color(red: 0.02, green: 0.29, blue: 0.68)
        case .memory: return Color(red: 0.01, green: 0.37, blue: 0.25)
        case .disk: return Color(red: 0.36, green: 0.18, blue: 0.63)
        case .network: return Color(red: 0.02, green: 0.33, blue: 0.45)
        }
    }

    func value(_ row: AppResourceSnapshot) -> Double? {
        switch self {
        case .cpu: row.availableMetrics.contains(.cpu) ? row.cpuUsagePercent : nil
        case .memory: row.availableMetrics.contains(.memory) ? Double(row.ramBytes) : nil
        case .disk: row.availableMetrics.contains(.disk) ? row.diskBytesPerSecond : nil
        case .network: row.availableMetrics.contains(.network) ? row.networkBytesPerSecond : nil
        }
    }

    func text(_ row: AppResourceSnapshot) -> String {
        let formatted: String
        switch self {
        case .cpu:
            formatted = row.cpuUsagePercent.formatted(.number.precision(.fractionLength(1))) + "%"
        case .memory:
            formatted = ByteCountFormatter.string(fromByteCount: Int64(clamping: row.ramBytes), countStyle: .memory)
        case .disk:
            formatted = ByteRateFormatter.string(for: row.diskBytesPerSecond)
        case .network:
            formatted = ByteRateFormatter.string(for: row.networkBytesPerSecond)
        }
        if self == .network && row.hasPartialNetwork { return "≥" + formatted }
        guard let n = value(row) else { return "N/A" }
        return n < (self == .cpu ? 0.05 : 0.5) ? "–" : formatted
    }

    func detail(_ row: AppResourceSnapshot) -> String {
        guard value(row) != nil else { return text(row) }
        switch self {
        case .cpu: return "100% CPU equals one core"
        case .memory: return "Memory footprint"
        case .disk: return "Read " + ByteRateFormatter.string(for: row.diskReadBytesPerSecond) + " · Write " + ByteRateFormatter.string(for: row.diskWriteBytesPerSecond)
        case .network: return "Download " + ByteRateFormatter.string(for: row.downloadBytesPerSecond) + " · Upload " + ByteRateFormatter.string(for: row.uploadBytesPerSecond)
        }
    }
}

struct AppTablePresentation {
    let metric: LoadMetric?
    let maximum: [LoadMetric: Double]
    let appWidth: CGFloat
    let metricWidth: CGFloat

    init(_ rows: [AppResourceSnapshot], metric: LoadMetric?, width: CGFloat) {
        // Share one grid between the fixed header and the scrolling rows.
        // Leave room for five gaps and the trailing action button.
        appWidth = min(218, max(160, floor(width * 0.27)))
        metricWidth = floor((width - appWidth - 5 * 8 - 24) / 4)
        self.metric = metric
        var peaks: [LoadMetric: Double] = [:]
        for lens in LoadMetric.allCases where metric == nil || metric == lens {
            peaks[lens] = rows.lazy.compactMap { lens.value($0) }.max() ?? 0
        }
        maximum = peaks
    }
}
