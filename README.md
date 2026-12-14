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
2. Click **Create C: and settings**. Extract `boot0.vhd` and `boot1.vhd`
   from `NGage-drives.zip` into the same folder.
3. Start the core. The first boot takes about two minutes.
   Press Enter (X on a gamepad) at the time and date prompts.

## Game cards

Drop a game folder, archive (ZIP, RAR or 7z) or Aaru dump into the
[card maker](https://ngage-mister.vercel.app/cards). Save the `.mmc`
image in `games/NGage/`. Several games can share a card up to 1 GB.
If a game asks for its own card, make a separate image.

Choose **Mount MMC card**. If the game doesn't start, press F5 to open
the phone's menu. Exit the game before changing cards. MiSTer remembers
the last card you mounted.

On the QD, background scans of large cards can interrupt play. To stop
the scans, select [Add FixQD](https://ngage-mister.vercel.app/cards#about-fixqd)
when making a card, then mount it and reload the core.
[FixQD by zg](web/fixqd/) is optional and works only on the QD.

## Saves

**Back up both VHD files together.** A fresh settings file (`boot1.vhd`)
erases the C: drive (`boot0.vhd`) on the next boot.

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
| Nokia logo for over five minutes on first boot | Check that `boot0.vhd` (4 MiB) and `boot1.vhd` (64 KiB) are both writable. |
| Slow boot after a power cut | Let the phone finish repairing C:. |
| Clock on a black screen | Press any key to dismiss the screen saver. |
| Sonic N shows a muted speaker | Press 0 (Y) a few times to raise the volume. |

Bluetooth multiplayer is unavailable. The QD can search for devices,
but the core has no radio.

[Known issues](docs/TODO.md) ·
[RetroTINK 4K profile](docs/RETROTINK4K.md) ·
[Building and testing](docs/BUILDING.md)

## Credits and license

The [CPU](rtl/cpu/) includes code from Revanth Kamaraj's ZAP processor
([NOTICE](rtl/cpu/NOTICE), [GPL-3.0-or-later](rtl/cpu/LICENSE)).
The rest of the project's own code is [GPL-2.0-or-later](LICENSE).
The combined core is distributed under GPLv3.

AI tools assisted with firmware analysis, flash descrambling and Verilog development.
