# Firmware and startup files

The core selects the phone model from the sizes of `boot0.rom` and
`boot1.rom`. Both files must finish loading before the CPU starts.

| Model | Firmware | `boot0.rom` | `boot1.rom` |
| --- | --- | --- | --- |
| N-Gage QD (RH-29) | 4.10 | 16 MiB CS0 | 8 MiB CS1 |
| N-Gage (NEM-4) | 4.03 | 8 MiB CS0 | 8 MiB CS1 followed by 8 MiB CS2 |

## N-Gage QD

Extract [blank-drives.zip](../releases/blank-drives.zip?raw=true)
to `games/NGage/` alongside the ROMs. The QD drive includes
[FixQD](../web/fixqd/) on C:.

The [firmware unpacker](https://ngage-mister.vercel.app/) extracts QD
4.10. Use any one of these inputs.

- `N-GageQD RH-29.zip` from the *Nokia DCT4 firmwares* collection on the
  Internet Archive. The full archive is 811,528,203 bytes.
- The smaller `RH-29_dp_emea_v_3_0_mcusw4_10-Oct19-151031.exe` or
  `RH-29_dp_apac_v_3_0_MCUSW4_10.exe` package. Drop it on the page
  without running it.
- `RH2941.0C1` and a matching 4.10 language pack, such as `RH2941.021`.

The SHA-256 of the full ZIP is
`8cbfc6e54b9e59b4c8cb72712297629359db443af78505d9f7188eda8f38732b`.

For other QD versions, including 4.15 and 4.60, supply flat images in
the QD layout above. The [command-line tool](../tools/mkimage.py) checks
the 4.10 reference pair by hash. It requires `--force` for a different
language pack.

## Original N-Gage

Use 4.03 flash images in the NEM-4 layout above. Extract
[extras/blank-4.0.3-drives.zip](../releases/extras/blank-4.0.3-drives.zip?raw=true)
to `games/NGage/` alongside the ROMs. The phone takes about two minutes
to format C: on first boot.

If 4.03 reports “App. closed Main” with a large card inserted, unmount
it and restart with a smaller card. Keep the drive and settings files.

## Using more than one firmware

Both ZIPs contain `boot0.vhd` and `boot1.vhd`. Extract the matching
pair into a separate folder for each firmware version.

The [launchers](launchers/) look in `games/NGage/403/`, `410/`, `415/`
or `417/`. In each folder, save the 4 MiB drive as `c.vhd` and the
64 KiB settings as `pmm.vhd`.

For example, [NGage 4.03.mgl](launchers/NGage%204.03.mgl) loads these files.

```text
games/NGage/403/
    boot0.rom
    boot1.rom
    c.vhd
    pmm.vhd
```

### File slots

The [Firmware menu](../NGage.sv) lets you load the four files manually.
Launchers mount the drives before uploading the ROMs. The MMC slot is
independent of the second ROM slot.

| Slot | File at startup | Contents |
| --- | --- | --- |
| S0 | `boot0.vhd` | C: drive at `0x02400000–0x027FFFFF` |
| S1 | `boot1.vhd` | Settings in the top 64 KiB of CS0 |
| F3 | `boot0.rom` | CS0 at `0x00000000` |
| F4 | `boot1.rom` | CS1 at `0x02000000` and, on NEM-4, CS2 at `0x04000000` |
| S4 | Last mounted card | MMC image, selected with **Mount MMC card** |

## How saves work

The two VHD files overlay the corresponding flash regions in SDRAM.
Resetting the phone or reloading the ROMs preserves pending changes.
Opening the MiSTer menu starts a save on both drives. Later changes wait
for the next opening or **Save C: and PMM now**. Reloading the core
discards any changes still in SDRAM.

[flash_save](../rtl/mister/flash_save.sv) tracks changes in 4 KiB pages.
It reads each dirty page from SDRAM and sends it to MiSTer in one request. A page changed during the transfer
is queued again. The two files update independently, so let both saves
finish before switching cores or cutting power. MMC writes use a separate
path and do not wait for the menu.

PMM group 212, record 3 tells Symbian whether to format C:. The QD
starts at `100` to keep its preformatted drive. The original N-Gage
starts at `105` to format the blank drive, then writes `100`. A value
of `105` erases even a valid filesystem. Always back up and restore
the two files together.

[The generator](../web/drives.py) also seeds group 50 records 0 and 1 so
`Startup.app` can read the network defaults before the modem software
(NOS) writes them. The firmware creates the remaining PMM sectors.

| Layout | QD | Original |
| --- | --- | --- |
| PMM base | `0x00FF0000` | `0x007F0000` |
| Sectors | 8 × 8 KiB | 4 × 16 KiB |
| Second catalogue offset | `0xC000` | `0x8000` |

## Boot diagnostics

The core runs Nokia's NOS from flash. It models the devices that NOS
expects during startup. These are useful checkpoints for a [firmware
trace](BUILDING.md#boot-the-firmware). Addresses below refer to QD 4.10
unless marked otherwise.

| Startup check | Expected response |
| --- | --- |
| Clock ready at `0x514A6DCC` | Writes of `0x40` and `0x20` to `0x0C120004` set bit 25 of `0x0C120020`. |
| Delay calibration at `0x514C2C7C` | `0x0C150112` counts down through zero and reloads from `0x0C150114`, initially `0x0080`. |
| PLL lock at `0x5167AF8A` | `0x0C148000` reads `0x2491` after the write of `0x2490`. |
| Battery checks | UEM ADC channels 6 and 12 read 485 and 512 respectively. Five zero voltage samples trigger shutdown. |
| FBUS and MBUS | `0x0C150504` reads `0x01D0` at idle. Bit 6 of `0x0C150002` selects GSM. Command strobes at `0x0C15021C` read clear. |
| Supervisor wait at `0x503287C0` | An enabled Timer 1 one-shot loaded with zero expires after one tick. Wrapping through 32 bits delays startup by about 124 seconds. |
| Modem startup | DSP device `0x7C` announces itself on the D2M ring. CTSI bit 10 signals the message. NOS reads four halfwords before Symbian starts `EFile.exe`. |

### QD self-tests

If the phone shows “Device start-up failed”, inspect the NOS test
registry at `0x800239E4` and MTC state at `0x8001044C`. A fatal
self-test can leave MTC in state 8.

| Test | Expected readback |
| --- | --- |
| UPP revision | `0x0C14B000[7:4]` reads 8. |
| Backup battery | UEM `0x1F` has bit 11 set and bit 5 clear. Bit 1 follows the power key. |
| Ear and TX loopbacks | With the UEM routes enabled, GENIO1 follows GENIO0 and GENIO3 follows GENIO2. |
| SIM loopbacks | With the SIM route enabled, GENIO17 reads high when GENIO16 and GENIO18 are both high. |
| MBUS loopback | `0x0C15021E[6]` follows bit 7. |

### Current sensor and Bluetooth

CBUS device 4 is the Zocus current sensor. Subtract `0x80` from the
addresses in the ngbench reports for [NEM-4 without a charger](https://github.com/ngagesdk/ngage-emu/blob/858d044efc43e4a4c8c14c0f85ca64aaf439293e/docs/HARDWARE.md#zocus-current-sensor-ngbench)
and [QD on its charger](https://github.com/ngagesdk/ngage-emu/blob/858d044efc43e4a4c8c14c0f85ca64aaf439293e/docs/HARDWARE.md#current-sensor-and-power-chip)
to get the register numbers below.

| Register | NEM-4 | QD | Core behavior |
| --- | --- | --- | --- |
| `0x00` | `0x0442` | `0x0461` | Fixed chip ID |
| `0x05` | `0x0004` | 0 | Writable |
| `0x0D` | `0x1300` | `0x1300` | Writable integration length |
| `0x0E` | `0x8B64` | 0 | Writable |
| `0x0F` | 1437 | 1359 | Fixed reference count |
| `0x15` | 795 | 797 | Fixed sample |
| `0x17` | `0x7F00` | `0x6E00` | Writable |

The phones were running during the sweeps. The reset values and write
behavior are modeling choices. NEM-4 samples ranged from 786 to 796.
QD references ranged from 1357 to 1361. The QD sample represents the
794–801 range between charging pulses. The core leaves QD registers
`0x05` and `0x0E` at zero on reset because there are no unplugged
readings for them. It does not simulate charging or changes in load.

The [Bluetooth startup tests](BLUETOOTH.md#startup-self-tests) use device 5
independently. With both Bluetooth replies present, NEM-4 4.03 reached
the home screen in ngage-emu even with zero reference and sample counts.

### SIM receive path

NOS starts reception by writing 1 to `0x0C150808`. The
[test SIM](../rtl/upp/upp_test_sim.v) returns `3B 00` on reset and
`9F 16` for SELECT DF-GSM. [SIMIF](../rtl/upp/upp_simif.v) signals
FIQ 26. A working boot reaches SIM server state 8. Without a reply
the phone can stop at “Insert SIM card”.

### NEM-4 hardware

- The external DSP startup uses [EUART1](../rtl/upp/upp_euart.v).
  `euart1.pdd` polls bit 2 of `0x0C150514` for transmit idle. UART and
  SIMIF share FIQ 26. Game audio uses the [internal DSP link](NOS_STANDIN.md#audio).
- CBUS device 5 shares CTSI status `0x0C150102` with the rocker.
  Bit 4 belongs to Bluetooth and lies outside the keypad mask `0x00EE`.
- General timers run at 26 MHz on NEM-4 and 104/3 MHz on QD. The NOS
  comparator runs at 64 Hz on both models.
- NEM-4 sends packed LCD commands under `0x09200000` and RGB444 pixel
  pairs under `0x8924xxxx`. Both profiles write the same RGB565 framebuffer.
- [NEM-4 keypad wiring](../rtl/upp/upp_nem4_keypad.v) puts the rocker
  and OK on GENIO. Menu connects D1 to E0 on NEM-4 and D4 to E0 on QD.
