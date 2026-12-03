<div align="center">

<img src="Docs/assets/icon.png" alt="Siliscope app icon: a graphite Apple silicon chip with a white signal trace" width="128" height="128">

# Siliscope

**A free Mac system monitor for Apple silicon, in the menu bar.**

CPU and GPU usage, CPU and GPU temperature, fan speed, memory, storage and every running process,<br>
on M1, M2, M3, M4, M5 and M6 Macs. No sudo, no helper tool, no kernel extension.

[![Download Siliscope for macOS](https://img.shields.io/github/v/release/MatisMLDR/siliscope?label=download&color=3A3A3C)](https://github.com/MatisMLDR/siliscope/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black?logo=apple)
![Apple silicon](https://img.shields.io/badge/Apple%20silicon-M1%20to%20M6-black)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)

[Features](#features) · [Download](#download-and-install) · [Supported Macs](#supported-macs) · [How it works](#how-it-works) · [FAQ](#faq) · [Build from source](#build-from-source)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/assets/panel-dark.png">
  <img src="Docs/assets/panel-light.png" alt="The Siliscope menu bar panel on a Mac: CPU, RAM and GPU usage with history curves and temperatures, storage, fan speed in rpm, a running iOS simulator with its Shut Down button, the busiest apps, and the load and frequency of each Apple silicon core cluster" width="424">
</picture>

</div>

Siliscope is an open-source system monitor for Macs with Apple silicon. Click its icon in the menu bar to see how hard your Mac is working: CPU and GPU load, CPU and GPU temperature, fan speed, RAM and swap, free disk space, and the apps behind it all. A Processes window goes further than Activity Monitor, grouping every process under its app and spotting iOS simulators left running. It is a light, free alternative to iStat Menus and Stats, built only for Apple silicon.

## Features

### CPU, GPU and memory usage in the menu bar

Pick what the menu bar shows from the panel's ⋯ menu: the icon alone, the icon and the CPU usage, CPU and RAM usage on two lines, or live CPU, RAM and GPU graphs.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/assets/menubar-dark.png">
  <img src="Docs/assets/menubar-light.png" alt="The four Siliscope menu bar styles: icon only, icon and CPU usage at 30%, CPU 30% over RAM 58%, and three small CPU, RAM and GPU graphs" width="368">
</picture>

### CPU temperature, GPU temperature and fan speed

- **CPU and GPU temperature**, read from the Mac's own sensors (SMC and HID), with no admin password.
- **Fan speed** in rpm and as a share of the maximum, with the airflow and lid air temperatures. Hidden on Macs without fans, such as the MacBook Air.
- **Thermal throttling on the MacBook Air**: on Macs without fans, a Throttling tile takes the place of the fans. It combines the thermal pressure level macOS reports (no `sudo`) with the CPU and GPU clocks measured under full load against their full-load clocks, since the chip slows down before macOS raises its level. It shows how far the clocks fell and how long the Mac has been throttled. A thermometer joins the menu bar icon while it lasts.
- **Thermal pressure** in the status line when macOS starts to slow the Mac down.

### Usage, memory and storage

- **CPU and GPU usage** with a two-minute history, out of 100% or per core, as Activity Monitor counts it.
- **Memory**: RAM used, swap and memory pressure, with the same definitions as Activity Monitor.
- **Storage**: space used and free on the startup disk, purgeable space counted as free, as in Finder.
- **The six busiest apps**, by CPU or by memory, helpers included.
- **A status line** that tells you what matters now: an app using a lot of CPU, memory or storage running out.
- **Running iOS simulators**, with the memory each one holds and a button that shuts it down. The list only shows up while a simulator runs.

### Apple silicon core clusters and frequencies

**Mac Load** shows the activity and the clock speed of each core cluster (super, performance and efficiency cores) and of the GPU, against their maximum frequency, without `powermetrics` or `sudo`.

### A Processes window, an Activity Monitor alternative

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/assets/processes-dark.png">
  <img src="Docs/assets/processes-light.png" alt="The Siliscope Processes window, an Activity Monitor alternative: every app, background process, system process and iOS simulator with its CPU, memory, process count and uptime, and the details of Xcode on the right" width="900">
</picture>

- Everything running on the Mac, grouped by app: apps, background tools and agents, macOS system processes, iOS simulators.
- Search by name, path or PID. Sort by CPU, memory, process count or uptime.
- For each row: its processes, CPU and memory trends, and for each process its command line and what launched it.
- Terminate, Force Quit, Quit App, or **shut down an iOS simulator** left running in the background, which often holds 2 to 3 GB of RAM.

### And

- **English and French**, following macOS or chosen in the app.
- **Light on your Mac**: with the panel closed, about 0.2% of one CPU core with the icon alone, under 1% with live readings in the menu bar; about 2.5% with the panel open.
- **No network access, no account, no analytics.** Siliscope only reads.

## Download and install

1. Download **Siliscope-x.y.z.dmg** from the [latest release](https://github.com/MatisMLDR/siliscope/releases/latest).
2. Open it and drag **Siliscope** into **Applications**.
3. Open Siliscope. Its icon, a chip with a signal trace, appears in the menu bar. Click it to open the panel.

The app is signed with a Developer ID and notarized by Apple. It asks for no permission.

**Requirements:** macOS 26 Tahoe or later, on a Mac with Apple silicon.

## Supported Macs

Every Apple silicon chip, from M1 to M6, on the MacBook Air, MacBook Pro, Mac mini, iMac, Mac Studio and Mac Pro:

| Generation | Chips |
| --- | --- |
| M1 | M1, M1 Pro, M1 Max, M1 Ultra |
| M2 | M2, M2 Pro, M2 Max, M2 Ultra |
| M3 | M3, M3 Pro, M3 Max, M3 Ultra |
| M4 | M4, M4 Pro, M4 Max |
| M5 | M5, M5 Pro, M5 Max |
| M6 | M6 |

Pro, Max and Ultra versions share the support of their generation, so a new variant works as it ships. Siliscope reads the chip's layout from the Mac itself (core clusters, core counts, GPU cores, fans), so it is right on every variant, including chips with disabled cores. Intel Macs are not supported.

## How it works

Everything is read in-process, with the same interfaces macOS uses, and without administrator rights.

| Reading | Source |
| --- | --- |
| CPU usage | Mach `host_processor_info` |
| GPU usage | `PerformanceStatistics` of the GPU driver (`IOAccelerator`) |
| Frequencies and activity per core cluster | IOReport "CPU Core Performance States" and "GPU Performance States", with the chip's own DVFS tables. No `powermetrics`, no `sudo` |
| Temperatures | Read-only SMC keys from a per-generation catalog, and the IOHID temperature sensors |
| Fan speed | SMC `F<n>Ac` and `F<n>Mx`, read only: Siliscope never changes the fans |
| Thermal throttling | macOS thermal pressure level (`com.apple.system.thermalpressurelevel`, the level `powermetrics` prints, without `sudo`), the IOReport clocks against a full-load clock learned on the Mac, and the GPU power controller's reason (`PWRCTRL`) |
| Memory and swap | Mach `host_statistics64` and `vm.swapusage`, as in Activity Monitor |
| Processes | libproc for your processes, `ps` for system ones |
| iOS simulators | The `launchd_sim` process tree and each device's `device.plist`; shutdown through `xcrun simctl` |

With the panel closed, Siliscope reads the system every 10 seconds, or every 2 seconds when the menu bar shows live readings. Processes are read only while the panel or the Processes window is open.

The [Docs](Docs) folder has the details: [chip support](Docs/Chips.md), [temperatures](Docs/Temperatures.md), [fans](Docs/Fans.md), [throttling](Docs/Throttling.md), [processes](Docs/Processes.md), [simulators](Docs/Simulators.md) and [performance](Docs/Performance.md).

## FAQ

### How do I check the CPU temperature on an Apple silicon Mac?

Install Siliscope and click its icon in the menu bar: the CPU and GPU temperatures sit at the foot of their tiles. macOS has no built-in temperature reading, and Siliscope needs no `sudo` or helper tool to get it.

### How do I see the fan speed on my Mac?

The Fans tile shows the speed of each fan in rpm and as a share of its maximum, with the airflow temperatures. Macs without fans, such as the MacBook Air, do not show it.

### How do I know if my MacBook Air is thermal throttling?

On a Mac without fans, the Throttling tile says it: "None" when no slowdown is detected, "Possible" under moderate thermal pressure, then "Active", "Severe" or "Critical" once the Mac is slowed down. It reads the same pressure level as `powermetrics`, without an admin password, and also measures the CPU and GPU clocks under full load, because the chip slows down before macOS raises its level. It shows how far the clocks fell and how long the Mac has been throttled.

### Can Siliscope control my fans?

No. It reads the fan speed and never writes to the SMC.

### Is Siliscope an alternative to iStat Menus, Stats or Activity Monitor?

For a quick look at your Mac's load, yes: usage, temperatures, fan speed, memory and processes in one menu bar panel, free and open source. It is built for Apple silicon only, and it does not cover network, battery or disk activity.

### Why is my Mac's memory full when an iOS simulator runs?

A booted iOS simulator often holds 2 to 3 GB of RAM, and it can stay booted in the background long after you stop using it. Siliscope lists running simulators in its menu bar panel, with the memory each one holds, and shuts one down in a click, from the panel or from the Processes window.

### Why do the CPU rows say super, performance or efficiency?

Siliscope shows one row per core cluster, named as macOS names them. Up to M4 that is performance and efficiency. The M5 brings super cores: super and efficiency on the base M5, super and performance on the M5 Pro and Max. The M6 has all three.

### Does Siliscope work on Intel Macs?

No. It reads Apple silicon sensors and counters only.

### Why does a value say Unavailable?

The sensor or counter is missing on that Mac, or a future chip renamed it. Siliscope never shows a guessed value.

### Is Siliscope free?

Yes, and open source under the MIT license. It has no account, no analytics and no network access.

## Build from source

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
git clone https://github.com/MatisMLDR/siliscope.git
cd siliscope
xcodegen generate
open Siliscope.xcodeproj
```

`project.yml` signs with the maintainer's Developer ID. To build on your Mac, put your own team in `DEVELOPMENT_TEAM`, or sign ad hoc:

```sh
xcodebuild -project Siliscope.xcodeproj -scheme Siliscope -configuration Release \
  -derivedDataPath build CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build
open build/Build/Products/Release/Siliscope.app
```

| Command | What it does |
| --- | --- |
| `scripts/build-app.sh` | Release build, installed in `/Applications` and relaunched |
| `Tests/run.sh` | Standalone checks: formatting, chip rules, temperature catalogs, fans, processes, simulators, panel layout, sampling pace. Some read the real hardware |
| `Tests/run.sh FrequencyChecks -- --require-clocks` | One check, with its flags |

## Contributing

Issues and pull requests are welcome. Interface text lives in `App/Localizable.xcstrings`, with English as the source language: a new translation is a good first contribution. Reports from chips other than the M5 Pro (`Tests/run.sh TemperatureChecks -- --dump-sensors`) help a lot.

Releases are built with `scripts/release.sh`, which signs, notarizes and publishes the DMG. See the comment at the top of the script.

If Siliscope is useful to you, a star on GitHub helps other Mac users find it.

## License

[MIT](LICENSE) © 2026 Matis MLDR
