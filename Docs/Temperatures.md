# Checking the temperatures — October 5, 2026

## Sources examined

Public code downloaded and read, without running these apps:

- [Stats, SMC/HID catalog](https://github.com/exelban/stats/blob/abf1329715dca515e2f2f5c7ce0bd85112a3a1a4/Modules/Sensors/values.swift), [reader](https://github.com/exelban/stats/blob/abf1329715dca515e2f2f5c7ce0bd85112a3a1a4/Modules/Sensors/readers.swift) and [SMC protocol](https://github.com/exelban/stats/blob/abf1329715dca515e2f2f5c7ce0bd85112a3a1a4/SMC/smc.swift).
- [macmon, native interfaces](https://github.com/vladkens/macmon/blob/98010ed053372a7a62595683e1b027453903fb28/src_lib/sources.rs) and [temperature aggregation](https://github.com/vladkens/macmon/blob/98010ed053372a7a62595683e1b027453903fb28/src_lib/metrics.rs).
- [Hot, collection and exclusion of calibrations](https://github.com/macmade/Hot/blob/9405e2a9d7e5d07c50f5e17be81eaa290f2c442a/Hot/Classes/ThermalLog.swift).
- [VirtualSMC, key reference](https://github.com/acidanthera/VirtualSMC/blob/master/Docs/SMCSensorKeys.txt).
- [Philip Turner's HID notes](https://gist.github.com/philipturner/81bed277f2942c87ea8825910e91a766): repeated names, varying resolution and a constant `tcal` value.

Stats's catalog tells generations and GPU variants apart. macmon uses SMC or HID, but sorts some keys by prefix; that heuristic is not enough to credit each reading to a component. Hot leaves out calibrations. These findings led to an explicit catalog and a separate list of unidentified readings.

## Values read

| Value | Selection |
| --- | --- |
| CPU | Average of the sensors used, with performance/efficiency/super averages when they are readable |
| CPU/GPU maximum | Instant maximum of the sensors in their average, not a historical record |
| GPU | Catalog of the generation; M4 tells the chip variants apart |
| Battery | HID `gas gauge battery`, otherwise the first key available among TB0T/TB1T/TB2T |
| SSD / NAND | HID `NAND CH0 temp`, another NAND channel, then the first SMC storage key available |
| Ambient air · near the lid | SMC `TAOL`, line hidden when missing |
| Airflow · left / right | SMC `TaLP` / `TaRF`, lines hidden when missing |
| Wi-Fi | SMC `TW0P`, line hidden when missing |
| Other components (diagnostics only) | Identified readings of memory, system, SoC, ANE, ISP and power management, depending on the Mac |
| Unknown role (diagnostics only) | SMC key or HID name kept; never part of the CPU/GPU aggregates |

CPU/GPU catalogs for M1–M6 and A18 Pro (Pro, Max and Ultra share their generation's); Intel fallback on package/diode/filtered diode/proximity. An unknown generation uses only the recognized HID names and the generic keys, without taking the M1 catalog by mistake (for example M10).

SMC comes first for each CPU family and for the GPU. HID replaces a missing family. The main and alternate SMC catalogs are never added up. SMC and HID can expose the same sensor: the diagnostic inventory shows both, without adding them up in the averages. HID services with the same name are merged, keeping the hottest reading. The diagnostic reading count counts distinct entries per source and name, not physical sensors or cores.

The panel shows the CPU and GPU averages at the foot of their tiles, and the airflow and air near the lid in the Fans tile (Docs/Fans.md). The other summaries in the table (maxima, core groups, battery, SSD, Wi-Fi) are still read, but not shown.

## Local validation

Machine: Apple M3, Mac15,13, macOS 27. First inventory: 171 readings within the accepted bounds, including two HID calibrations `PMU tcal` and `PMU2 tcal`. After leaving them out: 169 readings in the diagnostic inventory. No HID pACC/eACC/GPU/ANE/ISP/SoC sensor on this machine: those families stay conditional.

First reading: CPU about 47 °C, GPU 44 °C, battery 31.5 °C. The SMC sensors TH0T and TH0x agreed with each other near 35.18 °C, while HID NAND CH0 read 34 °C. That difference rules out claiming they are exactly the same; the summary uses the explicitly named NAND channel, and both SMC readings stay available in the diagnostics. The HID battery agreed with TB0T/TB1T; TB2T differed and was not averaged with them.

Collection time seen: about 118 ms for the first inventory and 71 ms for the next reading. The inventory is cached per connection, then only the values are read. The normal reading no longer does this inventory, which is not shown: it reads only the sensors behind the summaries, 35 reads in about 6 ms on Mac17,9 against 273 in 121 ms. The full inventory stays available for `--dump-sensors` (Docs/Performance.md). Collection stays in the existing actor, off the interface thread.

`Tests/TemperatureChecks.swift` checks decoding, size errors, missing and non-finite values, catalogs per generation, M4 variants, unknown generations, Intel selection, HID fallbacks, leaving out calibrations and the absence of double counting. `--require-sensors` needs all four summaries on the validation Mac; `--dump-sensors` prints the inventory and the sensors used. The other generations are checked with fixtures, without hardware validation.

## Limits

Apple's keys are private and partly documented. A valid numeric reading does not prove where it is physically: it can be filtered or computed. Sensor names are never turned into core identifiers. The bounds `10 ≤ T ≤ 150 °C` throw away unusable data; they do not diagnose overheating. The floor was 0 °C until November 25, 2026; it moved to 10 °C, as in macmon, after a GPU reading at 5 °C reported on an M2 Ultra (macmon #68). `tcal` values are kept apart and left out of the temperature list. Private interfaces or missing sensors give "Unavailable".

## Looking for a case temperature

No reliable mapping to a surface sensor was found for this Mac15,13. [VirtualSMC](https://github.com/acidanthera/VirtualSMC/blob/master/Docs/SMCSensorKeys.txt) historically describes `Ts0P` as a palm rest/trackpad sensor; the [iSMC catalog](https://github.com/dkorunic/iSMC/blob/master/smc/sensors.go) credits it to the SSD controller on M1–M5. Other surface keys may be synthetic and change role from one model to another.

`TAOL`, present on the Mac tested, is described as the ambient temperature near the lid in iSMC, and as the case's ambient air in [MacMonitor](https://github.com/ryyansafar/MacMonitor/blob/main/SENSORS.md). These names do not prove it measures the outer metal surface. None of these readings is shown as a "case temperature". The lack of a confirmed label does not prove the sensors are physically absent.

## Environment sensors — November 18, 2026, Mac17,9 (M5 Pro)

Real inventory: 273 readings. Added because two independent sources agree on their role:

| Key | Idle reading | Sources |
| --- | --- | --- |
| `TAOL` | 28.6 °C | iSMC "Ambient Outside Lid", MacMonitor "Ambient chassis airflow" |
| `TaLP` / `TaRF` | 39.1 / 39.5 °C | Stats and iSMC "Airflow left/right" |
| `TW0P` | 40.1 °C | Stats "Airport", MacMonitor "Wi-Fi / Wireless module" |

Left out, with a conflicting role or a single source:

- `Ts0P` (30.3 °C) / `Ts1P` (28.8 °C): palm rest sensor in VirtualSMC (Intel), SSD controller on M1–M5 in iSMC, SSD proximity in MacMonitor. The values, close to the ambient air and lower than the NAND (36 °C), fit an SSD controller poorly, but nothing confirms a surface. Not shown.
- `TaLT` / `TaRT` (Thunderbolt), `TaLW` / `TaRW` (airflow walls), `TaTP`: iSMC only.
- `TCHP`: "CPU Heatpipe" (iSMC) against "CPU/Charger Proximity" (MacMonitor).
- `Tm**`: memory on M1, CPU cluster sensors on M5 Pro according to iSMC; no memory identified on this chip.
- `TDBP`, `TDeL`/`TDeR` (display), `TPD*`, `TRD*`, `TUD*`, `TN0*`, `TV**`: partial or conflicting roles.

No case surface sensor is reliably identified; the air near the lid is the closest measurement.

## M6 catalog and Ultra chips — November 25, 2026

M6 catalog taken from Stats (`m6Gen`), with three CPU families at once:

- super: `Tp0j Tp0g Tp09 Tp07`;
- performance: `Tp0m Tp0L Tp0I Tp0d Tp0E Tp0G Tp0b Tp05`;
- efficiency: `Te07 Te08 Te09 Te0c Te0h Te0i`;
- GPU: 12 `Tg…` keys.

The M1, M2 and M3 Ultra use their generation's catalog, as Stats does. The base M5 has no known efficiency key: its efficiency family comes from the HID `eACC` sensors when they exist. None of this has been validated on hardware: fixtures only (`TemperatureChecks`). Chip support as a whole is described in Docs/Chips.md.
