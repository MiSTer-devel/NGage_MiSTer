# Nokia N-Gage for MiSTer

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

## Setup

You'll need a 32 MB or larger SDRAM module.

For QD 4.10, open the [firmware unpacker](https://ngage-mister.vercel.app/)
and drop in `N-GageQD RH-29.zip` from the Internet Archive's
*Nokia DCT4 firmwares* collection.
For the original N-Gage or other versions, see the [firmware guide](docs/FIRMWARE-PROFILES.md).

Save both ROMs in `games/NGage/`. Select
[Create C: and settings](https://ngage-mister.vercel.app/#drives)
and extract the ZIP to the same folder. Name the 64 KiB settings file
`boot1.vhd` and leave both VHD files writable.

| File | Size for QD 4.10 | Contents |
| --- | ---: | --- |
| `boot0.rom` | 16 MiB | First flash chip |
| `boot1.rom` | 8 MiB | Second flash chip |
| `boot0.vhd` | 4 MiB | C: drive, including saves |
| `boot1.vhd` | 64 KiB | Phone settings (PMM) |

On first boot, allow about two minutes for the phone to format C:.
Press Enter at the time and date prompts.

**Back up both VHD files together.** Pairing a fresh settings file
with an existing C: drive erases the drive.
If you're about to power off after saving a game, choose **Save C: and
PMM now** and wait for confirmation.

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
| Black screen or invalid firmware | Check both ROM names and sizes. Use a matching pair. |
| Nokia logo for over five minutes on first boot | Check the VHD sizes and write permissions. |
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
