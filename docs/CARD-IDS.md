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

**Unknown card ID** means the files have no matching entry. Some games
still work. For one that fails, use an Aaru dump of the original card
with its registers intact.

## How the lookup works

The [catalog](../web/card-ids.json) uses the SHA-256 of the 20 bytes of
`NOKIA.DAT` followed by the exact bytes of `GAME.ID` from the card root.
Different games can share either file. The archive name and the title
printed on the download page play no part in the lookup.

Each entry stores the first 15 bytes of the CID in card order. The
converter computes the CRC7 and end bit when it writes the register.
It builds the capacity register (CSD) from the new filesystem size.
All matching takes place in the browser.

The initial catalog comes from the [preserved Aaru card metadata](https://archive.org/metadata/Nokia_N-Gage_AARU_media_dump_collection)
and a Pandemonium! cross-check. The
[documented preview](https://wakkatobakka.github.io/ngage-archive/games/classic-pandemonium/index.html)
and retail v1.0 have the same `NOKIA.DAT`. The catalog uses the retail
pair of files and the ID verified with retail v1.0 on MiSTer.

To check a new entry, compare both marker files against a card dump with
verified sector checksums. Read its CID from the dump, keep the original
game files intact and test past the game's card check. Do not infer an ID
from a similar title or another version.

## Hardware checks

On the December 14, 2026 release with QD 4.10, Pandemonium! v1.0 failed
after character selection and Rayman 3 v2.3 failed before the main menu.
With only the CID changed, Nikki ran and jumped in Skull Fortress and
Rayman collected the first Lum. These are the two hardware-tested entries.
The other entries were checked against dump metadata.
