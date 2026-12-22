# Nokia NOS and the DSP

Both models run Nokia's modem software (NOS) from CS0. The core
emulates the SIM, UEM and internal DSP interfaces. It has no cellular
radio. See [boot diagnostics](FIRMWARE-PROFILES.md#boot-diagnostics)
for the SIM sequence and the power-on self-tests.

## DSP startup

NOS and the DSP exchange PhoNet frames over the [MDI rings](UPP_WD2.md#internal-dsp-mdi).
Each ring holds 250 halfwords. Words carry the high byte first.
The 16-bit length at bytes 4–5 counts the bytes after it.

Once NOS enables the link and sets both pointers, the
[MDI controller](../rtl/upp/upp_mdi.v) waits 20 ticks at 64 Hz on both models
and sends `0000 7CD0 0001 0400`. NOS waits for this announcement
before Symbian starts the file server.
The [DSP model](../rtl/upp/upp_mdi_peer.v) answers version query
`0xF1/0xA0` with RF version 3 and software ID `HDL01`.
Both values are placeholders.

## Audio

`SoundDevice.mda` writes signed 16-bit mono samples to SDRAM.
NOS sends playback commands to DSP device `0x7C` on resource `0xE8`.
Byte 9 selects the operation. Multi-byte fields use big-endian order.

| Opcode | Payload from byte 10 | Response |
| --- | --- | --- |
| `0x20` Start | `82 02`, samples per half (16 bits), physical addresses A and B (32 bits each), `00`, rate | `0x21` |
| `0x23` Submit | Half 0 or 1, flag, sample count (16 bits) | `0x24` |
| `0x26` Request from DSP | `00` and the free half number | Client fills that half |
| `0x27` Refill | Unused byte, flag, sample count (16 bits) | `0x28` |
| `0x2A` Stop | Empty | `0x2B` with the byte position |

The two halves must be 16-bit aligned, fit within
`0x0A061000–0x0A06FFFF` and occupy separate ranges. Rate `0x32` selects
8 kHz and `0x46` selects 16 kHz. The [renderer](../rtl/upp/upp_pcm.v)
resamples to 48 kHz and sends the same signal to both channels.

Flag 2 means more data follows. After playing a buffer with flag 1,
the DSP sends `0x2B` without waiting for a stop command. Tony Hawk's
Pro Skater starts with 8,192 silent samples in a 5,600-sample half.
Both the [RTL](../rtl/upp/upp_dsp_pcm.v) and [QEMU model](../model/hw/ngage_mdi.c)
play the full count, crossing the half boundary. Rejecting that buffer
prevents playback. How the phone handles it is unknown.

## Clock

The UEMK supplies the time of day and an eight-bit day counter.
`rtc.dll` reads two dates from PMM group 212, records 0 and 1.
It accepts the date only when both values match and are nonzero
(QD 4.10, `0x50349088` and `0x5034A678`).

When setting the clock, the phone first writes dates a minute apart.
It waits for UEM interrupts 15 and 12 before making them equal.
The core lacks those interrupts. At boot, [pmm_date](../rtl/mister/pmm_date.sv)
sets both existing records in DDR3 to midnight on MiSTer's current
date. [rtc_wall](../rtl/mister/rtc_wall.sv) supplies the time of day.
A blank PMM has neither record, so the phone still asks for the time
and date on first boot.
