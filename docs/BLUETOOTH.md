# N-Gage QD Bluetooth controller

The QD emulates a Bluetooth 1.1 controller. It starts offline with
no devices in range. For multiplayer, each phone can use a MiSTer or
the QEMU model. This feature is experimental and specific to the QD
(RH-29).

## Install on MiSTer

Use the [MidiLink core from #10](https://github.com/MiSTer-devel/NGage_MiSTer/pull/10)
with a QD firmware pair and the two companion branches below. This core
advertises `UART230400` in its [configuration string](../NGage.sv) so
Main can show the UART menu.

* [MiSTer Main](https://github.com/jakesjews/Main_MiSTer/tree/ngage-midilink)
  adds **NGage BT** to the UART menu when the bridge is installed.
* [MidiLink](https://github.com/jakesjews/MidiLink_MiSTer/blob/ngage-midilink/uartmode)
  adds mode 7 to the system `uartmode` script. The stock Linux image
  needs this update for the experiment. The `midilink` executable is unchanged.

For a test setup, use the [Main build instructions](https://github.com/jakesjews/Main_MiSTer/tree/ngage-midilink)
and copy `bin/MiSTer` to `/media/fat/MiSTer_NGage`. Use the following
section in `MiSTer.ini` to keep the regular Main for other cores.

```ini
[NGage]
main=MiSTer_NGage
```

The [bridge](#build-the-mister-executable) is a separate ARM executable.
Copy it to `/media/fat/ngage-bt`. For a temporary test, stage the
companion `uartmode` script as `/tmp/uartmode-ngage` and run these
commands on MiSTer from the main menu.

```sh
chmod +x /tmp/uartmode-ngage
mount -o bind /tmp/uartmode-ngage /sbin/uartmode
```

If you used the earlier installer, remove its line containing
`ngage-bt start` from `/media/fat/linux/user-startup.sh` and reboot
**before** the temporary mount. This version needs no boot hook.

Load N-Gage, open **System → UART mode → Connection**, select **NGage BT**
and choose **Save**. The baud rate is fixed at **230400**. Main restores
the connection when the core loads.
For offline play, choose **None** and save. Return to the MiSTer menu
before running `umount /sbin/uartmode` to end the temporary test.
Rebooting also clears the mount.

## Host and join

The connection carries raw controller packets. There is no login or
encryption. Use a trusted private network or a private tunnel between
the players. **Keep TCP port 6405 off the public internet.**

1. Load N-Gage on each MiSTer. Open **QD Bluetooth** in the OSD.
2. Choose **Host**. Use Left or Right to select the LAN or VPN address
   under **Your address**. Press Enter or A to listen on TCP port 6405.
   Escape or B cancels. If you see **No network**, connect to the
   network and reopen Host.
3. On the other board choose **Join**. Type the host's IPv4
   address or a DNS name that resolves to IPv4 and press Enter. You can
   also move around the on-screen keyboard with the D-pad, type with A,
   delete with B and join with Start. Escape or R cancels.
4. Successful setup resets the phone on that board. Start the same
   game on both phones. In *Asphalt Urban GT*, one player creates a
   Bluetooth multiplayer game and the other searches and joins.
   Accept the player in the game to start the race. If you decline
   and the next invitation never appears, reopen the game lobby.

The bridge host runs all the virtual radios. Either player can host
the game itself. An unsuccessful connection leaves the address in the
editor. **Host** and **Join** stay disabled while a session is active,
including while a host waits for a guest. To end a session or retry
after a lost link, exit the game and choose **Disconnect and reset**.
Loading another core also ends the session. For diagnostics, see
`/tmp/ngage-bt.log`.

## Join from QEMU

To test with one board, choose **Host** on the MiSTer first. The
[QEMU model](BUILDING.md#qemu-reference-model) can join it as another
phone. Replace the example IP with the address selected on MiSTer.
Use a raw card image with matching `.cid` and `.csd` files.

```sh
NGAGE_OUT=build/phone-a NGAGE_MMC=/path/to/card.img \
    NGAGE_BT_HOST=192.168.1.42 NGAGE_BT_PORT=6405 model/run.sh -w
```

Give each instance its own `NGAGE_OUT` and writable drives. Setting
`NGAGE_BT_PORT` enables wall-clock pacing by default. Leave it unset
for offline use. QEMU runs the ARM firmware with software models
of the peripherals.

## How it works

Symbian still handles device discovery, SDP, L2CAP and RFCOMM. The
bridge runs a [BlueZ Classic controller](https://github.com/bluez/bluez/blob/7ee714ce58a25b5c350294d80d34b7428ac50706/emulator/btdev.c)
for each phone on the host.
Each phone gets a distinct address starting at `00:60:57:00:00:01`.
It survives a controller reset and can change on reconnect. There is
no physical radio, persistent pairing database or SCO audio transport.
The MiSTer host reserves the first address for its own UART and
accepts up to seven additional TCP connections. Games may allow fewer
players. A joining MiSTer relays its UART to the host, just as QEMU
does with its virtual serial device.

The separate [physical radio experiment](BLUETOOTH-RADIO.md) is
independent of the normal multiplayer setup.

### Automatic setup

While mode 7 is selected, `uartmode` runs the bridge in the foreground
of its restart loop. The bridge holds the UART and waits for the
[setup screen](../rtl/mister/bt_setup.sv) request. It opens a network
socket only after confirmation. Each session gets a fresh process.
Changing the UART mode or leaving the core stops the service.

The [OSD actions](https://mister-devel.github.io/MkDocs_MiSTer/developer/conf_str/)
are momentary. Each sets a bit in the core, which asserts DTR (DSR on
Linux) for setup and the ensuing game.

The FPGA repeats `F8` or `F9` until it receives the first screen. Each row
starts with a byte from `80` through `8F` followed by 256 bytes of bitmap
data. Each of its eight lines has a 32-byte stride. Linux sends `F1`
to display the screen, `F2` to start the session, `F3` to cancel or
`F4` to keep the editor alive. While editing, the FPGA sends keyboard
make codes and gamepad button presses. The [editor](../tools/bt/screen.h)
renders only during setup. Disconnect releases DTR and resets the
phone offline.

### Compatibility and framing

The QD driver expects HCI 1.1, so the bridge reports the offline
controller's version, features and buffer sizes. It initializes the
class of device to `0x400204` (telephony, phone, cellular). The QD
4.10 boot trace never writes it. With an empty class, *Asphalt* got
an inquiry result and a remote name but left its list empty. Setting
the class made the same peer selectable. See the
[GameComms discovery filter](https://github.com/ngagesdk/PhantomLink/blob/372c7f975d1fb913766e61ae603b18edfcee5fda/docs/REVERSE_ENGINEERING.md#24-discoverer-and-resolver-2x).

The [QEMU chardev](../model/hw/ngage_bt.c) and the
[FPGA UART](../rtl/board/bt_serial.sv) use the same framing.

* A two-byte big-endian length precedes each complete CBUS packet,
  up to 520 bytes. The count includes the type and zero pad. Commands
  begin with `01 00`, ACL with `02 00` and events with `04 00`.
  The final low byte of an odd CBUS word is padding and stays off the wire.
* Zero length requests a controller reset. The bridge echoes zero after
  initialization. Both clients discard stale replies up to that marker
  and wait at least 10 ms before reporting completion.
* On MiSTer, `/dev/ttyS1` runs at 230400 baud, 8N1 with RTS/CTS.
  The bridge configures it directly and restores the previous
  settings on exit. Use `-v` on the bridge to see resets and HCI packets.
  The FPGA waits to acknowledge a write until the UART has taken the
  final byte. It holds one complete reply for the phone and queues
  incoming bytes while the phone reads it. A framing error, overflow
  or invalid length stops reception until a phone reset.
* *Asphalt* sends its invitation and HCI Disconnect back to back.
  BlueZ closes both ends immediately, which can cut off the other
  phone's reply. After an ACL packet the bridge gives that phone one
  maximum UART frame time (522 bytes, about 23 ms) to reply before
  processing Disconnect. Other players continue normally.

## Build the MiSTer executable

On Linux, put Main's ARM GCC 10.2.1 toolchain on `PATH`. Run
`tools/bt/build.sh` from the repository root. It verifies a pinned
BlueZ source archive and builds `build/bt/native/ngage-bt`. The
controller code lives entirely in that executable. The bridge uses
the C and C++ runtime libraries already on MiSTer.

## Verification

On MiSTer, check that **NGage BT** appears with the executable installed.
Save the mode and reload the core. Check that one `ngage-bt` process
holds `/dev/ttyS1`, including after cancelling setup. Return to the
MiSTer menu and verify that the port is free. With the executable
removed, a saved **NGage BT** connection stays selected but the core
remains offline. Choose **None** to clear it. **NGage BT** should then
disappear from the connection list until you reinstall the bridge.

For a test on one MiSTer, copy [test_bt_bridge.py](../tools/test_bt_bridge.py)
and the ARM executable `ngage-bt` into a temporary directory. Run
`python3 test_bt_bridge.py` there as root. It uses two pseudo-terminals
and a temporary Linux network namespace to exercise both OSD actions,
address selection, hostname entry, discovery, data transfer and
disconnect. It leaves the FPGA UART and LAN interfaces alone.
Set `NGAGE_BT_TRACE` to a verbose two-player Asphalt capture to also
replay the race and check the 17,787 and 12,030 payloads in order.

To check the RTL, run the following from the repository root. The
last command uses a packet log from the QEMU client.

```sh
make -C sim bt bt-serial bt-setup
make -C sim bt-serial BT_LOG="$PWD/build/phone-a/bt.log"
```

The setup bench checks the screen, input, cancellation, reset and a
missing bridge. The serial bench checks CBUS handshakes, both UART
directions, flow control, reset during a transfer and framing errors. The optional
log replay checks the bytes of each packet in order without the gaps
between packets. It does not measure latency or emulate game execution.

## Controller reference

`make -C sim bt` compares each access in [the RTL](../rtl/board/bt_module.sv)
with the [C model](../model/hw/ngage_bt_chip.h). The addresses below
refer to RH-29 4.60. In 4.10, subtract `0x340` from `btldd.ldd` addresses
and `0xEA0` from `hci.dll` addresses. The `cbus.dll` table stays at `0x5037E544`.

## CBUS device 5

`btldd.ldd` uses the 16-bit registers at indices 37–42 in the CBUS table.

| Register | Index | Function | Driver address |
| --- | ---: | --- | --- |
| `0x00` | 37 | Packet data, high byte first | `0x503F16D4` read, `0x503F1D08` write |
| `0x01` | 38 | Incoming packet length in bytes | `0x503F168C` |
| `0x06` | 39 | Read status. Write 0 then 1 to reset or 0 then 2 to wake. | `0x503F0B14`, `0x503F19E0` |
| `0x08` | 40 | Write handshake (`LPRF_MCU_Reg0`) | `0x503F1BE4` |
| `0x09` | 41 | Reset reason. The driver returns −36 if bit 3 is clear. | `0x503F0EB0` |
| `0x0A` | 42 | Write `0x8000` to request the buffer size | `0x503F18CC` |

Each event sets CTSI bit 4 at `0x0C150102`. The interrupt handler
clears it by writing `0x10` before queuing the status read. The model
uses a pulse per event and clears status bits 4–8 on read. The driver's
saved copy of the bits at `0x503F117C` suggests this behavior.

| Status bit | Driver interpretation | Driver address |
| --- | --- | --- |
| 1, 5 | Sleep handshake | `0x503F0D70`, `0x503F0D54` |
| 2, 3 | Both clear when asleep | `0x503F11A4`, `0x503F1258` |
| 4 | Packet ready | `0x503F12DC` |
| 6 | Reply in `0x08` | `0x503F1348` |
| 7 | Reset complete | `0x503F0E98` |
| 8 | Wake complete | `0x503F0C84` |

## Reset and transfer

The driver waits up to 1.5 seconds for reset, checks the reason and
requests the buffer size. The model assumes a 10 ms reset and a
520-byte buffer, the largest packet the driver accepts. It stays awake.

For a write of `n` bytes, the driver uses this sequence.

1. Request space by writing `0x8000 | n` to `0x08`. Wait for status bit 6
   and a reply of `n`. The driver can skip this check when the advertised
   buffer holds at least 520 bytes.
2. Write the packet to `0x00`, two bytes per word.
3. Write `0xC000 | n` to `0x08`. Wait for bit 6 and a reply of `0x4000 | n`.

Each handshake times out after one second with error −33. On status
bit 4 the driver reads the length from `0x01` and copies the packet
from `0x00` into a 4 KiB ring.

## Offline HCI

Commands start with `01 00` and events with `04 00`. The model accepts
one command at a time. It discards ACL and SCO data.

| Command | Model response |
| --- | --- |
| Read Local Version / Features | HCI and LMP 1.1, manufacturer 1, revisions 0, features `FF FF 0F 00 00 00 00 00` |
| Read Buffer Size | Eight 339-byte ACL buffers and eight 64-byte SCO buffers |
| Read BD_ADDR | `00:60:57:00:00:00` |
| Change / Read Local Name | Store or return up to 248 bytes |
| Reset | Restore defaults and cancel any inquiry |
| Inquiry | Command Status, followed by Inquiry Complete after the requested duration in 1.28 s units |
| Inquiry Cancel | Cancel the search, or return Command Disallowed if idle |
| Other link control and link policy commands | Command Disallowed |
| Unrecognized commands | Unknown HCI Command |

Inquiry Complete must contain just the status byte (`04 00 01 01 00`).
An extra result count makes `hci.dll` at `0x5046BCE8` return error −6018.
The host resolver then clears its results. When Asphalt Urban GT asks
for the next result, the socket server raises `eSock panic` 19 at
`0x50427D62`. With the one-byte reply, the game keeps searching and
Back returns to the menu.
