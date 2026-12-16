# Local multiplayer with a physical N-Gage QD

[`ngage-bt-radio`](../tools/bt/ngage-bt-radio.c) is an experimental Linux
daemon for playing over Bluetooth Classic with a nearby phone. One MiSTer
or QEMU instance gets one physical radio. For games between emulated
phones, use the [virtual bridge](BLUETOOTH.md) instead.

## MiSTer

The current core has no manual serial mode. The earlier MiSTer hardware
test below used a prototype that provided it. The separate daemon is
still available for QEMU experiments and is not part of a normal
[network installation](BLUETOOTH.md#install-on-mister).

Use wired controls. The selected adapter is unavailable to MiSTer while
the daemon owns it. Disconnect other devices from the adapter before the
test. To check the adapter without claiming it, run the following on
MiSTer after copying the experimental executable.

```sh
/media/fat/games/NGage/ngage-bt-radio --probe hci0
```

## QEMU test

The daemon also accepts one QD on a loopback TCP port. For example,
from the computer running QEMU, forward that port over SSH and start
the daemon on MiSTer.

```sh
ssh -T -o ExitOnForwardFailure=yes -L 127.0.0.1:16406:127.0.0.1:16406 root@mister \
    '/media/fat/games/NGage/ngage-bt-radio --qemu 16406 -v hci0'
```

Wait for the listening message. In another terminal, start the
[model](BUILDING.md#qemu-reference-model) with its own writable drives.
Add `NGAGE_MMC` for a game card with its CID and CSD sidecars.

```sh
NGAGE_OUT=build/radio-phone NGAGE_BT_PORT=16406 model/run.sh -w
```

The radio is reserved when QEMU connects and released when it disconnects.
Keep this port private. The connected firmware controls the adapter.

## Implementation

The [Linux HCI user channel](https://github.com/bluez/bluez/wiki/HCI)
gives the QD's Symbian stack control of the selected adapter. The daemon
only operates on its HCI interface. A whole USB reset could also affect
Wi-Fi on a combination adapter.

The daemon translates [CBUS framing](BLUETOOTH.md#compatibility-and-framing)
to HCI commands, events and ACL data. It sets the phone class after reset,
limits the modern controller's capabilities to the QD 1.1 profile and
splits large incoming ACL packets into fragments of at most 339 bytes.
It preserves the actual Bluetooth address. In the virtual *Asphalt*
trace the guest sent its address over RFCOMM and the host connected
back to it to race. Vendor commands such as Nokia's `FC03` are rejected
locally. SCO audio, Internet forwarding and multiple emulated phones
on one physical adapter are outside this mode.

## Build and test

The [build script](../tools/bt/build-radio.sh) needs Zig and the BlueZ
headers (Debian or Ubuntu `libbluetooth-dev`). If extracted elsewhere,
set `BLUEZ_INCLUDE` to the directory containing `bluetooth/hci.h`.
The default build produces a static ARMv7 executable for MiSTer.
Set `CC=arm-linux-gnueabihf-gcc` to use a cross GCC instead.

```sh
tools/bt/build-radio.sh
# Output: build/bt/radio/ngage-bt-radio
```

On Linux, the test build uses a simulated HCI controller and a
pseudo-terminal. Only this build includes the test substitutes.

```sh
CC=gcc tools/bt/build-radio.sh --test
python3 tools/test_bt_radio.py -v
```

To run on MiSTer, cross-build with `tools/bt/build-radio.sh --test`,
copy the test binary and the Python test to a temporary directory and
run `NGAGE_RADIO_TEST=./ngage-bt-radio-test python3 test_bt_radio.py -v`.

## Verification

QD 4.10 in QEMU completed both startup resets and read the address of a
simulated adapter through the ARM test daemon running on MiSTer. Replaying
the MiSTer side of the earlier virtual *Asphalt* run matched 17,842
outgoing and 29,895 incoming packets byte for byte.

In a separate hardware test, a MiSTer running QD 4.10 hosted a Single
Race in *Asphalt Urban GT* with a Realtek RTL8821CU adapter. A physical
N-Gage QD joined the race and both players could play.
