# FixQD 0.666

FixQD by zg (2006) is licensed under the [GNU GPL version 2 or later](COPYING).
The accompanying headers are by zg (2005) under the same license.

The QD scans the card for games in the background. On a crowded card
this can interrupt play. FixQD disables the scan in memory until the
phone powers off. It works only on the QD.

The [QD drive](https://ngage-mister.vercel.app/#drives) includes
`C:\System\Recogs\FixQD.mdl`. The phone loads it at startup, so it
works across card changes. The card maker doesn't add FixQD.
The original N-Gage drive starts blank.

## Checksums

The 2,728-byte module comes from the
[original installer](https://sourceforge.net/projects/almalert/files/fixqd/0.666/).

| File | SHA-256 |
| --- | --- |
| fixqd.sis | `757a31eede57d85bd372977c5afbf19a5779d34769770e8b0b34404c0e3b07fd` |
| FixQD.mdl | `079beeb7045c468b475354f2e318e07d5eabacbd73864f5afc93272f095d3ef8` |

## Source

The [author's Subversion tree](https://svn.code.sf.net/p/almalert/code/trunk/)
at revision 168, dated 2006-01-25, supplies `fixqd/` and the three headers
it uses in `common/inc/`. The two identical license files are together
here as `COPYING`. One trailing space in `fixqd.mmp` was removed.

To build with the Symbian S60 1st Edition SDK, keep the two directories
beside each other, set EPOCROOT to the SDK on that drive and run
`runme.cmd` in `fixqd/group/`. It builds the Thumb release target.
