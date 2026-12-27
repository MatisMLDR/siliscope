# Processes

The Processes window ("All Processes…" button under the list of apps, or the ⋯ menu) shows everything running on the Mac, background included, with the details of each process.

## Sorting

Each process is grouped as in the panel (.app bundle, otherwise executable), then sorted:

- **App**: a foreground app according to AppKit (`activationPolicy == .regular`, icon in the Dock), identified by PID. A widget or a daemon packaged as a .app is not one;
- **Background**: anything that is neither an app nor Apple's: menu bar apps, third-party agents and helpers, third-party root services (`/Library/PrivilegedHelperTools`…), tools launched from a terminal or an agent (`/bin`, `/usr/bin`, Homebrew, Claude Code…);
- **System**: Apple's read-only paths (`/System/`, `/usr/libexec/`, `/usr/sbin/`, `/sbin/`, `/usr/lib/`, `/Library/Apple/`) other than apps, and processes of another user whose path is unreadable;
- **Simulator**: the whole tree of a running simulator (see `Simulators.md`), as one row.

The name never decides the sorting.

## Reading

The same readings as the panel, every 2 s, only while the window or the panel is open. For the user's own processes, everything comes from libproc (parent, start, kernel name, command line through `KERN_PROCARGS2`); for root's, `ps` gives parent, user, CPU, resident memory and age (`etime`), without a command line. Per-process GPU utilization comes from `IOAccelerator` child `IOUserClient` entries (`AppUsage` → `accumulatedGPUTime`), covering both user and system processes (such as `WindowServer` and `SimMetalHost`) without root. Process paths are cached per alive PID, and `SimulatorSampler` reuses the already-read process list rather than calling libproc twice. The trends (CPU, GPU, memory) cover the last 2 minutes since the window opened and are cleared when it closes. AppKit's list of apps is read at most every 10 s (~20 ms on the main thread).

The table is sorted by column with ties broken by ID: without that, hundreds of rows at 0% change order on every reading and the table redraws everything.

## Details and actions

The details of a row show CPU, GPU, memory, number of processes, age of the oldest one, trends, and the list of processes. For the selected process: PID, user, start, the "Launched by" chain up to launchd, command line (read off the main thread and cached per PID).

- "Terminate" sends SIGTERM and "Force Quit" SIGKILL, after confirmation, only for the user's own processes, never Siliscope or launchd;
- "Quit App" goes through `NSRunningApplication.terminate()`, like ⌘Q;
- "Shut Down" on a simulator goes through `simctl` (see `Simulators.md`).

`Tests/ProcessCatalogChecks.swift` checks the parsing of `etime` and `KERN_PROCARGS2`, versioned executable names, the sorting, the grouping of simulators, sending signals, a real reading and the window's life cycle (independent of the panel, nothing kept after closing).
