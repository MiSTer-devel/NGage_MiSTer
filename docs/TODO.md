# To do

The core should play games at least as fast as a real N-Gage QD.
Use the [freshly reset QD](PROGRESS-LOG.md#phone-comparison) for
performance comparisons. Check actual gameplay alongside the benchmarks.
The core can give up any extra speed to help timing.

Difficulty: **low** a parameter or a small block; **medium** new RTL or
stand-in code with some reverse engineering; **high** a large design;
**blocked** needs something we do not have.

With pull request 10 the core runs the original NOS, not the stand-in. The
entries below that name the stand-in describe the core before that: each
needs looking at again under the original NOS before it is worked on.

## In progress

- [x] **Small-page TLB with two ways** and **caches of 16 KB and 16 KB**:
  released as NGage_20261116.rbf (2D Image 38.0 fps against the phone's
  37.33, 3D score 522 against 485, nothing under the phone).
- [x] **The data line fill's cost** and the phone's own 8 KB D-cache:
  released on 2026-11-16 (the second NGage_20261116.rbf). A request that
  waits through a fill is taken two clocks after the line is written
  instead of eight; with 16 KB I and 8 KB D FillRate is 1.73 Mtexels/s
  (the phone's; it was 1.66) and nothing is under the phone. What is left
  in a fill: 2 clocks to the bus, 8 to the first word, 6 for three more
  (a 16-bit SDRAM, two clocks a word), 2 to install; after a dirty line's
  write-back the SDRAM's first word takes 23.
- [x] **The timing work's exact changes**: released on 2026-11-16 (the
  third NGage_20261116.rbf, seed 50, -1.362 / -1.414 ns; the release
  before: -1.597 / -1.553). The fitter's placement effort at 4, the
  D-cache's relookup multiplexers gone, TLB valid bits as generation
  numbers, the register file's held masks decoded, the D-cache's victim
  line and store merge behind their registers, the memory system's reset
  as a register, two more register sets in the peripheral bus's two-clock
  set. The core is the release before's clock for clock (the same clock
  counts in flashcopy and dfill, the same SPMark04 figures).
- [x] **A read-ahead line for SDRAM line fills**: released as
  NGage_20261119.rbf (seed 5, -1.478 / -1.412 ns), since 2026-11-20
  NGage_20261120.rbf (the same sources, seed 31337 of sixteen, -1.148 /
  -1.321 ns). A line fill reads the
  row's next 16 bytes too and the memory bus keeps them for the next fill
  (`rtl/upp/upp_bus.sv`, `rtl/mem/sdram.sv`). On the board 3D Game 8.88 ->
  8.98 fps and PolyCount 28.41 -> 29.67, nothing slower. In `make -C sim
  dfill`, clocks a load: seq 19.3 -> 17.8, use 20.3 -> 16.8, copy 34.2 ->
  21.3, rmw 32.1 -> 25.5; row and two (another row every load) unchanged.
  With it: the board's reset button during an SDRAM read no longer leaves
  the core unable to read the SDRAM.
- [x] Seed 133 on `69654ae9` meets [104 MHz timing](BUILDING.md#the-core)
  at all four corners. The worst setup margin is 0.008 ns.
- [ ] Investigate “App. closed Main” on the original N-Gage 4.03 with
  a 48-game card inserted at startup. Smaller cards worked. Check this
  separately from the fixed MMC long response ordering problem.
- [ ] **Held back from the release, to come back with a sweep of their
  own** (2c7623a, ecd84e1): the flash store's registers (lookup, DDR3
  read channel, cached-copy update). They cost a clock on flash misses
  and word reads, and FillRate, on the edge of a whole second, read 1.67
  instead of 1.73 with them: they need the fill rate off that edge first.
  (The return stack's write a clock later came back on 2026-12-02, below;
  upp_haudio is gone since pull request 10.)
- [x] **The timing pass of 2026-12-02** (the log of that day), merged and
  released as NGage_20261202.rbf: eight exact changes, each taking its
  own register group out of the failing paths (the fetch queue, the
  predictor's return stack, the dirty RAM's write side, what starts at
  the MMU enable and at the MDI control word, the predictor's training
  fields) or shortening it (the caches' valid flags, by sixteen sets
  now). No clock changes: the CPU suite's 2,380 result files are those
  of the sources before, and SPMark04 on the board reads what the
  release before read. On GitHub's builds, twenty seeds each on the same
  day, the worst slack is -1.94 ns on average against -2.51, with half
  the failing endpoints; the released seed has -1.38. On the Mac's
  Quartus the worst slack does not move.
- [ ] Before a release, check timing on the selected RBF and run
  all nine SPMark04 tests from a fresh C: on the same build.

## Performance on hardware

- [ ] Recheck application and game performance after CPU, memory or
  clock changes. Compare the same RBF with the QD using SPMark04 and
  QDProbe. Check QDBench and gameplay on MiSTer with both caches at
  32 KiB. A faster average can hide individual slower workloads.
- [x] **The phone's own figures** (2026-11-30): QDProbe ran on a real QD
  and on the released core. Table in docs/CPU.md (Differences from a real
  ARM925T), all of it in the log entry of that day; the entries below
  carry its numbers, in clocks.
- [ ] Flash and SDRAM bus timing: the memory controller's registers are
  storage and flash reads come at the core's own speed. Measured: a D
  line from flash 46 on the phone, 10.8 here; from SDRAM 20.4 to 20.9
  (28.5 after a row change) against 13.6 to 17.5 (22.9); a store to
  SDRAM 6.1 a word against 3.1; a dirty line's write-back 32 against 8.5
  to 13.6; system calls whose code is not in the cache 804 and 1,286
  against 358 and 841 (medium).
- [ ] The write buffer holds 16 to 17 words on the phone, 4 to 6 here
  (low to medium).
- [ ] Flash program and erase times (assumed values) and the MMC clock
  (26 MHz against 8.66 MHz, `MMC_DIV`): Contacts, Calendar and Disk Access
  run 1.3 to 5.8 times the phone (low).
- [ ] CPU cycle timing: no branch predictor on the phone (a taken branch
  3, bl and return 6, here 1 and 2), MUL of 3 to 6 and long multiplies of
  4 to 7 (here 2) (high; the plan is in docs/CPU.md).
- [ ] The instruction side walks a page twice after a TLB miss (found
  2026-11-15; low to medium).
- [ ] Section, large-page and tiny-page TLBs are still one way; whether to
  model the phone's 64-entry fully associative TLBs outright (open
  question, see the log). Measured: the phone misses from 65 pages on
  either side, about 30 clocks a miss (the data side 45 in one of two
  runs); the core does not miss up to 384 data pages and 120 code pages.
- [ ] The phone completes the fill of a line it fetched behind a taken
  branch, and its I-cache replaces at random (three lines in a set miss
  two times in three, here every time). Neither is modelled (medium).

## Speed fidelity (the core is slower than the phone here)

Found by QDProbe on 2026-11-30. The aim is never below the phone.

- [ ] A mispredicted branch costs 7 clocks, the phone's taken branch 3: a
  branch taken every other time makes its loop 11.5 clocks against 7.5.
- [ ] A jump by a register (add pc, pc, register) costs 10 clocks against
  3. It is predicted in one layout only (stubs 4,112 bytes apart, at most
  32 of them); why is not traced.
- [ ] A load followed by an add costs 3.75 clocks when the add uses the
  value and 3.5 when it does not; the phone 3 and 2. The 1.5 clocks of
  the second case are not explained.
- [ ] Small system calls in a loop: User::TickCount 74.0 against 57.7,
  Mem::Copy of 64 bytes 195.0 against 116.5. Probably the three above
  together; not traced.
- [ ] A jump to a code line that is not in the cache and does not follow
  the last one filled: a sled stub costs 32.9 against 20.6.
- [ ] 17 and 24 loads 1 KB apart cost 31.7 and 56.9 clocks a load, where
  16 and 32 cost 25.1 (the phone: 31.3 for all). Not explained; first
  step is the CPU simulation.

## Things a player can run into

- [ ] The UEMK's clock interrupts: rtc.dll sets the clock in nine steps
  that wait for UEMK interrupts 15 and 12 (register 21 bits 0 and 3, masks
  in register 22; cbus.dll reads them when CTSI status bit 15 at
  `0x0C150100` is set) and writes minutes and hours to registers 2 and 3,
  with bit 7 of 3 set for one purpose and clear for the other (the time's
  load and the alarm; which is which is open). The core makes none of it,
  so a time set in the phone is never stored as set; the date comes from
  MiSTer's clock at each start instead (`rtl/mister/pmm_date.sv`), and a
  time set in the phone lasts until the next start (medium).
- [x] Game audio with the original NOS: PCM goes through MDI to the DSP
  peer (`rtl/upp/upp_dsp_pcm.v`, `upp_pcm.v`). Listened to on a MiSTer on
  2026-12-01 with the release NGage_20261128.rbf: it works.
- [ ] The original N-Gage's firmware 4.03 in this core: not run through on
  a MiSTer (docs/FIRMWARE-PROFILES.md, "Remaining validation").
- [ ] A boot of the whole core against the reference model, now that both
  run the unmodified firmware: `make -C sim coreboot` with `--devlog` and
  `make -C sim/cpu boot-model`, compared by `sim/cpu/boot/cmp_flow.py`. Not
  run yet with these images (medium; the core's run takes hours).
  `boot-model` itself has not been run since its change of 2026-11-28: the
  build server no longer has the glib and pixman development files that
  `sim/cpu/model/build_linux.sh` takes as its DEPS_ROOT.
- [ ] The model's first start depends on the two group 50 records in
  the initial PMM. Without them Startup.app asks NOS for one before
  NOS has written them and waits for ever, where the core has them written
  in time (`tools/mkpmm.py` has the story). Which of the model's timings
  makes the order differ is not known (low).
- [ ] Left from the stand-in, to go at the core's next change: the RTC
  date register at `0x0C1F0100` (`rtl/upp/upp_periph.sv`, `upp_cbus.sv`,
  `model/hw/ngage_cbus.c`), the comments in `rtl/upp` and `NGage.sv` that
  speak of the stand-in or its audio device, and `NGage.sdc`'s two-clock
  set, which still names `upp_haudio`'s rate accumulator (it matches
  nothing now; `upp_pcm`'s `facc` is written from the MDI side; the
  paths from `upp_mdi|control` are gone since 2026-12-02, when the
  running flag became a register, and those from the bus's error
  and the grants into the audio blocks meet timing in all but one fit of
  twenty or forty). And in the CPU's bench: `sim/cpu/tb/ngage.h` and
  `main.cpp`'s `--machine ngage`, the October copy of the model's devices,
  which no target uses any more (low; the CPU suite has to be rerun after
  it).
- [ ] What the phone's DSP does with a sound buffer longer than a half
  (docs/UPP_WD2.md, "The DSP's PCM playback"): the core plays it past the
  half's end, into what the other half holds by then (low).
- [ ] Requests of Symbian's side that NOS answers on the phone through a
  network: dialling a number, network search, GPRS, SMS. With the test SIM
  and no radio NOS answers them itself; what each shows on the phone has
  not been gone through (low to medium each).
- [ ] The System Agent's current-call variable (`0x100052CB`), which the
  Phone app publishes once its call engine is up: not in our notes. Left
  unknown, games take it for a call in progress (Snakes pauses its music
  at start; github.com/plasticbugs/n-gage, docs/hardware.md section 8).
  Check what our boot leaves there (low).
- [ ] Sound in Java games, tones and a second audio stream: never checked
  (low to test, medium to fix).
- [ ] Vibration to gamepad rumble: Call of Duty, Shadowkey and Worms World
  Party carry the vibration library (medium). The path, half traced on
  2026-11-16: the games' `VIBRACTRL.DLL` (N-Gage SDK 2.5; it reads the
  profile's `VibrAlert` setting) loads the ROM's `vbrdrv.dll`
  (`0x510EE1C0` in 4.10), which calls DSClient.dll: start and stop
  (its export slot at `0x50FF6DFC`, with 0 and 1) and an intensity of 0
  to 40 (two fifths of the caller's 0 to 100, `0x510EE3D4`). From DosSrv on it is a modem
  message, not a UEMK access of ours: on the first N-Gage's firmware it is
  resource `0x1C`, message `0x0C` with `[10]` on/off and `0x0E` with
  `[10]` the level 0-100, each answered with the message number + 1
  (github.com/nortido/NGage-MiSTer, `hps/guest/nos_isi.c`). Open: see the
  request our firmware sends (a game with vibration on, the stand-in's
  log), answer it and give the level to the gamepad.
- [ ] Bluetooth play between two cores: a link at HCI level, not a radio
  (high).

## Accuracy with little to show for it

- [ ] Check the stand-in's replies against the decoded NOS code; a real
  IMEI (medium).
- [ ] The rest of the UEMK: power-off, lights, charger, RTC alarm, its
  interrupt line (low to medium).
- [ ] The display: the panel's reset line (GENIO4, which lcd.ldd pulses)
  and its tearing-effect line (GENIO28, which nothing in the Symbian ROM
  reads) are not connected; the bus timing and the panel's refresh rate
  are assumed; power-on delays are missing (low).
- [ ] TLB lockdown, write-buffer depth (4 entries against 17 words), a
  cache switched off loses its contents (medium).
- [ ] Interrupt sources that never fire (LCDBuffer, FlashCopyRdy,
  infrared, the GPIOs), the OS-timer status (low to medium).
- [ ] Clock switching and sleep on the 32 kHz clock (medium).
- [ ] MMC card extras (stream read, erase, lock); flash lock state and
  sector map (low).
- [ ] Serial ports, infrared, microphone (medium).
- [ ] JTAG, EmbeddedICE, big-endian mode (medium, never exercised).

## Blocked

- [ ] The DSP and the real audio path: type and code unknown. NOS runs
  against a peer that answers at the message level
  (`rtl/upp/upp_mdi_peer.v`).
- [ ] The radio chain. The SIM is a test card with made-up identities
  (`rtl/upp/upp_test_sim.v`).
- [ ] The ASIC's boot ROM: never dumped.
- [ ] The LCD controller's identity: needs a module taken apart.

## Standing

- [ ] The development board's wrong bits on file reads (2026-11-14/15):
  one bit of its own memory, physical `0x1908D7F4` bit 30, takes no
  writes (found 2026-11-16, memtester agrees); not the core. Linux is
  kept off that page since 2026-11-16 (a reservation in the boot loader's
  `u-boot.txt`). The read probes around board sessions are dropped.
