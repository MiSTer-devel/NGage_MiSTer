# Hardware measurements

Use the same application binaries on MiSTer and a physical N-Gage QD.
Record the RBF hash, firmware, card contents, C: state and whether FixQD
was active. Keep both core caches at 32 KiB. Check gameplay separately
with the same scenes and inputs.

## SPMark04

Run all nine tests in one pass on a fresh C: drive. Record the six
graphics and image results separately from Contacts, Calendar and Disk
Access. The last three depend on database contents and storage timing.

## MiSTer and N-Gage QD

Use QDProbe for individual CPU and memory operations. QDBench measures
15 routines from games and benchmarks. Both require `arm-none-eabi-gcc`.
QDBench also needs Python, Unicorn, Pillow and the [application
fixtures](../sim/cpu/payload-bench/README.md#inputs). Build it with the
QD 4.10 `boot0.rom` or the decoded original N-Gage `core.bin`.

```sh
tools/phoneprobe/build.sh
tools/phonebench/build.sh --rom boot0.rom \
  --spmark-dir /path/to/SPMark --fixtures /path/to/games
```

Copy the same executable to each test card. QDBench embeds parts of
the supplied applications. Keep it for personal testing.

| Build output | Card path | Approximate runtime |
| --- | --- | --- |
| `build/phoneprobe/QDProbe.app` | `System/Apps/QDProbe/QDProbe.app` | 7 minutes |
| `build/phonebench/QDBench.app` | `System/Apps/QDBench/QDBench.app` | 6 minutes |

Launch the app from the phone menu and wait for it to exit.
QDBench shows a white screen while running. Each app writes `result.txt`
beside its executable. Save the two devices' results separately.

```sh
python3 tools/phoneprobe/report.py phone/QDProbe/result.txt core/QDProbe/result.txt
python3 tools/phonebench/report.py phone/QDBench/result.txt core/QDBench/result.txt
```

Both reports estimate clock speed from the add loops and use the
faster reading of repeated tests. QDBench subtracts the cost of an
empty call. Check both passes for correct output before comparing times.

## Phone comparison

On 13 December 2026, a freshly reset QD and MiSTer ran the same apps on
RH-29 4.10. The QD had FixQD 0.666 on a 1 GB MMC. MiSTer used a small
card per app, fast flash and two 32 KiB caches at 104 MHz. The card
contents and phone databases differed.

These results apply to the seed 6 build of `96749cf`, SHA-256
`9cee04f0107c37e4045fedfe10f6c5625722582a51c176c618bc5b227ad47a82`.

| Workload | Results matching or beating the QD | Median throughput change |
| --- | ---: | ---: |
| SPMark04 | 8 of 9 | +23.11% |
| QDBench | 9 of 15 | +1.57% |
| Game loops in QDBench | 4 of 8 | −2.93% |
| QDProbe v2 | 320 of 324 | +96.71% |
| CPU loops in QDProbe | 54 of 55 | +101.45% |

SPMark04 3D Game ran at 7.92 fps on the QD and 9.75 fps on MiSTer.
Contacts was 7.07% slower on MiSTer. Both Super Monkey Ball loops, Sega
Rally's span and Asphalt's double lookup ran 6.8–10.6% slower. These
loops cover only part of a frame.

On 26 December 2026 the same apps ran on MiSTer with a seed 3 build of
[c39ecad](https://github.com/MiSTer-devel/NGage_MiSTer/commit/c39ecad),
which removes two CPU waits. The QD figures are those of 13 December.

| Workload | Results matching or beating the QD | Median throughput change |
| --- | ---: | ---: |
| SPMark04 | 8 of 9 | +25.32% |
| QDBench | 12 of 15 | +7.10% |
| Game loops in QDBench | 6 of 8 | +3.23% |
| QDProbe v2 | 320 of 324 | +96.71% |
| CPU loops in QDProbe | 54 of 55 | +101.45% |

SPMark04 3D Game ran at 10.19 fps and Contacts was 6.75% slower than the
QD. Both Super Monkey Ball loops ran 2.3% slower and triangle setup 5.6%
slower. Sega Rally's span and Asphalt's double lookup were 1% faster.

On 27 December 2026 SPMark04 and QDBench ran again with
[NGage_20261227.rbf](../releases/NGage_20261227.rbf?raw=true). All 15
QDBench loops were within 0.3% of the 26 December build. SPMark04's six
graphics and image tests were within 0.4%. 3D Game ran at 10.21 fps.

The repository includes the [QDBench](../tools/phonebench/results/)
and [QDProbe](../tools/phoneprobe/results/) logs from several builds.
The archived November QDProbe phone run predates the reset.

## Flash in SDRAM

On 26 December 2026 the flash images moved from DDR3 to SDRAM and the
flash cache was removed. The new core used fitter seed 19. Both
MiSTer runs used blank drives held in its RAM. The QD figures are those of
13 December.

| SPMark04 | QD | Release 16 December | Flash in SDRAM |
| --- | ---: | ---: | ---: |
| 3D Game (fps) | 7.92 | 9.76 | 9.76 |
| 3D FillRate (Mtexels/s) | 1.73 | 1.80 | 1.80 |
| 3D PolyCount (Ktriangles/s) | 27.44 | 38.84 | 38.88 |
| 2D Image (fps) | 36.67 | 38.22 | 38.22 |
| Image Scaling (bitmaps/s) | 1.58 | 1.97 | 1.97 |
| JPEG Encoding (Kpixels/s) | 156.54 | 175.78 | 175.70 |
| Contacts (contacts/s) | 3.11 | 2.88 | 2.91 |
| Calendar (events/s) | 1.34 | 6.65 | 6.74 |
| Disk Access (files/s) | 2.57 | 19.81 | 20.13 |

Against a build of `main` (5c1760f), all 15 QDBench loops were within
1% and so were 313 of the 324 in QDProbe. Uncached reads of the ROM took
13–20% less time. Four QDProbe loops were slower than the QD by more
than 1%, the same four as on `main`.

The change did not improve timing. Over 20 seeds the worst slack
averaged −0.347 ns, against −0.266 ns for `main`, and the failing paths
stayed in the CPU core. Two further trials did no better: 0.25 ns of
extra setup margin for the fitter (−0.377 ns, one seed in 20 met timing)
and four shorter paths in the caches and the execute stage (−0.381 ns).
The last trial's 421 failing paths had 189 different routes through the
logic. The most frequent one failed in 4 of the 20 fits.

## Pauses on crowded cards

The QD's `GD1ENG.DLL` periodically scans `E:\System\Apps` for games.
A 400-second replay of Tony Hawk's Pro Skater in Warehouse Free Skate
used 320 inputs and 7,895 extra empty files on a RAM-backed card.
On the same seed 6 core, 51 of 52 long pauses coincided with the scan.

| QD 4.10 on MiSTer | Pauses of at least 150 ms | Longest gap |
| --- | ---: | ---: |
| Stock | 52 | 666 ms |
| [FixQD](../web/fixqd/) on the card | 0 | 69 ms |
| FixQD on C: | 0 | 84 ms |

For the C: test, the QD first booted without a card. After a cold
restart it used the same unmodified card as the stock run. The
firmware kept `C:\System\Recogs\FixQD.mdl` through both boots.

The capture sampled 13 horizontal bands from each completed frame
across all three scaler buffers. A pause meant every band stayed
unchanged. Reading only one buffer misses frames and can capture
partial writes. An in-game timer alone also misses visible stalls.

## FPGA timing

All three releases and the 26 December build met timing at 104 MHz in
Quartus Prime Lite 17.0.2. The 13 December phone comparison used seed 6.

### 27 December 2026

[NGage_20261227.rbf](../releases/NGage_20261227.rbf?raw=true)
used [fitter seed 5](https://github.com/MiSTer-devel/NGage_MiSTer/actions/runs/52052993488/job/160948253488).

| Check | Worst slack across four corners |
| --- | ---: |
| Setup | +0.037 ns |
| Hold | +0.078 ns |
| Recovery | +3.633 ns |
| Removal | +0.512 ns |

The fit used 32,560 ALMs, 40,612 registers, 407 M10Ks and 46 DSP blocks.
The RBF SHA-256 is `ddc4e57dbee6af1712b3544804d2b2d9148e2871bfd6029e1316400739cd07f5`.

### 26 December 2026

This build of [c39ecad](https://github.com/MiSTer-devel/NGage_MiSTer/commit/c39ecad)
used [fitter seed 3](https://github.com/MiSTer-devel/NGage_MiSTer/actions/runs/51967260701/job/160677433269).
It was not released.

| Check | Worst slack across four corners |
| --- | ---: |
| Setup | +0.094 ns |
| Hold | +0.101 ns |
| Recovery | +3.637 ns |
| Removal | +0.487 ns |

The fit used 31,833 ALMs, 40,120 registers, 407 M10Ks and 43 DSP blocks.
The RBF SHA-256 is `a4ba1bd4b907b7c43c0e50f621687a939b59471f46e39df7b02c2bf783d2c830`.

### 16 December 2026

[NGage_20261216.rbf](../releases/NGage_20261216.rbf?raw=true)
used [fitter seed 25](https://github.com/MiSTer-devel/NGage_MiSTer/actions/runs/49914165451/job/153859730993).

| Check | Worst slack across four corners |
| --- | ---: |
| Setup | +0.074 ns |
| Hold | +0.057 ns |
| Recovery | +3.607 ns |
| Removal | +0.390 ns |

The fit used 32,732 ALMs, 41,396 registers, 413 M10Ks and 43 DSP blocks.
The RBF SHA-256 is `2cfde5028c5a1b3dc958dca12ba7ff586dad99c780897846324d64fce7e3c8d9`.

### 14 December 2026

[NGage_20261214.rbf](../releases/NGage_20261214.rbf?raw=true)
used fitter seed 152.

| Check | Worst slack across four corners |
| --- | ---: |
| Setup | +0.058 ns |
| Hold | +0.032 ns |
| Recovery | +3.825 ns |
| Removal | +0.550 ns |

The fit used 33,201 ALMs, 40,793 registers, 426 M10Ks and 43 DSP blocks.
The RBF SHA-256 is `d9032fe269afcaafea656a8a04562a29b55c1d89439bc488cd9525c61e659941`.

See [Building](BUILDING.md#build-the-core) for timing reports and
[fit_compare.py](../tools/fit_compare.py) for comparing paths across fits.
Dated references in the source refer to the
[development log](https://github.com/MiSTer-devel/NGage_MiSTer/blob/c229d11a5a2ff6a45bf77fd9722bd9663b9b14fa/docs/PROGRESS-LOG.md).
