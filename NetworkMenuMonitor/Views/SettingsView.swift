import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var viewModel: MenuBarViewModel
    @State private var page: Page = .general

    private enum Page: String, CaseIterable {
        case general = "General"
        case menuBar = "Menu Bar"
        case processes = "Processes"
        case disks = "Disks"
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $page) {
                ForEach(Page.allCases, id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch page {
                    case .general:
                        generalSettings
                    case .menuBar:
                        MenuBarEditor(viewModel: viewModel)
                    case .processes:
                        processSettings
                    case .disks:
                        DiskSettings(viewModel: viewModel, directSelection: false)
                    }
                }
                .frame(maxWidth: 620, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
            .id(page)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 480, minHeight: 420)
    }

    @ViewBuilder private var generalSettings: some View {
        SettingsGroup("Startup & appearance") {
            Toggle("Launch at login", isOn: Binding(
                get: { viewModel.launchAtLoginEnabled }, set: viewModel.setLaunchAtLoginEnabled
            ))
            if let message = viewModel.settingsErrorMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .accessibilityLabel("Settings warning: " + message)
            }
            Divider()
            HStack(spacing: 10) {
                Text("Panel opacity")
                Spacer()
                Slider(value: Binding(
                    get: { viewModel.backgroundOpacity }, set: viewModel.setBackgroundOpacity
                ), in: 0.55...1, step: 0.05)
                .frame(width: 158)
                .accessibilityLabel("Panel opacity")
                .accessibilityValue(viewModel.backgroundOpacity.formatted(.percent.precision(.fractionLength(0))))
                Text(viewModel.backgroundOpacity, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .frame(width: 44, alignment: .trailing)
            }
        }

        SettingsGroup("Monitoring") {
            HStack {
                Text("Refresh interval")
                Spacer()
                Picker("Refresh interval", selection: Binding(
                    get: { viewModel.highRefreshEnabled }, set: viewModel.setHighRefreshEnabled
                )) {
                    Text("1 second").tag(true)
                    Text("10 seconds").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 196)
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Network totals")
                    Text(networkScope).font(.caption).foregroundStyle(Color.accessibleSecondaryText)
                }
                Spacer()
                Picker("Network totals", selection: Binding(
                    get: { viewModel.networkSource }, set: viewModel.setNetworkSource
                )) {
                    ForEach(NetworkTotalsMonitor.Source.allCases, id: \.self) { source in
                        Text(source.label).tag(source)
                    }
                }
                .labelsHidden()
                .frame(width: 148)
            }
        }

        SettingsGroup("Diagnostics") {
            status("System", viewModel.systemMetricsFreshnessText)
            status("Network", viewModel.networkFreshnessText)
            status("Applications", viewModel.processMonitoringStateText)
            if viewModel.monitoringHasIssue {
                Divider()
                Label(viewModel.monitoringIssueDetails, systemImage: "exclamationmark.triangle")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var networkScope: String {
        switch viewModel.networkSource {
        case .primary: "Follows the active macOS route."
        case .physical: "Combines active Wi-Fi and Ethernet connections."
        case .allIncludingVPN: "Includes traffic from VPN tunnels."
        }
    }

    private func status(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
            Spacer(minLength: 0)
            Text(value)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(Color.accessibleSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var processSettings: some View {
        SettingsGroup("Applications") {
            Toggle("Show active apps only", isOn: Binding(
                get: { viewModel.activeAppsOnly }, set: viewModel.setActiveAppsOnly
            ))
            Divider()
            Toggle("List helper processes separately", isOn: Binding(
                get: { viewModel.showHelperProcesses }, set: viewModel.setShowHelperProcesses
            ))
            Divider()
            settingPicker("Sort by") {
                Picker("Sort by", selection: Binding(
                    get: { viewModel.appSortOrder }, set: viewModel.setAppSortOrder
                )) {
                    ForEach(MenuBarViewModel.AppSortOrder.allCases, id: \.self) { order in
                        Text(order.label).tag(order)
                            .disabled(viewModel.showHelperProcesses && order == .custom)
                    }
                }
            }
            Divider()
            settingPicker("Filter by") {
                Picker("Filter by", selection: Binding(
                    get: { viewModel.appResourceFilter }, set: viewModel.setAppResourceFilter
                )) {
                    ForEach(MenuBarViewModel.AppResourceFilter.allCases, id: \.self) { filter in
                        Text(filter.label).tag(filter)
                    }
                }
            }
            if viewModel.appResourceFilter != .all {
                Divider()
                settingPicker("Minimum") {
                    Picker("Minimum", selection: Binding(
                        get: { viewModel.appDisplayThresholdBytesPerSecond }, set: viewModel.setAppDisplayThreshold
                    )) {
                        ForEach(viewModel.thresholdOptions, id: \.self) { value in
                            Text(thresholdLabel(for: value)).tag(value)
                        }
                    }
                }
            }
        }

        SettingsGroup("Current memory") {
            HStack(spacing: 8) {
                reading("Pressure", viewModel.memoryMetricIsAvailable ? viewModel.memoryPressureLabel : "N/A")
                Divider()
                reading("Compressed", viewModel.formattedCompressedMemory)
                Divider()
                reading("Swap used", viewModel.formattedSwapUsed)
            }
        }
    }

    private func reading(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.callout).foregroundStyle(Color.accessibleSecondaryText)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func settingPicker<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(label)
            Spacer()
            control().labelsHidden().frame(width: 148)
        }
    }

    private func thresholdLabel(for threshold: Double) -> String {
        switch viewModel.appResourceFilter {
        case .all:
            return "Off"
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
}

private struct SettingsSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.accessibilityHidden(true)
            Spacer(minLength: 0)
            Toggle(configuration)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

private struct SettingsGroup<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 9) {
                content
            }
            .toggleStyle(SettingsSwitch())
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
            .overlay {
                RoundedRectangle(cornerRadius: 11).stroke(Color.primary.opacity(0.09), lineWidth: 1)
            }
        }
    }
}

struct MenuBarEditor: View {
    @ObservedObject var viewModel: MenuBarViewModel
    @State private var draggedMetric: MenuBarViewModel.TrayMetric?
    @State private var placement: TrayMetricDropPlacement?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsGroup("Appearance") {
                HStack {
                    Text("Style")
                    Spacer()
                    Picker("Style", selection: Binding(
                        get: { viewModel.menuBarLabelStyle }, set: viewModel.setMenuBarLabelStyle
                    )) {
                        ForEach(MenuBarViewModel.MenuBarLabelStyle.allCases) { style in
                            Text(style.label).tag(style)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 180)
                    .onMoveCommand(perform: viewModel.moveMenuBarLabelStyle)
                }
                ScrollView(.horizontal) {
                    preview.padding(.horizontal, 10).frame(height: 38)
                }
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Menu bar preview")
                .accessibilityValue(viewModel.menuBarAccessibilityComponents.joined(separator: ", "))
                Text(viewModel.menuBarLabelStyle.helpText)
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.caption).foregroundStyle(Color.accessibleSecondaryText)
            }
            SettingsGroup("Menu bar metrics") {
                VStack(spacing: 0) {
                    ForEach(viewModel.trayMetricOrder) { metric in
                        if metric != viewModel.trayMetricOrder.first { Divider() }
                        metricRow(metric)
                    }
                }
                Text("Drag to reorder. Keep at least one metric visible.")
                    .font(.caption).foregroundStyle(Color.accessibleSecondaryText)
            }
        }
    }

    @ViewBuilder private var preview: some View {
        if let style = viewModel.menuBarLabelStyle.graphicStyle {
            Image(nsImage: MenuBarGraphicRenderer.image(for: MenuBarGraphicRenderer.layout(
                entries: viewModel.menuBarGraphicEntries(for: viewModel.menuBarLabelStyle), style: style
            )))
            .renderingMode(.template)
            .foregroundStyle(.primary)
        } else {
            Text(viewModel.menuBarTitle)
                .font(.body.monospacedDigit().weight(.medium))
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func metricRow(_ metric: MenuBarViewModel.TrayMetric) -> some View {
        let required = viewModel.trayMetricEnabled(metric) && viewModel.selectedTrayMetrics.count == 1
        let resource = LoadMetric.allCases.first { $0.graph == metric }
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.secondary)
                .imageScale(.small)
                .accessibilityHidden(true)
            Image(systemName: resource?.symbol ?? auxiliaryIcon(metric))
                .frame(width: 18).foregroundStyle(resource?.color(scheme) ?? .secondary)
                .accessibilityHidden(true)
            Toggle(metric.title, isOn: Binding(
                get: { viewModel.trayMetricEnabled(metric) },
                set: { enabled in
                    if enabled != viewModel.trayMetricEnabled(metric) { viewModel.toggleTrayMetric(metric) }
                }
            ))
            .disabled(required)
            .controlSize(.small)
            .help(required ? "At least one metric must remain visible" : "Use the arrow keys to reorder")
            .onMoveCommand { direction in
                switch direction {
                case .up: moveTrayMetric(metric, direction: -1)
                case .down: moveTrayMetric(metric, direction: 1)
                default: break
                }
            }
        }
        .frame(height: 34)
        .contentShape(Rectangle())
        .contextMenu { moveCommands(metric) }
        .accessibilityElement(children: .contain)
        .accessibilityActions { moveCommands(metric) }
        .onDrag {
            draggedMetric = metric
            placement = nil
            return NSItemProvider(object: metric.rawValue as NSString)
        } preview: { Text(metric.title).padding(8) }
        .onDrop(of: [.utf8PlainText], delegate: TrayMetricDropDelegate(
            targetMetric: metric, targetHeight: 34, draggedMetric: $draggedMetric,
            dropPlacement: $placement, animation: reduceMotion ? nil : .easeOut(duration: 0.12)
        ) { source, target, edge in
            viewModel.moveTrayMetric(source, relativeTo: target, insertAfter: edge == .after)
        })
        .overlay(alignment: placement?.edge == .before ? .top : .bottom) {
            if placement?.targetMetric == metric {
                Capsule().fill(Color.accentColor).frame(height: 2)
            }
        }
    }

    private func auxiliaryIcon(_ metric: MenuBarViewModel.TrayMetric) -> String {
        switch metric {
        case .cpuTemp: "thermometer.medium"
        default: "externaldrive"
        }
    }

    @ViewBuilder private func moveCommands(_ metric: MenuBarViewModel.TrayMetric) -> some View {
        Button("Move Up") { moveTrayMetric(metric, direction: -1) }
            .disabled(!canMoveTrayMetric(metric, direction: -1))
        Button("Move Down") { moveTrayMetric(metric, direction: 1) }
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
        VStack(alignment: .leading, spacing: 18) {
            SettingsGroup("Menu bar") {
                Toggle("Show external disks", isOn: Binding(
                    get: { viewModel.trayMetricEnabled(.externalDisk) },
                    set: { enabled in
                        if enabled != viewModel.trayMetricEnabled(.externalDisk) { viewModel.toggleTrayMetric(.externalDisk) }
                    }
                ))
                .disabled(viewModel.trayMetricEnabled(.externalDisk) && viewModel.selectedTrayMetrics.count == 1)
                Divider()
                HStack {
                    Text("Include")
                    Spacer()
                    Picker("Include disks", selection: Binding(
                        get: { viewModel.externalDiskSelectionMode }, set: viewModel.setExternalDiskSelectionMode
                    )) {
                        ForEach(MenuBarViewModel.ExternalDiskSelectionMode.allCases, id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 196)
                }
            }

            SettingsGroup("External disks") {
                if viewModel.availableExternalDiskActivities.isEmpty {
                    Label("No external disks connected", systemImage: "externaldrive")
                        .foregroundStyle(Color.accessibleSecondaryText).padding(.vertical, 6)
                } else {
                    ForEach(viewModel.availableExternalDiskActivities) { disk in
                        if disk.id != viewModel.availableExternalDiskActivities.first?.id { Divider() }
                        diskRow(disk)
                    }
                }
            }
        }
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
