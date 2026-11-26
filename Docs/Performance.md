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

## Verification

- `MonitorLifecycleChecks --require-clocks`:
  - panel closed, a background tick grows the history without notifying the observed views, which are notified as soon as the panel opens;
  - the paces, the setting and cancellation are unchanged;
  - a menu bar style with readings gives a reading every 2 s with the panel closed and the background refresh off; the icon alone gives none.
- `TemperatureChecks --require-sensors`:
  - on fixtures, the HID filter changes no value shown, with or without the SMC;
  - on the real Mac, the normal reading uses the same sensors and fields as the full inventory.
- `Fmt.rpm` with the cached formatter: same output as the old code over 35,786 values.
- Every other check in `Tests/` passes, and the `PanelLayoutChecks --render` preview shows every line.
