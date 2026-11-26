# Simulators

The Processes window lists the running Xcode simulators and lets you shut them down by hand. A simulator does not shut down when Xcode quits: forgotten, it holds 2 to 3 GB of RAM for days, along with the apps launched in it.

## Reading

Read with the processes, only while the panel or the Processes window is open (every 2 s), without a subprocess:

- each `launchd_sim` is a running simulator; its UDID comes from its arguments (`…/Devices/<UDID>/data/var/run/launchd_bootstrap.plist`), its name and iOS version from the `device.plist` next to it;
- memory (`phys_footprint`, like the rest of the app) and CPU are added up over the whole tree launched by `launchd_sim`, plus the Metal hosts `SimMetalHost (<name>: …)`, credited by name only when a single simulator matches;
- `SimRenderServer` and the shared CoreSimulator services are credited to no simulator;
- running apps installed in the simulator (`data/Containers/Bundle/Application`) are named under it, extensions included; the iOS system is ignored.

The panel's status line reports running simulators when no more important alert is active.

## Shutdown

"Shut Down" runs `xcrun simctl --set <set> shutdown <UDID>`, as Xcode does. If `xcode-select` points at a folder without simctl (the Command Line Tools), the command goes through Xcode with `DEVELOPER_DIR`. The simulator stays marked as shutting down until its `launchd_sim` is gone. A simulator already shut down in the meantime is not an error; other simctl failures are shown.

`Tests/SimulatorChecks.swift` checks reading the UDID, the iOS version, the attribution of Metal hosts (cut names, prefixes, ambiguity) and of apps, then the real reading. `--require-booted` needs a running simulator; `--shutdown <UDID>` shuts that simulator down and checks it is gone from the reading.
