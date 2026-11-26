# Fans and chip layout

## Fans

Read-only from the SMC (`FanSampler`), over the same AppleSMC connection as the temperatures.

| Key | Type (M5 Pro) | Role |
|---|---|---|
| `FNum` | `ui8` | Number of fans (2 on a 14/16-inch MacBook Pro) |
| `F<n>Ac` | `flt` | Measured speed, rpm |
| `F<n>Mx` | `flt` | Declared maximum speed (7,826 rpm on Mac17,9) |

The panel shows the fans in a tile on the second row, next to storage, laid out like CPU/GPU:

- the average speed in large type;
- as caption, the share of the maximum (`F<n>Mx`) and the speed of each fan;
- in small tertiary text, the left/right airflow (`TaLP`/`TaRF`) and the air near the lid (`TAOL`), each line hidden when its sensors are missing;
- a history curve of the average share of the maximum.

Without a readable `F<n>Mx` (missing, or outside 1,000–20,000 rpm), the curve stays at zero and the caption says "average". The color follows the average share of the maximum (blue under 60%, orange under 85%, red above).
Keys present but not shown: `F<n>Mn` (2,317 rpm on Mac17,9), `F<n>Tg` (requested speed), `F<n>md` (mode).

Apple silicon MacBook Pros stop their fans when idle: `F<n>Ac = 0` shows as "Stopped".
Intel Macs expose these speeds as `fpe2`; `SMCValueDecoder` accepts them too.
The fan count is never guessed from the Mac model: it is read from the SMC at launch (`FanSampler.count()`). A fan counts when its `F<n>Ac` speed is readable, even zero (stopped when idle). An `FNum` without a readable speed does not count. Depending on the Mac:

- MacBook Air (no fans): `FNum` missing or zero. The tile is not shown, and the tiles become two rows of two: CPU and GPU, then Storage and RAM.
- One fan (MacBook Pro with a base chip on some models, Mac mini, iMac, Mac Studio…): speed in large type, share of the maximum as caption, no per-fan list.
- Two fans or more (14/16-inch MacBook Pro with a Pro or Max chip, Mac Pro): the caption adds each fan's speed, up to 8.

The layout is fixed at launch (`SystemMonitor.hasFans`): the panel never rearranges itself on the way.
The app never changes the fans.

The left/right order of `F0`/`F1` is not documented: "Fan 1" and "Fan 2".

## Cores

- CPU: `hw.perflevel<n>.name` and `hw.perflevel<n>.logicalcpu`. On M5, `perflevel0` = **Super** cores and `perflevel1` = **Performance** cores (no Efficiency): the names are read, never assumed.
- GPU: `gpu-core-count` property of the `IOAccelerator` service (AGX).
- They drive the "Per core" mode of the ⋯ menu.

## Frequencies per core group

`FrequencySnapshot.clusters` holds one domain per `hw.perflevel` tier (two up to M5, three on M6). The "Mac Load" card shows one line per group. Channels, tables and per-chip rules are described in Docs/Chips.md.

Display: each line of the card, at the bottom of the panel, shows a colored dot, the average activity and the average frequency against the declared maximum ("3.63 / 4.61 GHz"). The state label ("Idle", "Moderate load", "Near max"…) is in the tooltip. A GPU line, then a "Memory pressure" line, close the card.
