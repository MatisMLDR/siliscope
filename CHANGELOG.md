# Changelog

All notable changes to Siliscope are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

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
