# Local validation — 2026-09-07

MacResourceBar **1.2 (4)** was built and checked on an Apple silicon Mac running macOS 27.0. The universal binary contains both `arm64` and `x86_64`; Intel execution and macOS 13 execution have not been tested on physical hardware.

## Automated checks

- `swift test`: **25 tests passed**. Coverage includes CPU time-unit conversion against an independent native measurement, live process memory reads, 64-bit network-counter decoding, counter resets, PID reuse, unavailable metrics, bounded `nettop` failure handling, helper grouping, filters, preference reload, and continued CPU/memory sampling during slow disk discovery.
- `./script/build_and_run.sh --build-only`: Debug build passed.
- `RELEASE_DIR=Release/qa/2026-09-07/package ./script/package_dmg.sh`: universal Release app and local DMG passed build, strict code-signature verification, architecture checks, and `hdiutil verify`.
- Shell syntax checks and independent Swift typechecks passed for the build, packaging, launch, and measurement scripts.
- `RELEASE_MODE=public ./script/package_dmg.sh` exited with status 2 because a Developer ID Application identity is missing. No public artifact was produced.

## Installed application

The package was installed at the standard Applications location after preserving the previous bundle and preferences locally. A release receipt verified the installed bundle tree, the executable checksum, the running executable path, and its mapped inode against the built package.

Live checks observed:

- The popover opens and reports system CPU, memory, temperature, disk and network activity under concurrent media transfers.
- Full, Compact and Mini can be selected from the popover header. Both refresh options update their selected state; the same selection appears in Settings.
- Search narrows the table by application name, the no-match state appears for a temporary query, and clearing that query restores the list.
- General and Menu Bar settings render with the saved tray order, external disks, opacity, source and launch preference. Network totals warm up and report the selected interface after a refresh-mode change.
- Closing the popover stops per-application sampling. No persistent child `nettop` remained during the closed-panel check.

Synthetic UI text entry was occasionally interrupted by concurrent user interaction. Successful checks above were accepted from the resulting visible state, not from the action response alone. Process termination, launch-at-login changes and permission changes were not exercised against user applications.

## Responsiveness and overhead

Measurements are local observations under an active workload, not a cross-device benchmark. CPU percentages use one logical core as 100%. The measurement script includes CPU consumed by reaped helper processes.

| Scenario | Observation |
| --- | --- |
| First popover layout | 301 ms |
| Repeated popover layout | 54–106 ms |
| Closed panel, 10-second refresh, 30 seconds | 0.48% application CPU + 0.13% helpers = **0.61% combined**; about 74 MiB physical footprint |
| Closed panel, 1-second refresh, 20 seconds | **2.42%** application CPU; about 69 MiB footprint |
| Visible portions of a 60-second interaction session, 1-second refresh | About **11.3%** application CPU + 0.3% helpers over 25 fully visible one-second samples; included search, style changes and accessibility inspection |

The initial 18.6% measurement mixed open and closed panel time and is not a comparable steady-state baseline. Visibility logs were used for the final measurements. The layout timer covers the synchronous show/layout path; it is not a display-frame or input-latency measurement. Steady open-panel overhead without UI automation and subjective interaction quality should also be checked by a person.

Local receipts, timing logs, measurements and rollback files live under the ignored `Release/qa/2026-09-07/` directory. They contain machine-specific evidence and are not part of the public repository.

## Public release gate

**The source and local development package are checked; the public installer remains on hold.** The local app and DMG use ad-hoc signing. Follow [RELEASE.md](../RELEASE.md) to supply Developer ID Application signing, notarize and staple the app and DMG, and pass Gatekeeper assessment before publishing a binary release.

## Tray layouts — 1.2 (5), 2026-09-08

Two lines and Icons are available from the popover header and Menu Bar settings. Two lines fills columns from top to bottom, preserving the selected metric order and keeping network directions together. Icons uses a single row. Both share measured layout code with the settings preview, keep unavailable values explicit, and reserve value widths so neighbouring metrics stay in place.

- `swift test`: **29 tests passed**, including stable columns across zero/three-digit/unavailable values, odd metric counts, network-pair overflow, both styles across preference reload, and mouse forwarding to the native status button.
- Debug and universal Release builds passed; the local DMG passed signature, architecture and image verification. The installed build at `/Applications/MacResourceBar.app` and its running executable match the release receipt.
- Both layouts were inspected in the actual macOS menu bar. Native checks confirmed selection from the popover, matching selection and preview in Settings, return to Full, visible keyboard focus, and the Two lines selection after relaunch. The final local selection is Two lines.
- A drawing layer uses the status button's semantic foreground colour to keep small values readable. The native cell retains a corresponding image; mouse gestures route to its original action, and the native accessibility label/value still describes all metrics.
- Synthetic desktop clicks and arrow-key selection were inconsistent during concurrent desktop interaction; they are **not** accepted as manual mouse/keyboard verification. A person should confirm opening/closing from the menu bar, the context menu and arrow-key selection on their desktop. Actual light-menu-bar appearance and Retina/Intel hardware were not exercised in this follow-up.

A 30.7-second read-only run after a fresh launch, with Two lines and 10-second refresh, measured **0.61% combined CPU** on the one-core scale and a median **23.5 MiB** footprint. All 30 visibility samples confirmed a closed panel. This is a local observation under concurrent media transfers, not a comparison with the earlier open-panel history state. The measured white glyph interior on the current blue menu-bar background had a **6.84:1** contrast ratio.

The latest local receipts, screenshots and rollback bundles are under ignored `Release/qa/2026-09-07-tray/`. This remains an ad-hoc development package; the public signing and notarization gate above is unchanged.

## Explicit text styles — 1.2 (6), 2026-09-08

Full and Compact now keep the selected text format when the menu bar is narrow. The previous Full -> Compact -> Mini fallback could make two choices look identical. Overflow retains the selected labels, shows `+N`, and keeps both network directions together; the tooltip and panel retain all selected values. A missing network sample uses the same `N/A` label as its reserved text slot.

- The identical Full/Compact rendering was reproduced on the installed build 5. After installing build 6, the user confirmed that the styles are visibly different.
- `swift test`: **29 tests passed**. The native-button forwarding test now explicitly creates `NSApplication`, which the macOS 15 CI runner did not create before action dispatch. Its existing click and outside-release assertions are unchanged.
- Debug and universal Release builds passed. The local DMG passed architecture, signature and image verification. The installed app and running executable passed release-receipt correspondence.
- CI's bundle-version check was brought forward to build 6. The selected metric order, sampling intervals and the new graphic layouts are unchanged by this follow-up.

Follow-up receipts, screenshots and the previous app bundle are under ignored `Release/qa/2026-09-08-full/`. Public signing/notarization and the manual/hardware checks recorded above remain separate acceptance gates.

## Three two-line styles — 1.2 (7), 2026-09-08

The saved style picker now offers Two lines, Two lines compact and Two lines icons. The compact variants use short rate units and closer columns; the icon variant retains external disk labels and network arrows. All three use fixed value fields with right-aligned digits. Settings uses a menu picker so all seven styles fit.

- `swift test`: **31 tests passed**. Coverage includes all eight displayed values across unit boundaries, rounding, zero, three-digit percentages and `N/A`; fixed column positions and unclipped values; network-pair overflow; and persistence for all graphic styles.
- The universal Release build and local DMG passed architecture, signature and image verification. The installed build 7 and running executable passed release-receipt correspondence.
- All three styles were inspected in the actual menu bar and Settings preview, with both external disks and both network directions visible. The popover and Settings choices agree. Two lines compact survived a normal quit/relaunch; the original Two lines selection was restored after the check.
- Settings keyboard checks passed: Tab visibly focused the style picker, Space opened it, and Home/Enter selected Two lines. Measured glyph-interior contrast was **6.81:1** on the current menu bar and **14.67:1** in the light Settings preview.

Build command: `RELEASE_DIR=Release/qa/2026-09-08-density/package ./script/package_dmg.sh`. Local screenshots, receipts, test/build logs and the previous installed app are under ignored `Release/qa/2026-09-08-density/`. The existing public signing/notarization and untested hardware gates still apply; this change did not alter sampling or re-measure its overhead.


## Disk presence and trailing icons — 1.2 (8), 2026-09-15

Disconnected external disks no longer reserve a menu-bar column or show an `EXT N/A` placeholder. Saved selections survive absence and reconnection, including a changed BSD device name. Connected disks retain `N/A` while counters warm up. If external disks are the only selected metric and none are connected, `MRB` keeps the menu accessible.

Two lines icons and Icons put each value before its identifier, retaining disk names and network directions. The two-line icon layout keeps a 3-point value-to-identifier gap across rate units and digit counts. Other styles retain their existing leading labels.

- `swift test`: **33 tests passed**. Coverage includes two disks disappearing one at a time, all seven styles, selection reload, reconnect with a new BSD name, unavailable versus zero, external-only fallback, fixed column positions, bounded overflow and measured trailing gaps.
- `./script/build_and_run.sh --verify` and the universal Release build passed. The local app passed strict signature verification and contains `arm64` and `x86_64`.
- The installed `/Applications/MacResourceBar.app` and running process match the local Release receipt. The previous installation and preferences were backed up.
- Native Settings previews were inspected for both icon styles with live metrics and both connected disks. Keyboard menu selection restored Two lines icons; the popover continued reporting current samples. Saved metric order, disk selection, style and refresh preferences were preserved.
- The UI tool captured Settings and the popover, but no independent crop of the actual status item. Physical unplug/replug, Intel/macOS 13 and login-at-startup remain untested; disk presence transitions were verified with regression inputs.
- Developer ID signing was canceled at the macOS key-access prompt (`CSSMERR_CSP_USER_CANCELED`). The installed update is a local ad-hoc build. Public release still requires signing and Apple team/notarization approval; no new notarization submission or GitHub binary release was made. Build 8 supersedes the previous build 7 candidate.

Local evidence and release continuation inputs are in the ignored `Release/qa/2026-09-15-tray/` directory.

## Inspecting the last 15 minutes — 1.2 (9), 2026-12-03

- On the installed universal Release app, a closed-panel 64 MiB uncached write produced a one-second peak. The inspector explicitly reported that application data had not been collected. The independent disk trace captured the cumulative bytes read and written on the internal physical disk at roughly 100 ms intervals. OS activity contributes to the system total. The displayed time identifies the end of the sampling interval.
- For the open-panel test, a native test application launched after MacResourceBar wrote 48 MiB over 2.95 seconds and recorded its own kernel disk-I/O counter after each write. At 00:48:36 Singapore time, the inspector showed History Test Writer at 16.2 MiB/s and system disk activity at 89.1 MiB/s. The process counter advanced at 16.27 MiB/s over the burst. The first implementation missed the newly launched application. The shipped implementation reads the current application inventory on opening and observes membership changes.
- In the 10-second mode the panel was closed during collection. After reopening, adjacent disk samples at 00:51:55 and 00:52:05 showed 58.9 and 2.45 MiB/s. The inspector retained the closed-panel attribution state. The original one-second preference was restored.
- A live 16 MiB memory pulse lasted about 0.10 s and was released between consecutive one-second reads of the test process. The independent read inside the pulse saw the allocation. The two scheduled endpoint reads missed it. CPU and I/O rates average over their counter intervals. A graph can preserve a measured peak down to the original sample, but cannot recover its instantaneous height or a missed memory reading.
- Coordinate selection was exercised with two window-local mouse clicks on the production SwiftUI chart in an AppKit test host. The quarter and three-quarter positions selected the expected source timestamps, 675 and 225 seconds before the end. The installed popover was exercised through macOS Accessibility. The Apple silicon runtime and both executable architectures were verified. Intel execution was not exercised.

Local build and installation receipts, raw disk counters and validation logs are under the ignored `Release/qa/recent-peak/` directory.

## Closed-panel CPU, build 10 · 2026-12-03

On Mac15,10 (14 logical CPUs, macOS 27.3), builds 9 and 10 ran on the same two physical disks with all six metrics, the two-line icon style and one-second refresh. The original installed Release executable was the one used for the earlier 12.042% observation at `eb442a1`. Each launch used an 18-second warm-up after readiness. The unmodified `script/measure_overhead.swift <pid> 120` then recorded CPU for the app and reaped children. The order was 9, 10, 9, 10, 9, 10. Settings and disk-set hashes matched before and after every run. Other applications remained active and the system load varied.

| Combined CPU, % of one core | Run 1 | Run 2 | Run 3 | Median | Range |
|---|---:|---:|---:|---:|---:|
| Release 9 | 8.843 | 8.287 | 8.211 | 8.287 | 8.211–8.843 |
| Release 10 | 2.267 | 1.735 | 1.902 | 1.902 | 1.735–2.267 |

The ratio of medians was **4.36×**. The 100× target remains open. Stack samples in build 9 showed AppKit repeatedly snapshotting the status button and its custom drawing view. Build 10 supplies rasterized template images to the native button, reuses glyphs and symbols, and coalesces nearby changes from the system and network timers. The disk sampler reuses identified IOKit drivers and reads their live Statistics property. The network sampler narrows the routing query when the primary interface is known. Temperature events are still read from the live services on the existing schedule.

Each separately instrumented Release copy ran for 65 seconds after warm-up. Values below are thread CPU milliseconds per elapsed second. Nested operations overlap.

| Operation | Build 9 calls | Build 9 ms/s | Build 10 calls | Build 10 ms/s |
|---|---:|---:|---:|---:|
| Draw the menu columns | 2,096 | 49.573 | 66 | 0.860 |
| Update the status item synchronously | 130 | 3.865 | 66 | 2.278 |
| CPU / RAM / swap reads | 65 each | 0.061 / 0.026 / 0.010 | 66 each | 0.046 / 0.027 / 0.007 |
| Internal / external disk reads | 65 each | 1.326 / 1.800 | 66 each | 0.097 / 0.177 |
| System network counters | 65 | 3.554 | 66 | 0.452 |
| Temperature reads | 12 | 1.614 | 12 | 0.264 |
| Append one history point | 337 | 0.010 | 342 | 0.011 |

With collectors stopped and the last two real images already rendered, setting the image on the configured status button once per second used 16.909 ms of process CPU/s. Its lowest measured one-second window used 9.880 ms/s. A plain AppKit status button used 13.423 ms/s on average and 8.547 ms/s in its cheapest window. The static configured item used 0.198 ms/s. Each control had three seconds to settle and approximately twenty seconds of measurement. These results identify a cost above the 1.204 ms/s budget with the tested native buttons. The lower bound across other macOS rendering methods remains open.

The live history recorded 66 points for each one-second resource during the profile. The median interval was 1.000 s. The CPU, RAM and disk intervals ranged from 0.968 to 1.037 s and the network intervals from 0.987 to 1.014 s. The 12 temperature reads were 5.003–6.003 s apart. After profiling, a two-second injected failure affected only the internal disk. Its series went through unavailable, warming up and measured states, while CPU, RAM, network and external disk remained available. The external disk also returned measured zero. All 38 package tests passed, including the missed 16 MiB memory pulse lasting 0.109 s.

With the installed build 10 panel closed, a temporary file received 160 MiB between 01:36:54.190 and 01:36:54.323 SGT. After more than five minutes the real Disk history inspector selected 01:36:54 and showed 169 MiB/s, 17.9% CPU, 67.8% RAM and 118 KiB/s network. Its adjacent disk values were 5.59 and 10.6 MiB/s. Attribution identified the closed-panel interval. An independent IOKit trace contained 340 physical counter reads at a median spacing of 58 ms. Three overlapping 0.988–0.992 s windows covering the write gave 166.5–167.1 MiB/s. A nominal 1.000 s window aligned using the surrounding samples gave 165.1 MiB/s. The displayed rate describes a complete system sampling interval. The writer log supplies the 133 ms burst duration. Its instantaneous maximum remains unknown.

The installed popover responded to the chart’s Accessibility press action and selected the highest original reading. The native Sample time slider selected the timed write, and Previous and Next visited adjacent samples. In 10-second mode the neighboring displayed timestamps were 01:43:33 and 01:43:44 (whole seconds). The original one-second setting was restored. The window-targeted driver exposed no pointer-addressable popover window on this macOS version, so a mouse click at a specific screen coordinate was unverified.

During a separate 11-second open/close cycle, a 10 ms child-process observer saw three short nettop invocations. After the confirmed close, subsequent five-second polling periods had no nettop invocation. Closed-panel history still contained the system readings.

## Labels above values · 1.2 (28)

Run `swift test --filter MenuBarGraphicLayoutTests` on macOS. The tests exercise rate formatting, fixed glyph positions at digit boundaries, the native status image and wrapping in the Settings preview.

In Settings, choose **Labels above values**. Select temperature, CPU, GPU, memory, disk, one external disk and network in that order. Reopen the app and check that the choice persists. The existing `twoLinesIcons` preference selects this same style. For a three-letter disk label the reference layout measures 240 pt, or 244 pt with app padding. Hiding GPU reduces the padded width to 215 pt. Each additional three-letter drive adds 35 pt. Check that each drive has its own heading and that split read and write values stay together. System margins are additional. Watch both network arrows and the uppercase labels as readings change. Each must stay in place. The same layout appears in the preview. Rates show tenths below 100 and round to whole units from 100 onward. For example, 326.6 MB/s appears as `327M`. **Two lines compact** retains tenths. The automated checks use synthetic readings and do not require a disk or network load.

Run `swift test --filter GPU` to check handling of missing and invalid GPU counters, changes in device availability, selection, both display styles and history. On a Mac with a reporting GPU, enable it, wait for the next refresh and open **15 min → GPU**. Check that the selected point shows a percentage and that the graph uses a 0–100% range. A missing reading should leave a gap. Hide GPU, reopen the app and confirm that the original metrics stay in order.

## Letters · 1.2 (29)

Run `swift test --filter MenuBarGraphicLayoutTests` on macOS. In Settings or the dashboard style picker, switch from **Labels above values** to **Letters**. With temperature, CPU, GPU, memory, internal disk, SAN and network in that order, check for T, C, G, R, D, S, ↓ and ↑ on one line, each immediately followed by its reading. Reopen the app and confirm that Letters persists. Watch the labels through a rate change from 99.9M to 100M. They should stay fixed. Return to **Labels above values** and confirm the same readings appear beneath their headings. The tests simulate overlapping drive initials and a narrow menu bar.

## Menu bar style selection · 1.2 (31)

Run `swift test --filter MenuBarGraphicLayoutTests` for formatting, style order, keyboard navigation and reload. The migration test covers all six retired values in isolated defaults and checks that the selected metrics keep their order. Verify the actual picker in the running macOS app separately. Build 29 could pass the model tests while every style in the open list was disabled.

1. Open Settings from the menu bar and note the current style. Open the style list beside **Menu bar**. Only **Labels above values** and **Letters** should appear. Both must remain selectable across two refreshes. Check the same two choices under **Refresh interval → Menu bar style** in the dashboard. Checking only the button's enabled state misses disabled menu items.
2. Select **Labels above values** and then **Letters**. Check the preview and status item after each change. Close and reopen Settings and verify that **Letters** is still selected.
3. In **Advanced**, open the network and external disk lists. Check that their options are selectable, then dismiss without changing them. Restore the original style and window state.
