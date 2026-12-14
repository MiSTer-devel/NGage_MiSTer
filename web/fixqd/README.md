# FixQD 0.666

FixQD by zg (2006) is licensed under the [GNU GPL version 2 or later](COPYING).
The accompanying headers are by zg (2005) under the same license.

FixQD is optional. The QD can pause during play while its game detection
engine scans a crowded card. This Symbian recognizer stops that scan
in memory until power off. It leaves the ROMs, game files and CPU clock
alone. It is specific to the QD. Leave it off for the original N-Gage.

In the card maker, check **Add FixQD** when building a new card. Or copy
`System/Recogs/FixQD.mdl` from the optional download to the same path on
the card. Start the QD with the card inserted. On MiSTer, mount the
card and reload the core. MiSTer remembers the selected image.
To play without the patch, boot with an unpatched card.

The [original package](https://sourceforge.net/projects/almalert/files/fixqd/0.666/)
contains the same 2,728-byte recognizer.

The installer and the file it installs have these SHA-256 digests.

| File | SHA-256 |
|---|---|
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
The shipped module was extracted from the author's SIS.

The offsets in this version of the recognizer are specific to the QD.
