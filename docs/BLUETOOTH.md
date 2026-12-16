# N-Gage QD Bluetooth controller

The QD emulates a Bluetooth 1.1 controller. It starts **Offline** with
no devices in range. For multiplayer, each phone can use a MiSTer or
the QEMU model. This feature is experimental and specific to the QD
(RH-29).

## Install on MiSTer

Use a core with the **QD Bluetooth** submenu and a working
[QD firmware pair](FIRMWARE-PROFILES.md). The
[native bridge](../tools/bt/ngage-bt.cpp) includes Google's RootCanal
controller. It uses stock MiSTer Main and the FPGA UART. No Bluetooth
dongle, Python package or companion computer is needed for play.

1. Copy the [built executable](#build-the-mister-executable) to
   `/media/fat/games/NGage/ngage-bt`.
2. From a Linux console or SSH session on the MiSTer, run this once.

   ```sh
   /media/fat/games/NGage/ngage-bt install
   ```

The command starts a watcher immediately. It appends a single guarded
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
   Keep **Manual on reset** at **Offline**. If a previous manual
   session is active, select Offline and reset once.
2. Choose **Host game...** on one board. If it shows several network
   interfaces, use Left or Right to choose the host's LAN or VPN address.
   Give the displayed address to the other player. Press Enter or A.
3. On the other board choose **Join game...**. Type the host's IPv4
   address or a DNS name that resolves to IPv4 and press Enter. You can
   also move around the on-screen keyboard with the D-pad, type with A,
   delete with B and join with Start. Escape or R cancels.
4. Successful setup resets the phone on that board. Start the same
   game on both phones. In *Asphalt Urban GT*, one player creates a
   Bluetooth multiplayer game and the other searches and joins.
   Accept the player in the game to start the race.

The bridge host runs all the virtual radios. Either player can host
the game itself. An unsuccessful connection leaves the address in the
editor. To end a session, exit the game and choose **QD Bluetooth →
Disconnect and reset**. Use the same command after a lost link before
trying again. Loading another core also ends the session.

## Manual operation

To run the executable from a terminal without installing the boot hook,
load the core first and start one of these commands on each MiSTer.
Replace the example address with the host's own private address.

```sh
/media/fat/games/NGage/ngage-bt host 192.168.1.42
/media/fat/games/NGage/ngage-bt join 192.168.1.42
```

Select **QD Bluetooth → Manual on reset → Serial bridge** and reset.
Keep the command open. Join also accepts a DNS name. Both commands
take an optional port after the address. With no address,
`ngage-bt host` listens only on `127.0.0.1`, useful for an SSH forward
from QEMU. Add `-v` before the role for packet logs. Select **Offline**,
reset and use Ctrl-C to stop. The automatic mode writes its diagnostics
to `/tmp/ngage-bt.log`.

## Bridge on a computer

Run one [bridge](../tools/bt_bridge.py) per group on a computer with
Python 3.10 or newer and [uv](https://docs.astral.sh/uv/). From the
repository root, keep this command running during the game.

```sh
uv run tools/bt_bridge.py
```

The script uses the native library in the
[RootCanal 1.13.0 wheel](https://pypi.org/project/rootcanal/1.13.0/#files).
Run it on a supported computer such as an Apple Silicon Mac or an x86-64
Linux host. A MiSTer can use the native `join` command above to reach
a forwarded port, or use SSH and `socat` as described below.

The bridge listens on `127.0.0.1:6405`. All players on that port are
within virtual radio range. The protocol has no login or encryption.
Keep it private and only connect trusted players. Players on another
network can use an existing SSH account on the bridge host and run this
on their computer, leaving it open during play.

```sh
ssh -NT -o ExitOnForwardFailure=yes -L 127.0.0.1:6405:127.0.0.1:6405 user@bridge-host
```

With that tunnel, both of the following setups use a local port. If
6405 is occupied, choose another local port and set `NGAGE_BT_PORT`
accordingly. The bridge itself accepts `--port`.

### MiSTer with the SSH helper

1. Load a [QD firmware pair](FIRMWARE-PROFILES.md) with a core that has
   **QD Bluetooth** in its menu. Leave the MiSTer UART free.
2. On the computer running the bridge or SSH tunnel, run
   `tools/bt_mister.sh root@mister`. The [helper](../tools/bt_mister.sh)
   forwards the MiSTer's loopback port 16405 to the computer and starts
   `socat` on the MiSTer. Keep it running.
3. Choose **QD Bluetooth → Manual on reset → Serial bridge**, then **Reset**.
   The setting takes effect on reset so the controller cannot change
   during a transfer.
4. Start the same game on both devices. For *Asphalt Urban GT*, start
   a Bluetooth multiplayer game on one, then search and join on the
   other. Accept the player and start the race.

To return to standalone play, choose **Offline**, reset and stop the
helper with Ctrl-C. After a lost connection or a framing error, restart
the helper and reset the QD. Reloading the core can stop the UART
process, so start the helper after loading the core.

### QEMU

Build the [software model](BUILDING.md) with `model/build.sh`.
Use a raw card image with matching `.cid` and `.csd` sidecars. For
example, on macOS with the QD flash images in the
[default locations](../model/args.sh), run this in a separate terminal.

```sh
NGAGE_OUT=build/phone-a NGAGE_MMC=/path/to/card.img NGAGE_BT_PORT=6405 model/run.sh -w
```

Give the second phone its own `NGAGE_OUT`, such as `build/phone-b`, for
independent C: and PMM files. If using explicit `NGAGE_C`, `NGAGE_PMM`
or `NGAGE_MMC_SAVE` paths, keep those separate too. The model uses
wall-clock pacing (`shift=4,sleep=on,align=on`) by default when connected.
Omit `NGAGE_BT_PORT` for the original offline behavior. The model runs
the ARM firmware with C implementations of the peripherals. It does
not run the FPGA RTL.

## How it works

Symbian still handles device discovery, SDP, L2CAP and RFCOMM. The
bridge creates one [RootCanal controller](https://github.com/google/rootcanal/blob/v1.13.0/model/controller/ffi.h)
per connection and passes Classic radio packets between controllers.
Each phone gets a distinct address starting at `00:60:57:00:00:01`.
It survives a controller reset and can change on reconnect. There is
no physical radio, persistent pairing database or SCO audio transport.
The native bridge reserves the first address for its own UART and
accepts up to seven additional TCP connections. Games may allow fewer
players. A joining MiSTer relays its UART to the host, just as QEMU
does with its virtual serial device.

### Can a real QD join?

The virtual controllers cannot reach a physical phone. A possible
future extension would give one emulated QD exclusive use of a
Bluetooth Classic USB adapter through an
[HCI transport](https://google.github.io/bumble/hardware/index.html).
In the *Asphalt* trace, the joining phone sent its address over RFCOMM,
then the host connected back to it for the race. A physical controller
would need to report its own radio address to Symbian and support both
directions of connection setup. This path is untested.

### Automatic setup

The [OSD actions](https://mister-devel.github.io/MkDocs_MiSTer/developer/conf_str/)
are momentary. Each sets a bit in the core, which asserts DTR (DSR on
Linux). The watcher checks `/tmp/RBFNAME` and the modem pins reported
in `/proc/tty/driver/serial` every 250 ms. The worker opens the UART
for the [setup screen](../rtl/mister/bt_setup.sv) before CBUS takes over.

The FPGA repeats `F8` or `F9` until it receives the first screen. Each row
starts with a byte from `80` through `8F` followed by 256 bytes of bitmap
data. Each of its eight lines has a 32-byte stride. Linux sends `F1`
to display the screen, `F2` to start the session, `F3` to cancel or
`F4` to keep the editor alive. While editing, the FPGA sends keyboard
make codes and gamepad button presses. The [editor](../tools/bt/screen.h)
renders only during setup. In-game packets retain the same framing as
the desktop bridge. Disconnect releases DTR and resets the phone offline.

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
  The native bridge configures it directly and restores the previous
  settings on exit. The SSH helper sets `cread` explicitly because
  `socat`'s `rawer` option disabled reception on the tested MiSTer.
  Use `-v` on the bridge to
  see resets and HCI packets.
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
Only copy the executable to the MiSTer.

## Verification

On a physical MiSTer running QD 4.10, Host and Join each started a
worker from the OSD. The firmware read the first controller address
as host and the second as guest with a loopback peer. Cancel and a
missing binary left the phone running. Disconnect closed the socket
and reset the phone offline. A separate test on the board resolved
a name using an isolated DNS server and canceled a stalled lookup.

The following earlier tests used QD 4.10 and *Asphalt Urban GT* in
Miami with the bridge started manually.

* Two QEMU instances on separate machines discovered each other and
  raced over SSH. In a second run, a proxy added 20 ms per direction
  to one player's link. Both screens still showed changes of lead and
  a shared pause. RootCanal rejected two late ACL packets from the
  guest after the host had disconnected in each run.
* A physical MiSTer joined a QEMU host over the UART and SSH. The
  Shelby and Hummer traded places, the MiSTer paused and resumed the
  game, and the host reached lap two. The bridge log showed 16,342
  ACL packets from the host and 11,650 from the MiSTer on the race
  connection, relayed in order. The MiSTer left through the game
  menu. The host briefly reported “Connection Lost” and both returned
  to the menus.
* The same MiSTer then hosted both the game and the native bridge.
  QEMU joined through an SSH forward to the MiSTer's loopback port.
  The cars traded places, the MiSTer paused and resumed the race,
  and both players returned to the menu after the host quit. All
  17,787 race ACL packets from MiSTer and 12,030 from QEMU matched
  in order across the bridge and QEMU logs. The bridge used about
  4 MiB of resident memory with both controllers active.

These were local network tests. A complete race, two MiSTers and
play over the public internet remain unverified.

```sh
uv run tools/test_bt_bridge.py
make -C sim bt bt-serial bt-setup
make -C sim bt-serial BT_LOG="$PWD/build/phone-a/bt.log"
```

The first command uses two TCP clients and real RootCanal instances.
To run the same tests against the ARM executable, copy
[`test_bt_bridge.py`](../tools/test_bt_bridge.py) beside it on MiSTer
Linux and run `NGAGE_BT_BIN=./ngage-bt python3 test_bt_bridge.py`.
The test starts a host and a guest with pseudo-terminals, checks
the UART settings and sends traffic both ways over loopback. It also
exercises the OSD protocol, editing and a join by hostname. It
doesn't need the core loaded or the Python RootCanal package.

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
