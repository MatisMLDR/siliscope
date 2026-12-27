# Changelog

All notable changes to Siliscope are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.3.0] - 2026-12-27

### Added

- History window (`History…` in the `⋯` menu, or click any tile in the panel) with interactive charts for CPU, RAM, GPU, fans and storage across 15 min, 1h, 6h, 24h and 7d. Records a compact 3-tier history (up to 7 days, under 300 KB in memory) persisted to `~/Library/Application Support/Siliscope/history.bin` off the main thread, with a button to clear it
- Per-process GPU utilization in the Processes window (via `IOAccelerator` `IOUserClient` entries, covering both user and system processes such as `WindowServer` and `SimMetalHost` without root), with a GPU trend curve in the row details and summary cards
- GPU sort option in the panel app list, and CPU/GPU percentages in both the panel app list and the Processes window now follow the chosen percentage scale (out of 100% of the whole chip or per core)

### Changed

- Lower CPU and GPU overhead across the app: `Sparkline` renders fill and stroke in a single `Canvas` pass, `HistoryView` downsamples curves while preserving peaks and sleep gaps and separates the hover overlay from the static plot, and per-reading animations are disabled
- Menu bar updates skip redundant redraws and tooltips when the visible text or curve has not changed, and live updates pause when the Processes or History window is minimized (or when History is occluded)
- Sampler and syscall hygiene: cached `IOAccelerator`, `hw.memsize`/`hw.pagesize`, chip temperature catalogs and HID services, reused CPU tick buffer, zero-allocation frequency decoding, per-PID `proc_pidpath` caching, bounded `IconCache`, and a shared process list between `ProcessSampler` and `SimulatorSampler`
- Command lines for selected processes are read off the main thread and cached per PID, and app list sorting breaks ties by ID to avoid unnecessary row churn

## [1.2.0] - 2026-12-03

### Added

- Thermal throttling on Macs without fans, such as the MacBook Air: a Throttling tile takes the place of the Fans tile. Its verdict comes from the thermal pressure level macOS reports (Heavy and above means throttled, Moderate only "possible"), or from a slowdown measured on the CPU or GPU clock: at least 10% below the full-load clock learned on the Mac, busy, hot, over two readings. It shows how far the clocks fell and how long the Mac has been throttled, this episode and since launch
- A thermometer on the menu bar icon while a Mac without fans is throttled, and the episode in the tooltip

### Changed

- The status line reads the detailed thermal pressure level instead of `ProcessInfo.thermalState`, which puts Moderate and Heavy together and can stay stuck. It says "Performance reduced by heat" from Heavy on
- The open panel uses five times less CPU (2.5% of a core instead of 12%) and 45 MB instead of 73 MB: the values that change every 2 s (tile values, app list, its bars) are no longer animated
- With live readings in the menu bar and the panel closed, the clocks and temperatures are read every 10 s instead of every 2 s on Macs with fans, since the menu bar does not show them: about a third less CPU

## [1.1.0] - 2026-11-26

### Added

- Running iOS simulators listed in the panel, each with its memory and a button that shuts it down through `xcrun simctl`. The list only shows up while a simulator runs

### Changed

- The status line no longer counts running simulators: the new list replaces it
- The panel shows one app less per simulator listed, so it still fits a 13-inch MacBook Air

### Fixed

- A simulator that fails to shut down now shows simctl's error, in the panel and in the Processes window

## [1.0.0] - 2026-11-26

First public release.

- Menu bar panel with CPU, GPU, RAM and storage tiles, each with a live history curve
- CPU and GPU temperatures, read from the SMC and HID sensors without sudo or a helper
- Fan speed in rpm and as a share of the maximum, with the airflow and lid air temperatures (Macs with fans)
- Mac Load: activity and frequency of each core cluster (super, performance, efficiency) and of the GPU, plus memory pressure
- The six busiest apps by CPU or memory, and a status line for thermal pressure, heavy apps, low memory, full storage and running iOS simulators
- Processes window: everything running, grouped by app, with search, trends, command lines, what launched each process, Terminate and Force Quit
- iOS simulators listed with their memory and CPU, and shut down from the Processes window
- Four menu bar styles: icon only, icon and CPU, CPU and RAM stacked, and CPU, RAM and GPU graphs
- CPU and GPU percentages out of 100% or per core
- Every Apple silicon chip from M1 to M6, base, Pro, Max and Ultra
- English and French interface, with a language choice in the app
