# UPP_WD2 register reference

Addresses refer to the N-Gage QD (RH-29) running 4.60 unless a row
specifies 4.10 or NEM-4. Bootstrap addresses are offsets in decoded
CS0. Addresses starting with `0x50` are virtual ROM addresses.
In 4.10 the bootstrap and kernel stay at the same addresses, but
`hci.dll` moves down by `0xEA0` and `nosdriver.ldd` by `0x51D0`.
Use [romhdr.py](../tools/romhdr.py) to locate each module in a dump.

Symbian maps physical `0x0C000000` to virtual `0x58000000`.
The kernel helpers take the offset from this base.

| Access | Read | Write | Masked update |
| --- | --- | --- | --- |
| 32 bits | `0x5031E6B0` | `0x5031E6BC` | `0x5031E6C8` |
| 16 bits | `0x5031E6FC` | `0x5031E708` | `0x5031E714` |

The confidence column distinguishes behavior clear from firmware (A),
inferences from driver usage (B) and assumptions in the model (C).
For unknown registers the [QEMU model](../model/hw/ngage_upp.c)
stores the last write and logs the first access in `model/.out/regs.log`.
[upp_periph](../rtl/upp/upp_periph.sv) decodes the peripheral bus in RTL.

## Memory map

| Physical base | Size | Function | Evidence | Confidence |
| --- | --- | --- | --- | --- |
| `0x00000000` | 16 MiB QD, 8 MiB NEM-4 | CS0 NOR | Reset vector and flash ID | A |
| `0x02000000` | 8 MiB | CS1 NOR | ID probe `0xA40` | A |
| `0x04000000` | 8 MiB on NEM-4 | CS2 NOR. Reads zero on the QD. | Probe `0x0C0047B8` | A |
| `0x08000000` | 4 KiB | Memory controller | Bootstrap `0xB24` | A |
| `0x0A000000` | 16 MiB | SDRAM | Memory test `0x264` and boot stack | A |
| `0x0C000000` | 4 KiB | ASIC ROM. The model returns Thumb `BX LR`. | QD fetch at `0x580003DE` | A for access, C for contents |
| `0x0C001000` | 1020 KiB | On-chip RAM, including communication RAM at `0x0C004000` | Flash code at `0x0C004748`, uploads at `0x0C030000` and `0x0C06FF00` | A for these regions, C elsewhere |
| `0x0C100000` | 1000 bytes | MDI rings at offset `0x01100000` in MiSTer SDRAM | QD NOS reads and writes | A |
| `0x0C1003E8` | Through `0x0C1FFFFF` | Peripheral registers | Bootstrap page table | A |
| `0x0D000000` | 16 MiB | Second I/O window, including STI at `0x0DE00000` | Kernel `0x5031E4A8` | B |

## Clock and system page (0x0C120000)

| Address | Register | Model | Evidence | Confidence |
| --- | --- | --- | --- | --- |
| `0x0C120004` | Clock source | Stores the selection | Bootstrap `0x376C` writes `0x0C`, kernel restart writes `0x200` | B |
| `0x0C120020` | Clock status | Bits 26–28 read high. Bit 25 reads high when the selector holds `0x20` or `0x40`. | Boot polls at `0x3770` and `0x382C`. QD 4.10 NOS polls bit 25 at `0x514A6DCC`. | A for bits, C for immediate lock |
| `0x0C120044` | OS timer enable | Bits 2:0 gate FIQ from `+0x50` | Kernel `0x5031C7A8` writes 2 | B |
| `0x0C120050` | OS timer status | Write 1 to clear. No source drives this input. | FIQ dispatcher `0x5031C99C` tests bit 1 for a tick | B |
| `0x0C120064`, `0x0C120068` | Possible DMA routing | Stores four-bit fields | Kernel `0x5031EDF8` | C |
| `0x0C120074` | Unknown | Storage | Kernel `0x5031C724` writes 3 | C |

## Interrupt controller (0x0C120100)

[ngage_intc.c](../model/hw/ngage_intc.c) and [upp_intc.sv](../rtl/upp/upp_intc.sv)
implement three 32-source banks for IRQ and FIQ. Bank `k` starts at
`0x0C120100 + 0x40 × k` for IRQ or `0x0C1201C0 + 0x40 × k` for FIQ.
Bit `b` selects source `32 × k + b`.

| Offset | Register | Behavior | Kernel address | Confidence |
| --- | --- | --- | --- | --- |
| `+0x08` | Enable | Set bits written as 1 | `0x5031E874`, `0x5031E998` | B |
| `+0x0C` | Disable | Clear bits written as 1 | `0x5031E8CC`, `0x5031E9F0` | B |
| `+0x10` | Raw pending | Read before masking | `0x5031E7B0`, `0x5031E930` | B |
| `+0x14` | Active source | Lowest enabled pending bit plus one, or zero if idle | `0x5031C87C`, `0x5031C99C` | A for numbering, C for priority |

The kernel's name table starts at `0x5031D674`. The RTL routes
the UEM alarm to source 1 with Timer 1. Source 26 is FIQ-only and
carries SIMIF and NEM-4 EUART1 events. Sources 14–20 and 27 onward
have no inputs in the core.

| Source | Kernel name |
| --- | --- |
| 0–5 | Timer0–5 |
| 6–13 | DmaChannel0–7 |
| 14, 15 | FlashCopyRdy, LCDBuffer |
| 16–20 | Ir4M TxData, TxIdle, RxData, RxIdle, RxBusy |
| 21, 22 | MMCDataIdle, MMCDataRdy |
| 23, 24 | MMCCmdIdle, MMCCmdRdy |
| 25, 26 | CTSI_IRQ, CTSI_FIQ |
| 27, 28 | APIIOAbort, APIMissAlign |
| `29 + 2n`, `30 + 2n` | GPIO low and high for pins 0–21 |

## Timers (0x0C120A00)

[Timers 0–5](../rtl/upp/upp_timers.sv) start at `0x0C120A00 + 0x20 × n`.
On the QD, the kernel converts microseconds using `34666 / 1000`
(`0x5031CB74`) and loads `0x843E2` for a 64 Hz system tick
(`0x5031C6F0`). That implies a 104/3 MHz clock. NEM-4 uses 26 MHz
and a reload of 406,250. Timer 0 supplies the system tick, Timer 1
handles high-resolution deadlines and Timer 4 runs as a one-shot.

Timer 5 in mode 1 counts the shared 32.768 kHz sleep clock on both
models. A counter write preserves the phase of that clock.
[Five paired NEM-4 measurements](https://github.com/ngagesdk/ngage-emu/blob/858d044efc43e4a4c8c14c0f85ca64aaf439293e/docs/HARDWARE.md#L406)
support 512 Timer 5 counts per Timer 0 period. The [QD clock test](https://github.com/ngagesdk/ngage-emu/blob/858d044efc43e4a4c8c14c0f85ca64aaf439293e/device/ngbench/tests/clock.txt#L8-L12)
uses Timer 5 as the reference. The [measured QD timer rates](https://github.com/ngagesdk/ngage-emu/blob/858d044efc43e4a4c8c14c0f85ca64aaf439293e/docs/HARDWARE.md#other-clocks-ngbench)
agreed with ngage-emu within 0.02% across clock settings. The core
keeps the stock dividers for timers 0–4 and other Timer 5 modes.
These measurements do not establish Timer 5 expiry behavior.

| Offset | Register | Behavior | Evidence | Confidence |
| --- | --- | --- | --- | --- |
| `+0x04` | Control | Bit 1 runs with automatic reload. Bit 0 alone selects one-shot mode. Zero stops the count. | Boot `0x31AC`, Timer 1 `0x5031CA78`, kernel `0x5031EA58` | B for bit 1, C for bit 0 |
| `+0x08` | Acknowledge | Any write clears underflow. Reads return the last write. | Timer 0 writes zero at `0x5031C5C0`. Timer 1 writes one at `0x5031CACC`. Boot polls at `0x3208`. | B |
| `+0x10` | Counter | Read the current count or write to reload. Loading zero on armed Timer 1 triggers it on the next tick. | Kernel `0x5031E6B4`, QD 4.10 supervisor `0x503287C0` | B for counter, C for zero load |
| `+0x18` | Reload | Load on underflow | Boot `0x31B4`, kernel `0x5031EAC4` | B |

## DMA controller (0x0C120300)

[DMA](../rtl/upp/upp_dma.sv) has eight channels at `0x0C120300 + 0x40 × n`.
The kernel allocates channels 0–6 at `0x5031B17C`. On completion,
interrupt `6 + n` calls `0x50326B08` to stop the channel.

| Offset | Register | Behavior | Kernel address | Confidence |
| --- | --- | --- | --- | --- |
| `+0x04` | Enable | Write 1 before setup, 0 to stop and acknowledge | `0x5031B2E8`, `0x5031B4F0` | B |
| `+0x08` | Start / busy | 1 starts a memory copy, 2 selects peripheral pacing, 0 stops and acknowledges. Reads zero when idle. | `0x5031B43C`, `0x5031B5D8`, `0x5031B2D4` | B |
| `+0x0C`, `+0x10` | Possible status | Read zero | `0x5031B2F4` | C |
| `+0x14`, `+0x20` | Source, destination | Physical addresses. `0x1xxxxxxx` selects peripheral `0x0Cxxxxxx`. | `0x503401F4`, `0x503401D0` | B |
| `+0x18`, `+0x24` | Address mode | 0 fixed, 2 increment in on-chip RAM, 4 increment in SDRAM | `0x5031B344` | B |
| `+0x1C`, `+0x28` | Width | 8, 16 or 32 bits | `0x5034025C` | B |
| `+0x2C` | Count | Number of source units minus one | `0x5031B5CC` | B |

The peripheral tables list `0x10121208` for the LCD FIFO, `0x10120624`
for the MMC FIFO and `0x10150554` and `0x10150500` for accessories.

## MMC host (0x0C120600)

`epbus.dll` drives the [MMC host](../rtl/upp/upp_mmc.sv) in one-bit
mode. All offsets below are relative to `0x0C120600`.

| Offset | Register | Behavior | Driver address | Confidence |
| --- | --- | --- | --- | --- |
| `+0x04` | Control | Write bit 0 to start. Bits 5:2 select the transfer type. Bit 6 skips the response CRC check for CMD1. | `0x503F53DC`, `0x503F5490` | A for commands, B for data |
| `+0x08` | Length | Bytes in the next block | `0x503F53A0` | B |
| `+0x0C`, `+0x10` | Possible timeouts | Store `0x1DC130` on power-up | `0x503F5E18`, `0x503F5DDC` | C |
| `+0x14` | Possible clock divider | Store `0x280` on power-up | `0x503F5DA4` | C |
| `+0x18` | Status | Bit 3 command busy, bit 2 data busy, bit 8 response available | `0x503F5E4C` | A |
| `+0x1C` | Command | Command index | `0x503F52A4` | A |
| `+0x20` | Argument / response | Write the argument. Read one word for R1 or R3, four for R2, high word first. | `0x503F5350`, `0x503F54F4`, `0x503F555C` | A |
| `+0x24` | Data FIFO | 8-bit DMA target `0x10120624` | Kernel `0x503401D0` | B |

Response errors set bits 1 (CRC), 6 (timeout) or 9 (other). Data errors
set bits 0 (CRC), 5 (busy timeout), 7 (timeout) or 10 (other).

| Transfer type | Operation |
| --- | --- |
| 0–4 | Command with no reply, R1, R3, R2 or R1 with busy (inferred) |
| 5, 6, 7 | Start write, continue, write final block then send CMD12 |
| 8, 9, 10 | Start read, continue, read final block then send CMD12 |

For a 4 KiB read the driver issues type 8, six type 9 transfers and
type 10. It loads CMD12 and the block length before the final DMA
(`0x503F56E4–0x503F57A8`). The [QEMU card](../model/hw/ngage_mmc.c)
reads CID and CSD from `.cid` and `.csd` sidecars. A MiSTer `.mmc` stores
both registers in its [last sector](BUILDING.md#game-cards).

### R2 interrupt order

EPBUS reads three CID or CSD words on MMCCmdRdy and the fourth on
MMCCmdIdle. The loop starts at `0x503F49B0` in 4.03, `0x503F51CC` in
QD 4.10 and `0x503F550C` in QD 4.60. If the transfer finishes before
the first read, interrupt 23 can take priority over 24. Firmware 4.03
then rejects the card before reading sector zero.
[The ngage-v5 trace](https://github.com/asturur/test_template_1/blob/70b8ef3ea2855699bbadbebbaabac3c796504cef/docs/mmc-r2-order.md)
shows the sequence.

The RTL delays MMCCmdIdle while more than one valid R2 word remains.
Bit 3 still reflects activity on the wire. A missing reply or CRC error
can signal idle without a FIFO read.

## LCD bus interface (0x0C121200)

The [LCD interface](../rtl/upp/upp_lcdif.sv) queues control and data
words for an 8-bit panel bus. In [QEMU](../model/hw/ngage_lcd.c) the
transfer completes immediately.

| Offset | Register | Behavior | Evidence | Confidence |
| --- | --- | --- | --- | --- |
| `+0x00` | Control | Bits 15:0 give the byte count minus one. Bits 19:18 select packing. Bit 30 reads high when the FIFO is empty and the bus idle. | `lcd.ldd` `0x50406928`, `0x504068A0` | A |
| `+0x04` | Auxiliary | Bit 2 signals FIFO space. The driver writes 2 then 1 to reset the FIFO. The model ignores this sequence. | Bootstrap `0x6858`, `0x6834` | B |
| `+0x08` | FIFO | Writes supply the current phase. Reads return one byte, starting with a dummy byte. | Bootstrap RDDID `0x6C44` | A |

Packing mode 2 sends a command byte (`0x09280000`). Mode 1 packs two
12-bit units into three bytes. With bit 31 clear, parameters go out
low byte first (`0x0924xxxx`). With bit 31 set, the model sends RGB444
pixels in `R0G0 B0R1 G1B1` order (`0x8314xxxx` or `0x8924xxxx`). Mode 3
sends four bytes, low byte first. `0x0784xxxx` selects a read phase.

A panel ID beginning with `0x29` selects module `0x10` in the bootstrap
at `0x62D8`. The screen saver (`lcd.ldd` `0x50406278`) sets a partial
row range with `0x30`, sends `0x12` and `0x39` and redraws the frame.
It moves the date bar once a minute. The [panel model](../rtl/board/lcd_panel.sv)
blacks out the other rows and uses one bit per color in idle mode.
A key press sends `0x38` and `0x13` to restore the full screen.

## DPLLs and test interface (0x0C14xxxx)

| Address | Register | Behavior | Evidence | Confidence |
| --- | --- | --- | --- | --- |
| `0x0C148000` | NOS clock | Read bit 0 high for immediate lock | QD 4.10 and NEM-4 write `0x2000` then `0x2490`. QD polls at `0x5167AF8A`. | A for bit, C for timing |
| `0x0C149000` | MCU DPLL | Read bit 0 high | Bootstrap writes `0x2210` at `0x37F8` and polls at `0x37FC` | A |
| `0x0C14B000` | UPP revision | Bits 7:4 read as 8 on QD | QD 4.10 reads at `0x515B5E96` and checks at `0x516A1A8C` | A for test, C for value |
| `0x0C14D000–0x0C14D010` | Serial trace control | Storage | Kernel `0x5031E40C` writes 2, `0x300`, `0x205` and 0 to offsets 0, 2, 4 and 8 | B |
| `0x0C14F000–0x0C14F010` | TESTIF / pin setup | Storage | Bootstrap `0x67F8` | C |

## Internal DSP MDI

The [MDI controller](../rtl/upp/upp_mdi.v) moves halfwords through two
SDRAM rings. The [QEMU model](../model/hw/ngage_mdi.c) transfers a whole
frame at once. See [NOS and the DSP](NOS_STANDIN.md) for the startup
exchange and PCM messages.

| Address | Function | Behavior |
| --- | --- | --- |
| `0x0C100000–0x0C1001F3` | MCU to DSP | Consuming data latches CTSI bit 9. |
| `0x0C1001F4–0x0C1003E7` | DSP to MCU | After the last write, the DSP advances the producer and latches CTSI bit 10. |
| `0x0C1003E8`, `0x0C1003EC` | Respective ring pointers | Producer in the low halfword, consumer in the high halfword |
| `0x0C14B004` | Link control | Low halfword `0x0500` enables the link |

## CTSI and GENIO (0x0C150000)

[upp_uif.sv](../rtl/upp/upp_uif.sv) latches keypad, clock, MDI and
Bluetooth events. The following NOS addresses refer to QD 4.10.

| Offset | Register | Behavior | Evidence | Confidence |
| --- | --- | --- | --- | --- |
| `+0x000` | Reset reason | Zero at power-on | Boot `0x2E58` masks `0x0E`. A nonzero value sends `ecust` at `0x503439C0` to boot data in on-chip RAM. | B |
| `+0x002` | System type | Bit 6 selects GSM on both phones | NOS `0x514C2886` | A for test, C for value |
| `+0x010`, `+0x012` | Group 1 disable, enable | Write ones for bits 7, 9, 10, 12 and 13. Software bits 12 and 13 also set or clear pending. | NOS `0x514C1BF2`, `0x514C1C5A` | B |
| `+0x014`, `+0x016` | Group 2 disable, enable | Write `0x10` to mask or enable Bluetooth | `btldd` `0x503F084C`, `0x503F0B48` | B |
| `+0x024`, `+0x028` | IRQ and FIQ enable | Storage | Kernel `0x5031C730` and `0x5031C73C` write 1 | C |
| `+0x100` | Group 1 status | Write ones to clear keypad (2, 3), deadline (7), MDI (9, 10) and software (12, 13). Bit 15 is storage. | NOS `0x514C198A`, `ekeyb` `0x5041CD6C` | B |
| `+0x102` | Group 2 status | Bit 4 latches Bluetooth events. Only enabled events read high and raise source 25. Write 1 to clear. | `cbus.dll` `0x5037D5BC`, `btldd` `0x503F0B68` | A for bit, C for masking |
| `+0x112` | Calibration counter | Counts down at 32.768 kHz through zero, then reloads | NOS `0x514C2C7C` | B |
| `+0x114` | Calibration window | 16-bit reload. Reset and a zero write select `0x0080` on QD and `0x009F` on NEM-4. | NOS waits half a window | C for default |
| `+0x116`, `+0x118` | NOS count and compare | QD counts at 64 Hz independently of the window. NEM-4 counts window wraps. A match sets status bit 7. | NOS `0x514AF288`, `0x514AF37C` | B for QD, C for NEM-4 |
| `+0x200–0x20F` | GENIO pins | Offsets `0x202` and `0x206` set bits, `0x204` and `0x208` clear them. UEM loopback routes drive inputs 1, 3 and 17. | NOS `0x516A1D20` | B |
| `+0x210–0x218` | GENIO configuration | Storage | Bootstrap `0x3A24`, `0x67C0` | B |
| `+0x21C`, `+0x21E` | MBUS command and loopback | Command bits `0x9818` read clear. Loopback bit 6 follows bit 7. | NOS `0x515B9188` and `0x516A14E2` | B |
| `+0x504` | FBUS transmit status | Idle value `0x01D0` | NOS `0x515BA844` tests status and `0x515BA8A6` checks `0x01C0` | B |
| `+0x538`, `+0x53C` | Unknown | Storage | Kernel `0x5031E410` before trace setup | C |

[NEM-4 phone snapshots](https://github.com/ngagesdk/ngage-emu/blob/858d044efc43e4a4c8c14c0f85ca64aaf439293e/docs/HARDWARE.md#L409)
show a reload of 159 and about 202 increments per second at `+0x116`.
Counting through zero gives 160 sleep ticks per window, or 204.8 Hz.
The RTL assumes the same relationship at other reloads. The reset
value, zero-write behavior and NEM-4 interrupt bits still need a trace.

### SIM interface

[SIMIF](../rtl/upp/upp_simif.v) and the [test SIM](../rtl/upp/upp_test_sim.v)
exchange bytes. A nonzero status raises FIQ 26 and sets bit 2 at
`0x0C1500B8`. See [SIM startup](FIRMWARE-PROFILES.md#sim-receive-path)
for the expected replies.

| Offset from `0x0C150000` | Function |
| --- | --- |
| `+0x800` | Status. Bit 4 means a byte is ready, bit 3 means transmit complete. Write ones to clear. |
| `+0x804` | Configuration |
| `+0x808` | Write 1 to begin reception |
| `+0x80C` | Read or write a byte |

### QD keypad (0x0C150400)

Port D drives columns and port E reads rows. At idle the columns are
low and the rows have pull-ups and interrupts enabled. The driver scans
one line at a time. The [switch matrix](../rtl/board/keypad_matrix.sv)
can produce ghost keys. Power connects separately to the UEMK.

| D offset | E offset | Function | Driver evidence |
| --- | --- | --- | --- |
| `+0x00` | `+0x0C` | Data. Write the output latch and read pin levels. | `ekeyb` `0x5041CBA8` |
| `+0x02` | `+0x0E` | Direction, 1 for output | Operations 2 and 3 at `0x5041C804` |
| `+0x04` | `+0x10` | Interrupt enable | Operations 4 and 5 |
| `+0x08` | `+0x14` | Unknown | Operations 6 and 7 |
| `+0x0A` | `+0x16` | Pull-up enable | Operations 8 and 9 at idle, `0x5041CCE0` |

For all but the data registers, the low byte sets bits and the high
byte clears them. The driver also writes zero at `+0x18` (`0x5041CCFC`).

| Row | D0 | D1 | D2 | D3 | D4 |
| --- | --- | --- | --- | --- | --- |
| E0 | Up | Left | Right soft | Clear | Menu |
| E1 | Down | Right | End | Edit | OK |
| E2 | Left soft | | 1 | 6 | 8 |
| E3 | Call | | 5 | 7 | `#` |
| E4 | | | 9 | 0 | 3 |
| E5 | | | `*` | 2 | 4 |

### CBUS (0x0C150420)

[upp_cbus.sv](../rtl/upp/upp_cbus.sv) handles each transfer in two clocks.
The [QEMU model](../model/hw/ngage_cbus.c) completes it immediately.
`cbus.dll` lists 69 entries at `0x5037E544`. See the
[register list](../model/cbus-regs.txt) for their reset values.

| Offset | Function | Evidence |
| --- | --- | --- |
| `+0x00` | Bits 4:0 hold the transfer length in bits minus one | `0x5037D014`, boot `0x35F4` |
| `+0x02` | Bits 4:0 select the register and 7:5 the device. Bit 8 starts a read. Bit 10 indicates completion. | `0x5037D028`, `0x5037CF74`, boot `0x3644` |
| `+0x04` | Data bits 31:16 | `0x5037D388`, `0x5037D074` |
| `+0x06` | Data bits 15:0. Writing starts a transfer. | Boot `0x3604`, `0x5037D39C` |

Device 1 is the UEMK. Device 4 must return `0x04xx` from register zero
or the self-test at `0x5037E008` raises fault 25. Device 5 is the
[Bluetooth controller](BLUETOOTH.md) on QD and plain storage on NEM-4.

### UEMK

| Register | Function | Behavior | Evidence | Confidence |
| --- | --- | --- | --- | --- |
| `0x01` | RTC day counter | Eight writable bits. The driver treats 255 as loss of power. | `rtc.dll` `0x5034A678`, `0x5034932C`, `0x50349030` | B |
| `0x02`, `0x03` | RTC alarm | Minutes and hours. Bit 7 of `0x03` enables the alarm. | `rtc.dll` `0x5034A3C8` | B |
| `0x04` | RTC calibration | Reset value `0xC0`. Zero indicates loss of power. | `rtc.dll` `0x50349030`, `0x50349CB0` | B |
| `0x0A`, `0x0C`, `0x1B` | Loopback | Bits 3, 5 and 10 respectively enable ear, SIM and TX routes | QD 4.10 GENIO self-tests | B |
| `0x11–0x13` | Time of day | Read seconds (6 bits), minutes (6 bits) and hours (5 bits). Writes have separate functions. | `rtc.dll` `0x5034A2C4` repeats the read until seconds agree | A |
| `0x15` | Interrupt status | Bit 3 latches the alarm. Write 1 to clear it. Bit 4 reflects the power key. | Boot `0x2E6C`, `ecust` `0x50343B64` | B |
| `0x16` | Interrupt mask | Storage | Boot `0x2E88` unmasks bits 3 and 4 | B |
| `0x19` | ADC control | Bits 15:12 select a channel. Bit 11 starts conversion. | Boot `0x3604` writes `0x6800`, `cbus.dll` `0x5037E1E8` writes `0x6880` | B |
| `0x1A` | ADC result | Ten bits. Channel 6 reads 485 and channel 12 reads 512. | Boot `0x3104`, `cbus.dll` `0x5037E228` | A for width, C for samples |
| `0x1F` | Power status | Bit 1 follows the power key. Bit 11 set and bit 5 clear signal a good backup battery. | Boot `0x3090`, `ekeyb` `0x5041CC9C`, QD 4.10 NOS `0x516A1B18` | B |

Channel 6 identifies the battery. At `0x5037E240`, `cbus.dll` accepts
380–590 as a normal battery and 5–93 as a test fixture. Channel 12
reports voltage. Repeated zero samples trigger shutdown.

The core holds the power key for three seconds after reset and at
least until the first read of `0x1F`. The bootstrap checks the flash
digest before reading this bit. Releasing it too soon can select
startup reason 9, which has no entry in `Starter_Arm.RSC`.

### Startup reasons

`ecust` computes `TWD2StartupReason` at `0x503439AC`. Resource 2 in
`Starter_Arm.RSC` selects the applications to start.

| Hardware reason | Software reason | Startup list |
| --- | --- | --- |
| 0 | 100 | Resource 3, normal boot |
| 4 or 1 | 100 | Resource 6 or 7, without the phone application |
| 5 | 100 | Test servers |
| 7 | 100 | Resource 5, `Startup.app` |
| 0 | 210 | `SysAp` and `Startup.app` only |

Starter forces the last case at `0x50961FDC` if the C: drive reports
a media type other than `EMediaFlash` (6).

## NOR flash

[ngage_mem.sv](../rtl/upp/ngage_mem.sv) clocks the three x16 interfaces
with a shared enable every third 104 MHz cycle. The rate comes from
the NEM-4 service manual (issue 2, section 7, page 7-7). The QD wait
states are unknown. Full words take two flash slots once SDRAM data is
available. The images are in the [upper half of a 64 MB module](../rtl/mem/flash_store.sv).
Array reads go straight to the SDRAM controller. The three-cycle constraints in [NGage.sdc](../NGage.sdc)
apply only between registers on this enable. Run `make -C sim upp`
to check chip selection and timing.

| Operation | Behavior | Firmware evidence |
| --- | --- | --- |
| Command set | AMD unlock at byte offsets `0xAAA` and `0x554`, `0xA0` program, `0x80` then `0x30` erase, `0x90` autoselect, `0x98` CFI and `0xF0` reset. Samsung `0x60` accepts lock commands without locking blocks. | Boot `0x0C004748`, `medint.pdd` `0x5037FE44` and `0x50380020` |
| QD geometry | 64 KiB sectors with eight 8 KiB sectors at the top | `medint.pdd` `0x5037FC28` for CS1. CS0 geometry is inferred. |
| Sector erase | The busy sector returns DQ7 low, DQ3 high and toggling DQ6 and DQ2. Other sectors return array data. | `medint.pdd` `0x5037FEAC` polls status and `0x5037FF34` checks for two reads of `0xFFFF` |
| Suspend and resume | `0xB0` suspends with DQ7 high and DQ2 toggling. `0x30` resumes. | `medint.pdd` `0x5037FEE4`, `0x5037FDEC` |
| C: drive | CS1 offsets `0x400000–0x7FFFFF` hold a 4 MiB LFFS volume with virtual aliases at `0x59200000` and `0x59600000` | `medint.pdd` `0x5037FD64` |

EStart checks the [PMM format flag](FIRMWARE-PROFILES.md#how-saves-work)
even on a valid C: volume. A blank volume fails to mount with
`KErrCorrupt`. Without a format request EStart falls back to a RAM
drive (`0x503E9D40–0x503E9E40`).

### CS0 scrambling

The words at CS0 offsets `0x174` and `0x178` give the first scrambled
byte and the first byte after it. The core checks for ordered, in-range
4 KiB boundaries. On QD 4.10 and 4.60 the range is
`[0xA000, 0x2AD000)`. On NEM-4 it ends at `0x2B3000`.

Array reads use Andrea Bogazzi's [16 address-dependent formulas](../tools/nos_scramble.py)
to decode each halfword. The [loader](../rtl/mister/flash_loader.sv) applies
them once and stores the decoded image. Status, autoselect and CFI reads
have no decoding. The QD bootstrap's MD5 entry at `0x8F18` verifies the decoded
bytes starting at virtual address `0x50009000`. The firmware does
not program this region, so writes remain unverified.

## Trace window (0x0DE00000)

The kernel writes debug text one byte per address through `0x0DFFFFFF`
(`0x5031E4A8`, `0x5031E538`). The stream starts with `0xC0` and writes
`0xE0` at `0x0DFD0000` on wrap. Bit 30 of the ROM header's `iTraceMask`
enables output. [ngage_sti.c](../model/hw/ngage_sti.c) logs the text
to `model/.out/kern.log`.

## Emulator registers (0x0C1F0100)

These read-only registers are specific to the emulator. The firmware
uses [PMM and the UEMK](NOS_STANDIN.md#clock) for the date.

| Offset | Register | Meaning |
| --- | --- | --- |
| `+0x00` | DATE | Base year in bits 31:16, month in 15:8 and day in 7:0. Zero means unknown. |
| `+0x04` | CBLANK | Bit 0 stays high until the first non-erased data in C:. Only loading CS1 again resets the flag. |
