// SPDX-License-Identifier: GPL-2.0-or-later
//
// Makes game-card images (.mmc) for the N-Gage QD core on MiSTer, as
// tools/mkcard.py does, from what a game comes as:
//   - a folder that holds System, or an archive of one (.zip, .rar, .7z);
//   - a Java ME game (.jar);
//   - an Aaru dump of a card (.aaruf, or the zip it came in);
//   - a card image: an .mmc made earlier, or raw sectors.
// Everything happens on the bytes handed in; nothing is sent anywhere.
//
// One game gives a card of its own: its files on a FAT card laid out as the
// retail cards are, or, for a dump or an image, the card as it was read,
// with its own registers. Several games give one card with all of them, up
// to 2 GB. Games bring their own copies of the phone's libraries; where
// these differ the newest build is the shared one, and a game whose
// programs were made against another build gets that one beside its
// program, where the phone's loader looks first. The files in a card's root
// are left out of a shared card: they belong to one game's copy protection
// and another game can refuse to start over them.
//
// An .mmc is the card's sectors followed by one 512-byte block with its
// registers, which rtl/board/mmc_card.sv reads:
//   0   "NGAGEMMC"
//   8   version, 1
//   16  CID, 16 bytes
//   32  CSD, 16 bytes
//   48  OCR, 4 bytes, most significant first
(function (root) {
	'use strict';

	const SECTOR = 512;
	const PART_START = 32;            // LBA of the partition, as on the retail cards
	const SPT = 32;                   // sectors a track
	const RESERVED = 1, NFATS = 2, ROOT_ENTRIES = 512, MEDIA = 0xF8;
	const ROOT_SECTORS = ROOT_ENTRIES * 32 / SECTOR;
	const C_SIZE = 4094;              // a card is 4095 x 2^(C_SIZE_MULT + 2) blocks
	// MB, heads, C_SIZE_MULT, sectors per cluster. The multiplier tops out
	// at 7. The 2 GB card uses 1024-byte read blocks and 512-byte sectors.
	const SIZES = [[16, 2, 1, 8], [32, 4, 2, 8], [64, 8, 3, 8], [128, 16, 4, 8],
		[256, 32, 5, 8], [512, 64, 6, 16], [1024, 128, 7, 32], [2048, 128, 7, 64]];
	const readBlockSize = (bytes) => bytes > 2 ** 30 ? 1024 : 512;
	const FREE = 128 * 1024;          // room kept on the smallest card that fits
	const RETAIL_CSD = [0x8c, 0x08, 0x03, 0x2a, 0x00, 0x79, 0xa3, 0xff, 0xb6, 0xc0, 0x81, 0xe1, 0x80, 0x00, 0x20];   // SonicN
	const OCR = [0x00, 0xFF, 0x80, 0x00];
	const NO_TIME = new Date(2004, 0, 1).getTime();     // for files whose source has no time
	const ARCHIVE_MAX = 512 * 1024 * 1024;    // an archive is unpacked in memory
	const JUNK_FILES = new Set(['thumbs.db', 'desktop.ini', '.ds_store']);
	const JUNK_DIRS = new Set(['__macosx']);
	const STRAY = ['apps', 'libs', 'programs'];
	const CANON = { system: 'System', apps: 'Apps', libs: 'Libs', programs: 'Programs', data: 'Data' };
	const SHAREABLE = ['system/libs/', 'system/programs/'];
	const INSIDE = new Set(['rar', '7z', 'zip', 'jar', 'aaruf', 'img', 'mmc', 'blz', 'sis']);   // looked at inside a folder or an archive

	class CardError extends Error {
		constructor(code, detail) {
			super(detail || code);
			this.name = 'CardError';
			// not-game (nothing this knows), no-system (no card files), jar, blz, sis,
			// damaged, unsupported, too-large (an archive), names, clash (games
			// that cannot share a card), too-big (more than a card holds)
			this.code = code;
		}
	}
	const damaged = (what) => new CardError('damaged', what);

	const bytesOf = async (blob) => new Uint8Array(await blob.arrayBuffer());
	const u16 = (b, p) => b[p] | (b[p + 1] << 8);
	const u32 = (b, p) => (b[p] | (b[p + 1] << 8) | (b[p + 2] << 16) | (b[p + 3] << 24)) >>> 0;
	const u64 = (b, p) => u32(b, p) + u32(b, p + 4) * 4294967296;
	const ascii = (b, p, n) => { let s = ''; for (let i = p; i < p + n && i < b.length; i++) s += String.fromCharCode(b[i]); return s; };
	const baseName = (path) => path.replace(/^.*[\\/]/, '');
	const stem = (name) => baseName(name).replace(/\.[^.]+$/, '');
	const extOf = (name) => (/\.([^./\\]+)$/.exec(name) || ['', ''])[1].toLowerCase();
	const hex = (b) => Array.from(b, (v) => v.toString(16).padStart(2, '0')).join('');
	const slug = (name) => name.toLowerCase().replace(/['`]/g, '').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '') || 'card';
	const utf8 = (s) => new TextEncoder().encode(s);

	let crcTable = null;
	function crc32(bytes) {
		if (!crcTable) {
			crcTable = new Uint32Array(256);
			for (let i = 0; i < 256; i++) {
				let c = i;
				for (let k = 0; k < 8; k++) c = c & 1 ? (c >>> 1) ^ 0xEDB88320 : c >>> 1;
				crcTable[i] = c >>> 0;
			}
		}
		let c = 0xFFFFFFFF;
		for (let i = 0; i < bytes.length; i++) c = crcTable[(c ^ bytes[i]) & 0xFF] ^ (c >>> 8);
		return (c ^ 0xFFFFFFFF) >>> 0;
	}

	// MMC CRC7, x^7 + x^3 + 1, most significant bit first
	function crc7(bytes) {
		let crc = 0;
		for (const byte of bytes) {
			for (let bit = 7; bit >= 0; bit--) {
				const fb = ((crc >> 6) & 1) ^ ((byte >> bit) & 1);
				crc = (crc << 1) & 0x7F;
				if (fb) crc ^= 0x09;
			}
		}
		return crc;
	}
	// a register's 15 bytes with its CRC as byte 15
	const withCrc = (reg) => { const r = Uint8Array.from(reg).subarray(0, 15); return Uint8Array.from([...r, (crc7(r) << 1) | 1]); };

	async function digest(bytes, how) {
		return hex(new Uint8Array(await globalThis.crypto.subtle.digest(how, bytes)));
	}

	// Retail games can check the physical card ID well after launch. Several
	// different games share a NOKIA.DAT, so match both root files exactly.
	// Review kits can share *both* files. Their keys include the executable
	// bytes too. Never select a release from a title or an app path alone.
	// card-ids.json contains the first 15 CID bytes. sidecar adds the CRC7.
	// Entries marked missing have no known ID and patchCardCheck cannot help them.
	// A few games also compare the CSD, which holds the card's size and timing.
	const cardIds = typeof module !== 'undefined' && module.exports ? require('./card-ids.json') : root.NGageCardIds;
	const idApps = new Set(Object.values(cardIds).map((r) => r.app).filter(Boolean));
	async function matchCard(g, dat, id) {
		if ((dat && dat.size !== 20) || id?.size > 1024) return;
		const markers = new Blob([dat?.data || '', id?.data || '']);
		if (dat && id?.size) {
			const match = cardIds[await digest(await bytesOf(markers), 'SHA-256')];
			if (match && !match.app) return match;
		}
		for (const path of idApps) {
			const app = g.files.get(path);
			if (!app) continue;
			// Some dumps only have an app. Don't give an existing shared
			// card its ID just because one of its apps matches.
			if (!dat && !id && g.dump) {
				const dir = path.split('/')[2];
				if (g.dirs.has('system/midp') || [...g.apps.keys()].some((key) => key !== dir && !key.startsWith(dir + '_'))) continue;
			}
			const key = await digest(await bytesOf(new Blob([markers, app.data])), 'SHA-256');
			if (cardIds[key]?.app === path) return cardIds[key];
		}
	}
	// A raw .cid stores the register in card order. MMCDUMP prints four
	// words in the opposite order, also used in EKA2L1 folder names.
	function printedCid(text) {
		const words = text.match(/(?:MMC[ -]ID[: ]+|\[)((?:[\da-f]{1,8}-){3}[\da-f]{1,8})(?=$|[\s)\]])/i);
		if (!words) return;
		const hex = words[1].split('-').reverse().map((s) => s.padStart(8, '0')).join('');
		const cid = Uint8Array.from(hex.match(/../g), (s) => parseInt(s, 16));
		if (withCrc(cid)[15] === cid[15]) return cid.slice(0, 15);
	}
	const bytesOfHex = (s) => Uint8Array.from(s.match(/../g), (x) => parseInt(x, 16));
	async function suppliedCid(file) {
		if (file.size > 4096) return;
		if (file.size === 15 || file.size === 16) return (await bytesOf(file)).slice(0, 15);
		const text = (await file.text()).trim();
		if (/^[\da-f]{30}([\da-f]{2})?$/i.test(text)) return Uint8Array.from(text.slice(0, 30).match(/../g), (s) => parseInt(s, 16));
		return printedCid(text);
	}
	// The firmware has a second version of some functions that also asks the
	// phone to check the card ID. Point a game's imports at the plain version,
	// so that it runs without its original ID. NOKIAFC only does the check:
	// import an EUSER function that returns at once in its place.
	const PLAIN = {
		CONE: { 318: 214 }, FBSCLI: { 156: 76 }, MEDIACLIENTAUDIO: { 8: 4, 9: 2, 10: 3 }, MEDIACLIENTAUDIOSTREAM: { 2: 1 },
		BITGDI: { 162: 6, 163: 7, 164: 8, 165: 9, 166: 10, 167: 43, 168: 53, 170: 86, 171: 113 },
	};
	const EUSER_RETURN = 931;
	function withoutCardCheck(d) {
		const v = new DataView(d.buffer, d.byteOffset, d.byteLength), u = (o) => v.getUint32(o, true);
		if (d.length < 0x7C || ascii(d, 0x10, 4) !== 'EPOC') return null;
		const importAt = u(0x6C), blocks = [];
		// each library's ordinals are listed twice: in the import section and in the address table after the code
		let p = importAt + 4, table = u(0x64) + u(0x60);
		for (let i = 0; i < u(0x54) && importAt; i++) {
			if (p + 8 > d.length) return null;
			const nameAt = importAt + u(p), n = u(p + 4), at = p + 8;
			p = at + 4 * n;
			if (p > d.length || table + 4 * n > d.length || nameAt >= d.length) return null;
			for (let k = 0; k < n; k++) if (u(at + 4 * k) !== u(table + 4 * k)) return null;
			const end = d.indexOf(0, nameAt);
			if (end < 0) return null;
			blocks.push({ nameAt, name: ascii(d, nameAt, end - nameAt), n, at, table });
			table += 4 * n;
		}
		const out = Uint8Array.from(d), w = new DataView(out.buffer), euser = blocks.find((b) => /^EUSER\[/i.test(b.name));
		let changed = false;
		for (const b of blocks) {
			const lib = b.name.split(/[[.]/)[0].toUpperCase();
			const drop = lib === 'NOKIAFC' && euser && euser.name.length <= b.name.length;
			if (drop) out.fill(0, b.nameAt, b.nameAt + b.name.length).set(utf8(euser.name), b.nameAt);
			for (let k = 0; k < b.n; k++) {
				const plain = drop ? EUSER_RETURN : PLAIN[lib]?.[u(b.at + 4 * k)];
				if (!plain) continue;
				w.setUint32(b.at + 4 * k, plain, true);
				w.setUint32(b.table + 4 * k, plain, true);
				changed = true;
			}
		}
		return changed ? out : null;
	}
	async function patchCardCheck(g) {
		let patched = 0;
		for (const f of g.files.values()) {
			if (f.size < 0x7C || ascii(await bytesOf(f.data.slice(0x10, 0x14)), 0, 4) !== 'EPOC') continue;
			const d = withoutCardCheck(await bytesOf(f.data));
			if (!d) continue;
			f.data = new Blob([d]);
			patched++;
		}
		return patched;
	}
	async function identifyCards(out, cidFile) {
		const missing = new Set();
		for (const g of out.games) {
			const dat = g.files.get('nokia.dat'), id = g.files.get('game.id');
			const d = g.dump;
			if (!dat && !id && !g.apps.size && !d) continue;
			// Keep original registers. Only repair images with the card maker's
			// synthetic manufacturer, product name and revision (see madeCid).
			if (d?.cid && (!d.trailer || !isGeneratedCid(d.cid))) {
				const original = d.trailer && isMadeCsd(d.csd) && await matchCard(g, dat, id);
				if (original?.csd) {
					g.needsOwnCard = true;
					g.cardId = bytesOfHex(original.cid);
					g.csd = bytesOfHex(original.csd);
					g.dump = null;      // build it again at the original card's size
					g.notes.push('Original card size restored · ' + original.name);
					if (original.note) g.notes.push(original.note);
					continue;
				}
				g.needsOwnCard = true;
				g.notes.push('Original card ID preserved.');
				continue;
			}
			const info = g.files.get('mmcinfo.txt');
			let supplied;
			const side = (out.games.length === 1 && cidFile) || g.cidFile;
			if (side) {
				supplied = await suppliedCid(side);
				if (!supplied?.some(Boolean)) {
					supplied = null;
					g.notes.push('Could not read the .cid file. Using normal card detection.');
				}
			}
			if (!supplied && info?.size <= 4096) supplied = printedCid(await info.data.text());
			supplied ||= printedCid(g.name);
			if (!supplied && out.games.length === 1) supplied = printedCid(stem(g.from));
			if (supplied) {
				g.needsOwnCard = true;
				g.cardId = supplied;
				g.notes.push('Using the supplied card ID.');
				continue;
			}
			const match = await matchCard(g, dat, id);
			if (!match && (dat?.size !== 20 || !id?.size)) continue;
			g.needsOwnCard = true;
			if (match?.missing) {
				missing.add(g);
				out.problems.push({ name: g.name, error: new CardError('card-id', 'missing card ID') });
			} else if (match) {
				g.cardId = bytesOfHex(match.cid);
				if (match.csd) g.csd = bytesOfHex(match.csd);
				const note = match.profile ? 'Using an ID from a similar card. Original ID unknown.'
					: match.recovered ? 'Card ID reconstructed from the recorded checksum.' : 'Card ID restored';
				g.notes.push(note + ' · ' + match.name);
				if (match.note) g.notes.push(match.note);
			} else if (await patchCardCheck(g)) {
				g.dump = null;          // an older image: build it again with the changed files
				g.notes.push('Patched to run without its original card ID.');
			}
		}
		out.games = out.games.filter((g) => !missing.has(g));
		return out;
	}

	// ------------------------------------------------- the archive reader
	//
	// Archives (zip, RAR, 7z) are read by 7-Zip itself, as the npm package
	// 7z-wasm has it compiled to WebAssembly: its command line, run on a file
	// system that lives in memory. Every run gets a fresh instance, so that
	// its memory goes when the archive is done.

	// factory: the package's export (SevenZip); wasm: the bytes of its 7zz.wasm
	function loadArc(factory, wasm) {
		return { factory, wasm: new Uint8Array(wasm) };
	}

	// One run of 7-Zip: put(fs) writes its input, argv is its command line.
	// Returns { fs, code, said }: its file system, exit code and messages.
	async function sevenZip(arc, put, argv) {
		const said = [];
		const z = await arc.factory({
			wasmBinary: arc.wasm,
			print: (line) => said.push(line),
			printErr: (line) => said.push(line),
			stdin: () => null,              // it must never stop to ask for anything
		});
		put(z.FS);
		let code;
		try {
			code = z.callMain(argv);
		} catch (e) {
			code = typeof e.status === 'number' ? e.status : 2;
			said.push(String(e.message || e));
		}
		return { fs: z.FS, code, said: said.join('\n') };
	}

	// The files of an archive: { entries: [{ path, data, size, time }], dirs }
	async function arcEntries(arc, bytes, tick, ...filters) {
		const run = await sevenZip(arc, (fs) => {
			fs.writeFile('/archive', bytes);
			fs.mkdir('/out');
		}, ['x', '/archive', '-o/out', '-y', '-bd', '-pnone', ...filters]);
		// 7-Zip's exit code 1 is a warning (data after the archive's end, say): its files are whole
		if (run.code > 1) {
			const said = run.said;
			if (/Wrong password/i.test(said)) throw new CardError('unsupported', 'the archive is protected by a password');
			if (/Missing volume|Multivolume = \+/i.test(said)) throw new CardError('unsupported', 'incomplete multi-part archive');
			if (/Unsupported/i.test(said)) throw new CardError('unsupported', '7-Zip cannot read this format');
			if (run.code === 8 || /allocate/i.test(said)) throw new CardError('too-large', 'insufficient memory to extract the archive');
			throw damaged(/Unexpected end/i.test(said) ? 'it ends early' : /CRC Failed|Data Error|Headers Error/i.test(said) ? 'a file in it fails its checksum' : 'it does not open as an archive');
		}
		const fs = run.fs, entries = [], dirs = [];
		const walk = (dir, rel) => {
			for (const name of fs.readdir(dir)) {
				if (name === '.' || name === '..') continue;
				const at = dir + '/' + name, st = fs.stat(at);
				if (fs.isDir(st.mode)) {
					dirs.push(rel + name);
					walk(at, rel + name + '/');
				} else if (fs.isFile(st.mode)) {
					const data = fs.readFile(at);
					fs.unlink(at);
					entries.push({ path: rel + name, data: new Blob([data]), size: data.length, time: st.mtime.getTime() });
				}
			}
		};
		walk('/out', '');
		await tick(1);
		return { entries, dirs };
	}

	// Aaru's LZMA blocks: five property bytes, then a raw LZMA1 stream. Each
	// becomes an .lzma file (the same with the unpacked length between the
	// two), and 7-Zip unpacks them all in one run. blocks: [{ packed, length }].
	async function unLzma(arc, blocks) {
		if (!arc) throw new CardError('unsupported', 'the dump is compressed and the unpacker did not load');
		const run = await sevenZip(arc, (fs) => {
			fs.mkdir('/in');
			fs.mkdir('/out');
			blocks.forEach((b, i) => {
				const file = new Uint8Array(b.packed.length + 8);
				file.set(b.packed.subarray(0, 5), 0);
				new DataView(file.buffer).setUint32(5, b.length, true);
				file.set(b.packed.subarray(5), 13);
				fs.writeFile('/in/' + i + '.lzma', file);
			});
		}, ['x', '/in/*.lzma', '-o/out', '-y', '-bd']);
		return blocks.map((b, i) => {
			let data = null;
			try {
				data = run.fs.readFile('/out/' + i);
			} catch (e) {
				// reported below
			}
			if (run.code || !data || data.length !== b.length) throw damaged('a compressed block of the dump does not unpack');
			return data;
		});
	}

	// ------------------------------------------------- a game's files

	function addDir(node, name) {
		const key = name.toLowerCase();
		let c = node.dirs.get(key);
		if (!c) {
			c = { name, dirs: new Map(), files: new Map() };
			node.dirs.set(key, c);
		}
		return c;
	}

	// entries [{ path, data, size, time }] and dirs [path] as one tree; names
	// are told apart as FAT does, ignoring case. Left out: what Windows and
	// macOS leave behind in folders.
	function intake(entries, dirs) {
		const top = { name: '', dirs: new Map(), files: new Map() };
		const place = (path, entry) => {
			const parts = path.replace(/\\/g, '/').split('/').filter((s) => s && s !== '.');
			if (parts.some((s) => s === '..' || JUNK_DIRS.has(s.toLowerCase()))) return;
			const file = entry ? parts.pop() : null;
			let n = top;
			for (const s of parts) n = addDir(n, s);
			if (!entry || !file || JUNK_FILES.has(file.toLowerCase()) || file.startsWith('._')) return;
			n.files.set(file.toLowerCase(), { name: file, data: entry.data, size: entry.size === undefined ? entry.data.size : entry.size, time: entry.time });
		};
		for (const d of dirs || []) place(d, null);
		for (const e of entries) place(e.path, e);
		return top;
	}

	// The folders that hold System: each is one card's root.
	function findRoots(node, path, out) {
		if (node.dirs.has('system')) {
			out.push({ node, path });
			return out;
		}
		for (const key of [...node.dirs.keys()].sort()) findRoots(node.dirs.get(key), path.concat(node.dirs.get(key).name), out);
		return out;
	}

	function graft(into, dir) {
		const have = into.dirs.get(dir.name.toLowerCase());
		if (!have) {
			into.dirs.set(dir.name.toLowerCase(), dir);
			return;
		}
		for (const [key, f] of dir.files) {
			if (have.files.has(key)) throw new CardError('names', have.name + '/' + f.name + ' appears twice');
			have.files.set(key, f);
		}
		for (const d of dir.dirs.values()) graft(have, d);
	}

	function badName(name) {
		for (let i = 0; i < name.length; i++) {
			const c = name.charCodeAt(i);
			if (c < 32 || '"*/:<>?\\|'.includes(name[i])) return true;
		}
		return name.length > 255 || name.endsWith('.') || name.endsWith(' ');
	}

	// files: Map lower path -> { path, name, data, size, time }; dirs: Map lower path -> path
	function makeGame(name, from, files, dirs, notes) {
		let size = 0, newest = 0;
		for (const f of files.values()) {
			size += f.size;
			if (f.time === null || f.time === undefined) f.time = NO_TIME;
			newest = Math.max(newest, f.time);
		}
		const apps = new Map();
		for (const [low, f] of files) {
			const parts = low.split('/');
			if (parts.length >= 4 && parts[0] === 'system' && parts[1] === 'apps') apps.set(parts[2], f.path.split('/')[2]);
		}
		return {
			name, from, files, dirs, notes, size, newest: newest || NO_TIME, apps,
			rootFiles: [...files].filter(([low]) => !low.includes('/')).map(([, f]) => f.name),
			dump: null, opaque: false, img: null, sums: new Map(), nlibs: 0,
		};
	}

	// A card's root as a game. Two packaging slips are put right, as
	// tools/mkcard.py does: Apps, Libs or Programs beside System instead of
	// in it, and System/App for System/Apps.
	function gameFromRoot(node, name, from) {
		const notes = [];
		const system = node.dirs.get('system');
		for (const key of STRAY) {
			const d = node.dirs.get(key);
			if (!d) continue;
			node.dirs.delete(key);
			notes.push(d.name + '/ moved into ' + system.name + '/');
			graft(system, d);
		}
		const app = system.dirs.get('app');
		if (app && !system.dirs.has('apps')) {
			system.dirs.delete('app');
			notes.push(system.name + '/' + app.name + '/ renamed ' + system.name + '/Apps/');
			app.name = 'Apps';
			system.dirs.set('apps', app);
		}
		const files = new Map(), dirs = new Map();
		const walk = (n, low, real) => {
			for (const [key, f] of n.files) {
				if (n.dirs.has(key)) throw new CardError('names', real + f.name + ' is a file and a folder');
				if (badName(f.name)) throw new CardError('names', real + f.name + ' is an invalid FAT filename');
				files.set(low + key, { path: real + f.name, name: f.name, data: f.data, size: f.size, time: f.time });
			}
			for (const [key, d] of n.dirs) {
				if (badName(d.name)) throw new CardError('names', real + d.name + ' is an invalid FAT filename');
				dirs.set(low + key, real + d.name);
				walk(d, low + key + '/', real + d.name + '/');
			}
		};
		walk(node, '', '');
		if (!files.size) throw new CardError('no-system', 'its folders are empty');
		return makeGame(name, from, files, dirs, notes);
	}

	// ------------------------------------------------- card images

	// FAT date and time words for a file's time, in this computer's time zone
	function dosTime(ms) {
		const d = new Date(ms);
		const y = Math.min(Math.max(d.getFullYear(), 1980), 2107);
		if (y !== d.getFullYear()) return [((y - 1980) << 9) | (1 << 5) | 1, 0];
		return [((y - 1980) << 9) | ((d.getMonth() + 1) << 5) | d.getDate(), (d.getHours() << 11) | (d.getMinutes() << 5) | (d.getSeconds() >> 1)];
	}
	const fromDos = (date, time) => date ? new Date(1980 + (date >> 9), ((date >> 5) & 15) - 1, date & 31, time >> 11, (time >> 5) & 63, (time & 31) * 2).getTime() : null;

	const isBoot = (s) => s[510] === 0x55 && s[511] === 0xAA && (s[0] === 0xEB || s[0] === 0xE9) && u16(s, 11) === SECTOR
		&& s[13] !== 0 && (s[13] & (s[13] - 1)) === 0 && s[16] >= 1 && s[16] <= 2;

	// The files of a FAT12 or FAT16 card image (with or without a partition
	// table): Maps as makeGame() takes them. The files' data are pieces of blob.
	async function readFat(blob) {
		const none = () => new CardError('not-game', 'no FAT file system');
		if (blob.size < 64 * SECTOR) throw none();
		const first = await bytesOf(blob.slice(0, SECTOR));
		let part = 0, bs = first;
		if (!isBoot(first)) {
			if (first[510] !== 0x55 || first[511] !== 0xAA || ![0x01, 0x04, 0x06, 0x0E].includes(first[450])) throw none();
			part = u32(first, 454) * SECTOR;
			if (part + SECTOR > blob.size) throw none();
			bs = await bytesOf(blob.slice(part, part + SECTOR));
			if (!isBoot(bs)) throw none();
		}
		const spc = bs[13], reserved = u16(bs, 14), nfats = bs[16], rootN = u16(bs, 17), fatSize = u16(bs, 22);
		const total = u16(bs, 19) || u32(bs, 32);
		if (!fatSize || !rootN) throw new CardError('unsupported', 'a FAT32 card');
		const fatAt = part + reserved * SECTOR, rootAt = fatAt + nfats * fatSize * SECTOR, dataAt = rootAt + rootN * 32;
		const clusters = Math.floor((total - reserved - nfats * fatSize - rootN * 32 / SECTOR) / spc);
		if (clusters < 1 || clusters >= 65525 || dataAt > blob.size) throw none();
		const bits = clusters < 4085 ? 12 : 16;
		const fat = await bytesOf(blob.slice(fatAt, fatAt + fatSize * SECTOR));
		const next = (c) => {
			if (bits === 16) return u16(fat, 2 * c);
			const v = u16(fat, (c * 3) >> 1);
			return c & 1 ? v >> 4 : v & 0xFFF;
		};
		const cb = spc * SECTOR, used = new Set();
		const chain = (c, what) => {
			const out = [];
			while (c >= 2 && c < (bits === 12 ? 0xFF8 : 0xFFF8)) {
				if (c >= clusters + 2 || used.has(c)) throw damaged('the card\'s file system is not in order at ' + what);
				used.add(c);
				out.push(c);
				c = next(c);
			}
			return out;
		};
		// a chain's bytes as one Blob: its runs of neighbouring clusters
		const pieces = (ch, size) => {
			const parts = [];
			for (let i = 0; i < ch.length;) {
				let k = i;
				while (k + 1 < ch.length && ch[k + 1] === ch[k] + 1) k++;
				parts.push(blob.slice(dataAt + (ch[i] - 2) * cb, dataAt + (ch[k] - 1) * cb));
				i = k + 1;
			}
			const whole = parts.length === 1 ? parts[0] : new Blob(parts);
			return size === undefined ? whole : whole.slice(0, size);
		};
		const list = (raw) => {
			const out = [];
			let lfn = new Map();
			for (let i = 0; i + 32 <= raw.length; i += 32) {
				const e = raw.subarray(i, i + 32);
				if (e[0] === 0) break;
				if (e[0] === 0xE5) { lfn = new Map(); continue; }
				if (e[11] === 0x0F) {
					lfn.set(e[0] & 0x1F, { units: [...e.subarray(1, 11), ...e.subarray(14, 26), ...e.subarray(28, 32)], sum: e[13] });
					continue;
				}
				let sum = 0;
				for (let k = 0; k < 11; k++) sum = (((sum & 1) << 7) + (sum >> 1) + e[k]) & 0xFF;
				const seqs = [...lfn.keys()].sort((a, b) => a - b);
				let name;
				if (seqs.length && seqs.every((s, k) => s === k + 1 && lfn.get(s).sum === sum)) {
					name = '';
					for (const s of seqs) {
						const un = lfn.get(s).units;
						for (let k = 0; k < 26; k += 2) name += String.fromCharCode(un[k] | (un[k + 1] << 8));
					}
					name = name.split('\0')[0];
				} else {
					let b = ascii(e, 0, 8).trimEnd(), x = ascii(e, 8, 3).trimEnd();
					if (e[12] & 0x08) b = b.toLowerCase();      // Windows NT's case flags, which mtools writes too
					if (e[12] & 0x10) x = x.toLowerCase();
					name = b + (x ? '.' + x : '');
				}
				lfn = new Map();
				if (e[11] & 0x08 || name === '.' || name === '..') continue;        // the volume label, the dot entries
				out.push({ name, dir: !!(e[11] & 0x10), cluster: u16(e, 26), size: u32(e, 28), time: fromDos(u16(e, 24), u16(e, 22)) });
			}
			return out;
		};
		const files = new Map(), dirs = new Map();
		const walk = async (raw, low, real, depth) => {
			if (depth > 32) throw damaged('the card\'s folders loop');
			for (const e of list(raw)) {
				const ch = chain(e.cluster, real + e.name);
				if (e.dir) {
					dirs.set(low + e.name.toLowerCase(), real + e.name);
					await walk(await bytesOf(pieces(ch)), low + e.name.toLowerCase() + '/', real + e.name + '/', depth + 1);
				} else {
					if (Math.ceil(e.size / cb) !== ch.length) throw damaged(real + e.name + ' is not whole on the card');
					files.set(low + e.name.toLowerCase(), { path: real + e.name, name: e.name, data: e.size ? pieces(ch, e.size) : new Blob([]), size: e.size, time: e.time });
				}
			}
		};
		await walk(await bytesOf(blob.slice(rootAt, dataAt)), '', '', 0);
		return { files, dirs };
	}

	// An .mmc made earlier (the registers are its own) or raw sectors
	// (registers are made for it), as a game that is also a ready card.
	async function readImage(blob, name) {
		if (blob.size % SECTOR || blob.size < 64 * SECTOR) throw new CardError('not-game', 'not a card image');
		let sectors = blob, cid = null, csd = null;
		const last = await bytesOf(blob.slice(blob.size - SECTOR));
		if (ascii(last, 0, 8) === 'NGAGEMMC') {
			sectors = blob.slice(0, blob.size - SECTOR);
			cid = last.slice(16, 31);
			csd = last.slice(32, 47);
		}
		const fat = await readFat(sectors);
		const game = makeGame(stem(name), name, fat.files, fat.dirs, []);
		game.dump = { sectors, cid, csd, trailer: cid ? last : null };
		return game;
	}

	// CRC-64/XZ as Aaru stores it (the digest, most significant byte first),
	// in two 32-bit halves
	let crc64Table = null;
	function crc64(bytes) {
		if (!crc64Table) {
			const hi = new Uint32Array(256), lo = new Uint32Array(256);
			for (let i = 0; i < 256; i++) {
				let h = 0, l = i;
				for (let k = 0; k < 8; k++) {
					const bit = l & 1;
					l = ((l >>> 1) | (h << 31)) >>> 0;
					h >>>= 1;
					if (bit) { h = (h ^ 0xC96C5795) >>> 0; l = (l ^ 0xD7870F42) >>> 0; }
				}
				hi[i] = h;
				lo[i] = l;
			}
			crc64Table = { hi, lo };
		}
		const { hi, lo } = crc64Table;
		let h = 0xFFFFFFFF, l = 0xFFFFFFFF;
		for (let i = 0; i < bytes.length; i++) {
			const k = (l ^ bytes[i]) & 0xFF;
			l = (((l >>> 8) | (h << 24)) ^ lo[k]) >>> 0;
			h = ((h >>> 8) ^ hi[k]) >>> 0;
		}
		h = ~h >>> 0;
		l = ~l >>> 0;
		return [h >>> 24, (h >>> 16) & 255, (h >>> 8) & 255, h & 255, l >>> 24, (l >>> 16) & 255, (l >>> 8) & 255, l & 255];
	}

	// An Aaru dump (AaruFormat 1.x, as tools/mkcard.py reads it): index INDX,
	// data blocks DBLK (raw or LZMA), the user-data table DDT* and the media
	// tags 55 and 56 (the card's CID and CSD). Every stored CRC64 is checked,
	// and the sectors against the dump's own SHA-256 or SHA-1 (block CKSM)
	// or, without one, the SHA-1 of the CICM sidecar that came with it.
	async function readAaru(bytes, name, cicm, arc) {
		if (bytes.length < 96 || bytes[72] !== 1) throw new CardError('unsupported', 'unsupported Aaru version');
		const at = u64(bytes, 80);
		if (ascii(bytes, at, 4) !== 'INDX') throw damaged('the dump has no index');
		const index = [];
		for (let i = 0, p = at + 14; i < u16(bytes, at + 4); i++, p += 14) index.push({ id: ascii(bytes, p, 4), type: u16(bytes, p + 4), at: u64(bytes, p + 6) });
		const stored = (p) => bytes.subarray(p, p + 8);
		const equal = (a, b) => a.every((v, i) => v === b[i]);
		// where a block's stored bytes are, how they are stored and how long they are stored and unpacked
		const where = (p) => (ascii(bytes, p, 4) === 'DBLK' ? { at: p + 36, comp: u16(bytes, p + 6), clen: u32(bytes, p + 12), length: u32(bytes, p + 16) }
			: { at: p + 49, comp: u16(bytes, p + 6), clen: u64(bytes, p + 17), length: u64(bytes, p + 25) });
		// the compressed blocks are unpacked several at once, in one run of 7-Zip
		const unpacked = new Map();
		const unpack = async (positions) => {
			const todo = [...new Set(positions)].map(where).filter((w) => w.comp === 1 && !unpacked.has(w.at));
			if (!todo.length) return;
			const got = await unLzma(arc, todo.map((w) => ({ packed: bytes.subarray(w.at, w.at + w.clen), length: w.length })));
			todo.forEach((w, i) => unpacked.set(w.at, got[i]));
		};
		const payload = (p, comp, clen, length, ccrc, crc, what) => {
			let data;
			if (comp === 0) data = bytes.subarray(p, p + length);
			else if (comp === 1) {
				if (ccrc.some((v) => v) && !equal(crc64(bytes.subarray(p, p + clen)), ccrc)) throw damaged(what + ' of the dump fails its checksum');
				data = unpacked.get(p);
			} else throw new CardError('unsupported', 'unsupported compression method');
			if (!data || data.length !== length || (crc.some((v) => v) && !equal(crc64(data), crc))) throw damaged(what + ' of the dump fails its checksum');
			return data;
		};
		const blocks = new Map();
		const block = (p) => {
			if (!blocks.has(p)) {
				if (ascii(bytes, p, 4) !== 'DBLK') throw damaged('the dump\'s index points at no data block');
				blocks.set(p, { sector: u32(bytes, p + 8), data: payload(p + 36, u16(bytes, p + 6), u32(bytes, p + 12), u32(bytes, p + 16), stored(p + 20), stored(p + 28), 'a block') });
			}
			return blocks.get(p);
		};
		const tag = (type) => {
			const e = index.find((x) => x.id === 'DBLK' && x.type === type);
			return e ? block(e.at).data : null;
		};
		await unpack(index.filter((x) => x.id === 'DBLK' || x.id === 'DDT*').map((x) => x.at));
		const cid = tag(55), csd = tag(56);
		if (!cid || !csd || cid.length < 15 || csd.length < 15) throw new CardError('unsupported', 'the dump has no card registers (CID and CSD)');
		const tables = index.filter((x) => x.id === 'DDT*' && x.type === 1);
		if (tables.length !== 1) throw damaged('the dump has no table of its sectors');
		const t = tables[0].at, shift = bytes[t + 8], count = u64(bytes, t + 9);
		const table = payload(t + 49, u16(bytes, t + 6), u64(bytes, t + 17), u64(bytes, t + 25), stored(t + 33), stored(t + 41), 'the sector table');
		const sectors = new Uint8Array(count * SECTOR);
		const per = 2 ** shift;
		// blocks the table names that the index did not
		const named = [];
		for (let i = 0; i < count; i++) {
			const e = u64(table, 8 * i);
			if (e) named.push(Math.floor(e / per));
		}
		await unpack(named);
		let missing = 0;
		for (let i = 0; i < count; i++) {
			const e = u64(table, 8 * i);
			if (!e) { missing++; continue; }
			const b = block(Math.floor(e / per));
			if (b.sector !== SECTOR) throw new CardError('unsupported', 'a dump with sectors of ' + b.sector + ' bytes');
			const k = (e % per) * SECTOR;
			sectors.set(b.data.subarray(k, k + SECTOR), i * SECTOR);
		}
		const sums = {};
		for (const e of index.filter((x) => x.id === 'CKSM')) {
			let p = e.at + 9;
			for (let i = 0; i < bytes[e.at + 8]; i++) {
				const type = bytes[p], n = u32(bytes, p + 1);
				if (type === 2) sums['SHA-1'] = hex(bytes.subarray(p + 5, p + 5 + n));
				if (type === 3) sums['SHA-256'] = hex(bytes.subarray(p + 5, p + 5 + n));
				p += 5 + n;
			}
		}
		if (!Object.keys(sums).length && cicm) {
			const m = /<ContentChecksums>([\s\S]*?)<\/ContentChecksums>/.exec(cicm);
			const s = m && /<Checksum type="sha1">([0-9a-fA-F]+)<\/Checksum>/.exec(m[1]);
			if (s) sums['SHA-1'] = s[1].toLowerCase();
		}
		const how = sums['SHA-256'] ? 'SHA-256' : sums['SHA-1'] ? 'SHA-1' : null;
		if (how && await digest(sectors, how) !== sums[how]) throw damaged('the dump\'s sectors do not match its checksum');
		const blob = new Blob([sectors]);
		let game;
		try {
			const fat = await readFat(blob);
			game = makeGame(stem(name), name, fat.files, fat.dirs, []);
		} catch (e) {
			if (!(e instanceof CardError)) throw e;
			game = makeGame(stem(name), name, new Map(), new Map(), []);
			game.opaque = true;
		}
		game.size = game.size || sectors.length;
		game.dump = { sectors: blob, cid: cid.slice(0, 15), csd: csd.slice(0, 15) };
		game.notes.push('a card dump' + (how ? ', checked against its ' + how : '') + (missing ? ', ' + missing + ' sectors not dumped' : ''));
		return game;
	}

	// Extras > Apps looks for installed MIDlet suites on the card. Symbian
	// creates the settings and record store itself on first launch.
	// QD MidpInstaller escapes each component using the index in this table.
	// A single unescaped vendor or suite can prevent the whole Apps list opening.
	const midpEscapes = '\\/:*?"<>|.';
	const midpName = (text) => Array.from(text, (c) => {
		const index = midpEscapes.indexOf(c);
		return index >= 0 ? '_0' + index : c === '_' ? '__' : c;
	}).join('');

	async function readJar(blob, name, opts) {
		const java = typeof module !== 'undefined' && module.exports ? require('./j2me.js') : root.NGageJ2ME;
		if (!java) throw new CardError('jar', 'Java game support failed to load');
		let bytes = await bytesOf(blob);
		const fix = java.builds[await digest(bytes, 'SHA-256')];
		if (fix) {
			try {
				bytes = java.rebuild(bytes, fix);
			} catch {
				throw new CardError('jar', 'could not apply the compatibility patch');
			}
			if (await digest(bytes, 'SHA-256') !== fix.output) throw new CardError('jar', 'patched JAR failed verification');
			blob = new Blob([bytes]);
		}
		const { entries } = await arcEntries(opts.arc, bytes, opts.tick, '-ssc-', 'META-INF/MANIFEST.MF');
		const manifest = entries.find((e) => e.path.toLowerCase() === 'meta-inf/manifest.mf');
		if (!manifest) throw new CardError('jar', 'missing META-INF/MANIFEST.MF');
		// Unfold continued lines in the main section, ignoring per-file digests.
		const main = (await manifest.data.text()).replace(/\r\n?/g, '\n').split('\n\n', 1)[0].replace(/\n /g, '');
		const fields = new Map([...main.matchAll(/^([\w-]+):[ \t]*(.*)$/gm)].map(([, k, v]) => [k.toLowerCase(), v.trim()]));
		const title = fields.get('midlet-name'), vendor = fields.get('midlet-vendor'), version = fields.get('midlet-version');
		if (!title || !vendor || !version || !fields.get('midlet-1')) throw new CardError('jar', 'incomplete MIDlet manifest');

		// Apps also uses the descriptor's title as a filename. Escape the
		// installation path and keep a usable title in the JAD, leaving
		// the manifest and the MIDlet entry points inside the JAR alone.
		const label = /[\x00-\x1f"*/:<>?\\|]/.test(title)
			? title.replace(/[\x00-\x1f"*/:<>?\\|]+/g, ' ').replace(/ +/g, ' ').trim() || 'Game' : title;
		const base = midpName(label);
		const dir = 'System/midp/' + midpName(vendor) + '/untrusted/' + base + '/' + midpName(version) + '/';
		const descriptor = label === title ? main : main.replace(/^MIDlet-Name:.*$/gim, () => 'MIDlet-Name: ' + label);
		const jad = descriptor.replace(/^MIDlet-Jar-(Size|URL):.*\n?/gim, '').trim()
			+ '\nMIDlet-Jar-Size: ' + blob.size + '\nMIDlet-Jar-URL: ' + base + '.jar\n';
		const file = (leaf, data = new Blob()) => ({ path: dir + leaf, data });
		const game = gameFromRoot(intake([
			file(base + '.jar', blob), file(base + '.jad', new Blob([jad])),
			file('StartInstallFile.midp'), file('CompleteInstallFile.midp'),
		]), title, name);
		game.notes.push('Java game · ' + (fix ? 'N-Gage compatibility patch applied' : 'JAR unchanged'));
		return game;
	}

	// ------------------------------------------------- reading what was dropped

	function sniff(h, name) {
		const s = ascii(h, 0, 8);
		if (s === 'AARUFRMT' || s === 'DICMFRMT') return 'aaru';
		if (s.startsWith('Rar!\x1a\x07')) return 'arc';
		if (h[0] === 0x37 && h[1] === 0x7A && h[2] === 0xBC && h[3] === 0xAF && h[4] === 0x27 && h[5] === 0x1C) return 'arc';
		if (h[0] === 0x50 && h[1] === 0x4B && ((h[2] === 3 && h[3] === 4) || (h[2] === 5 && h[3] === 6))) return extOf(name) === 'jar' ? 'jar' : 'arc';
		if (s.startsWith('NGPK') || extOf(name) === 'blz') return 'blz';
		if (extOf(name) === 'sis' || (h.length >= 12 && u32(h, 8) === 0x10000419)) return 'sis';
		return 'image';
	}

	// One dropped file: adds its games to out.games and what could not be
	// used to out.problems.
	async function readFile(out, blob, name, opts, depth, cicm) {
		try {
			const kind = sniff(await bytesOf(blob.slice(0, 16)), name);
			if (kind === 'blz') throw new CardError('blz', 'a BLZ package');
			if (kind === 'sis') throw new CardError('sis', 'a SIS installer');
			if (kind === 'image') {
				out.games.push(await readImage(blob, name));
				return;
			}
			if (blob.size > ARCHIVE_MAX) throw new CardError('too-large', 'archive exceeds the 512 MiB limit');
			if (kind === 'aaru') {
				out.games.push(await readAaru(await bytesOf(blob), name, cicm, opts.arc));
				return;
			}
			if (!opts.arc) throw new CardError('unsupported', '7-Zip failed to load');
			if (kind === 'jar') {
				out.games.push(await readJar(blob, name, opts));
				return;
			}
			const got = await arcEntries(opts.arc, await bytesOf(blob), opts.tick);
			await readEntries(out, got.entries, got.dirs, stem(name), name, opts, depth + 1);
		} catch (e) {
			if (!(e instanceof CardError)) throw e;
			out.problems.push({ name, error: e });
		}
	}

	// A folder's or an archive's files: the card roots in it are games. With
	// none, the archives, dumps and images in it are read, each as dropped
	// by itself.
	async function readEntries(out, entries, dirs, name, from, opts, depth) {
		const top = intake(entries, dirs);
		const roots = findRoots(top, [], []);
		const filesIn = (n) => n.files.size + [...n.dirs.values()].reduce((s, d) => s + filesIn(d), 0);
		// A collection can contain both card folders and loose JARs. Never
		// reinstall a JAR that's already part of a card's filesystem.
		const inside = entries.filter((e) => {
			if (!INSIDE.has(extOf(e.path)) || baseName(e.path).startsWith('._')) return false;
			const parts = e.path.toLowerCase().split(/[\\/]/).filter((s) => s && s !== '.');
			if (parts.some((p) => p === '..' || JUNK_DIRS.has(p))) return false;
			return !roots.length || (extOf(e.path) === 'jar' && !roots.some((r) => r.path.every((p, i) => parts[i] === p.toLowerCase())));
		});
		const beside = filesIn(top) - roots.reduce((s, r) => s + filesIn(r.node), 0) - inside.length;
		for (const r of roots) {
			const title = r.path.length ? r.path[r.path.length - 1] : name;
			try {
				const game = gameFromRoot(r.node, title, from);
				if (beside > 0 && roots.length === 1) game.notes.push(beside + (beside === 1 ? ' file' : ' files') + ' beside the game\'s folder left out');
				out.games.push(game);
			} catch (e) {
				if (!(e instanceof CardError)) throw e;
				out.problems.push({ name: title, error: e });
			}
		}
		if (!inside.length) {
			if (roots.length) return;
			out.problems.push({ name: from, error: new CardError('no-system', 'no System folder') });
			return;
		}
		if (depth > 1) {
			out.problems.push({ name: from, error: new CardError('unsupported', 'too many nested archives') });
			return;
		}
		const sidecars = new Map(entries.filter((e) => extOf(e.path) === 'cid').map((e) => [e.path.toLowerCase(), e.data]));
		for (const e of inside.sort((a, b) => (a.path < b.path ? -1 : 1))) {
			let cicm = null;
			if (extOf(e.path) === 'aaruf') {
				const side = entries.find((x) => x.path.toLowerCase() === e.path.toLowerCase().replace(/\.aaruf$/, '.cicm.xml'));
				if (side) cicm = new TextDecoder().decode(await bytesOf(side.data));
			}
			const before = out.problems.length;
			const index = out.games.length;
			await readFile(out, e.data, baseName(e.path), opts, depth, cicm);
			const cidFile = sidecars.get(e.path.toLowerCase() + '.cid');
			if (cidFile && out.games.length === index + 1) out.games[index].cidFile = cidFile;
			for (const p of out.problems.slice(before)) p.name += ' in ' + from;
		}
	}

	const options = (opts) => Object.assign({ arc: null, tick: async () => {} }, opts || {});

	// Takes a dropped file (a File or Blob) and its name. opts: { arc (from
	// loadArc), tick (called with the part done) }.
	// Returns { games, problems: [{ name, error (a CardError) }] }.
	async function read(source, name, opts) {
		const out = { games: [], problems: [] };
		await readFile(out, source, name, options(opts), 0, null);
		return identifyCards(out, opts?.cid);
	}

	// The same for a dropped folder: entries [{ path, data, time }] with paths
	// from the folder's own name on, and dirs [path] (so that empty folders
	// are kept).
	async function readFolder(entries, dirs, name, opts) {
		const out = { games: [], problems: [] };
		await readEntries(out, entries, dirs, name, name, options(opts), 0);
		return identifyCards(out, opts?.cid);
	}

	// ------------------------------------------------- several games on one card

	// The header of a Symbian (EKA1) program or library: build time, export
	// count, and the libraries it imports with the ordinals it uses.
	function e32(d) {
		const v = new DataView(d.buffer, d.byteOffset, d.byteLength), u = (o) => v.getUint32(o, true);
		if (d.length < 0x7C || ascii(d, 0x10, 4) !== 'EPOC') return null;
		const e = { time: v.getBigUint64(0x24, true), version: u(0x20), exports: u(0x5C), imports: [] };
		const codeSize = u(0x30), refs = u(0x54), codeAt = u(0x64), importAt = u(0x6C);
		if (codeAt + codeSize > d.length || (refs && !(importAt > 0 && importAt < d.length - 4))) return null;
		let p = importAt + 4;
		for (let i = 0; i < refs && importAt; i++) {
			if (p + 8 > d.length) return null;
			const nameAt = importAt + u(p), n = u(p + 4);
			p += 8;
			if (p + 4 * n > d.length || nameAt >= d.length) return null;
			let top = 0;
			for (let k = 0; k < n; k++) {
				const word = codeAt + u(p + 4 * k);
				if (word + 4 <= d.length) top = Math.max(top, u(word));
			}
			p += 4 * n;
			let end = nameAt;
			while (end < d.length && d[end]) end++;
			e.imports.push({ name: ascii(d, nameAt, end - nameAt), top });
		}
		return e;
	}
	// 'GAMECOMMS[1000xxxx].DLL' -> 'gamecomms.dll'
	const libName = (name) => name.toLowerCase().replace(/\[[^\]]*\]/, '');
	const versionOf = (e) => (e.version >>> 24) + '.' + String((e.version >>> 16) & 0xFF).padStart(2, '0') + '(' + (e.version & 0xFFFF) + ')';

	// What a shared card needs to know of a game: its programs and libraries.
	async function analyse(g) {
		if (g.img) return;
		const img = new Map();
		for (const [low, f] of g.files) {
			if (!low.startsWith('system/') || f.size < 0x7C) continue;
			if (ascii(await bytesOf(f.data.slice(0x10, 0x14)), 0, 4) !== 'EPOC') continue;
			const e = e32(await bytesOf(f.data));
			if (e) img.set(low, e);
		}
		g.nlibs = [...g.files.keys()].filter((low) => low.startsWith('system/libs/')).length;
		g.img = img;
	}

	async function sumOf(g, low) {
		if (!g.sums.has(low)) g.sums.set(low, await digest(await bytesOf(g.files.get(low).data), 'SHA-1'));
		return g.sums.get(low);
	}
	const same = async (a, la, b, lb) => a.files.get(la).size === b.files.get(lb).size && await sumOf(a, la) === await sumOf(b, lb);
	// where a program in the folder of `importer` finds a library: beside itself, then in System/Libs
	const resolve = (has, importer, dll) => {
		const here = importer.slice(0, importer.lastIndexOf('/') + 1) + dll;
		if (has(here)) return here;
		return has('system/libs/' + dll) ? 'system/libs/' + dll : null;
	};

	// The files of one card for these games: { files: [{ path, data, size,
	// time }], dirs: [path], notes }. One game keeps everything it has.
	// Several are merged as build/cards' card with every game was (see the
	// top of this file); games that cannot share a card throw 'clash'.
	async function merge(games) {
		if (games.length === 1) return { files: [...games[0].files.values()], dirs: [...games[0].dirs.values()], notes: [] };
		const clash = (what) => new CardError('clash', what);
		const notes = [];
		const own = new Map();          // game -> its files without the card root's
		for (const g of games) {
			if (g.needsOwnCard) throw clash(g.name + ' needs its own card ID');
			if (g.opaque) throw clash(g.name + ' has an unreadable filesystem');
			await analyse(g);
			own.set(g, new Set([...g.files.keys()].filter((low) => low.includes('/'))));
			if (g.rootFiles.length) notes.push(g.name + ': ' + g.rootFiles.join(', ') + ' omitted from the card root');
		}
		const owner = new Map();
		for (const g of games) {
			for (const [app, spelled] of g.apps) {
				if (owner.has(app)) throw clash(owner.get(app).name + ' and ' + g.name + ' both use the folder System/Apps/' + spelled);
				owner.set(app, g);
			}
		}
		const having = new Map();
		for (const g of games) {
			for (const low of own.get(g)) {
				if (!having.has(low)) having.set(low, []);
				having.get(low).push(g);
			}
		}
		const shared = new Map();       // lower path -> [game, lower path in it]
		for (const low of [...having.keys()].sort()) {
			const gs = having.get(low);
			const groups = new Map();
			if (gs.length > 1) {
				for (const g of gs) {
					const key = g.files.get(low).size + ':' + await sumOf(g, low);
					if (!groups.has(key)) groups.set(key, []);
					groups.get(key).push(g);
				}
			}
			if (groups.size <= 1) {
				shared.set(low, [gs[0], low]);
				continue;
			}
			if (!SHAREABLE.some((p) => low.startsWith(p)))
				throw clash(gs.map((g) => g.name).join(' and ') + ' have different files named ' + gs[0].files.get(low).path);
			// the newest build; among equals the one with the most exports, then the game with the most libraries
			let best = null;
			for (const ggs of groups.values()) {
				const e = ggs[0].img.get(low);
				const key = [e ? e.time : 0n, e ? e.exports : 0, Math.max(...ggs.map((g) => g.nlibs))];
				if (!best || key[0] > best.key[0] || (key[0] === best.key[0] && (key[1] > best.key[1] || (key[1] === best.key[1] && key[2] > best.key[2])))) best = { key, ggs };
			}
			const winner = best.ggs.reduce((a, b) => (b.nlibs > a.nlibs ? b : a));
			shared.set(low, [winner, low]);
			const e = winner.img.get(low);
			notes.push(winner.files.get(low).name + ': ' + groups.size + ' builds in ' + gs.length + ' games, ' + winner.name + '\'s is the shared one' + (e ? ' (' + versionOf(e) + ')' : ''));
		}
		const sharedIs = async (g, low) => { const [sg, sl] = shared.get(low); return sg === g || await same(sg, sl, g, low); };

		// a game's own build of a library beside the program that imports it
		const priv = new Map();         // lower path -> [game, lower path in it]
		for (const g of games) {
			const has = (low) => own.get(g).has(low);
			const given = [];
			for (const prog of [...g.img.keys()].filter((low) => low.startsWith('system/apps/')).sort()) {
				const deps = new Map(), todo = [prog];
				while (todo.length) {
					const cur = todo.pop();
					if (deps.has(cur)) continue;
					deps.set(cur, new Set());
					for (const im of g.img.get(cur).imports) {
						const target = resolve(has, cur, libName(im.name));
						if (target === null || !g.img.has(target)) continue;
						deps.get(cur).add(target);
						todo.push(target);
					}
				}
				const libs = [...deps.keys()].filter((low) => low.startsWith('system/libs/') && low.split('/').length === 3);
				const dirty = new Set();
				for (const low of libs) if (!(await sharedIs(g, low))) dirty.add(low);
				for (let grew = true; grew;) {
					grew = false;
					for (const low of libs) {
						if (!dirty.has(low) && [...deps.get(low)].some((d) => dirty.has(d))) {
							dirty.add(low);
							grew = true;
						}
					}
				}
				const folder = prog.slice(0, prog.lastIndexOf('/') + 1);
				for (const low of [...dirty].sort()) {
					const dest = folder + low.slice(low.lastIndexOf('/') + 1);
					if (shared.has(dest)) throw clash(g.name + ' needs its own ' + g.files.get(low).name + ' beside its program, where another file of that name is');
					if (priv.has(dest)) {
						const [pg, pl] = priv.get(dest);
						if (!(await same(pg, pl, g, low))) throw clash(g.name + ' needs two builds of ' + g.files.get(low).name + ' beside its program');
					} else {
						priv.set(dest, [g, low]);
						given.push(g.files.get(low).name);
					}
				}
			}
			if (given.length) notes.push(g.name + ': installed ' + given.join(', ') + ' beside its program');
		}

		// every program must find on the shared card the files its own card gave it
		const all = new Map([...shared, ...priv]);
		const onCard = (low) => all.has(low);
		for (const g of games) {
			const has = (low) => own.get(g).has(low);
			for (const prog of [...g.img.keys()].filter((low) => low.startsWith('system/apps/')).sort()) {
				const todo = [[prog, prog]], seen = new Set();
				while (todo.length) {
					const [mine, there] = todo.pop();
					if (seen.has(mine + '\n' + there)) continue;
					seen.add(mine + '\n' + there);
					const [cg, cl] = all.get(there);
					if (!(cg === g && cl === mine) && !(await same(cg, cl, g, mine))) throw clash(g.name + ' would find another build of ' + g.files.get(mine).name + ' on the shared card');
					for (const im of g.img.get(mine).imports) {
						const dll = libName(im.name);
						const a = resolve(has, mine, dll), b = resolve(onCard, there, dll);
						if (a === null) {
							// the game came without this library: here it finds another game's
							if (b !== null) {
								const [lg, ll] = all.get(b);
								const e = lg.img.get(ll);
								notes.push(g.name + ': came without ' + dll + ' and finds ' + lg.name + '\'s here'
									+ (e && im.top > e.exports ? ', which has fewer functions than it uses' : ''));
							}
							continue;
						}
						if (b === null) throw clash(g.name + ' would not find ' + dll + ' on the shared card');
						if (g.img.has(a)) todo.push([a, b]);
					}
				}
			}
		}

		// spellings: System, Apps, Libs, Programs and Data at the top two levels, otherwise the first game's
		const spelled = new Map();
		const spell = (lows, reals) => lows.map((part, i) => {
			const cur = lows.slice(0, i + 1).join('/');
			if (!spelled.has(cur)) spelled.set(cur, (i < 2 && CANON[part]) || (reals ? reals[i] : part));
			return spelled.get(cur);
		});
		const files = [];
		for (const low of [...shared.keys()].sort()) {
			const [g, l] = shared.get(low);
			const f = g.files.get(l), real = f.path.split('/');
			files.push({ path: [...spell(low.split('/').slice(0, -1), real.slice(0, -1)), f.name].join('/'), data: f.data, size: f.size, time: f.time });
		}
		for (const g of games) for (const [low, real] of g.dirs) spell(low.split('/'), real.split('/'));
		for (const low of [...priv.keys()].sort()) {
			const [g, l] = priv.get(low);
			const f = g.files.get(l);
			files.push({ path: [...spell(low.split('/').slice(0, -1), null), f.name].join('/'), data: f.data, size: f.size, time: f.time });
		}
		const dirs = [...spelled.keys()].map((low) => spell(low.split('/'), null).join('/'));
		return { files, dirs, notes: [...new Set(notes)] };
	}

	// ------------------------------------------------- the card

	function geometry([mb, heads, mult, spc], exact) {
		const blockSize = readBlockSize(mb * 1048576);
		const sectors = exact || (C_SIZE + 1) * 2 ** (mult + 2) * blockSize / SECTOR;
		const total = Math.floor(sectors / (heads * SPT)) * heads * SPT - PART_START;     // the partition ends on a cylinder
		for (const bits of [12, 16]) {
			let fatSize = 1, clusters;
			for (;;) {
				clusters = Math.floor((total - RESERVED - NFATS * fatSize - ROOT_SECTORS) / spc);
				const need = Math.ceil((clusters + 2) * bits / (8 * SECTOR));
				if (need <= fatSize) break;
				fatSize = need;
			}
			if ((bits === 12 && clusters < 4085) || (bits === 16 && clusters >= 4085 && clusters < 65525))
				return { mb, heads, mult, spc, blockSize, sectors, total, bits, fatSize, clusters, data: RESERVED + NFATS * fatSize + ROOT_SECTORS };
		}
		throw new Error('no FAT layout for ' + mb + ' MB');
	}

	// a name's 8.3 form when it has one as it is: in one case a part, which
	// the entry's case flags keep (as Windows and mtools write them)
	const SHORT = /^[A-Z0-9!#$%&'()\-@^_`{}~]+$/;
	function plain83(name) {
		const dot = name.lastIndexOf('.');
		const base = dot < 0 ? name : name.slice(0, dot), ext = dot < 0 ? '' : name.slice(dot + 1);
		if (!base || base.length > 8 || ext.length > 3 || (dot >= 0 && !ext)) return null;
		const lower = (s) => {
			if (s && !SHORT.test(s.toUpperCase())) return -1;
			return s === s.toUpperCase() ? 0 : s === s.toLowerCase() ? 1 : -1;
		};
		const b = lower(base), e = lower(ext);
		if (b < 0 || e < 0) return null;
		return { short: base.toUpperCase().padEnd(8) + ext.toUpperCase().padEnd(3), flags: (b ? 0x08 : 0) | (e ? 0x10 : 0) };
	}
	// the 8.3 entry behind a long name
	function alias(name, taken) {
		let lossy = false;
		const clean = (s) => {
			let o = '';
			for (const ch of s.toUpperCase()) {
				if (ch === ' ' || ch === '.') lossy = true;
				else if (SHORT.test(ch)) o += ch;
				else { o += '_'; lossy = true; }
			}
			return o;
		};
		const dot = name.lastIndexOf('.');
		let base = clean(dot > 0 ? name.slice(0, dot) : name), ext = dot > 0 ? clean(name.slice(dot + 1)) : '';
		if (base.length > 8 || ext.length > 3 || !base) lossy = true;
		base = base.slice(0, 8) || '_';
		ext = ext.slice(0, 3);
		const full = (b) => b.padEnd(8) + ext.padEnd(3);
		if (!lossy && !taken.has(full(base))) return full(base);
		for (let n = 1; ; n++) {
			const s = full(base.slice(0, 8 - String(n).length - 1) + '~' + n);
			if (!taken.has(s)) return s;
		}
	}

	const LFN_AT = [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30];
	const byName = (a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0);

	// A FAT card with these files, laid out as tools/mkcard.py's are (and
	// the retail cards): a partition table with one partition at sector 32
	// that ends on a cylinder, FAT12 (16 MB) or FAT16, one reserved sector,
	// two FATs, 512 root entries, long names where a name needs one. Every
	// folder and file is in one piece, folders first. Returns the sectors as
	// Blob parts and the layout.
	// size: the card's sectors when it must be exactly that large
	function fatCard(files, dirs, stamp, size) {
		const top = { name: '', kids: new Map(), files: [], parent: null };
		const dirAt = (parts) => {
			let n = top;
			for (const s of parts) {
				const key = s.toLowerCase();
				if (!n.kids.has(key)) n.kids.set(key, { name: s, kids: new Map(), files: [], parent: n });
				n = n.kids.get(key);
			}
			return n;
		};
		for (const d of dirs) dirAt(d.split('/'));
		for (const f of files) {
			const parts = f.path.split('/');
			dirAt(parts.slice(0, -1)).files.push({ name: parts[parts.length - 1], data: f.data, size: f.size, time: f.time });
		}
		// each folder's entries: its folders, then its files, in name order
		const order = [];
		for (let q = [top]; q.length;) {
			const n = q.shift();
			order.push(n);
			n.items = [...[...n.kids.values()].sort(byName).map((d) => ({ name: d.name, dir: d })), ...n.files.sort(byName).map((f) => ({ name: f.name, file: f }))];
			const taken = new Set();
			for (const it of n.items) {
				const p = plain83(it.name);
				if (p) { it.short = p.short; it.flags = p.flags; it.long = false; taken.add(p.short); }
			}
			for (const it of n.items) {
				if (it.short) continue;
				it.short = alias(it.name, taken);
				it.flags = 0;
				it.long = true;
				taken.add(it.short);
			}
			n.count = (n.parent ? 2 : 0) + n.items.reduce((s, it) => s + 1 + (it.long ? Math.ceil(it.name.length / 13) : 0), 0);
			q.push(...n.items.filter((it) => it.dir).map((it) => it.dir));
		}
		if (top.count > ROOT_ENTRIES) throw new CardError('too-big', 'too many files in the root directory');
		const content = files.reduce((s, f) => s + f.size, 0);
		let g = null, cb = 0, need = 0;
		const mb = Math.ceil(size / 2048), row = SIZES.find((r) => r[0] >= mb);
		for (const r of size ? [8, 4, 2, 1].map((spc) => [mb, row[1], row[2], spc]) : SIZES) {
			g = geometry(r, size);
			cb = g.spc * SECTOR;
			need = files.reduce((s, f) => s + Math.ceil(f.size / cb), 0) + order.slice(1).reduce((s, n) => s + Math.max(1, Math.ceil(n.count * 32 / cb)), 0);
			if (g.clusters - need >= (size ? 0 : Math.ceil(FREE / cb))) break;
			g = null;
		}
		if (!g) throw new CardError('too-big', Math.ceil(content / 1048576) + ' MB of files, and the ' + (size ? 'original card holds ' + mb + ' MB' : 'largest card is 2 GB'));

		// clusters: the folders, then the files, each in one run
		let nextCluster = 2;
		for (const n of order.slice(1)) {
			n.cluster = nextCluster;
			n.clusters = Math.max(1, Math.ceil(n.count * 32 / cb));
			nextCluster += n.clusters;
		}
		const inOrder = [];
		for (const n of order) {
			for (const it of n.items) {
				if (!it.file) continue;
				it.file.clusters = Math.ceil(it.file.size / cb);
				it.file.cluster = it.file.clusters ? nextCluster : 0;
				nextCluster += it.file.clusters;
				inOrder.push(it.file);
			}
		}
		const fat = new Uint8Array(g.fatSize * SECTOR);
		const setFat = (c, v) => {
			if (g.bits === 16) { fat[2 * c] = v & 0xFF; fat[2 * c + 1] = v >> 8; return; }
			const o = (c * 3) >> 1;
			if (c & 1) { fat[o] = (fat[o] & 0x0F) | ((v << 4) & 0xF0); fat[o + 1] = (v >> 4) & 0xFF; }
			else { fat[o] = v & 0xFF; fat[o + 1] = (fat[o + 1] & 0xF0) | ((v >> 8) & 0x0F); }
		};
		const last = g.bits === 16 ? 0xFFFF : 0xFFF;
		setFat(0, last & (0xFF00 | MEDIA));
		setFat(1, last);
		const run = (first, n) => { for (let i = 0; i < n; i++) setFat(first + i, i === n - 1 ? last : first + i + 1); };
		for (const n of order.slice(1)) run(n.cluster, n.clusters);
		for (const f of inOrder) run(f.cluster, f.clusters);

		const [stampDate, stampTime] = dosTime(stamp);
		const entry = (buf, at, short, attr, flags, cluster, size, date, time) => {
			for (let i = 0; i < 11; i++) buf[at + i] = short.charCodeAt(i);
			buf[at + 11] = attr;
			buf[at + 12] = flags;
			const w = (o, v) => { buf[at + o] = v & 0xFF; buf[at + o + 1] = (v >> 8) & 0xFF; };
			w(14, time); w(16, date); w(18, date); w(22, time); w(24, date); w(26, cluster);
			w(28, size & 0xFFFF); w(30, Math.floor(size / 65536));
		};
		const folderBytes = (n) => {
			const buf = new Uint8Array(n.parent ? n.clusters * cb : ROOT_ENTRIES * 32);
			let at = 0;
			if (n.parent) {
				entry(buf, 0, '.'.padEnd(11), 0x10, 0, n.cluster, 0, stampDate, stampTime);
				entry(buf, 32, '..'.padEnd(11), 0x10, 0, n.parent.parent ? n.parent.cluster : 0, 0, stampDate, stampTime);
				at = 64;
			}
			for (const it of n.items) {
				if (it.long) {
					let sum = 0;
					for (let i = 0; i < 11; i++) sum = (((sum & 1) << 7) + (sum >> 1) + it.short.charCodeAt(i)) & 0xFF;
					const len = it.name.length, count = Math.ceil(len / 13);
					for (let seq = count; seq >= 1; seq--, at += 32) {
						buf[at] = seq | (seq === count ? 0x40 : 0);
						buf[at + 11] = 0x0F;
						buf[at + 13] = sum;
						for (let k = 0; k < 13; k++) {
							const i = (seq - 1) * 13 + k;
							const c = i < len ? it.name.charCodeAt(i) : i === len ? 0 : 0xFFFF;
							buf[at + LFN_AT[k]] = c & 0xFF;
							buf[at + LFN_AT[k] + 1] = c >> 8;
						}
					}
				}
				if (it.dir) entry(buf, at, it.short, 0x10, it.flags, it.dir.cluster, 0, stampDate, stampTime);
				else {
					const [d, t] = dosTime(it.file.time);
					entry(buf, at, it.short, 0x20, it.flags, it.file.cluster, it.file.size, d, t);
				}
				at += 32;
			}
			return buf;
		};

		// the sectors before the first cluster: partition table, boot sector, the FATs, the root
		const head = new Uint8Array((PART_START + g.data) * SECTOR);
		const chs = (lba) => {
			const c = Math.floor(lba / (g.heads * SPT));
			return c > 1023 ? [254, 0xFF, 0xFF] : [Math.floor(lba / SPT) % g.heads, (lba % SPT + 1) | ((c >> 2) & 0xC0), c & 0xFF];
		};
		const v = new DataView(head.buffer);
		const big = g.total >= 0x10000;
		head.set([0x80, ...chs(PART_START), g.bits === 12 ? 0x01 : big ? 0x06 : 0x04, ...chs(PART_START + g.total - 1)], 446);
		v.setUint32(454, PART_START, true);
		v.setUint32(458, g.total, true);
		head.set([0x55, 0xAA], 510);
		const b = PART_START * SECTOR;
		head.set([0xEB, 0x3C, 0x90], b);
		head.set(utf8('MSWIN4.1'), b + 3);
		v.setUint16(b + 11, SECTOR, true);
		head[b + 13] = g.spc;
		v.setUint16(b + 14, RESERVED, true);
		head[b + 16] = NFATS;
		v.setUint16(b + 17, ROOT_ENTRIES, true);
		v.setUint16(b + 19, big ? 0 : g.total, true);
		head[b + 21] = MEDIA;
		v.setUint16(b + 22, g.fatSize, true);
		v.setUint16(b + 24, SPT, true);
		v.setUint16(b + 26, g.heads, true);
		v.setUint32(b + 28, PART_START, true);
		v.setUint32(b + 32, big ? g.total : 0, true);
		head.set([0x80, 0, 0x29, 0, 0, 0, 0], b + 36);
		head.set(utf8('NO NAME    ' + (g.bits === 12 ? 'FAT12   ' : 'FAT16   ')), b + 43);
		head.set([0x55, 0xAA], b + 510);
		for (let i = 0; i < NFATS; i++) head.set(fat, b + (RESERVED + i * g.fatSize) * SECTOR);
		head.set(folderBytes(top), b + (RESERVED + NFATS * g.fatSize) * SECTOR);

		const parts = [head, ...order.slice(1).map(folderBytes)];
		let bytes = parts.reduce((s, p) => s + p.length, 0);
		const zeros = new Blob([new Uint8Array(1 << 20)]);
		const gap = (n) => {
			bytes += n;
			for (; n > 0; n -= zeros.size) parts.push(n >= zeros.size ? zeros : zeros.slice(0, n));
		};
		for (const f of inOrder) {
			if (!f.size) continue;
			parts.push(f.data);
			bytes += f.size;
			gap(f.clusters * cb - f.size);
		}
		gap(g.sectors * SECTOR - bytes);
		return { parts, mb: g.mb, mult: g.mult, blockSize: g.blockSize, files: files.length, content, free: (g.clusters - need) * cb };
	}

	// Registers for a card made here. CID: maker and application 0, the
	// product name from the card's name, serial number its CRC-32, the date
	// the newest file's month. Cracked games do not check it.
	function madeCid(name, stamp) {
		const pnm = (name.toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 6) || 'NGAGE').padEnd(6);
		const d = new Date(stamp), year = Math.min(Math.max(d.getFullYear(), 1997), 2012), serial = crc32(utf8(name));
		return [0, 0, 0, ...utf8(pnm), 0x10, serial >>> 24, (serial >>> 16) & 255, (serial >>> 8) & 255, serial & 255, ((d.getMonth() + 1) << 4) | (year - 1997)];
	}
	function isGeneratedCid(cid) {
		return !cid[0] && !cid[1] && !cid[2] && cid[9] === 0x10 && /^[A-Z0-9]+ *$/.test(ascii(cid, 3, 6));
	}
	// CSD: the SonicN retail card's, made writable (as an ordinary card of
	// the time), with this capacity: (cSize + 1) x 2^(mult + 2) blocks
	function madeCsd(mult, cSize, blockSize) {
		const c = RETAIL_CSD.slice();
		c[1] = 0x0F; c[2] = 0x00;                         // TAAC 10 ms, NSAC 0
		c[4] = 0x01; c[5] = 0x70 | Math.log2(blockSize);  // CCC 0x017, READ_BL_LEN
		if (blockSize === 1024) c[6] &= ~0x20;             // no reads across a native block boundary
		c[6] = (c[6] & 0xFC) | (cSize >> 10);
		c[7] = (cSize >> 2) & 0xFF;
		c[8] = (c[8] & 0x3F) | ((cSize & 3) << 6);
		c[9] = (c[9] & 0xFC) | ((mult >> 1) & 3);
		c[10] = (c[10] & 0x7F) | ((mult & 1) << 7);
		c[12] = (c[12] & 0xE0) | (2 << 2) | 0b10;         // R2W_FACTOR 2, WRITE_BL_LEN 9
		c[13] = (c[13] & 0x3F) | 0x40;
		c[14] &= ~0x30;                                   // no write protection
		return c;
	}
	// madeCsd's TAAC, NSAC and command classes, which no retail card has together
	const isMadeCsd = (c) => c[1] === 0x0F && !c[2] && c[4] === 0x01 && (c[5] & 0xF0) === 0x70;
	const csdSectors = (c) => ((((c[6] & 3) << 10) | (c[7] << 2) | (c[8] >> 6)) + 1) * 2 ** ((((c[9] & 3) << 1) | (c[10] >> 7)) + 2 + (c[5] & 15) - 9);
	function sidecar(cid, csd) {
		const s = new Uint8Array(SECTOR);
		s.set(utf8('NGAGEMMC'), 0);
		s[8] = 1;
		s.set(withCrc(cid), 16);
		s.set(withCrc(csd), 32);
		s.set(OCR, 48);
		return s;
	}

	// The card for these games. Returns { blob (the .mmc), save (a file
	// name), name, mb, files, content, free (bytes, null for a card kept as
	// read), kept (a dump or image as it was read), notes }.
	async function make(games, title) {
		if (!games.length) throw new CardError('not-game', 'no games');
		const one = games.length === 1 ? games[0] : null;
		const name = title || (one ? one.name : 'N-Gage games');
		const save = (one ? slug(name) : 'games') + '.mmc';
		if (one && one.dump) {
			const d = one.dump;
			let csd = d.csd;
			const notes = [];
			if (!csd) {
				// registers for raw sectors: the capacity as the core takes it for an image without them
				if (d.sectors.size > 2 ** 31) throw new CardError('too-big', 'image exceeds 2 GB');
				const blockSize = readBlockSize(d.sectors.size);
				const blocks = Math.floor(d.sectors.size / blockSize);
				let mult = 0;
				while (mult < 7 && Math.floor(blocks / 2 ** (mult + 2)) > 4096) mult++;
				const q = Math.floor(blocks / 2 ** (mult + 2));
				csd = madeCsd(mult, q - 1, blockSize);
				notes.push(one.cardId ? 'Generated the CSD for this raw image.' : 'Generated CID and CSD registers for this raw image.');
			}
			// For an existing .mmc, leave every byte outside the CID untouched.
			const trailer = d.trailer?.slice() || sidecar(d.cid || one.cardId || madeCid(name, one.newest), csd);
			if (d.trailer && one.cardId) trailer.set(withCrc(one.cardId), 16);
			return {
				blob: new Blob([d.sectors, trailer]), save, name,
				mb: Math.round(d.sectors.size / 1048576), files: one.files.size, content: one.size, free: null, kept: true, notes,
			};
		}
		const { files, dirs, notes } = await merge(games);
		const stamp = files.reduce((t, f) => Math.max(t, f.time), 0) || NO_TIME;
		const card = fatCard(files, dirs, stamp, one?.csd && csdSectors(one.csd));
		return {
			blob: new Blob([...card.parts, sidecar(one?.cardId || madeCid(name, stamp), one?.csd || madeCsd(card.mult, C_SIZE, card.blockSize))]), save, name,
			mb: card.mb, files: card.files, content: card.content, free: card.free, kept: false, notes,
		};
	}

	// Try the whole shared card once. Only retry one at a time if there is
	// a conflict, keeping the other games together in their original order.
	async function makeCards(games, share) {
		const cards = [], problems = [], names = new Set();
		const shared = new Set(share ? games.filter((g) => !g.needsOwnCard) : []);
		const add = (made, count) => {
			const stem = made.save.slice(0, -4);
			for (let i = 2; names.has(made.save); i++) made.save = stem + '-' + i + '.mmc';
			names.add(made.save);
			cards.push({ ...made, count });
		};
		if (shared.size > 1) {
			try {
				add(await make([...shared]), shared.size);
			} catch (e) {
				if (!(e instanceof CardError)) throw e;
				shared.clear();
				let combined;
				for (const g of games) {
					if (g.needsOwnCard) continue;
					try {
						combined = await make([...shared, g]);
						shared.add(g);
					} catch (reason) {
						if (!(reason instanceof CardError)) throw reason;
					}
				}
				if (combined) add(combined, shared.size);
			}
		} else shared.clear();
		for (const g of games) {
			if (shared.has(g)) continue;
			try {
				const made = await make([g]);
				if (shared.size && !g.needsOwnCard) made.notes.push('Saved separately because it could not share this card.');
				add(made, 1);
			} catch (error) {
				if (!(error instanceof CardError)) throw error;
				problems.push({ name: g.name, error });
			}
		}
		return { cards, problems };
	}

	const api = { read, readFolder, make, makeCards, loadArc, readFat, CardError, slug, SIZES: SIZES.map((r) => r[0]), ARCHIVE_MAX };
	if (typeof module !== 'undefined' && module.exports) module.exports = api;
	else root.NGageCard = api;
})(typeof globalThis !== 'undefined' ? globalThis : this);
