# [Nokia N-Gage](https://en.wikipedia.org/wiki/N-Gage) for MiSTer

The core runs N-Gage games and Symbian OS 6.1 applications using
Nokia's original firmware.

## Features

- Original N-Gage (NEM-4) or N-Gage QD (RH-29), detected automatically
  from the firmware
- [ARM925T processor](docs/CPU.md) at 104 MHz, 16 MiB of RAM and
  24 MiB of NOR flash
- 176 × 208 color display, upright or rotated 90° in either direction
- 16-bit mono sound at 8 or 16 kHz
- The phone's full keypad, soft keys and rocker on a [keyboard or gamepad](#controls)
- Built-in test SIM
- MMC images made from a single Aaru dump keep the card's ID and
  write protection
- Writable [game cards](#game-cards) for one or more games
- Automatic saves for the C: drive and phone settings
- Date and time set from MiSTer's clock at boot
- [Launchers](docs/FIRMWARE-PROFILES.md#using-more-than-one-firmware)
  with separate saves for each firmware version

## Requirements

- MiSTer with at least 32 MB of SDRAM
- Keyboard or gamepad
- `N-GageQD RH-29.zip` (QD 4.10) from the Internet Archive's
  *Nokia DCT4 firmwares* collection ([other firmware](docs/FIRMWARE-PROFILES.md))

## Setup

1. Drop the firmware ZIP into the [firmware unpacker](https://ngage-mister.vercel.app/).
   Save `boot0.rom` and `boot1.rom` in `games/NGage/`.
2. Download the [QD drives](https://ngage-mister.vercel.app/NGage-QD-drives.zip)
   and extract `boot0.vhd` and `boot1.vhd` into the same folder.
3. Start the core. Press Enter (X on a gamepad) at the time and date prompts.

## Game cards

Drop a game folder, archive (ZIP, RAR or 7z) or Aaru dump into the
[card maker](https://ngage-mister.vercel.app/cards). Save the `.mmc`
image in `games/NGage/`. Several games can share a card up to 1 GB.
If a game asks for its own card, make a separate image.

Choose **Mount MMC card**. If the game doesn't start, press F5 to open
the phone's menu. Exit the game before changing cards. MiSTer remembers
the last card you mounted.

The QD loads [FixQD by zg](web/fixqd/) from C: at startup. It stops
background scans that can interrupt play on large cards.

## Saves

**Back up and restore both VHD files together.** The original N-Gage's
fresh settings file tells the phone to format C: on first boot, even if
it already contains saves.

If you just saved a game, choose **Save C: and PMM now** and wait for
confirmation before powering off.

## Controls

| Phone key | Keyboard | Gamepad |
| --- | --- | --- |
| Rocker | Arrow keys | D-pad |
| 5, 7 | Z, X | A, B |
| OK | Enter or Space | X |
| Left and right soft keys | F1, F2 | L, R |
| Menu | F5 or Home | Start |
| Call | F3 | Select |
| End | F4 | |
| 0 | 0 | Y |
| 1–9 | Number row or keypad | |
| `*` | Keypad `*` or keypad `-` | |
| `#` | Keypad `/` or `=` | |
| Clear | Backspace or Delete | |
| Edit | Left Shift | |
| Power | F8 | |

## Troubleshooting

| Symptom | What to do |
| --- | --- |
| Black screen or invalid firmware | Check the [ROM names and sizes](docs/FIRMWARE-PROFILES.md). Use a matching pair. |
| Nokia logo for over five minutes on first boot | Check that [`boot0.vhd` (4 MiB) and `boot1.vhd` (64 KiB)](docs/FIRMWARE-PROFILES.md#file-slots) are writable. |
| Slow boot after a power cut | Let the phone finish repairing C:. |
| Clock on a black screen | Press any key to dismiss the screen saver. |
| Sonic N shows a muted speaker | Press 0 (Y) a few times to raise the volume. |

Bluetooth multiplayer is unavailable. The QD can search for devices,
but the core has no radio.

[Known issues](docs/TODO.md) ·
[RetroTINK 4K profile](docs/RETROTINK4K.md) ·
[Building and testing](docs/BUILDING.md)

## Credits

- [**alanswx**](https://github.com/MiSTer-devel/EXL100_MiSTer/commits?author=alanswx)
  for assistance with core development.
- **Revanth Kamaraj** for [ZAP](https://github.com/krevanth/ZAP), the source
  of the [CPU's caches, MMU, register file and writeback stage](rtl/cpu/NOTICE).
- **Alexey Melnikov (Sorgelig)** for the [MiSTer framework](sys/) and the
  [SDRAM controller](rtl/mem/sdram.sv) based on **Mike Field**'s design.
- **zg** for [FixQD](web/fixqd/), which stops the QD's background card scans.
- **plasticbugs** for [tracing Glimmerati's freeze](https://github.com/plasticbugs/n-gage/releases/tag/v1.4.0)
  to the [way the CPU saves the stack pointer](sim/cpu/tests/stm_base.S).
- **nortido** for showing how the original N-Gage handles
  [vibration commands](https://github.com/nortido/NGage-MiSTer/blob/main/hps/guest/nos_isi.c).
- **TheJesusFish** for the Atari Lynx profile and **cajunpanda** for
  [rtink](https://github.com/cajunpanda/retrotink-skill). We used both
  to make the [RetroTINK 4K profile](docs/RETROTINK4K.md).

### Firmware and game cards

- **g3gg0** for [TriX](https://github.com/g3gg0/TriX) and **Florin9doi**
  for [romdump](https://github.com/Florin9doi/romdump), the references
  for our [Nokia flash reader](tools/fls2bin.py).
- **mroussev** for the QD 4.60 ROM dump we used to check the flash images.
- The [**EKA2L1 team**](https://github.com/EKA2L1/EKA2L1) for the Symbian 6
  system call names in the [trace analyzer](model/tools/excstat.py).
- **Natalia Portillo** and the [**Aaru team**](https://github.com/aaru-dps/Aaru)
  for the card image format that preserves the original card ID.
- **Igor Pavlov** for 7-Zip, **Alexander Roshal** for the original unRAR
  code and **Alexandru Ciuca** for the browser port,
  [7z-wasm](https://github.com/use-strict/7z-wasm).

### MiSTer framework

| Contributors | Work |
| --- | --- |
| Till Harbaum and Sorgelig | [HPS I/O](sys/hps_io.sv), [SD card interface](sys/sd_card.sv) and [scan doubler](sys/scandoubler.v) |
| Grabulosaure and TEMLIB | [Video cropping](sys/video_freak.sv) and the [Avalon scaler](sys/ascal.vhd) |
| Ludvig Strigeus and Sorgelig | [HQ2x](sys/hq2x.sv) |
| Mike Simone | [Luma and chroma output](sys/yc_out.sv) |
| Ultra-Embedded | [S/PDIF transmitter](sys/spdif.v) |
| Kitrinx and Sorgelig | [MT32-pi interface](sys/mt32pi.sv) |
| bellwood420 | [SDRAM reset handling](sys/f2sdram_safe_terminator.sv) |
| Jeff Wiencrot and Sorgelig | [Build timestamp](sys/build_id.tcl) |

### Development and testing

- **Julian Smolka** for the [ARM and Thumb tests](https://github.com/jsmolka/gba-tests)
  in the [CPU test suite](sim/cpu/ext/gba-tests/NOTICE).
- **Zachary Snow** for [sv2v](https://github.com/zachjs/sv2v), which converts
  the CPU to Verilog for Quartus, and **Tom Hawkins** for its original parser.
- **Fabrice Bellard** and the **QEMU team** for the emulator that runs the
  [phone model](docs/BUILDING.md#qemu-reference-model).
- **Wilson Snyder** and the **Verilator team** for the simulator we use
  to [test the RTL](docs/BUILDING.md#tests).
- **Nguyen Anh Quynh** and **Dang Hoang Vu** for [Unicorn](https://github.com/unicorn-engine/unicorn),
  used to check the [CPU benchmarks](sim/cpu/payload-bench/).

AI tools assisted with firmware analysis, flash descrambling and Verilog development.

## License

The [CPU](rtl/cpu/) includes code from Revanth Kamaraj's ZAP processor
([NOTICE](rtl/cpu/NOTICE), [GPL-3.0-or-later](rtl/cpu/LICENSE)).
The rest of the project's own code is [GPL-2.0-or-later](LICENSE).
The combined core is distributed under GPLv3.
