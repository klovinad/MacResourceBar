import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var viewModel: MenuBarViewModel
    var resize: (CGFloat) -> Void = { _ in }
    @State private var advanced = false

    nonisolated static let size = NSSize(width: 472, height: 214)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                MenuBarEditor(viewModel: viewModel)
                Divider()
                HStack {
                    Toggle("Launch at login", isOn: Binding(
                        get: { viewModel.launchAtLoginEnabled }, set: viewModel.setLaunchAtLoginEnabled
                    ))
                    Spacer()
                    Picker("Refresh", selection: Binding(
                        get: { viewModel.highRefreshEnabled }, set: viewModel.setHighRefreshEnabled
                    )) {
                        Text("1 s").tag(true)
                        Text("10 s").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 180)
                }
                if let message = viewModel.settingsErrorMessage {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color.accessibleSecondaryText).font(.callout)
                }
                DisclosureGroup("Advanced", isExpanded: $advanced) {
                    advancedSettings
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { geometry in
                max(Self.size.height, geometry.size.height.rounded(.up))
            } action: { height in
                resize(height)
            }
        }
        .toggleStyle(.checkbox)
        .frame(minWidth: Self.size.width, minHeight: Self.size.height)
    }

    private var advancedSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            HStack {
                Text("Network totals")
                Spacer()
                Picker("Network totals", selection: Binding(
                    get: { viewModel.networkSource }, set: viewModel.setNetworkSource
                )) {
                    ForEach(NetworkTotalsMonitor.Source.allCases, id: \.self) { source in
                        Text(source.label).tag(source)
                    }
                }
                .labelsHidden()
                .frame(width: 160)
            }
            HStack {
                Text("Panel opacity")
                Spacer()
                Slider(value: Binding(
                    get: { viewModel.backgroundOpacity }, set: viewModel.setBackgroundOpacity
                ), in: 0.55...1, step: 0.05)
                .frame(width: 148)
                .accessibilityLabel("Panel opacity")
                .accessibilityValue(viewModel.backgroundOpacity.formatted(.percent.precision(.fractionLength(0))))
                Text(viewModel.backgroundOpacity, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            Divider()
            DiskSettings(viewModel: viewModel, directSelection: false)
        }
        .padding(.top, 6)
    }
}

struct MenuBarEditor: View {
    @ObservedObject var viewModel: MenuBarViewModel
    @State private var previewWidth = CGFloat.greatestFiniteMagnitude
    @State private var draggedMetric: MenuBarViewModel.TrayMetric?
    @State private var placement: TrayMetricDropPlacement?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                preview
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        if width > 0 { previewWidth = width }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(minHeight: 38)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Menu bar preview")
                    .accessibilityValue(viewModel.menuBarAccessibilityComponents.joined(separator: ", "))
                Picker("Menu bar style", selection: Binding(
                    get: { viewModel.menuBarLabelStyle }, set: viewModel.setMenuBarLabelStyle
                )) {
                    ForEach(MenuBarViewModel.MenuBarLabelStyle.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
                .labelsHidden()
                .frame(width: 152)
                .onMoveCommand(perform: viewModel.moveMenuBarLabelStyle)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .leading), count: 4), spacing: 4) {
                ForEach(viewModel.trayMetricOrder) { metric in
                    GeometryReader { geometry in
                        metricRow(metric, width: geometry.size.width)
                    }
                    .frame(height: 24)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Menu bar metrics")
        }
    }

    @ViewBuilder private var preview: some View {
        if let style = viewModel.menuBarLabelStyle.graphicStyle {
            let rows = MenuBarGraphicRenderer.previewRows(
                entries: viewModel.menuBarGraphicEntries(for: viewModel.menuBarLabelStyle),
                style: style, width: previewWidth
            )
            VStack(spacing: 4) {
                ForEach(rows.indices, id: \.self) { index in
                    Image(nsImage: MenuBarGraphicRenderer.image(for: rows[index]))
                        .renderingMode(.template)
                        .foregroundStyle(.primary)
                }
            }
        } else {
            Text(verbatim: previewText)
                .font(.body.monospacedDigit().weight(.medium))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var previewText: String {
        // Wrap between metrics, keeping paired rates and units such as MB/s together.
        var text = ""
        var previousPair: String?
        for slot in viewModel.menuBarDisplaySlots(for: viewModel.menuBarLabelStyle) {
            if !text.isEmpty {
                let paired = slot.pairID != nil && slot.pairID == previousPair
                text += paired ? "\u{00a0}" : viewModel.menuBarComponentSeparator
            }
            text += slot.text.replacingOccurrences(of: " ", with: "\u{00a0}")
                .replacingOccurrences(of: "/", with: "/\u{2060}")
            previousPair = slot.pairID
        }
        return text
    }

    private func metricRow(_ metric: MenuBarViewModel.TrayMetric, width: CGFloat) -> some View {
        let required = viewModel.trayMetricEnabled(metric) && viewModel.selectedTrayMetrics.count == 1
        let label = metric == .externalDisk ? "External" : metric.title
        return Toggle(label, isOn: Binding(
            get: { viewModel.trayMetricEnabled(metric) },
            set: { enabled in
                if enabled != viewModel.trayMetricEnabled(metric) { viewModel.toggleTrayMetric(metric) }
            }
        ))
        .toggleStyle(.checkbox)
        .accessibilityLabel(metric.title)
        .disabled(required)
        .help(required ? "Keep at least one metric visible" : "Drag or use the arrow keys to reorder")
        .onMoveCommand { direction in
            switch direction {
            case .left, .up: moveTrayMetric(metric, direction: -1)
            case .right, .down: moveTrayMetric(metric, direction: 1)
            default: break
            }
        }
        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
        .contextMenu { moveCommands(metric) }
        .accessibilityActions { moveCommands(metric) }
        .onDrag {
            draggedMetric = metric
            placement = nil
            return NSItemProvider(object: metric.rawValue as NSString)
        } preview: { Text(metric.title).padding(8) }
        .onDrop(of: [.utf8PlainText], delegate: TrayMetricDropDelegate(
            targetMetric: metric, targetWidth: width, draggedMetric: $draggedMetric, dropPlacement: $placement,
            animation: reduceMotion ? nil : .easeOut(duration: 0.12)
        ) { source, target, edge in
            viewModel.moveTrayMetric(source, relativeTo: target, insertAfter: edge == .after)
        })
        .overlay(alignment: placement?.edge == .before ? .leading : .trailing) {
            if placement?.targetMetric == metric {
                Capsule().fill(Color.accentColor).frame(width: 2)
            }
        }
    }

    @ViewBuilder private func moveCommands(_ metric: MenuBarViewModel.TrayMetric) -> some View {
        Button("Move earlier") { moveTrayMetric(metric, direction: -1) }
            .disabled(!canMoveTrayMetric(metric, direction: -1))
        Button("Move later") { moveTrayMetric(metric, direction: 1) }
            .disabled(!canMoveTrayMetric(metric, direction: 1))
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
}

struct DiskSettings: View {
    @ObservedObject var viewModel: MenuBarViewModel
    let directSelection: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("External disks")
                Spacer()
                Picker("External disks", selection: Binding(
                    get: { viewModel.externalDiskSelectionMode }, set: viewModel.setExternalDiskSelectionMode
                )) {
                    ForEach(MenuBarViewModel.ExternalDiskSelectionMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 160)
            }
            ForEach(viewModel.availableExternalDiskActivities) { disk in
                diskRow(disk)
            }
        }
        .toggleStyle(.checkbox)
    }

    private func diskRow(_ disk: ExternalDiskActivity) -> some View {
        let selected = directSelection ? viewModel.externalDiskShownInMenuBar(disk) : viewModel.externalDiskSelected(disk)
        return Toggle(isOn: Binding(
            get: { directSelection ? viewModel.externalDiskShownInMenuBar(disk) : viewModel.externalDiskSelected(disk) },
            set: { enabled in
                if directSelection { viewModel.setExternalDiskShownInMenuBar(disk, shown: enabled) }
                else { viewModel.setExternalDisk(disk, selected: enabled) }
            }
        )) {
            HStack(spacing: 10) {
                Image(systemName: disk.systemImageName)
                VStack(alignment: .leading, spacing: 3) {
                    Text(viewModel.externalDiskDisplayLabel(for: disk)).lineLimit(1).truncationMode(.middle)
                    Text([disk.bsdName, viewModel.externalDiskCapacityText(for: disk)].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Color.accessibleSecondaryText)
                }
                Spacer()
                Text(viewModel.externalDiskRateText(for: disk)).monospacedDigit()
            }
        }
        .accessibilityLabel(disk.displayName)
        .accessibilityValue("\(disk.bsdName), \(selected ? "selected" : "not selected")")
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
    let targetWidth: CGFloat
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
            edge: info.location.x < targetWidth / 2 ? .before : .after
        )
    }

    private func clearDragState() {
        draggedMetric = nil
        dropPlacement = nil
    }
}
