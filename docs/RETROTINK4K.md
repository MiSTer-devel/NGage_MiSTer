# RetroTINK 4K

Set `direct_video=1` under `[NGage]` in `MiSTer.ini`. Save
[NGage.rt4](../tools/retrotink4k/NGage.rt4?raw=true) as
`profile/DV1/NGage.rt4` on the RetroTINK SD card. Auto Load DV1
selects the profile when the core starts.

The core sends full-range RGB at 60.07 Hz (413 × 262, 6.5 MHz pixel
clock). Auto-Crop uses the HDMI metadata to find the picture.

| Rotate | Active pixels | Integer scale at 4K | Output |
| --- | ---: | ---: | ---: |
| Off | 176 × 208 | 10× | 1760 × 2080 |
| Clockwise or anticlockwise | 208 × 176 | 12× | 2496 × 2112 |

To use your own profile, select HDMI input, 4K60 output, Full RGB
and Gen sync lock. Enable Auto-Crop, set Scaling Mode to **Auto Fill Int HV**
and choose **1:1 (Sq. Pixel)** for Aspect Correction. The supplied profile
leaves masks and scanlines off.

Adapted from TheJesusFish's Dead Stock Atari Lynx DV1 profile with
cajunpanda's `rtink` using the firmware 1.92 settings map.
