# N-Gage Bluetooth controller

The QD firmware can enable Bluetooth and search for devices. The core
emulates a Bluetooth 1.1 controller without a radio. Searches finish
with an empty list and games cannot establish a link.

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

## Startup self-tests

NEM-4 4.03 and QD 4.10 use CBUS device 5 and CTSI bit 4 for the same
two Nokia commands. The [session test](../sim/harness/bt_session.txt)
checks each reply. Only these two payloads are recognized for `0xFC03`.

| Test | Command parameters | Vendor event parameters |
| --- | --- | --- |
| `01` | `00 01 00 00 07` | `00 00 01 00 00 00 07` |
| `12` | `00 12 00 00 00` | `00 00 12 00 00 00 00` |

The controller first sends Command Complete (`04 00 0E 04 01 03 FC 00`).
When the driver reads its last word, a fresh interrupt announces the
11-byte vendor event (`04 00 FF 07` followed by the parameters above).
The [LRB-2 firmware running in ngage-emu](https://github.com/ngagesdk/ngage-emu/blob/5c5c02877e587b4f194544c9a8d85f06501da6ac/docs/HARDWARE.md#bluetooth-module)
also passes tests `01` and `12` with a vendor event.
The result is simulated. The controller performs no radio diagnostics.

With the Verilated controller attached to ngage-emu's CBUS and interrupt
model, NEM-4 4.03 reached the home screen. In separate runs with the C
controller, Unknown Command, Command Complete alone and the vendor event
alone all left the display at the Nokia logo. In QEMU on QD 4.10, the
second request appeared after the first result and the byte at
`0x800239F1` in the NOS test registry changed from 1 to 0.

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

## HCI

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
| Nokia startup tests `0xFC03` | Command Complete followed by a vendor event for the two [startup probes](#startup-self-tests) |
| Other link control and link policy commands | Command Disallowed |
| Unrecognized commands | Unknown HCI Command |

Inquiry Complete must contain just the status byte (`04 00 01 01 00`).
An extra result count makes `hci.dll` at `0x5046BCE8` return error −6018.
The host resolver then clears its results. When Asphalt Urban GT asks
for the next result, the socket server raises `eSock panic` 19 at
`0x50427D62`. With the one-byte reply, the game keeps searching and
Back returns to the menu.
