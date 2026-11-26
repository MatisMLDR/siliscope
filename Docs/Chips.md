# Apple silicon support — November 25, 2026

## Chips covered

M1, M2, M3, M4, M5 and M6, in their base, Pro, Max and Ultra versions. The code also accepts the A18 Pro.

No model table is hard-coded. The core count is read from the machine, so binned variants with disabled cores are right from the start, for example an M4 Pro with 12 or 14 cores, or an M3 Max with 14 or 16 cores.

## Where each value comes from

| Value | Source | Depends on the chip? |
| --- | --- | --- |
| Core groups, their name and core count | `hw.nperflevels`, `hw.perflevelN.logicalcpu` and `.name` (`ChipInfo.read()`) | No. Two tiers up to M5, three on M6 |
| Total CPU cores | `hw.logicalcpu` | No |
| GPU cores | `gpu-core-count` of the `IOAccelerator` (AGX) | No |
| CPU and GPU load, memory, storage | Mach (`host_processor_info`, `host_statistics64`), `PerformanceStatistics` of the `IOAccelerator`, capacity of the startup volume | No |
| Fans | SMC `FNum`, `F<n>Ac`, `F<n>Mx` (0 to 8 fans) | No. None on a MacBook Air |
| Frequency and activity per group | IOReport and the DVFS tables of `pmgr` (below) | Channel names, where the tables are |
| CPU/GPU temperatures | SMC catalog per generation, otherwise HID (Docs/Temperatures.md) | Yes |

## Frequencies per core group

**Tiers.** Each "CPU Core Performance States" IOReport channel belongs to a family: P, M or E. Each family maps to an `hw.perflevel` tier, as in macmon's `cpu_tier_index`:

- P goes to tier 0;
- E goes to the last tier;
- M goes to tier 1 when there are three tiers, otherwise to the last one.

| Chip | Tier 0 | Tier 1 | Tier 2 |
| --- | --- | --- | --- |
| M1 to M4, A18 Pro | Performance (`PCPU`) | Efficiency (`ECPU`) | — |
| M5 | Super (`PCPU`) | Efficiency (`ECPU`) | — |
| M5 Pro and M5 Max | Super (`PCPU`) | Performance (`MCPU`) | — |
| M6 | Super (`PCPU`) | Performance (`MCPU`) | Efficiency (`ECPU`) |

**Channel names recognized.** The whole name must match `^(DIE_n_)?(XACCn_)?(PCPU|MCPU|ECPU)(n|n_CPUn)$`:

- `PCPU3`, `MCPU13`: base, Pro and Max chips. `MCPU1x` is the second performance group of the M5 Pro.
- `DIE_1_PCPU1_CPU3`: Ultra (die, group, then core).
- `EACC_ECPU2`, `PACC0_MCPU5`: M6.

Aggregates and variants (`PCPU`, `PCPU_PM`…) are left out. The GPU is read from `GPUPH`, or from `DIE_n_GPUPH` with one channel per die, and the dies are averaged.

**Safeguard.** A group shows a value only when each of its cores was read: the channel count must equal `hw.perflevelN.logicalcpu`. Otherwise the app shows "Unavailable", never a partial value.

**DVFS tables.** They are read from the `pmgr` node, or `pmgr-child` (M6, according to macmon).

1. `acc-clusters` is read first: the list of its core groups' tables that the chip gives itself. 8 bytes per group, and byte 0 is the number of the `voltage-statesN-sram` table. Identical tables are merged, then sorted by maximum frequency:
   - P takes the fastest;
   - E takes the slowest;
   - M takes the second when there are three, otherwise the slowest.
2. Failing that, the known keys are used: `voltage-states5` (P), `1` (E), `22`/`23` (M) and `9` (GPU).
3. The unit comes from the values, not from the chip name: Hz up to M3 and on A chips, kHz from M4 on. The valid ranges, 100 to 6,000 MHz, do not overlap.

Read on a Mac17,9 (M5 Pro):

- `acc-clusters` = `(22,0) (23,1) (5,2)`;
- `voltage-states5-sram`: 20 states, up to 4,608 MHz (super);
- `voltage-states22-sram` and `voltage-states23-sram` identical: 15 states, up to 4,380 MHz (performance);
- `voltage-states9`: 14 states, up to 1,620 MHz, in Hz (GPU).

## Sources

- macmon, `src/sources.rs` and `src/metrics.rs` on `main` (November 2026):
  - Ultra names `DIE_N_…` and M6 names `EACC_`/`PACC0_`;
  - `acc-clusters` and `pmgr-child`;
  - M5/M6 tiers (issues #47 and #80);
  - an M2 Ultra GPU at 5 °C (issue #68).
- Stats, `Modules/Sensors/values.swift`: SMC catalogs per generation (`m1Gen` to `m6Gen`, `a18Pro`).

## Validation

| Machine | Validation |
| --- | --- |
| Mac17,9, M5 Pro (6 super + 12 performance, 20-core GPU) | On hardware: `FrequencyChecks --require-clocks`, `TemperatureChecks --require-sensors`, `MonitorLifecycleChecks --require-clocks`, `PanelLayoutChecks --render` |
| Mac15,13, M3 | On hardware for earlier versions (Docs/Temperatures.md), not run again here |
| M1, M2, M4, M5, M5 Max, M6, Ultra, A18 Pro | Fixtures only: channel names, tiers, units, `acc-clusters`, tables, temperature catalogs |

`PanelLayoutChecks` also measures the panel for a made-up three-tier chip (4 super + 8 performance + 6 efficiency): 801 pt against a maximum of 820. `build/load-preview-m6.png` shows the result.

## Limits

IOReport channels, `pmgr` tables and SMC keys are private. A channel or table name never seen before on a future chip gives "Unavailable" for that value, never a made-up one. A generation without a temperature catalog falls back to the HID sensors `pACC`/`eACC`/`GPU MTR`.
