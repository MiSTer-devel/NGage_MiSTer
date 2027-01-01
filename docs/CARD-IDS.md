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

**Patched to run without its original card ID** means the game checks its
card and has no matching entry. The card maker changed about 30 bytes in
the game so that it [skips the check](#games-without-a-known-id). Graphics,
sound and levels stay as they were.

**Missing card ID for copy protection** means the patch isn't enough for
that game. Use a cracked copy, an Aaru dump with the card registers, or
supply the original ID with the game. A supplied ID is always used in
place of the patch.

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
- `missing` marks a game with no known ID that the patch cannot help. The
  converter refuses it unless an ID is supplied. Replace the flag with the
  `cid` once somebody reads one from an original card.

`csd` holds the first 15 bytes of the original card's capacity register. Asphalt
Urban GT 2, Civilization, Glimmerati, ONE and Warhammer 40,000 compare it
with their own record and close at launch if it differs. The card maker
writes that register and builds a card of exactly that size. Drop an
`.mmc` of one of these games made before January 2027 on the page again to
correct it. `note` is a remark shown with the game.

Asphalt Urban GT 2, Civilization and Glimmerati can still close at launch on
the 27 December core, even from an original card image. They decrypt code
at run time without flushing the caches. In a simulation of both designs
the core's 32 KiB caches could still hold the old code, while the phone's
smaller ones never did. Starting the game again can help, and cracked
copies aren't affected.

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

The No-Intro set lacks IDs for 13 variants. Unpatched, they stop with
“Memory card corrupted” about 20 seconds after launch. Warhammer 40,000
closes at once instead.

The firmware's `GD1ENG.DLL` makes the check. `CONE`, `BITGDI`, `FBSCLI` and
the two media client libraries each have a second version of some functions
that does the normal work and also requests the check. The card maker
points the game's imports at the plain versions. It replaces the import
from `NOKIAFC.DLL`, which only checks the card, with a function that returns
at once. Games with a known or supplied ID aren't patched.

On 31 December 2026 these 11 ran past the check on MiSTer with the patch, a
made-up ID, QD 4.10 and the 27 December core:

- FIFA Football 2004 v1.1
- MLB Slam! v1.0.10
- MotoGP v1.0.26
- NCAA Football 2004 v0.16
- Puyo Pop v0.43
- Puyo Pop promo, which shows “Effect Buffer Error” in a round
- Puzzle Bobble VS v1.0.29
- Red Faction v1.19
- SonicN v1.0.1 promo
- Splinter Cell Team Stealth Action v1.2.8
- System Rush v5.19

Two need a cracked copy. Tomb Raider v1.0 keeps its program packed, out of
the patch's reach. Warhammer 40,000 v0.6.9 has a second check of its own
that also reads the card's capacity.

A review kit can use a different card from the retail release even when
the version numbers agree.

On the December 14, 2026 core with QD 4.10, changing only the CID let
Nikki run and jump in Skull Fortress in Pandemonium! v1.0 and Rayman
collect the first Lum in Rayman 3 v2.3. Virtua Cop v1.0.5.27a reached
the Docks. Asphalt Urban GT Review Kit Demo 299 and Rifts Review Kit 29
reached gameplay with substitute IDs.
