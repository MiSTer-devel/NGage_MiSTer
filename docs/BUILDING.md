# Building and testing

The tests and the core build were checked from a fresh clone on
2026-11-10 using macOS on Apple silicon and Quartus 17.0.2 Lite on
Linux. The timing results below are from GitHub Actions on 2026-12-14.
Only the sections that say so need Nokia firmware. It is never in the
repository.

## Tests

- `make lint`: Verilator lint of the RTL (Verilator 5; 5.054 was used).
- `make test`: the 18 benches of the board devices, the memory system and the
  whole core, about seven minutes (Verilator and a C++17 compiler). Some
  benches also replay recordings from `model/.out` when they are there and
  skip that part when they are not.
- `make -C sim flash-slots` uses sv2v and Yosys to prove the clock
  enable spacing and register holds for the three-cycle flash paths in
  `NGage.sdc`. Run it after changing the NOR interface or its timing.
- `make -C sim save pmm-save` exercises C: and PMM write-back, including
  a write on the last clock of a save.
- `make -C sim flashcopy hps-read-test`: two more checks on the whole core, a
  flash-to-RAM copy by the CPU and the bench's disk adapter (arm-none-eabi
  binutils).
- `make -C sim dfill`: not a check but a measurement on the whole core: what
  a data line fill costs in clocks, from loops of loads timed with a UPP
  timer (`sim/harness/dfill.S`; arm-none-eabi binutils).
- `make -C sim/cpu bins model run`: the CPU's directed and random tests on
  the RTL, each at three bus latencies (arm-none-eabi binutils).
  `make -C sim/cpu qemu diff` compares them with QEMU (qemu-system-arm and
  arm-none-eabi-gdb). `make -C sim/cpu units` runs the unit benches of the
  pipeline's parts and the proofs (yosys and sv2v for some).
- `make cpu-gen-check`: `rtl/cpu/arm925t_gen.v`, the netlist Quartus compiles,
  matches its sources (sv2v 0.0.13). `make cpu-gen` regenerates it.
- `make scramble-check`: the flash scrambler's three copies agree
  (`tools/nos_scramble.py`, `model/hw/ngage_scramble.h`; the core's copy in
  `rtl/mem/ddram_flash.sv` is checked against the header by the `ddrflash`
  bench).
- `make pmm-check` compares the browser and Python generators byte for
  byte and checks that existing files are preserved. It needs Node.js
  and Python 3. No firmware or npm installation is required.

`make help` lists the single benches.

## The core

The project is an ordinary MiSTer one. Open `NGage.qpf` in Quartus Prime
17.0.2 (the Lite edition is enough) and compile it, or run
`quartus_sh --flow compile NGage` in the repository root. The core is
`output_files/NGage.rbf`. The checked-in release and a fresh build can
differ when the source has advanced since the release.

- **The default fitter seed on master is 146.** The [seed 146 build](https://github.com/jakesjews/NGage_MiSTer/actions/runs/49287551230/job/151646218305)
  of `c014bbad` met 104 MHz at all four corners with zero failing setup
  endpoints. Worst setup slack was +0.018 ns and worst hold slack was
  +0.029 ns. Recheck timing after any design change.
- The [December 14 release](../releases/NGage_20261214.rbf) predates the
  remembered MMC card. It used [seed 133](https://github.com/jakesjews/NGage_MiSTer/actions/runs/49224044635/job/151432127116)
  on `69654ae9` with +0.008 ns setup and +0.065 ns hold at 104 MHz.
  The December 8 release used seed 50 and missed setup by 1.221 ns.
- To reproduce the fit, keep the Quartus version, source, fitter seed
  and menu version string in `rtl/version.vh` the same. The string
  synthesizes into logic. Changing the date once moved the same
  seed from −1.48 to −1.65 ns. The December 8 and December 14
  releases both display `261202`. The framework still writes
  `build_id.v` before each compile. Nothing reads it.
- `./build.sh` is optional, for a build server: it copies the tree to a Linux
  machine over ssh, runs the same compile there in Docker (image
  `theypsilon/quartus-lite-c5:17.0.2.docker0`) and fetches the core and the
  reports of `tools/report_timing.tcl` into `build/`:
  `BUILD_HOST=myserver BUILD_DIR=some/dir ./build.sh`. It needs zsh, ssh and
  rsync here and Docker on the server, and exits with status 2 while timing
  is not met.
- Start a GitHub build from **Actions → CI Build → Run workflow**.
  Choose the branch and enter one fitter seed or a comma-separated list such
  as `7,13,50` in the `seed` field. Each seed gets its own build and artifacts.
  Leaving the field blank runs one build using the seed in the selected
  branch's `NGage.qsf`.
  A negative setup slack gives a warning. Look for **timing-met** in
  the artifact name and check `build-info.txt` and the timing reports.
  Negative hold, recovery or removal slack fails the job. GitHub
  uploads the RBF and available reports either way.
- A pull request that changes the design, the timing scripts or the
  workflow is built by itself with ten seeds (5, 6, 7, 9, 13, 20, 30, 40,
  50 and 80). This comparison excludes seed 146. Leave the seed blank
  in **Run workflow** to build master with the project default.
  `tools/ci_summary.py` lists the results and links to
  each seed's reports and RBF on the run's summary page. It also posts
  the table as a comment on pull requests from the same repository.
  A newer push stops the builds of the push before it.
- `./deploy.sh [host]` copies `output_files/NGage.rbf` to a MiSTer (default
  `root@mister`) and loads it.

### The measurement core

Uncommenting `VERILOG_MACRO "NGAGE_DEBUG=1"` in `NGage.qsf` adds the debug
overlay, its per-second counters and the trace triggers (about 1,700 ALMs).
The OSD then has **Debug overlay**, and `tools/mister_dbg.py` decodes a
screenshot of it. Every build without the macro is the plain core.

## With your own firmware

- `tools/mkimage.py phoenix RH2941.0C1 RH2941.021 -o build/coreboot` makes the
  flat flash images `cs0.bin` and `cs1.bin`: the core's `boot0.rom` and
  `boot1.rom` (the unpacker page makes the same two files), and the input of
  the firmware bench and the reference model. They are flash as the chips
  store it: CS0 `0xA000`-`0x2ACFFF` is scrambled and the core decodes it on
  reads. Nothing in the firmware is changed. `--plain` writes CS0 decoded
  for a disassembler.
- Use the reference pair for bring-up. `mkimage.py` requires `--force` to
  try language packs other than `RH2941.021`.
- `tools/mkphone.py DIR` makes the [startup files](#startup-files).
  `tools/mkpmm.py --list FILE` prints the records of a PMM image. Add
  `--original` for the original N-Gage's 16 KiB sectors.
- `make -C sim coreboot` boots the firmware on the whole core in Verilator.
  It runs for hours.
- `model/build.sh` builds the reference model: QEMU 11.1.2 with the `ngage-qd`
  machine in `model/hw` (QEMU's build requirements and arm-none-eabi-gcc).
  `model/run.sh` runs the same flash images as the core, with the phone's
  C: and PMM in the core's own files (`NGAGE_C`, `NGAGE_PMM`: a `boot0.vhd`
  and a `boot1.vhd`, so a phone's state can be taken from the MiSTer and
  back). By default the model creates both files in `model/.out/` on first
  use and reuses them. Its header lists the logs and what else it takes
  (a card, a key script, the clock).
- `tools/mkcard.py` makes card images, for the core (`.mmc`) and for the
  model: `tools/mkcard.py SonicN.aaruf sonicn` from an Aaru dump of a card,
  `tools/mkcard.py --folder game.zip game` from a game's folder or an
  archive of it (this needs mtools, and unar for archives). Its header has
  the rest. The [game card page](#the-game-card-page) makes the same cards
  in a browser, and cards with several games.

## Startup files

For either phone, [create C: and settings](https://ngage-mister.vercel.app/#drives)
and extract the two files into a new `games/NGage/` folder. The command
`python3 -I tools/mkphone.py build/new-phone` creates identical files
locally and refuses to overwrite either one. Neither the release nor the
website ships a prebuilt drive.

- `boot0.vhd` is 4 MiB of erased flash (all `FF`).
- `boot1.vhd` is 64 KiB of settings (PMM). The first catalogue holds the
  two network defaults and a request to format C: (group 212, record 3,
  value 105). The firmware lays out the other sectors for its own model
  and changes 105 to 100. Subsequent starts reuse C:.

**Keep both files writable and together.** Pairing fresh settings with
a used C: tells the phone to erase it. Create a separate pair before
switching between QD and original firmware.

### Original N-Gage 4.03

Use a build with the image slots described below. The December 8 release can
report a good card as corrupt. Supply your own 4.03 `boot0.rom` (8 MiB
CS0) and `boot1.rom` (16 MiB, CS1 followed by CS2). The web unpacker
extracts QD 4.10 only. For a standalone installation put the two 4.03
ROMs beside a new pair of drives and follow the regular first boot steps.

To keep the QD as the default and launch 4.03 separately, follow these steps.

1. Copy the [4.03 launcher](launchers/NGage%204.03.mgl?raw=true) to
   `_Console/` alongside the core.
2. Put your 4.03 ROMs in a new `games/NGage/403/` folder.
3. Extract a fresh pair into that folder. Rename `boot0.vhd` to `c.vhd`
   and `boot1.vhd` to `pmm.vhd` for this launcher.
4. Start **NGage 4.03** and complete setup. Use **Mount MMC card** to
   choose a game.

If 4.03 reports “App. closed Main” on startup with a large card, unmount
the card in the OSD and try a smaller card. The single-game,
two-game and six-game cards worked in the release tests. One boot with
a 48-game card failed. Keep the C: drive and settings files.

### Optional FixQD

Both models start with stock firmware and an empty C:. On QD 4.10,
[FixQD 0.666 by zg](../web/fixqd/) can reduce pauses from scanning a
card with many files. The [card maker](https://ngage-mister.vercel.app/cards#about-fixqd)
can add `System/Recogs/FixQD.mdl` when building a card from game files.
A single card dump keeps its original sectors. To load the recognizer,
mount the new card and reload the QD core. It changes
callbacks in memory until power off. Start with an unpatched card to
disable it. Its offsets are QD-specific. Leave it off for 4.03.

## On the MiSTer

The core takes its files from `/media/fat/games/NGage/` as the
[README](../README.md) describes. When the core starts, MiSTer sends
`boot0.rom` and `boot1.rom` (the two flash images) and mounts `boot0.vhd`
(C:) and `boot1.vhd` (PMM). The CPU starts once both ROMs are in and
their sizes agree. See the [upgrade instructions](../README.md#setup)
before using existing saves.

- File indexes: 3 is CS0 and 4 is CS1 (**Load boot0.rom** and **Load
  boot1.rom** on the OSD's Firmware page). Image slots are 0 for C:,
  1 for PMM and 4 for MMC. Main remembers the card path automatically
  with `SC4`, outside the automatic boot image slots 0–3. Mounting a card
  from an MGL also updates that path. Unmounting clears it.
  For older custom launchers, change PMM from S2 to S1 and MMC from
  S1 to S4. The F4 firmware upload is independent of S4.
- C: is the upper half of CS1 and PMM the top 64 KiB of CS0. A mounted file
  takes the place of that part of the image and gets the firmware's writes;
  without one the phone runs on what the image holds and nothing is kept.
  A flash image loaded later leaves a mounted C: and PMM as they are.
- With a mounted PMM and a valid MiSTer clock, the core sets both existing
  date records in the in-memory copy before the CPU starts. The QD has
  eight 8 KiB PMM sectors and the original N-Gage has four 16 KiB sectors.
  [The date logic](../rtl/mister/pmm_date.sv) follows each sector's own
  record chain. It leaves a new PMM alone until the firmware creates those
  records. The UEMK supplies MiSTer's time of day on both models.
- A launcher can name every file itself, with no boot files in the folder:

```xml
<mistergamedescription>
    <rbf>_Console/NGage</rbf>
    <file delay="2" type="s" index="0" path="my-c-drive.vhd"/>
    <file delay="1" type="s" index="1" path="my-pmm.vhd"/>
    <file delay="1" type="f" index="3" path="cs0.bin"/>
    <file delay="1" type="f" index="4" path="cs1.bin"/>
    <file delay="1" type="s" index="4" path="sonicn.mmc"/>
</mistergamedescription>
```

- Other firmware versions: the launchers in [docs/launchers](launchers) load
  a version's four files from a folder of its own (`games/NGage/410/`,
  `403/` and so on, as `boot0.rom`, `boot1.rom`, `c.vhd` and `pmm.vhd`). The
  original N-Gage's 4.03 is an 8 MiB `boot0.rom` and a 16 MiB `boot1.rom`
  (CS1 followed by CS2); the core picks the phone from the two sizes.
  [FIRMWARE-PROFILES.md](FIRMWARE-PROFILES.md) describes the initial
  bring-up. The [progress log](PROGRESS-LOG.md) covers later MiSTer runs.

## The firmware unpacker page

[web/](../web) is the page the README links to
(<https://ngage-mister.vercel.app/>). Run `npm ci` and `npm run build` in
`web/` to assemble both pages in `web/public/`. The browser creates the
drive images on demand and uses [fflate](https://www.npmjs.com/package/fflate)
to package them as `NGage-drives.zip`. This works without a firmware archive.
`web/unpack.js` takes `N-GageQD RH-29.zip` (the archive of the phone's data
packages, read in pieces: the package for 4.10 is picked out of it), that
package by itself (a Microsoft cabinet that holds an InstallShield cabinet),
or the two flash files. From the firmware file (held to its SHA-256) and a
language pack for 4.10 (record checksums checked) it makes `boot0.rom` and
`boot1.rom`, the two flash images, as `tools/mkimage.py phoenix` does. Made
with `RH2941.021`, they are held to the hashes of that tool's output.

- Of the eleven packages in the zip named for 4.10, two have both files:
  `RH-29_dp_emea_v_3_0_mcusw4_10-Oct19-151031.exe` (56 packs; the page takes
  `RH2941.021` from it) and `RH-29_dp_apac_v_3_0_MCUSW4_10.exe` (the same
  firmware file; the page takes `RH2941.067`). The other nine hold language
  packs alone or the 4.60 firmware file.
- `node web/test.mjs PACKAGE.exe ["N-GageQD RH-29.zip"] [other packages]
  [flash files]` checks it against the real files: the package and the zip
  must give the two files and the reference images, everything else must be
  refused.
- `vercel deploy --prod` in `web/` publishes it (project `ngage-mister`).
  Use the built site to test locally (see below).
- `web/vercel.json` sends a content security policy that allows no
  connections: the page cannot send a file anywhere.

## The game card page

[web/cards.html](../web/cards.html) (<https://ngage-mister.vercel.app/cards>)
makes `.mmc` card images from games as they are passed around; the README
links to it. `web/card.js` is the library, `web/cards.js` the page around
it.

- It takes a game's files as a folder or an archive (zip, RAR, 7z; one game
  or several in it), an Aaru dump (`.aaruf`, or the zip it came in), an
  `.mmc` or a raw card image. A folder or archive becomes a FAT card laid
  out as `tools/mkcard.py` lays it out (partition at sector 32, FAT12 at
  16 MB, FAT16 above), in the sizes 16, 32, 64, 128, 256 and 512 MB and
  1 GB, the smallest that leaves 128 KB free. A dump or an image by itself
  comes out as it was read, with its own registers.
- Several games go on one card the way the 48-game card of 2026-11-20 was
  made: games bring differing builds of the phone's libraries in
  `System/Libs`; the newest build is shared, and a game whose programs
  import another build gets that one as a copy beside the importing program
  (the loader looks there first). The files of a card's root are left out
  (one game's copy-protection files stop another from starting). Two games
  with the same `System/Apps` folder, or with differing files of the same
  name elsewhere, are refused.
- Archives (zip, RAR, 7z) are read by 7-Zip itself: the npm package
  [7z-wasm](https://www.npmjs.com/package/7z-wasm) (7-Zip 24.09 compiled to
  WebAssembly, LGPL with the unRAR restriction). An archive is unpacked
  in memory, so one larger than 512 MB is refused.
- The build packages FixQD with its source and license. The card maker
  fetches the archive only on request and verifies the module's SHA-256
  before adding it to the card. `npm test` checks both the drive generator
  and the game card maker.
- `node web/test-cards.mjs [GAME...]` (after `npm install` in `web/`) checks
  the library: cards made from files of its own are read back file by file,
  checked with `fsck.fat` and listed with mtools where those are installed,
  and what must be refused is refused; each GAME (an archive, a folder, a
  dump) is made into a card and read back the same way.
- The page's content security policy (`web/vercel.json`) allows it to run
  WebAssembly and to load from its own address, and nothing else.
- `python3 -m http.server -d web/public` serves both pages on localhost,
  after `npm install` and `npm run build` in `web/`.
