# Known issues and open questions

## Games and peripherals

- **Large cards on N-Gage 4.03.** One cold boot with 48 games showed
  “App. closed Main” and “Device start-up failed”. Cards with one, two
  and six games worked. Check startup separately from [MMC response
  ordering](UPP_WD2.md#r2-interrupt-order).
- **Bluetooth.** Test the [QD bridge](BLUETOOTH.md) between two physical
  MiSTers and over higher-latency links. Check more games, a full race,
  recovery after a dropped connection and the original N-Gage separately.
- **Clock.** MiSTer supplies the date and time on each boot. The phone's
  clock-setting sequence waits for UEM interrupts 15 and 12 that the
  core does not generate. Alarm and power-off behavior need testing.
- **Audio.** Compare [oversized first buffers](NOS_STANDIN.md#audio)
  with a real phone. Check Java games, tones and concurrent streams.
- **Rumble.** Game vibration does not reach the gamepad. On QD 4.10,
  `vbrdrv.dll` calls `DSClient.dll` with start, stop and intensity
  (0–40). Trace the modem request before mapping it to the controller.

## Hardware accuracy

- [CPU timing](CPU.md#differences-from-the-phone) varies by workload.
  Compare slow game loops with the [QD measurements](PROGRESS-LOG.md#phone-comparison)
  and replay the same scenes on both devices.
- GENIO4 reset and GENIO28 tearing-effect signals are disconnected.
  The LCD models TEON and TEOFF status bits only.
- The core models DSP messages and a test SIM. It has no cellular radio.
  The ASIC boot ROM contents and the original DSP code are unknown.
- Compare a cold boot in [Verilator and QEMU](BUILDING.md#boot-the-firmware)
  with matching firmware, C: and PMM files. The order of writes to
  PMM group 50 affects first boot.
