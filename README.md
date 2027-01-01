# MacResourceBar

Native menu bar resource monitor for macOS 13 or later, on Apple silicon and Intel. Keep CPU, memory, temperature, disk and network activity in view, then open the dashboard to see which applications are using those resources.

[Download the latest installer](https://github.com/klovinad/MacResourceBar/releases/latest) · [Build from source](#build-and-run)

![MacResourceBar dashboard with system metrics, per-application usage, filters and sorting](Docs/macresourcebar-dashboard.png)

Screenshots show 1.2 (build 7). Features in the source may be newer than the published installer.

## Install

Open the downloaded DMG, drag MacResourceBar into Applications and launch it.

## Reading the dashboard

Click the menu bar to open the dashboard. Right-click for Settings, launch at login and Quit. Choose a 1- or 10-second refresh interval in the header.

Select a graph to inspect the last 15 minutes. System history continues while the panel is closed. Open the panel to collect per-app readings. A peak shows the original sample and, when available, the leading measured app for that interval. Short bursts can fall between samples.

Search, filter or sort the app table. Memory thresholds use bytes. Disk and network thresholds use bytes per second. One busy core counts as 100% for an app. System CPU uses the whole machine as 100%.

- A missing value can indicate warm-up, unavailable sensors or inaccessible processes. A measured zero indicates no activity for that reading.
- **Show helpers** expands grouped processes. Check the confirmation before terminating an app.
- Per-app network rates are estimates. They need two snapshots and can lag behind system totals. VPN traffic can appear on multiple interfaces. Choose the primary interface to limit double counting.
- Disconnected disks return to the menu bar when reconnected if still selected.

## Finding changes in load

**Apps** ranks multi-core CPU usage above a single busy core in Overall. Searching by name and sorting by Memory include idle apps. The selected minimum still applies. Clearing the search and leaving Memory sorting restores the previous All or Active choice.

**Growth** compares measured app values roughly 1, 5 or 15 minutes apart. Each list shows up to three increases and the actual time between readings. CPU is expressed in cores. Disk and network changes compare rates, without adding up transferred bytes. App comparisons require two usable readings for the same running instance. Paused collection, long gaps and relaunches need fresh readings. Network sampling is independent.

**Events** retains up to 60 entries in memory for 15 minutes. Select a row with a chevron to inspect the system graph near its timestamp. A simultaneous rise in two metrics alone cannot establish what caused a slowdown.

- System events cover memory pressure changes, swap growth of at least 512 MiB within 70 seconds, CPU at or above 85% for 10 seconds and recovery below 70%, and internal disk activity reaching 250 MiB/s.
- App events flag the largest increases over roughly one minute at 1 CPU core, 512 MiB of memory, 100 MiB/s of disk activity or 10 MiB/s of network traffic. A memory jump of 512 MiB between consecutive samples is also eligible immediately. Repeated alerts for an app and metric are suppressed for one minute.
- App comparisons use up to 256 groups from the existing samples. There is no additional background poll. The list resets when MacResourceBar quits.

## Menu Bar Styles

Choose a style in the dashboard header or **Settings**. Click a metric icon to show or hide it. Drag the icons to change their order. The preview changes immediately. Your choices persist across launches. The three two-line layouts use fixed-width columns.

Enable **GPU** in Settings to show the busiest GPU’s utilization next to CPU. Open **15 min → GPU** to inspect its history. A reading of `0%` means idle. `N/A` means the driver did not provide a device utilization reading.

| Style | Actual menu bar |
| --- | --- |
| **Two lines** | ![Two lines with text labels and full rate units](Docs/tray-two-lines.png) |
| **Two lines compact** | ![Two lines compact with short rate units](Docs/tray-two-lines-compact.png) |
| **Labels above values** | ![Temperature, CPU, GPU, RAM and individual drive readings below their labels, with network arrows](Docs/tray-two-lines-icons.png) |
| **Letters** | ![One row with a letter to the left of each reading](Docs/tray-letters.png) |

**Letters** shows a single row of large readings. T shows CPU temperature, C CPU usage, G GPU usage, R memory usage and D internal disk activity. Each external drive uses its initial, with a disk number when initials clash. The arrows show download and upload.

**Icons**, **Full**, **Compact** and **Mini** provide other single-row alternatives. On a narrow menu bar, `+N` points to additional values in the dashboard without changing the selected style. Short rate suffixes B / K / M / G / T / P mean bytes / KB / MB / GB / TB / PB per second.

![Settings with a live menu bar preview, metric icons, launch at login and refresh interval](Docs/macresourcebar-settings.png)

## Build And Run

With Xcode 16 or later, run `swift test` and `./script/build_and_run.sh --build-only`. Use `--verify` to quit existing instances and launch the new build.

Measure app and helper CPU with `swift script/measure_overhead.swift <pid> 30`. Compare the same workload with the panel open and closed. [Past measurements](Docs/VALIDATION.md)

[Package a DMG](RELEASE.md)

## Privacy

MacResourceBar reads local system counters and process metadata on the Mac. It does not send telemetry or snapshots anywhere.

## Security

Please report security issues privately. See [SECURITY.md](SECURITY.md) for supported versions and reporting guidance.

## License

MacResourceBar is released under the [MIT License](LICENSE).
