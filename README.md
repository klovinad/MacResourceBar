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

## Menu Bar Styles

Choose a style in the dashboard header or **Settings → Menu Bar**. The choice survives a relaunch. The three two-line layouts use fixed-width columns.

| Style | Actual menu bar |
| --- | --- |
| **Two lines** | ![Two lines with text labels and full rate units](Docs/tray-two-lines.png) |
| **Two lines compact** | ![Two lines compact with short rate units](Docs/tray-two-lines-compact.png) |
| **Two lines icons** | ![Two lines icons retaining disk labels and network arrows](Docs/tray-two-lines-icons.png) |

**Icons**, **Full**, **Compact** and **Mini** provide single-row alternatives. On a narrow menu bar, `+N` points to additional values in the dashboard without changing the selected style. Short rate suffixes B / K / M / G / T mean bytes / KB / MB / GB / TB per second.

![Menu Bar settings with the selected style, live preview and metric selection](Docs/macresourcebar-settings.png)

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
