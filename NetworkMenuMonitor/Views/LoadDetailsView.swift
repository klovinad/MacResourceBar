import SwiftUI

enum LoadPage: String, CaseIterable {
    case apps, growth, events

    var title: String {
        switch self {
        case .apps: "Apps"
        case .growth: "Growth"
        case .events: "Events"
        }
    }
}

extension LoadMetric {
    var title: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .disk: "Disk"
        case .network: "Network"
        }
    }

    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .disk: "internaldrive"
        case .network: "network"
        }
    }

    var graph: MenuBarViewModel.TrayMetric {
        switch self {
        case .cpu: .cpu
        case .memory: .memory
        case .disk: .disk
        case .network: .network
        }
    }
}

struct LoadDetailsView: View {
    let model: MenuBarViewModel
    @ObservedObject var updates: PopoverUpdateRelay
    @Environment(\.colorScheme) private var scheme
    private var page: LoadPage { updates.page }
    let inspect: (HistorySelection) -> Void
    private var seconds: Int { updates.comparisonSeconds }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(page == .growth ? "Largest increases" : "Last 15 minutes").font(.headline)
                Spacer()
                if page == .growth {
                    Picker("Compare with", selection: $updates.comparisonSeconds) {
                        ForEach([60, 300, 900], id: \.self) { time in
                            Text("\(time / 60) min").tag(time)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 194)
                }
            }
            HStack(spacing: 16) {
                Text("Memory pressure: \(model.memoryPressureLabel)")
                Text("Swap: \(model.formattedSwapUsed)")
                Text("Compressed: \(model.formattedCompressedMemory)")
            }
            .font(.callout.monospacedDigit())
            .foregroundStyle(Color.accessibleSecondaryText)
            Divider()
            if page == .growth {
                growth
            } else {
                events
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var growth: some View {
        let now = HistoryClock.now
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(LoadMetric.allCases, id: \.self) { metric in
                    let increases = model.loadAnalysis.gains(over: seconds, metric: metric, now: now)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(metric.title, systemImage: metric.symbol)
                                .foregroundStyle(metric.ink(scheme))
                                .font(.callout.weight(.semibold))
                            Spacer()
                            if metric == .cpu {
                                Text("1 core = 100% CPU").font(.caption)
                                    .foregroundStyle(Color.accessibleSecondaryText)
                            }
                        }
                        if increases.isEmpty {
                            let ready = model.loadAnalysis.ready(over: seconds, metric: metric, now: now)
                            Text(ready ? "No measured increase" : "Waiting for \(seconds / 60) min of comparable samples")
                                .font(.callout)
                                .foregroundStyle(Color.accessibleSecondaryText)
                                .padding(.leading, 22)
                        }
                        ForEach(increases, id: \.id) { gain in
                            HStack {
                                Text(gain.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(duration(gain.elapsed))
                                    .foregroundStyle(Color.accessibleSecondaryText)
                                Text(delta(gain))
                                    .fontWeight(.medium)
                                    .frame(minWidth: 105, alignment: .trailing)
                            }
                            .font(.callout.monospacedDigit())
                            .padding(.leading, 22)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    if metric != .network { Divider() }
                }
            }
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var events: some View {
        let recent = model.loadAnalysis.events
        if recent.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg").font(.title2)
                Text("No recent events").font(.headline)
                Text("Large increases and changes in memory pressure appear here.")
                    .foregroundStyle(Color.accessibleSecondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(recent) { event in
                        eventRow(event)
                        Divider()
                    }
                }
                .padding(.trailing, 10)
            }
        }
    }

    private func eventRow(_ event: LoadAnalysis.Event) -> some View {
        let (metric, label, value) = describe(event.kind)
        let point = model.history.series[metric.graph]?.last(where: { $0.time <= event.time })
        let available = point.map {
            $0.reading.value != nil && event.time.timeIntervalSince($0.time) <= $0.cadence * 1.5
        } ?? false
        let row = HStack(spacing: 10) {
                Text(event.wallTime, format: .dateTime.hour().minute().second())
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.accessibleSecondaryText)
                Image(systemName: metric.symbol).foregroundStyle(metric.ink(scheme)).frame(width: 18).accessibilityHidden(true)
                Text(label).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(value).fontWeight(.medium).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption)
                    .opacity(available ? 0.6 : 0).accessibilityHidden(true)
            }
            .font(.callout)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        return Group {
            if let point, available {
                Button { inspect(HistorySelection(metric: metric.graph, point: point)) } label: { row }
                    .buttonStyle(.plain)
                    .help("Inspect system \(metric.title) at this time")
            } else {
                row.accessibilityElement(children: .combine).help("No matching system sample")
            }
        }
    }

    private func describe(_ kind: LoadAnalysis.Event.Kind) -> (LoadMetric, String, String) {
        switch kind {
        case .increase(let gain):
            return (gain.metric, "\(gain.name) · \(gain.metric.title)", "\(delta(gain)) in \(duration(gain.elapsed))")
        case .pressure(let level):
            return (.memory, "Memory pressure", level.rawValue.capitalized)
        case .swap(let added):
            return (.memory, "Swap used", "+" + bytes(added))
        case .busyCPU(let percent):
            return (.cpu, "Sustained CPU usage", String(format: "%.0f%%", percent))
        case .recoveredCPU:
            return (.cpu, "CPU usage fell below 70%", "")
        case .disk(let rate):
            return (.disk, "Internal disk activity", ByteRateFormatter.string(for: rate * 1_048_576))
        }
    }

    private func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .memory)
    }

    private func delta(_ gain: LoadGain) -> String {
        switch gain.metric {
        case .cpu: cpuIncrease(gain.delta)
        case .memory: "+" + bytes(UInt64(min(gain.delta, Double(Int64.max))))
        case .disk, .network: "+" + ByteRateFormatter.string(for: gain.delta)
        }
    }

    private func cpuIncrease(_ value: Double) -> String {
        if value < 1 { return "<0.01 cores" }
        let cores = (value / 100).formatted(.number.precision(.fractionLength(1...2)))
        return "+\(cores) " + (value == 100 ? "core" : "cores")
    }

    private func duration(_ interval: TimeInterval) -> String {
        let seconds = Int(interval.rounded())
        return seconds % 60 == 0 ? "\(seconds / 60) min" : "\(seconds) s"
    }
}
