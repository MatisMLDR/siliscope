# Simulators

The panel lists the running Xcode simulators, each with a button that shuts it down; the Processes window lists them too. A simulator does not shut down when Xcode quits: forgotten, it holds 2 to 3 GB of RAM for days, along with the apps launched in it.

## Reading

Read with the processes, only while the panel or the Processes window is open (every 2 s), without a subprocess:

- each `launchd_sim` is a running simulator; its UDID comes from its arguments (`…/Devices/<UDID>/data/var/run/launchd_bootstrap.plist`), its name and iOS version from the `device.plist` next to it;
- memory (`phys_footprint`, like the rest of the app) and CPU are added up over the whole tree launched by `launchd_sim`, plus the Metal hosts `SimMetalHost (<name>: …)`, credited by name only when a single simulator matches;
- `SimRenderServer` and the shared CoreSimulator services are credited to no simulator;
- running apps installed in the simulator (`data/Containers/Bundle/Application`) are named under it, extensions included; the iOS system is ignored.

## Panel

The block shows up under the status line while at least one simulator runs, and goes away with the last one:

- one row per simulator: its device symbol, name, iOS version, memory, and a Shut Down button;
- rows sorted by name, then UDID: the reading sorts by memory, which would swap rows under the pointer;
- at most 3 rows; beyond, the first 2 and a row that opens the Processes window;
- the list of apps gives up one row per simulator row, and the block is more compact than an app row plus its spacing, so the panel still fits a 13-inch MacBook Air (`PanelLayoutChecks`, with three core groups);
- one click shuts down: an alert would close the popover. The button turns into a spinner until the simulator is gone;
- the shutdown states and errors the block reads are assigned only when they change: with the Processes window open, the hidden panel is not woken every 2 s (Docs/Performance.md).

The status line no longer counts the simulators: the block replaces it.

## Shutdown

"Shut Down" runs `xcrun simctl --set <set> shutdown <UDID>`, as Xcode does. If `xcode-select` points at a folder without simctl (the Command Line Tools), the command goes through Xcode with `DEVELOPER_DIR`. The simulator stays marked as shutting down until its `launchd_sim` is gone. A simulator already shut down in the meantime is not an error. Other simctl failures are kept per simulator until it stops running: the panel row says "Shutdown failed" with simctl's message as help, and the Processes window shows the message under the details. The button can be clicked again.

`Tests/SimulatorChecks.swift` checks reading the UDID, the iOS version, the device symbol, the attribution of Metal hosts (cut names, prefixes, ambiguity) and of apps, then the real reading. `--require-booted` needs a running simulator; `--shutdown <UDID>` shuts that simulator down and checks it is gone from the reading.
