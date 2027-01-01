import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var viewModel: MenuBarViewModel
    var resize: (CGFloat) -> Void = { _ in }
    @State private var advanced = false

    nonisolated static let size = NSSize(width: 472, height: 280)

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                MenuBarEditor(viewModel: viewModel)
                    .padding(.bottom, 10)
                Divider()
                SettingsRow("Refresh interval", symbol: "arrow.clockwise") {
                    Picker("Refresh interval", selection: Binding(
                        get: { viewModel.highRefreshEnabled }, set: viewModel.setHighRefreshEnabled
                    )) {
                        Text("1 second").tag(true)
                        Text("10 seconds").tag(false)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 186)
                }
                SettingsRow("Launch at login", symbol: "power") {
                    Toggle("Launch at login", isOn: Binding(
                        get: { viewModel.launchAtLoginEnabled }, set: viewModel.setLaunchAtLoginEnabled
                    ))
                    .labelsHidden()
                }
                if let message = viewModel.settingsErrorMessage {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color.accessibleSecondaryText).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                DisclosureGroup("Advanced", isExpanded: $advanced) {
                    advancedSettings
                }
                .disclosureGroupStyle(SettingsDisclosureStyle())
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { geometry in
                max(Self.size.height, geometry.size.height.rounded(.up))
            } action: { height in
                resize(height)
            }
        }
        .toggleStyle(.switch)
        .frame(minWidth: Self.size.width, minHeight: Self.size.height)
    }

    private var advancedSettings: some View {
        VStack(spacing: 0) {
            SettingsRow("Network totals", symbol: "network") {
                SettingsChoice(
                    title: "Network totals",
                    selection: Binding(get: { viewModel.networkSource }, set: viewModel.setNetworkSource),
                    options: NetworkTotalsMonitor.Source.allCases,
                    label: \.label
                )
            }
            SettingsRow("Panel opacity", symbol: "circle.lefthalf.filled") {
                HStack(spacing: 6) {
                    Slider(value: Binding(
                        get: { viewModel.backgroundOpacity }, set: viewModel.setBackgroundOpacity
                    ), in: 0.55...1, step: 0.05)
                    .accessibilityLabel("Panel opacity")
                    .accessibilityValue(viewModel.backgroundOpacity.formatted(.percent.precision(.fractionLength(0))))
                    Text(viewModel.backgroundOpacity, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit().frame(width: 40, alignment: .trailing)
                }
                .frame(width: 186)
            }
            Divider()
            DiskSettings(viewModel: viewModel, directSelection: false)
        }
    }
}

private struct SettingsRow<Control: View>: View {
    let title: String
    let symbol: String
    let control: Control

    init(_ title: String, symbol: String, @ViewBuilder control: () -> Control) {
        self.title = title
        self.symbol = symbol
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(Color.accessibleSecondaryText)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 8)
            control
        }
        .frame(minHeight: 35)
    }
}

private struct SettingsChoice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    let label: (Value) -> String

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.self) { option in
                    Text(label(option)).tag(option)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text(label(selection))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .accessibilityLabel(title)
        .accessibilityValue(label(selection))
    }
}

private struct SettingsDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 0) {
            Button {
                configuration.isExpanded.toggle()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "slider.horizontal.3")
                        .foregroundStyle(Color.accessibleSecondaryText)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    configuration.label
                    Spacer()
                    Image(systemName: configuration.isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accessibleSecondaryText)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 35)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            if configuration.isExpanded {
                configuration.content
            }
        }
    }
}

struct MenuBarEditor: View {
    @ObservedObject var viewModel: MenuBarViewModel
    @State private var previewWidth = CGFloat.greatestFiniteMagnitude
    @State private var draggedMetric: MenuBarViewModel.TrayMetric?
    @State private var placement: TrayMetricDropPlacement?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Menu bar").font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                SettingsChoice(
                    title: "Menu bar style",
                    selection: Binding(get: { viewModel.menuBarLabelStyle }, set: viewModel.setMenuBarLabelStyle),
                    options: MenuBarViewModel.MenuBarLabelStyle.allCases,
                    label: \.label
                )
                .onMoveCommand(perform: viewModel.moveMenuBarLabelStyle)
            }
            .frame(minHeight: 24)

            preview
                .frame(minWidth: 0, maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if width > 0 { previewWidth = width }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(minHeight: 46)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LinearGradient(
                            colors: [Color(red: 0.11, green: 0.20, blue: 0.34), Color(red: 0.075, green: 0.105, blue: 0.18)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(.white.opacity(0.14))
                        }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Menu bar preview")
                .accessibilityValue(viewModel.menuBarAccessibilityComponents.joined(separator: ", "))

            HStack(spacing: 0) {
                ForEach(viewModel.trayMetricOrder) { metric in
                    GeometryReader { geometry in
                        metricRow(metric, width: geometry.size.width)
                    }
                }
            }
            .frame(height: 50)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Menu bar metrics")
        }
    }

    @ViewBuilder private var preview: some View {
        if let style = viewModel.menuBarLabelStyle.graphicStyle {
            let minimumScale: CGFloat = style == .twoLinesIcons ? 1 : 1.25
            let rows = MenuBarGraphicRenderer.previewRows(
                entries: viewModel.menuBarGraphicEntries(for: viewModel.menuBarLabelStyle),
                style: style, width: style == .letters ? .greatestFiniteMagnitude : previewWidth / minimumScale
            )
            // Use spare room for magnification before wrapping the network pair.
            let widest = rows.map { $0.size.width }.max() ?? 1
            let fit = previewWidth / max(widest, 1)
            let scale = style == .letters ? min(1, fit) : min(1.25, max(minimumScale, fit))
            VStack(spacing: 4) {
                ForEach(rows.indices, id: \.self) { index in
                    Image(nsImage: MenuBarGraphicRenderer.image(for: rows[index]))
                        .resizable()
                        .renderingMode(.template)
                        .interpolation(.high)
                        .frame(width: rows[index].size.width * scale, height: rows[index].size.height * scale)
                        .foregroundStyle(.white)
                }
            }
        } else {
            Text(verbatim: previewText)
                .font(.body.monospacedDigit().weight(.medium))
                .foregroundStyle(.white)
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
        return Toggle(isOn: Binding(
            get: { viewModel.trayMetricEnabled(metric) },
            set: { enabled in
                if enabled != viewModel.trayMetricEnabled(metric) { viewModel.toggleTrayMetric(metric) }
            }
        )) {
            Text(metric.shortLabel)
        }
        .toggleStyle(MetricToggleStyle(metric: metric, required: required))
        .accessibilityLabel(metric.title)
        .help(required ? "Keep at least one metric visible" : "Drag or use the arrow keys to reorder")
        .onMoveCommand { direction in
            switch direction {
            case .left, .up: moveTrayMetric(metric, direction: -1)
            case .right, .down: moveTrayMetric(metric, direction: 1)
            default: break
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

private extension MenuBarViewModel.TrayMetric {
    var shortLabel: String {
        switch self {
        case .cpuTemp: "Temp"
        case .externalDisk: "External"
        default: title
        }
    }

    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .gpu: "display"
        case .cpuTemp: "thermometer.medium"
        case .memory: "memorychip"
        case .disk: "internaldrive"
        case .externalDisk: "externaldrive"
        case .network: "network"
        }
    }
}

// The last enabled metric stays visible even when the user cannot deselect it.
private struct MetricButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.65 : 1)
    }
}

private struct MetricToggleStyle: ToggleStyle {
    let metric: MenuBarViewModel.TrayMetric
    let required: Bool
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    private var metricColor: Color {
        switch metric {
        case .cpu: LoadMetric.cpu.color(colorScheme)
        case .gpu: colorScheme == .dark ? Color(red: 0.6, green: 0.78, blue: 1) : .indigo
        case .memory: LoadMetric.memory.color(colorScheme)
        case .network: LoadMetric.network.color(colorScheme)
        case .disk, .externalDisk: LoadMetric.disk.color(colorScheme)
        case .cpuTemp: colorScheme == .dark ? Color(red: 1, green: 0.65, blue: 0.32) : Color(red: 0.72, green: 0.29, blue: 0.02)
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let active = configuration.isOn
        let tint = metricColor
        Button {
            configuration.isOn.toggle()
        } label: {
            VStack(spacing: 5) {
                Image(systemName: metric.symbol)
                    .font(.system(size: 18, weight: .medium))
                    .frame(height: 23)
                    .foregroundStyle(active ? tint : Color.accessibleSecondaryText)
                    .overlay(alignment: .bottomTrailing) {
                        if active {
                            Image(systemName: "checkmark")
                                .font(.system(size: 7, weight: .heavy))
                                .foregroundStyle(colorScheme == .dark ? .black : .white)
                                .frame(width: 11, height: 11)
                                .background(tint, in: Circle())
                                .padding(1.5)
                                .background(.background, in: Circle())
                                .offset(x: 8, y: 3)
                        }
                    }
                configuration.label
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(active ? Color.primary : Color.accessibleSecondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(hovered ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(MetricButtonStyle())
        .disabled(required)
        .onHover { hovered = $0 }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.checkbox)
                .disabled(required)
        }
    }
}

struct DiskSettings: View {
    @ObservedObject var viewModel: MenuBarViewModel
    let directSelection: Bool

    var body: some View {
        VStack(spacing: 0) {
            SettingsRow("External disks", symbol: "externaldrive") {
                SettingsChoice(
                    title: "External disks",
                    selection: Binding(get: { viewModel.externalDiskSelectionMode }, set: viewModel.setExternalDiskSelectionMode),
                    options: MenuBarViewModel.ExternalDiskSelectionMode.allCases,
                    label: \.label
                )
            }
            ForEach(viewModel.availableExternalDiskActivities) { disk in
                diskRow(disk)
            }
        }
        .toggleStyle(.switch)
    }

    private func diskRow(_ disk: ExternalDiskActivity) -> some View {
        HStack(spacing: 10) {
            Image(systemName: disk.systemImageName)
                .foregroundStyle(Color.accessibleSecondaryText)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.externalDiskDisplayLabel(for: disk)).lineLimit(1).truncationMode(.middle)
                Text([disk.bsdName, viewModel.externalDiskCapacityText(for: disk)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(Color.accessibleSecondaryText)
            }
            Spacer(minLength: 4)
            Text(viewModel.externalDiskRateText(for: disk)).monospacedDigit()
                .foregroundStyle(Color.accessibleSecondaryText)
            Toggle(disk.displayName, isOn: Binding(
                get: { directSelection ? viewModel.externalDiskShownInMenuBar(disk) : viewModel.externalDiskSelected(disk) },
                set: { enabled in
                    if directSelection { viewModel.setExternalDiskShownInMenuBar(disk, shown: enabled) }
                    else { viewModel.setExternalDisk(disk, selected: enabled) }
                }
            ))
            .labelsHidden()
        }
        .frame(minHeight: 44)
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
