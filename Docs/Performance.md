# Performance — November 25, 2026

## Measurements

Machine: Mac17,9 (Apple M5 Pro), macOS 27.2. The installed build (commit `d38349a`) is compared with the optimized build, both running side by side. Panel closed, background refresh on.

| Panel closed | Before | After |
| --- | --- | --- |
| Average CPU over 60 s (`top`) | 4.5% (2.1% in another 30 s measurement) | 0.1% |
| Main thread busy over 25 s (`sample`) | 762 ms | 0 ms |
| Readings over 25 s (cooperative threads, wall time) | 204 ms | 22 ms |
| QoS of the readings | user-initiated | utility |

| Temperatures, one reading | Before | After |
| --- | --- | --- |
| SMC + HID reads | 273 | 35 |
| Duration | 121 ms | 6 ms |

With the panel open, the readings alone were measured without the interface, over 30 s: 0.51 to 0.55 s of CPU before, 0.40 to 0.49 s after. What is left is mostly waiting for `ps`, run every 2 s, which costs about 27 ms of CPU per call in the child process. It is the only way to read the CPU and memory of other users' processes (WindowServer, root daemons) without a privileged helper. Limiting `ps` to the refused PIDs (`-p`) gains nothing: it still walks every process.

## Rules

1. **Panel closed, nothing may invalidate its views.** The popover keeps its `NSHostingController` after closing. Before this change, SwiftUI recomputed the hidden panel's layout on every background reading. It also redrew it in software (glass blur, text). That came to about 300 ms of main thread and about 20 MB of throwaway allocations per reading. Now the periodic values that only the panel shows live in `SystemMonitor.Readings`. They are always up to date for whoever reads them, but they are published to the views (`withMutation`) only while the panel is open. On opening, they are published at once and without animation (`popoverWillShow`), as if the hidden panel had followed along. Any new periodic value the panel shows must go through `Readings` and `updateReadings`.
2. **Read only the sensors that are shown.** The full temperature inventory has not been shown since October (Docs/Temperatures.md). The normal reading therefore reads the SMC keys of the catalog. On the HID side, it reads only the services the summaries depend on: battery, storage, and the CPU/GPU families missing from the SMC. The inventory of every SMC key, which took thousands of calls on the first reading and after each wake, is no longer done. `TemperatureSampler.sample(inventory: true)` keeps the full inventory for `TemperatureChecks --dump-sensors`.
3. **Panel closed, the reading loop runs at `utility` priority**, with one second of tolerance on the 10 s tick, so macOS can coalesce the wake-ups. Panel open, the 2 s pace does not change.
4. **Live menu bar readings.** Every menu bar style except the icon alone keeps the system readings going every 2 s with the panel closed, at `utility` priority with 0.5 s of tolerance, whatever the background refresh setting. Processes are still read only for the open panel or the Processes window. The status item is redrawn from `SystemMonitor.onSystemReading`, without going through the panel's views, so rule 1 still holds. Measured on the installed Release build (Mac17,9, panel closed, `ps -o cputime` over 60 s): 0.12 s of CPU with the icon alone and background refresh on (0.2%), 0.49 s with "Icon and CPU" (0.8%).

5. **No animation on values that change at every reading.** With the panel open, SwiftUI animations restarted every
   2 s cost more than everything else, at 120 Hz on a ProMotion screen and under the glass, which is redrawn each
   frame: rolling digits (`contentTransition(.numericText())`) on the tiles and the fan speed, the process bars, and
   the reordering of the app list. Shorter animations (0.2 s) cost the same. Kept: color changes between load levels,
   the storage bar and the simulator list, which change rarely.
6. **Panel closed, on a Mac with fans, the clocks and temperatures are read at the 10 s pace**, even when the menu bar
   shows live readings every 2 s: it shows usage only. The readings in between repeat the last values, so the panel
   still opens on values at most 10 s old, as with the icon alone. Without fans, the throttling mark needs them at
   every reading. The clocks are the most expensive reading: one `IOReportCreateSamples` costs about 5 ms of CPU,
   all in the kernel, for the 20 channels the app needs (filtering them gains nothing: every one is used).

## Measurements — December 3, 2026

Same machine, macOS 27.2, installed Release build, `ps -o cputime` over 60 s, `footprint`, idle wake-ups from `top`.
The panel is opened through System Events.

| Configuration | Before | After |
| --- | --- | --- |
| Panel closed, background refresh off | — | 0.00 s (0%), 18 MB |
| Panel closed, icon alone, background refresh on | 0.06–0.11 s (0.1–0.2%), 21 MB | same |
| Panel closed, "Icon and CPU" (live every 2 s) | 0.50 s (0.8%) | 0.30 s (0.5%) |
| Panel closed, graphs (live every 2 s) | 0.59 s (1.0%) | 0.44 s (0.7%) |
| Panel open | 7.2–8.0 s (12–13%), 73–91 MB, ~40 wake-ups/s | 1.48 s (2.5%), 45 MB, ~2 wake-ups/s |

Panel open, by animation (same binary): all on 7.56 s; all off 1.38 s; without the per-reading animations but with
the list reordering 4.22 s; without both 1.47 s; per-reading animations shortened to 0.2 s 7.31 s.

CPU time of each reading (Release, `CLOCK_THREAD_CPUTIME_ID`, median): clocks (IOReport) 5.0 ms, with the GPU power
controller (Mac without fans) 5.0 ms, temperatures 0.8 ms, fans 0.13 ms, GPU usage 0.11 ms, CPU and memory under
0.05 ms each, thermal pressure and throttling 0.013 ms. Panel open only: processes 8.8 ms (plus `ps` in its own
process), simulators 0.7 ms. What is left with the icon alone and nothing read (0.06–0.1 s a minute) is AppKit
redrawing the status item's copies (`-[NSStatusItem _updateReplicants]`).

## Verification

- `MonitorLifecycleChecks --require-clocks`:
  - panel closed, a background tick grows the history without notifying the observed views, which are notified as soon as the panel opens;
  - with live menu bar readings on a Mac with fans, three readings in a row hold at most one new clock reading;
  - the paces, the setting and cancellation are unchanged;
  - a menu bar style with readings gives a reading every 2 s with the panel closed and the background refresh off; the icon alone gives none.
- `TemperatureChecks --require-sensors`:
  - on fixtures, the HID filter changes no value shown, with or without the SMC;
  - on the real Mac, the normal reading uses the same sensors and fields as the full inventory.
- `Fmt.rpm` with the cached formatter: same output as the old code over 35,786 values.
- Every other check in `Tests/` passes, and the `PanelLayoutChecks --render` preview shows every line.

## History, per-process GPU and additional optimizations

7. **History window isolated from the panel and from process readings.** `HistoryStore` records a compact 76-byte
   value struct (`HistoryPoint`, zero heap allocations) into three bounded tiers: fine (1 h, ≤ 1,800 points),
   1-minute averages + peaks (24 h, ≤ 1,440 buckets), and 15-minute averages + peaks (7 d, ≤ 672 buckets) — under
   300 KB of RAM for a full week. Disk persistence (`~/Library/Application Support/Siliscope/history.bin`) flushes
   at most every 5 minutes off the main thread, plus on sleep and termination, so normal ticks perform zero disk I/O.
   `HistoryView` observes only `historyRevision`, which increments solely while the History window is visible and not
   occluded; opening History drives 2 s system readings without waking the closed panel and without starting
   `ProcessSampler` or `ps`.
8. **GPU-efficient Canvas charts and separated hover overlay.** `Sparkline` draws its fill and stroke in a single
   `Canvas` pass (halving GPU layers and eliminating `[CGPoint]` allocations). `HistoryView` downsamples curves to
   180–300 vertices while preserving peaks and sleep gaps, disables per-reading animations, and separates the
   `Equatable` static plot `Canvas` from the hover crosshair overlay so moving the cursor never re-tessellates paths.
9. **Menu bar redraw deduplication and window visibility gating.** `MenuBarRenderer.CacheKey` skips `button.image`
   and `button.toolTip` assignments whenever the visible text/curve did not change, avoiding redundant
   `NSStatusItem` replicant updates across displays. Both windows pause live updates when minimized, and the History
   window also pauses when occluded (`windowDidChangeOcclusionState`).
10. **Sampler and syscall hygiene.** `GPUSampler` caches its `IOAccelerator` service handles; `MemorySampler` caches
    `hw.memsize` and `hw.pagesize`; `CPUSampler` reuses its tick buffer; `TemperatureSampler` caches its chip catalog,
    sorted keys and HID service list; `FrequencyDecoder` parses P/V states in zero-allocation ASCII; `ProcessSampler`
    caches `proc_pidpath` per alive PID, filters `ps` lines before field splitting, reads per-process GPU deltas only
    while the panel or Processes window is open, and shares its process list with `SimulatorSampler`.
