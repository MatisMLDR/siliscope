# Thermal throttling

A Mac without fans (MacBook Air) cannot blow its heat away: past a point, it slows down. On such a Mac the
Throttling tile takes the place of the Fans tile, and a thermometer joins the menu bar icon while it lasts. On every
Mac, the status line under the tiles uses the macOS pressure level.

The rule is to never show a false indicator. Two signals can say "throttled", each with its own guards:

1. the thermal pressure level macOS reports;
2. a slowdown measured on the clocks under full load, confirmed over two readings while the chip is hot.

macOS alone is not enough: the hardware slows the chip down before macOS raises its level. On a Mac17,9 (M5 Pro) at
full CPU and GPU load, the fastest cores fell from 4,608 to 2,769 MHz (−40%) at 98 °C while the level still read
Nominal; it reached Moderate after 2 minutes and Heavy after 3 and a half (`Tests/Fixtures/throttling-m5pro-stress.tsv`).
The same is reported on an M1 and an M3 MacBook Air, the M3 at 111 °C
([MacThrottle #19](https://github.com/angristan/MacThrottle/issues/19), which reads the same notify key), and on a Mac
mini M4 ([cool42](https://github.com/Okle42/cool42): −7.4% at Nominal).

## Signal 1: the thermal pressure level of macOS

`notify_register_check(kOSThermalNotificationPressureLevelName)` (`com.apple.system.thermalpressurelevel`), then
`notify_get_state` on each reading. The key and its five macOS levels are public, in the SDK's
`libkern/OSThermalNotification.h` (iOS uses other values). No root, no entitlement, no helper: it works under the
hardened runtime. powermetrics prints the same level as "Current pressure level", but needs root.

| macOS level | Verdict | Caption |
| --- | --- | --- |
| 0 Nominal | None | no slowdown detected |
| 1 Moderate | Possible | moderate pressure |
| 2 Heavy | Active | performance reduced |
| 3 Trapping | Severe | thermal protection |
| 4 Sleeping | Critical | thermal sleep imminent |
| error, or a value above 4 | — (unless a slowdown is measured) | unavailable |

- Throttling means Heavy or above, as in [MacThrottle](https://github.com/angristan/MacThrottle) (`isThrottling`)
  and [MTPLX](https://github.com/youssofal/MTPLX) (`THROTTLING_LEVELS`). Moderate is only "possible".
  [asitop](https://github.com/tlkh/asitop) counts every level above Nominal as throttling; that over-reports.
- [mactop](https://github.com/metaspartan/mactop) reads the level the same way (`getThermalState` in
  `ioreport.m`), checked against `powermetrics --samplers thermal`. No mismatch between notify and powermetrics is
  reported anywhere.
- A failed reading is never level 0. The reader registers again at the next reading.
- Caption "no slowdown detected", never "full performance": on chips where the clocks cannot show a hardware
  slowdown (see the M4 below), the tile cannot prove there is none.

`ProcessInfo.thermalState` is not used for the verdict. It maps Moderate and Heavy to the same `.fair` (seen in the
M5 Pro run: 1 for both), and it can stay stuck ([Hot #73](https://github.com/macmade/Hot/issues/73),
[mactop #71](https://github.com/metaspartan/mactop/issues/71)). It is only the fallback of the status line when the
pressure cannot be read.

## Signal 2: a slowdown measured on the clocks

Two domains, each compared with its own **full-load clock**:

- the fastest core group (hw.perflevel0), from the per-core IOReport residencies of Docs/Chips.md;
- the GPU (`GPUPH`).

The full-load clock is learned on the Mac: the highest average clock of the domain while it is at least 95% busy,
at Nominal pressure, without Low Power Mode, never above the DVFS table. Saved per Mac model
(`fullLoadClockMHz.<hw.model>`, `fullLoadClockWithGPUMHz.<hw.model>`, `fullLoadGPUClockMHz.<hw.model>`).

The cores share the chip's power with the GPU: with the GPU busy (a game, a render) they run flat out at a lower
clock, cool or not, and a MacBook Air has the smallest budget. So the cores have two full-load clocks, one with the
GPU quiet (under 20% busy) and one with the GPU busy (50% or more), and a reading is compared only with the one
learned under the same GPU load. In between, or with the GPU load unknown, the cores are not compared. Otherwise a
game would show the cores "slowed" by power sharing alone. The GPU needs no such split: its power controller tells
heat from power limits (below). The top of the CPU table is never the reference:
it is the boost of a single core, higher than the clock all cores hold together (4,464 against 3,936 MHz on an M4),
so comparing against it would show throttling on a cool Mac. On the M5 Pro run both were learned in the first two
seconds (4,608 and 1,620 MHz).

`SlowdownDetector` confirms a slowdown before the verdict moves:

- **enter** after 2 readings in a row with the domain at least 90% busy, at least 10% below its full-load clock, at
  80 °C or more (average of the domain's sensors), without Low Power Mode;
- **leave** after 2 readings in a row under 5%, or 2 readings without enough load; at once under 75 °C or when Low
  Power Mode turns on.

Each guard removes a known false positive:

| Guard | False positive it removes |
| --- | --- |
| 90% busy | a low clock at light load is normal DVFS |
| 80 °C | a cool chip is not thermally throttled: lower clocks there come from QoS or power sharing. No Apple silicon chip throttles below (M1 Air ~95 °C, M2–M4 ~100–110 °C hot spot) |
| 10% for 2 readings | one odd reading, and the few-% wobble of a hot chip |
| Low Power Mode | it lowers the clocks with no heat, at Nominal pressure ([Eclectic Light](https://eclecticlight.co/2025/01/16/how-low-power-mode-controls-cpu-cores/)) |
| cores: full-load clock per GPU load | the cores giving power to a busy GPU, cool or not |
| GPU: power controller reason | a busy GPU at a lower clock may be pacing its frames (`DEADLINE`, `DEADAWAR`) or held by a power limit (`PPMLIMIT`, `POWER`) |
| missing temperature | never confirms heat |

For the GPU, its power controller must also blame heat: IOReport `GPU Stats` / `GPU Power Controller States` /
`PWRCTRL`, at least 50% of its working time (idle states left out) in `PWR_ZONE` (power zone set by thermal
management), `FAST_DIE` (die temperature loop) or `CLTMLIMI` (closed-loop thermal management). Without that channel
the GPU is never called slowed. On the M5 Pro run the controller sat in these states while the GPU lost 2–9%: under
10%, not called slowed; at −16 to −23% (P8–P10 caps) it was.

On the M5 Pro run (`Tests/ThrottlingChecks.swift` replays it): nothing before 31 s (the chip under 89 °C), the cores
called slowed at 39 s and the GPU at 117 s, all at Nominal pressure; throttled 238 s of the 290 s observed.

### Why not `GPU_CLTM`

The `CLTM-induced GPU Performance States` channel (`GPU_CLTM`, states `P1`…`P15`, `NO_CLTM`) tells when thermal
management sets a ceiling, not whether it bites: on the M5 Pro run it read 42% capped while the GPU lost 1.5%, and the
`FAST_DIE` slowdowns showed no CLTM at all. A ceiling at a high state limits nothing. It is not used.

## Per chip

The pressure level is the same notify key on every chip. The measured path depends on what IOReport shows:

| Chip | Pressure level seen moving | IOReport CPU clock follows a slowdown | Notes |
| --- | --- | --- | --- |
| M1 | yes: Moderate, Heavy on a MacBook Air ([MacNativeGames #74](https://github.com/ly05010419/MacNativeGames/issues/74)) | yes ([macmon #78](https://github.com/vladkens/macmon/issues/78), maintainer) | Nominal while throttling reported (MacThrottle #19): the measured path covers it |
| M2 | yes: Heavy on a MacBook Air ([Hot #74](https://github.com/macmade/Hot/issues/74), [mbcheck #6](https://github.com/mingrath/mbcheck/issues/6)) | not confirmed | |
| M3 | **stays Nominal** on a MacBook Air at 111 °C (MacThrottle #19) | not confirmed | the measured path is the only signal there |
| M4 | yes: 0 → 1 → 2 on a MacBook Air (mbcheck #6, #16) | **no** on a Mac mini M4: the residency stays at the top state (4,464) while the real clock is 3,936 ([macmon #78](https://github.com/vladkens/macmon/issues/78)) | a hardware-only CPU slowdown cannot be measured: the verdict then rests on the pressure. No false positive results from it |
| M5 | yes: Heavy on a MacBook Air ([colibri #2921](https://github.com/JustVugg/colibri/issues/2921)); Moderate and Heavy on the M5 Pro here | yes: M5 Pro here (4,608 → 2,769 MHz), M5 Air (macmon maintainer: 1,308 = powermetrics) | |

A healthy M4 Air stays at Heavy for minutes under sustained load (mbcheck #16): the tile shows it as throttling, in
orange, not as an alarm. Trapping and above are red.

## Episodes and session time

The tile adds "This episode 4 min · Session 12 min" once the Mac is throttled (Active or above). Each interval between
two readings counts at the level of the reading that starts it. A gap longer than 25 s (readings stopped, sleep) is a
pause: nothing is extrapolated over it, and an episode still in progress afterwards starts again. An unreadable level
ends the episode. The clock keeps counting during sleep, so a night is a gap, never throttled time. Nothing is saved.

## Footnote

The clock of the fastest cores, or of the GPU when only it is slowed (or more slowed). Once heat is involved
(Possible or above) and the domain is busy, it adds how far it is below full load: "2.77 GHz · −40%". Low Power Mode
replaces it, since it lowers the clocks itself.

## Menu bar

While a Mac without fans is throttled (Active or above), a 6 × 9 pt thermometer is drawn in the lower right corner of
the glyph (icon and CPU styles), cut out of it so both stay legible once macOS tints them. The styles without a glyph
(stack and graphs) keep a 9 pt column for it on such a Mac, empty when the Mac is not throttled: no style's width
depends on the readings. The tooltip adds "Throttling: Active (4 min)". When readings stop (background refresh off
with the icon style and the panel closed), the status item redraws without the mark: it never shows an old state.

## Status line, every Mac

Sleeping: "Critical thermal pressure"; Trapping: "Very high thermal pressure"; Heavy: "Performance reduced by heat".
They come first, before the busiest app. On a Mac with fans only the pressure is read (no clocks compared, no
episodes): only the status line shows it.

## What other monitors do

None of them measures a slowdown on Apple silicon; most show nothing.

| App | On Apple silicon |
| --- | --- |
| [Stats](https://github.com/exelban/stats) | nothing: "Speed limit" comes from `pmset -g therm`, compiled for Intel only (`#if arch(x86_64)` in `Modules/CPU/main.swift`). Its maintainer: throttling "could be noticed only by frequency" ([#540](https://github.com/exelban/stats/issues/540), [#749](https://github.com/exelban/stats/issues/749)) |
| [Hot](https://github.com/macmade/Hot) | `ProcessInfo.thermalState`, which merges Moderate and Heavy and can stay stuck |
| [MacThrottle](https://github.com/angristan/MacThrottle) | the notify pressure level only, Heavy and above as throttling: blind to the hardware slowdowns above (#19) |
| [mactop](https://github.com/metaspartan/mactop), [asitop](https://github.com/tlkh/asitop) | the pressure level (asitop counts Moderate as throttling) |
| [cool42](https://github.com/Okle42/cool42) | clocks against an all-core reference, the idea reused here |
| iStat Menus, TG Pro | no throttling indicator found: temperatures, clocks and power only |

## Not used

- `powermetrics` (`--samplers thermal`, `--show-plimits`): root.
- `pmset -g therm`, `IOPMCopyCPUPowerStatus`, `machdep.xcpm.cpu_thermal_level`: Intel only.
- CLPC "Lost Performance" reasons and "CPU die-limited MHz": no longer exposed (0 channels in `CLPC Stats`).
- `PMU Loop Lost Performance Reason Code States`, `PPM Stats`, `PMP0` `THROT-*-SUM`: present, undocumented, never
  seen moving under the load above (`PMU_RC` stayed `NONE` while the GPU lost 23%).
- Temperature alone: it only gates the measured path, it never decides.

## Checks and validation

`Tests/ThrottlingChecks.swift`: levels, the power controller's reason, full-load clocks, reductions, the detector
(enter, leave, heat, load, Low Power Mode, reason), episodes, the replay of the M5 Pro run, and the real reading
(`--require-pressure`; `--require-clocks` also requires `PWRCTRL` and both temperatures).
`Tests/PanelLayoutChecks.swift`: the panel without fans, the tile at each state (`--render` writes
`build/throttling-*.png`), and the menu bar widths with and without the mark.

To validate on a MacBook Air (any chip), with a sustained load (Cinebench multi-core, 10 min, then a GPU load):

```sh
Tests/run.sh ThrottlingChecks -- --watch 900 > air-run.tsv
sudo powermetrics --samplers thermal,cpu_power,gpu_power -i 2000 > air-powermetrics.txt   # in a second terminal
```

The verdict must follow powermetrics' "Current pressure level", and a "slowed" domain must match a real clock drop in
powermetrics' cluster and GPU frequencies. On an M4, compare the CPU MHz of both: if IOReport stays at the top while
powermetrics falls, the CPU path is blind there, as reported.
