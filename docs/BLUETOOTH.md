# N-Gage QD Bluetooth controller

The QD emulates a Bluetooth 1.1 controller. It starts offline with
no devices in range. For multiplayer, each phone can use a MiSTer or
the QEMU model. This feature is experimental and specific to the QD
(RH-29).

## Install on MiSTer

Use a matching core and `ngage-bt` executable with a working
[QD firmware pair](FIRMWARE-PROFILES.md). The
[native bridge](../tools/bt/ngage-bt.cpp) includes Google's RootCanal
controller. It uses stock MiSTer Main and the FPGA UART. No Bluetooth
dongle, Python package or companion computer is needed for play.

On each MiSTer, copy these two files to the SD card.

| File | Destination |
| --- | --- |
| [Built bridge](#build-the-mister-executable) | `/media/fat/games/NGage/ngage-bt` |
| [Install script](../Scripts/NGage-Bluetooth-Install.sh) | `/media/fat/Scripts/NGage-Bluetooth-Install.sh` |

Open **Scripts → NGage-Bluetooth-Install** once. Choose **Finish** when
you see **N-Gage Bluetooth enabled**. No reboot is needed.

The installer starts a watcher immediately. It appends a single guarded
line to `/media/fat/linux/user-startup.sh`, creating the file if needed.
Running it again keeps the same entry. On subsequent boots the hook
checks for the executable before starting anything. The watcher waits
for the N-Gage core and a Host or Join request. Only then does it
launch a worker from the same binary. Leave `/dev/ttyS1` free. The
watcher leaves the UART closed and has no listening socket.

To disable automatic startup, remove or rename `ngage-bt`. For a full
uninstall, also remove the line ending in `# NGage Bluetooth` from
`user-startup.sh`. The core still works offline. If the setup screen
gets no reply for four seconds it reports a missing bridge and leaves
the phone running.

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
   Accept the player in the game to start the race.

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
bridge creates one [RootCanal controller](https://github.com/google/rootcanal/blob/v1.13.0/model/controller/ffi.h)
per connection and passes Classic radio packets between controllers.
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

The [OSD actions](https://mister-devel.github.io/MkDocs_MiSTer/developer/conf_str/)
are momentary. Each sets a bit in the core, which asserts DTR (DSR on
Linux). The watcher checks `/tmp/RBFNAME` and the modem pins reported
in `/proc/tty/driver/serial` every 250 ms. The worker opens the UART
for the [setup screen](../rtl/mister/bt_setup.sv) before CBUS takes over.

The FPGA repeats `F8` or `F9` until it receives the first screen. Each row
starts with a byte from `80` through `8F` followed by 256 bytes of bitmap
data. Each of its eight lines has a 32-byte stride. The FPGA stores
the 22 visible bytes per line and skips the padding. Linux sends `F1`
to display the screen, `F2` to start the session, `F3` to cancel or
`F4` to keep the editor alive. While editing, the FPGA sends keyboard
make codes and gamepad button presses. The [editor](../tools/bt/screen.h)
renders only during setup. Disconnect releases DTR and resets the
phone offline.

The [controller](../rtl/board/bt_module.sv) shares one UART between
setup and CBUS. The phone reset after `F2` clears the UART before packet
traffic starts. A controller reset during play keeps the UART running
so the current packet can finish before the reset echo.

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

## Build the MiSTer executable

This step is for developers. The test build used Ubuntu 26.04 x86-64,
GCC 15 for `arm-linux-gnueabihf`, Git, Python 3, pkg-config, the host
`protobuf-compiler` and a stable Rust toolchain with Cargo. Use the
**armhf** development packages for `libprotobuf-dev`, `libssl-dev`,
`libjitterentropy3-dev`, `libzstd-dev` and `zlib1g-dev`. The host
`protoc` and target protobuf library must match. For an extracted set
of packages, set `DEPS` to their `usr` directory. By default the script
looks in `/usr`.

```sh
rustup target add armv7-unknown-linux-gnueabihf
tools/bt/build.sh
```

The [build script](../tools/bt/build.sh) fetches
[RootCanal 1.13.0](https://github.com/google/rootcanal/tree/v1.13.0)
and its submodules, generates the packet definitions and links the
controller, UART and TCP code into `build/bt/native/ngage-bt`. Override
`CXX` for a versioned cross-compiler or `JOBS` for parallelism.
Install it with the [Scripts installer](#install-on-mister).

## Verification

A MiSTer running the bridge hosted an earlier *Asphalt Urban GT* test
with a QEMU guest. Both players could drive and share a pause. All
17,787 outgoing and 12,030 incoming race packets matched in order.
The bridge used about 4 MiB of resident memory with both controllers
active. This test predates the current menu.

For a test on one MiSTer, copy [test_bt_bridge.py](../tools/test_bt_bridge.py)
and the ARM executable `ngage-bt` into a temporary directory. Run
`python3 test_bt_bridge.py` there as root. It uses two pseudo-terminals
and a temporary Linux network namespace to exercise both OSD actions,
address selection, hostname entry, discovery, data transfer and
disconnect. It leaves the FPGA UART and LAN interfaces alone.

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
