# N-Gage card IDs

Some games read the MMC identification register (CID) after the title
screen. With the wrong ID, the phone can display “Memory card corrupted”
even when the filesystem and the files are intact.

## Repairing a card

Drop the original game archive, folder or an older single-game `.mmc`
into the [card maker](https://ngage-mister.vercel.app/cards). When it
reports **Card ID restored**, save the new image and mount it on MiSTer.
Keep the old image until the game works. Leave the two boot VHDs alone.

The card maker keeps original IDs from Aaru dumps and existing images.
For an old image with a generated ID, it replaces just the 16 CID bytes
in the final sector. For a shared image, start again from the individual
game archives. Older shared cards omitted the root files needed for a match.

**Missing card ID for copy protection** means the dump is one of the
[games known to fail](#games-without-a-known-id) without their original ID.
The files themselves are fine. The card maker leaves the game out until you
use an Aaru dump with the card registers or supply the original ID with it.

- Drop `game.img` and `game.img.cid` together, or `game.zip` and
  `game.zip.cid`. The CID can be 15 or 16 bytes in card order, in binary
  or hex as written by [mkcard.py](../tools/mkcard.py).
- A folder or ZIP can contain the phone's `MmcInfo.txt` next to `System`.
  A four-word MMC ID in the folder or archive name also works. MMCDUMP
  lists the last word first. The converter pads each word to eight hex
  digits, reverses the word order and checks the CRC7 before using it.

**Applications: System error** in Extras → Apps can have a different
cause. One Java title or vendor with punctuation can prevent the phone
from listing any games. Rebuild from the original JARs and save to a new
filename. Rebuilding does not transfer saved games. The card maker now
escapes the installation paths as the QD does and replaces characters
that cannot appear in a filename in the descriptor's display name.
Java games do not use the card ID catalog.

## How the lookup works

The [catalog](../web/card-ids.json) uses the SHA-256 of the 20 bytes of
`NOKIA.DAT` followed by the exact bytes of `GAME.ID` from the card root.
Some review kits share both files. Entries with an `app` path append
the executable's bytes before hashing, omitting any absent marker.
The converter never selects an entry from a game's title or path alone.

Each entry stores the first 15 bytes of the CID in card order. The
converter computes the CRC7 and end bit when it writes the register.
It builds the capacity register (CSD) from the new filesystem size.
All matching takes place in the browser.

The initial catalog comes from the [preserved Aaru card metadata](https://archive.org/metadata/Nokia_N-Gage_AARU_media_dump_collection)
and a Pandemonium! cross-check. The
[documented preview](https://wakkatobakka.github.io/ngage-archive/games/classic-pandemonium/index.html)
and retail v1.0 have the same `NOKIA.DAT`. The catalog uses the retail
pair of files and the ID verified with retail v1.0 on MiSTer.

Additional entries use card dumps and the four-word IDs preserved in
the [Mega Collection listing](https://archive.org/metadata/Nokia_N-Gage_Mega_Collection_Mirror).
Three flags mark entries without a confirmed original ID.

- `recovered` marks Atari Masterpieces Vol. 1 v0.41 and Glimmerati v0.50
  press. Each published ID had a missing leading hex digit. A single
  completion matched both the manufacturer data and recorded CRC7.
- `profile` marks a substitute from a card with identical `NOKIA.DAT`.
  The original ID is unknown. The converter only applies a substitute
  to a listed build with matching executable bytes. It labels the result
  and accepts a supplied original ID in preference to the substitute.
- `missing` marks a program that failed its card check in testing and has
  no known ID. The converter refuses it unless an ID is supplied. Replace
  the flag with the `cid` once somebody reads one from an original card.

To add an entry, compare the markers and executable against a dump with
verified sector checksums. Read its CID from the dump, keep the original
game files intact and test past the game's card check. A matching title
or version number alone is insufficient.

## Test coverage

The December 2026 audit converted 271 ZIPs, checked FAT consistency,
compared every extracted file and rebuilt each output byte for byte.
This includes 127 No-Intro archives, 61 archives with recorded MMC IDs
and 83 more releases, prototypes and demos. Some builds occur more than
once. Filesystem checks cannot establish that a game's own ID check passes.

### Games without a known ID

The No-Intro set lacks IDs for 13 variants. On 31 December 2026 each ran
in the QEMU model with QD 4.10 and a generated ID. These 12 showed
“Memory card corrupted” within about 20 seconds of launch:

- FIFA Football 2004 v1.1
- MLB Slam! v1.0.10
- MotoGP v1.0.26
- NCAA Football 2004 v0.16
- Puyo Pop v0.43 and the promo version
- Puzzle Bobble VS v1.0.29
- Red Faction v1.19
- SonicN v1.0.1 promo
- Splinter Cell Team Stealth Action v1.2.8
- System Rush v5.19
- Tomb Raider v1.0

The other is Warhammer 40,000 v0.6.9. It closed at launch, even in a test
copy with the calls to the card check removed, so the cause is something
else. The converter accepts it.

The firmware's `GD1ENG.DLL` makes the check. Games reach it through
`NOKIAFC.DLL` and through extra exports in `CONE`, `BITGDI`, `FBSCLI` and
the media client libraries. Those imports can't identify a game that will
fail, because modified copies that run without the ID can still have them.
The converter therefore only refuses exact matches.

A review kit can use a different card from the retail release even when
the version numbers agree.

On the December 14, 2026 core with QD 4.10, changing only the CID let
Nikki run and jump in Skull Fortress in Pandemonium! v1.0 and Rayman
collect the first Lum in Rayman 3 v2.3. Virtua Cop v1.0.5.27a reached
the Docks. Asphalt Urban GT Review Kit Demo 299 and Rifts Review Kit 29
reached gameplay with substitute IDs.
