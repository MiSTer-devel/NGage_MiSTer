// SPDX-License-Identifier: GPL-2.0-or-later
//
// Checks web/card.js:
//   node web/test-cards.mjs [GAME...]
// Without arguments it runs on files made here: a card tree goes through a
// zip and a folder onto a card, the card is read back file by file, and
// what must be refused is refused. Each GAME (an archive, a folder, an Aaru
// dump or a card image of real games) is made into a card of its own and
// read back, and with more than one, all of them into one card.
// Where dosfstools and mtools are installed, fsck.fat must find every card
// made here in order and mtools must list it.
// Run `npm ci` in web/ first.
import { readFileSync, writeFileSync, statSync, readdirSync, mkdtempSync, rmSync } from 'node:fs';
import { join, basename, relative, sep, dirname } from 'node:path';
import { tmpdir } from 'node:os';
import { spawnSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';
import { unzipSync } from 'fflate';

const here = dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);
const card = require('./card.js');
const arc = card.loadArc(require('7z-wasm'), readFileSync(join(here, 'node_modules/7z-wasm/7zz.wasm')));
const opts = { arc };

let failed = 0;
const check = (ok, what) => {
	console.log((ok ? 'ok    ' : 'FAIL  ') + what);
	if (!ok) failed++;
};
const bytesOf = async (blob) => new Uint8Array(await blob.arrayBuffer());
const equal = (a, b) => a.length === b.length && a.every((v, i) => v === b[i]);
const tool = (name) => ['/opt/homebrew/sbin', '/usr/sbin', '/sbin', ...(process.env.PATH || '').split(':')].map((d) => join(d, name))
	.find((p) => { try { return statSync(p).isFile(); } catch (e) { return false; } });
const fsck = tool('fsck.fat'), mdir = tool('mdir');
const scratch = mkdtempSync(join(tmpdir(), 'ngage-cards-'));

// A zip of stored members: [[name, bytes], ...], with their CRC-32.
const crc32 = (b) => { let c = 0xFFFFFFFF; for (const v of b) { c ^= v; for (let k = 0; k < 8; k++) c = c & 1 ? (c >>> 1) ^ 0xEDB88320 : c >>> 1; } return (c ^ 0xFFFFFFFF) >>> 0; };
const zip = (members) => {
	const parts = [], dir = [];
	let at = 0;
	const u16 = (n) => [n & 255, n >> 8], u32 = (n) => [n & 255, (n >>> 8) & 255, (n >>> 16) & 255, n >>> 24];
	for (const [name, bytes] of members) {
		const n = Array.from(new TextEncoder().encode(name)), sum = u32(crc32(bytes)), len = u32(bytes.length);
		const local = Uint8Array.from([0x50, 0x4B, 3, 4, 20, 0, 0, 8, 0, 0, 0x21, 0x60, 0x47, 0x31, ...sum, ...len, ...len, ...u16(n.length), 0, 0, ...n]);
		dir.push(Uint8Array.from([0x50, 0x4B, 1, 2, 20, 0, 20, 0, 0, 8, 0, 0, 0x21, 0x60, 0x47, 0x31, ...sum, ...len, ...len, ...u16(n.length), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, ...u32(at), ...n]));
		parts.push(local, bytes);
		at += local.length + bytes.length;
	}
	const size = dir.reduce((s, d) => s + d.length, 0);
	parts.push(...dir, Uint8Array.from([0x50, 0x4B, 5, 6, 0, 0, 0, 0, ...u16(dir.length), ...u16(dir.length), ...u32(size), ...u32(at), 0, 0]));
	return new Blob(parts);
};

// A made card read back: every file the games gave is on it under its name
// with its bytes, nothing else is, and the registers block is in place.
async function readBack(made, want, what) {
	const size = made.blob.size;
	const tail = await bytesOf(made.blob.slice(size - 512));
	const csd = tail.subarray(32, 48);
	const blocks = ((((csd[6] & 3) << 10) | (csd[7] << 2) | (csd[8] >> 6)) + 1) * 2 ** ((((csd[9] & 3) << 1) | (csd[10] >> 7)) + 2);
	check(size % 512 === 0 && new TextDecoder().decode(tail.subarray(0, 8)) === 'NGAGEMMC' && tail[8] === 1,
		what + ': ' + made.save + ', ' + made.mb + ' MB card, ' + size + ' bytes, registers at its end');
	check(made.kept || blocks * 2 ** (csd[5] & 15) === size - 512, what + ': the CSD\'s capacity is the card\'s (' + blocks + ' blocks)');
	const fat = await card.readFat(made.blob.slice(0, size - 512));
	let wrong = [...want.keys()].filter((low) => !fat.files.has(low)).length + [...fat.files.keys()].filter((low) => !want.has(low)).length;
	for (const [low, f] of want) {
		const got = fat.files.get(low);
		if (got && !(got.path === f.path && got.size === f.size && equal(await bytesOf(got.data), await bytesOf(f.data)))) wrong++;
	}
	check(!wrong, what + ': ' + want.size + ' files read back from the card with their names and bytes');
	if (fsck && mdir && size < 300e6) {
		const path = join(scratch, 'card.img');
		const all = await bytesOf(made.blob);
		const start = (all[454] | (all[455] << 8) | (all[456] << 16)) * 512;
		writeFileSync(path, all.subarray(start, size - 512));
		const r = spawnSync(fsck, ['-n', path], { encoding: 'utf8' });
		check(r.status === 0, what + ': fsck.fat finds it in order (' + (r.stdout.trim().split('\n').pop() || '').replace(/^.*: /, '') + ')');
		const m = spawnSync(mdir, ['-/', '-b', '-i', path, '::'], { encoding: 'utf8', env: { ...process.env, MTOOLS_SKIP_CHECK: '1' } });
		const listed = m.stdout.split('\n').filter((l) => l.startsWith('::/') && !l.endsWith('/')).map((l) => l.slice(3).toLowerCase());
		check(m.status === 0 && listed.length === want.size && listed.every((p) => want.has(p)), what + ': mtools lists the same ' + listed.length + ' files');
	}
	return fat;
}
const refused = async (run, code, what) => {
	try {
		const out = await run();
		if (out && out.problems && out.problems.length && !out.games.length) {
			const got = out.problems[0].error.code;
			check(got === code, what + ': refused as "' + got + '", ' + out.problems[0].error.message);
		} else check(false, what + ': accepted');
	} catch (e) {
		check(e instanceof card.CardError && e.code === code, what + ': refused as "' + e.code + '", ' + e.message);
	}
};

// ---------------------------------------------------------------- files made here

const rnd = (n, seed) => { const b = new Uint8Array(n); let s = seed; for (let i = 0; i < n; i++) { s = (s * 1103515245 + 12345) >>> 0; b[i] = s >>> 16; } return b; };
// a Symbian program or library: just enough of the header for the import walk
const e32 = (time, exportsN, imports) => {
	const b = new Uint8Array(0x100 + 64 * imports.length), v = new DataView(b.buffer);
	b.set(new TextEncoder().encode('EPOC'), 0x10);
	v.setUint32(0x24, time, true);
	v.setUint32(0x54, imports.length, true);
	v.setUint32(0x5C, exportsN, true);
	v.setUint32(0x64, 0x7C, true);
	v.setUint32(0x6C, 0x80, true);
	let p = 0x84, names = 4 + 8 * imports.length;
	for (const name of imports) {
		v.setUint32(p, names, true);
		p += 8;
		b.set(new TextEncoder().encode(name + '\0'), 0x80 + names);
		names += name.length + 1;
	}
	return b;
};
// A program with an address table, as a game has it: [[library, [ordinal, ...]], ...]
const program = (libs) => {
	const words = libs.flatMap(([, o]) => o), text = 16, code = 0x7C, at = code + text + 4 * words.length;
	const names = 4 + 8 * libs.length + 4 * words.length, b = new Uint8Array(at + names + libs.reduce((s, [n]) => s + n.length + 1, 0)), v = new DataView(b.buffer);
	b.set(new TextEncoder().encode('EPOC'), 0x10);
	for (const [o, x] of [[0x30, at - code], [0x54, libs.length], [0x60, text], [0x64, code], [0x6C, at]]) v.setUint32(o, x, true);
	words.forEach((x, i) => v.setUint32(code + text + 4 * i, x, true));
	let p = at + 4, n = names;
	for (const [name, ords] of libs) {
		v.setUint32(p, n, true);
		v.setUint32(p + 4, ords.length, true);
		ords.forEach((x, i) => v.setUint32(p + 8 + 4 * i, x, true));
		b.set(new TextEncoder().encode(name), at + n);
		p += 8 + 4 * ords.length;
		n += name.length + 1;
	}
	return b;
};
const tree = (app, libTime, extra) => [
	['System/Apps/' + app + '/' + app + '.app', e32(5, 1, ['GAMECOMMS[10005a3e].DLL'])],
	['System/Apps/' + app + '/' + app + '.rsc', rnd(700, 1)],
	['System/Apps/' + app + '/data/Level One - the long name.dat', rnd(70000, 2)],
	['System/Apps/' + app + '/data/MixedCase.Bin', rnd(4096, 3)],
	['System/Apps/' + app + '/data/empty.dat', new Uint8Array(0)],
	['System/Libs/GameComms.dll', e32(libTime, 55, [])],
	['System/Libs/shared.dll', e32(1, 3, [])],
	...extra,
];
const many = Array.from({ length: 150 }, (_, i) => ['System/Apps/Alpha/many/file number ' + i + '.bin', rnd(100 + i, i)]);
const alpha = tree('Alpha', 10, [['Game.id', rnd(16, 9)], ...many]);
const beta = tree('Beta', 20, [['Nokia.dat', rnd(16, 8)]]);
const wantOf = (g) => new Map([...g.files].map(([low, f]) => [low, f]));

// Exercise the two marker files without distributing any game files. Use
// a synthetic pair with a known CID and compare the complete register, CRC7 included.
{
	const ids = require('./card-ids.json');
	check(Object.entries(ids).every(([key, v]) => /^[a-f0-9]{64}$/.test(key) && v.name && (v.missing ? v.app && !v.cid : /^[a-f0-9]{30}$/.test(v.cid))),
		'card IDs have a SHA-256 key and 15 bytes before CRC7, or name the program known to need one');
	const dat = rnd(20, 15), id = rnd(24, 6);
	const marker = createHash('sha256').update(dat).update(id).digest('hex');
	const files = tree('Test', 1, [['NoKiA.Dat', dat], ['GAME.id', id]]);
	const source = zip(files);
	const read = async (blob, name) => (await card.read(blob, name, opts)).games[0];
	const unknown = await read(source, 'Rayman 3.zip');
	check(!unknown.cardId && !unknown.notes.length, 'a game name alone never selects an ID or causes a warning');
	const old = await bytesOf((await card.make([unknown])).blob);
	old[old.length - 1] = 42; // unrelated field in the existing trailer
	const expected = Buffer.from('070004000b34d818dd0100c40022a623', 'hex');
	ids[marker] = ids['78eabd1a727e436cfa84145c387ece598fedc8f95dfea7345ea8f68104e2a16f'];
	const known = await read(source, 'renamed.zip');
	const fresh = await card.make([known]);
	const cidOf = (card) => bytesOf(card.blob.slice(-496, -480));
	check(known.needsOwnCard && equal(await cidOf(fresh), expected), 'matched ZIP restores the complete CID regardless of filename');
	const entries = files.map(([path, data]) => ({ path: 'Game/' + path, data: new Blob([data]) }));
	const folder = await card.readFolder(entries, [], 'Game', opts);
	check(equal(await cidOf(await card.make(folder.games)), expected), 'folders use the same ID lookup');
	const raw = await read(new Blob([old.subarray(0, -512)]), 'raw.img');
	check(equal(await cidOf(await card.make([raw])), expected), 'raw sectors receive the matching card ID');
	const repair = async (data) => bytesOf((await card.make([await read(new Blob([data]), 'old.mmc')])).blob);
	const repaired = await repair(old);
	old.set(expected, old.length - 496);
	check(equal(repaired, old), 'repair changes only the CID, preserving all sectors and the rest of the trailer');
	check(equal(await repair(repaired), repaired), 'repair is idempotent');
	old.set(Buffer.from('070004000b30180e500100c300388685', 'hex'), old.length - 496);
	check(equal(await repair(old), old), 'an explicit card ID takes precedence over the catalog');
	await refused(() => card.make([known, unknown]), 'clash', 'games requiring their own ID cannot lose it on a shared card');
	const supplied = await card.read(source, 'unlisted.zip', { ...opts, cid: new Blob([Buffer.from('070004000b30180e500100c300388685', 'hex')]) });
	const provided = await cidOf(await card.make(supplied.games));
	check(equal(provided, old.slice(-496, -480)), 'a supplied raw CID takes precedence over a catalog entry');
	const side = await card.read(source, 'source.zip', { ...opts, cid: new Blob(['070004000b30180e500100c300388685\n']) });
	check(equal(await cidOf(await card.make(side.games)), provided), 'mkcard text CID sidecars and binary CIDs agree');
	const packed = await read(zip([['One/game.img', old.subarray(0, -512)], ['Two/game.img.cid', expected],
		['One/game.img.cid', provided]]), 'packed.zip');
	check(equal(await cidOf(await card.make([packed])), provided), 'a zipped image uses only its adjacent CID file');
	const info = new TextEncoder().encode('MMC ID: 00388685-500100c3-0b30180e-07000400\r\n');
	const suppliedZip = await read(zip([...files, ['MmcInfo.txt', info]]), 'dump.zip');
	check(equal(await cidOf(await card.make([suppliedZip])), provided), 'the phone’s MMC ID word order is decoded');
	const named = await read(source, 'dump (MMC-ID 00388685-500100c3-b30180e-7000400).zip');
	const wrapped = await read(zip(files.map(([p, b]) => ['Game/' + p, b])), 'dump [00388685-500100c3-b30180e-7000400].zip');
	check(equal(wrapped.cardId, named.cardId), 'a wrapper folder keeps the single archive’s recorded ID');
	const mistyped = await read(source, 'dump (MMC-ID 00388684-500100c3-b30180e-7000400).zip');
	check(equal(await cidOf(await card.make([named])), provided) && equal(await cidOf(await card.make([mistyped])), expected),
		'only a checksummed MMC ID in the archive name overrides the lookup');
	const blank = await card.read(source, 'test.zip', { ...opts, cid: new Blob([new Uint8Array(16)]) });
	const shortInfo = await read(zip([...files, ['MmcInfo.txt', Buffer.from('No ID available.')]]), 'short.zip');
	check(equal(blank.games[0].cardId, known.cardId) && equal(shortInfo.cardId, known.cardId),
		'empty registers and short metadata do not displace a known ID');
	{
		// a game that checks its card and has no known ID runs on the plain functions instead
		const E = 'EUSER[100039e5].DLL', F = 'NOKIAFC[101f8a5b].DLL', C = 'CONE[10003a41].DLL', B = 'BITGDI[10003b18].DLL', A = 'MEDIACLIENTAUDIOSTREAM[10003996].DLL';
		const checks = program([[B, [88, 170]], [C, [3, 318, 214]], [E, [1, 91]], [A, [2]], [F, [1]]]);
		const plain = program([[B, [88, 86]], [C, [3, 214, 214]], [E, [1, 91]], [A, [1]], [E.padEnd(F.length, '\0'), [931]]]);
		const game = (app) => zip([['nokia.dat', rnd(20, 31)], ['game.id', rnd(9, 32)], ['System/Apps/Leak/Leak.app', app], ['System/Apps/Leak/data.bin', rnd(900, 33)]]);
		const appOf = async (g) => bytesOf(g.files.get('system/apps/leak/leak.app').data);
		const leak = await read(game(checks), 'leak.zip');
		check(equal(await appOf(leak), plain) && leak.notes.some((s) => s.startsWith('Patched')), 'a game without a known ID loses only its calls to the card check');
		check(equal(await bytesOf(leak.files.get('system/apps/leak/data.bin').data), rnd(900, 33)), 'the patch leaves the other files alone');
		const clean = await read(game(plain), 'leak.zip');
		check(equal(await appOf(clean), plain) && !clean.notes.length, 'a game without the check is neither changed nor remarked on');
		const odd = checks.slice();
		odd[0x7C + 16] ^= 1;
		check(equal(await appOf(await read(game(odd), 'leak.zip')), odd), 'a program with an unfamiliar layout is left alone');
		const own = await card.read(game(checks), 'leak.zip', { ...opts, cid: new Blob([provided]) });
		check(equal(await appOf(own.games[0]), checks), 'a game with its original ID stays untouched');
		const image = await card.make(own.games), before = await bytesOf(image.blob);
		before.set((await bytesOf((await card.make([await read(zip(alpha), 'x.zip')])).blob)).subarray(-496, -480), before.length - 496);
		const again = await card.make([await read(new Blob([before]), 'leak.mmc')]), fat = await card.readFat(again.blob.slice(0, -512));
		check(!again.kept && equal(await bytesOf(fat.files.get('system/apps/leak/leak.app').data), plain), 'an older image with a made-up ID is built again with the patch');
	}
	for (const index of [files.length - 1, files.length - 2]) {
		const changed = files.map(([path, data], i) => [path, i === index ? rnd(data.length, 85) : data]);
		check(!(await read(zip(changed), 'renamed.zip')).cardId, 'a different ' + files[index][0] + ' prevents a match');
	}
	delete ids[marker];
	const { app } = Object.values(ids).find((v) => v.app);
	const build = rnd(32, 7);
	const key = createHash('sha256').update(dat).update(id).update(build).digest('hex');
	ids[key] = { name: 'Preview', app, cid: expected.subarray(0, 15).toString('hex'), profile: true };
	const preview = (data) => read(zip([['nokia.dat', dat], ['game.id', id], [app, data]]), 'preview.zip');
	const matched = await preview(build);
	check(equal(matched.cardId, known.cardId) && matched.notes.some((s) => s.includes('Original ID unknown'))
		&& !(await preview(rnd(32, 8))).cardId, 'review kits with the same markers require the right executable and disclose a substitute ID');
	{
		// a game that compares its card's CSD as well gets that register and a card of exactly that size
		const csd = Buffer.from('8c45102a005983ffb6fd0000064030', 'hex'), source = zip([['nokia.dat', dat], ['game.id', id], [app, build]]);
		const regOf = async (c) => (await bytesOf(c.blob.slice(-480, -465)));
		ids[key] = { name: 'Sized', app, cid: expected.subarray(0, 15).toString('hex') };
		const plain = await card.make([await read(source, 'sized.zip')]);
		ids[key].csd = csd.toString('hex');
		ids[key].note = 'A remark';
		const sized = await read(source, 'sized.zip'), exact = await card.make([sized]);
		check(equal(await regOf(exact), csd) && exact.blob.size === 33546240 + 512 && sized.notes.includes('A remark'), 'a game that needs its original CSD gets it on a card of that size');
		await readBack(exact, wantOf(sized), 'card of the original size');
		const older = await card.make([await read(plain.blob, 'sized.mmc')]);
		check(plain.blob.size !== exact.blob.size && equal(await bytesOf(older.blob), await bytesOf(exact.blob)), 'an older card of that game is built again at the original size');
		const dump = await bytesOf(exact.blob);
		check(equal(await bytesOf((await card.make([await read(new Blob([dump]), 'dump.mmc')])).blob), dump), 'a card with its original registers is kept as it is');
	}
	ids[key] = { name: 'No ID', app, missing: true };
	const noId = zip([['nokia.dat', dat], ['game.id', id], [app, build]]);
	await refused(() => card.read(noId, 'noid.zip', opts), 'card-id', 'a program known to need a missing ID');
	const given = await card.read(noId, 'noid.zip', { ...opts, cid: new Blob([provided]) });
	check(!given.problems.length && equal(await cidOf(await card.make(given.games)), provided), 'a supplied ID makes that game usable');
	const patched = await card.read(zip([['nokia.dat', dat], ['game.id', id], [app, rnd(32, 8)]]), 'patched.zip', opts);
	check(!patched.problems.length && patched.games.length === 1 && !patched.games[0].notes.length,
		'another build of its program is accepted without a warning');
	const mixed = await card.read(zip([['a.zip', await bytesOf(noId)], ['b.zip', await bytesOf(zip(alpha))]]), 'mixed.zip', opts);
	check(mixed.games.length === 1 && mixed.problems.length === 1 && mixed.problems[0].error.code === 'card-id',
		'the other games in the same archive are still read');
	delete ids[key];
	const byApp = createHash('sha256').update(build).digest('hex');
	const collection = await card.make([await read(zip([[app, build]]), 'one.zip'), await read(zip(alpha), 'two.zip')]);
	ids[byApp] = { name: 'App only', app, cid: expected.subarray(0, 15).toString('hex') };
	check((await read(zip([[app, build]]), 'one.zip')).cardId && !(await read(collection.blob, 'shared.mmc')).cardId,
		'a match on app bytes alone does not replace the ID of an old shared card');
	delete ids[byApp];
}

{
	const got = await card.read(zip(alpha.map(([n, b]) => ['Alpha game/' + n, b])), 'alpha.zip', opts);
	check(got.games.length === 1 && !got.problems.length && got.games[0].name === 'Alpha game' && got.games[0].files.size === alpha.length,
		'a zip with one game folder gives the game "Alpha game" with ' + alpha.length + ' files');
	const a = got.games[0];
	const made = await card.make([a]);
	check(made.save === 'alpha-game.mmc' && made.mb === 16 && !made.kept, 'its card is ' + made.save + ', the smallest size');
	const single = await readBack(made, wantOf(a), 'one game');
	check(!single.files.has('system/recogs/fixqd.mdl'), 'single games have no added FixQD module');
	const again = await card.make([a]);
	check(equal(await bytesOf(made.blob), await bytesOf(again.blob)), 'the same game gives the same card again');
	const back = await card.read(made.blob, 'alpha-game.mmc', opts);
	check(back.games.length === 1 && (await card.make(back.games)).kept && equal(await bytesOf((await card.make(back.games)).blob), await bytesOf(made.blob)),
		'the card dropped back comes out as it is');

	const jar = (manifest, seed = 1) => zip([['META-INF/MANIFEST.MF', new TextEncoder().encode(manifest)], ['Game.class', rnd(500, seed)]]);
	const midlet = jar('Manifest-Version: 1.0\r\nMIDlet-Name: Test\r\n Game\r\nMIDlet-Vendor: A/B\r\nMIDlet-Version: 1.1.0\r\n'
		+ 'MIDlet-1: TestGame,,Game\r\nMIDlet-Jar-URL: old.jar\r\nMIDlet-Jar-Size: 1\r\n\r\nName: Game.class\r\n');
	const java = (await card.read(midlet, 'renamed.JAR', opts)).games[0];
	const dir = 'system/midp/a_01b/untrusted/testgame/1_091_090/';
	const installed = await readBack(await card.make([java]), wantOf(java), 'J2ME');
	const files = installed.files;
	check(java.name === 'TestGame' && files.size === 4 && equal(await bytesOf(files.get(dir + 'testgame.jar').data), await bytesOf(midlet)),
		'the manifest names the game and the original JAR is intact');
	const jad = await files.get(dir + 'testgame.jad').data.text();
	check(jad.includes('MIDlet-Name: TestGame\n') && jad.endsWith('MIDlet-Jar-Size: ' + midlet.size + '\nMIDlet-Jar-URL: TestGame.jar\n')
		&& !/old\.jar|Size: 1\n|Game\.class/.test(jad), 'the descriptor points to the local JAR and omits per-file attributes');
	check(['startinstallfile.midp', 'completeinstallfile.midp'].every((n) => files.get(dir + n)?.size === 0), 'both installation markers are empty');
	const nested = await card.read(zip([['games/game.jar', await bytesOf(midlet)]]), 'collection.zip', opts);
	const mixed = await card.make([a, ...nested.games]);
	const shared = await card.readFat(mixed.blob.slice(0, -512));
	check(shared.files.has(dir + 'testgame.jar') && shared.files.has('system/apps/alpha/alpha.app'), 'a zipped JAR shares a card with a native game');
	const suite = (title, vendor, seed = 1) => jar('Manifest-Version: 1.0\nMIDlet-Name: ' + title
		+ '\nMIDlet-Vendor: ' + vendor + '\nMIDlet-Version: 1.0\nMIDlet-1: ' + title + ',,Game\n', seed);
	const tricky = suite('Dr. Light_09: Test / A', 'www.studio.com');
	const dotted = (await card.read(tricky, 'game.jar', opts)).games[0];
	const path = 'system/midp/www_09studio_09com/untrusted/dr_09 light__09 test a/1_090/dr_09 light__09 test a';
	const j = (await readBack(await card.make([dotted]), wantOf(dotted), 'Java punctuation')).files;
	check(equal(await bytesOf(j.get(path + '.jar').data), await bytesOf(tricky)),
		'vendor and title paths use Symbian escaping and keep the original JAR bytes');
	const desc = await j.get(path + '.jad').data.text();
	check(desc.includes('MIDlet-Name: Dr. Light_09 Test A\n') && desc.includes('MIDlet-1: Dr. Light_09: Test / A,,Game\n')
		&& desc.includes('MIDlet-Jar-URL: Dr_09 Light__09 Test A.jar\n'), 'Apps gets a usable title and local URL with the MIDlet entry intact');
	const collection = await card.read(zip([...alpha.map(([p, b]) => ['Native/' + p, b]),
		['Native/System/Data/embedded.jar', await bytesOf(midlet)], ['Java/game.jar', await bytesOf(tricky)],
		['__MACOSX/junk.jar', rnd(8, 2)], ['broken.jar', await bytesOf(zip([]))]]), 'collection.zip', opts);
	check(collection.games.length === 2 && collection.problems.length === 1 && collection.problems[0].name.includes('broken.jar')
		&& collection.games[1].name === dotted.name, 'loose Java games survive alongside native folders and bad siblings');
	const ownCard = { ...a, needsOwnCard: true };
	const batch = await card.makeCards([java, ownCard, dotted], true);
	check(!batch.problems.length && batch.cards.length === 2 && batch.cards[0].count === 2
		&& batch.cards[1].name === a.name, 'only the ID-dependent game needs a second card');
	const port = (await card.read(suite('Dr. Light_09: Test / A', 'www.studio.com', 2), 'port.jar', opts)).games[0];
	const split = await card.makeCards([dotted, port, java], true);
	check(split.cards.length === 2 && split.cards[0].count === 2 && split.cards[1].count === 1
		&& !split.problems.length, 'a conflicting JAR gets its own download without losing the others');
	const each = await card.makeCards([port, dotted], false);
	check(each.cards.length === 2 && each.cards[0].save !== each.cards[1].save, 'different ports never get the same download name');
	await refused(() => card.read(jar('Main-Class: Game\n'), 'desktop.jar', opts), 'jar', 'a desktop Java application');
	await refused(() => card.read(zip([]), 'empty.jar', opts), 'jar', 'a JAR without a manifest');

	// Use a synthetic game so the patch path can run without commercial JARs.
	const fixes = require('./j2me.js');
	const hash = (b) => createHash('sha256').update(b).digest('hex');
	const demo = 'Manifest-Version: 1.0\r\nMIDlet-Name: Demo\r\nMIDlet-Vendor: A/B\r\nMIDlet-Version: 1.0\r\n'
		+ 'MIDlet-1: Demo,,Game\r\nMicroEdition-Profile: MIDP-2.0\r\n';
	const testJar = jar(demo);
	const bytes = await bytesOf(testJar);
	const fix = {
		manifest: { 'MIDlet-Vendor': 'Studio', 'MicroEdition-Profile': 'MIDP-1.0' },
		edits: { 'Game.class': [[0, 1, 'AQI='], [4, 6, '']] },
		add: { 'DGC.class': 'DGC' },
	};
	const key = hash(bytes);
	fixes.builds[key] = fix;
	try {
		fix.output = hash(fixes.rebuild(bytes, fix));
		const other = (await card.read(jar(demo, 2), 'Demo.jar', opts)).games[0];
		check(other.notes.some((n) => n.includes('JAR unchanged')),
			'a different JAR with the same name and version skips the patch');
		const patched = await card.read(zip([['renamed.JAR', bytes]]), 'games.zip', opts);
		const game = patched.games[0];
		const fat = await readBack(await card.make([game]), wantOf(game), 'patched Java game');
		const base = 'system/midp/studio/untrusted/demo/1_090/demo';
		const installedJar = fat.files.get(base + '.jar').data;
		const contents = unzipSync(await bytesOf(installedJar));
		const original = unzipSync(bytes)['Game.class'];
		check(game.notes.some((n) => n.includes('patch applied')) &&
			equal(contents['Game.class'], Uint8Array.from([1, 2, ...original.slice(1, 4), ...original.slice(6)])) &&
			equal(contents['DGC.class'], Buffer.from(fixes.helpers.DGC, 'base64')),
			'a renamed JAR inside a ZIP gets the matching class edits and helper');
		const desc = await fat.files.get(base + '.jad').data.text();
		check(desc.includes('MicroEdition-Profile: MIDP-1.0\n') && desc.includes('MIDlet-Jar-Size: ' + installedJar.size + '\n')
			&& new TextDecoder().decode(contents['META-INF/MANIFEST.MF']).includes('MIDlet-Vendor: Studio'),
			'the patched manifest determines the installation path, descriptor and JAR size');
		const repeat = (await card.read(installedJar, 'Demo.jar', opts)).games[0];
		check(equal(await bytesOf(repeat.files.get(base + '.jar').data), await bytesOf(installedJar)),
			'the installed JAR passes through unchanged on a second drop');
		fix.output = 'wrong checksum';
		await refused(() => card.read(testJar, 'Demo.jar', opts), 'jar', 'a patch with the wrong output checksum');
	} finally {
		delete fixes.builds[key];
	}

	// the same files as a dropped folder, with a stray Libs folder beside System and junk
	const entries = beta.map(([n, b]) => ({ path: 'Beta/' + n.replace('System/Libs/', 'Libs/'), data: new Blob([b]), time: Date.UTC(2005, 5, 1) }));
	entries.push({ path: 'Beta/Thumbs.db', data: new Blob([rnd(10, 1)]), time: 0 }, { path: 'Beta/__MACOSX/x', data: new Blob([rnd(10, 1)]), time: 0 });
	const folder = await card.readFolder(entries, ['Beta/System/Apps/Beta/saves'], 'Beta', opts);
	const b = folder.games[0];
	check(folder.games.length === 1 && b.files.size === beta.length && b.files.has('system/libs/gamecomms.dll') && b.dirs.has('system/apps/beta/saves'),
		'a folder with Libs beside System: ' + b.notes.join('; ') + '; junk left out; the empty folder kept');
	await readBack(await card.make([b]), wantOf(b), 'the folder\'s game');

	// both on one card: the newer library is shared, Alpha keeps its own beside its program, root files stay out
	const both = await card.make([a, b]);
	const want = new Map();
	for (const g of [a, b]) for (const [low, f] of g.files) if (low.includes('/') && low !== 'system/libs/gamecomms.dll') want.set(low, { ...f, path: f.path.replace(/^system\/libs\//i, 'System/Libs/') });
	want.set('system/libs/gamecomms.dll', { ...b.files.get('system/libs/gamecomms.dll'), path: 'System/Libs/GameComms.dll' });
	want.set('system/apps/alpha/gamecomms.dll', { ...a.files.get('system/libs/gamecomms.dll'), path: 'System/Apps/Alpha/GameComms.dll' });
	check(both.save === 'games.mmc' && both.notes.some((n) => n.includes('Game.id')) && both.notes.some((n) => n.includes('beside its program')),
		'two games on one card: ' + both.notes.length + ' notes');
	const fat = await readBack(both, want, 'two games');
	check(fat.dirs.has('system/apps/beta/saves'), 'two games: the empty folder is on the card');
	check(!fat.files.has('system/recogs/fixqd.mdl'), 'shared cards have no added FixQD module');
	await refused(() => card.make([a, a]), 'clash', 'the same game twice on one card');
	const other = (await card.read(zip(tree('Beta', 20, [['System/Apps/Beta/Beta.rsc', rnd(700, 77)]]).map(([n, x]) => [n, x])), 'beta2.zip', opts)).games[0];
	await refused(() => card.make([b, other]), 'clash', 'two games with the same Apps folder');

	const z = await bytesOf(zip(alpha.map(([n, x]) => ['A/' + n, x])));
	await refused(() => card.read(new Blob([z.subarray(0, z.length - 40)]), 'cut.zip', opts), 'damaged', 'a zip cut short');
	const flipped = z.slice();
	flipped[flipped.length >> 1] ^= 1;
	await refused(() => card.read(new Blob([flipped]), 'flipped.zip', opts), 'damaged', 'a zip with one bit changed');
	await refused(() => card.read(zip([['readme.txt', rnd(100, 1)]]), 'none.zip', opts), 'no-system', 'a zip with no game in it');
	await refused(() => card.read(zip([['game.blz', rnd(100, 1)]]), 'blz.zip', opts), 'blz', 'a zip with a BLZ package');
	await refused(() => card.read(new Blob([rnd(5000, 4)]), 'noise.bin', opts), 'not-game', 'a file of noise');
	await refused(() => card.read(new Blob([new Uint8Array(64 * 512)]), 'zeros.img', opts), 'not-game', 'an image of zeros');
	const rar = Uint8Array.from([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00, ...rnd(200, 5)]);
	await refused(() => card.read(new Blob([rar]), 'bad.rar', opts), 'damaged', 'a RAR file of noise');
	const big = [['System/Apps/Big/Big.app', e32(1, 1, [])]];
	const huge = (await card.read(zip(big), 'big.zip', opts)).games[0];
	// Reuse the same MiB without materializing a multi-gigabyte buffer.
	const mib = new Blob([new Uint8Array(1048576)]);
	const withData = (mb) => {
		const data = new Blob(Array(mb).fill(mib));
		huge.files.set('system/apps/big/big.dat', { path: 'System/Apps/Big/big.dat', name: 'big.dat', data, size: data.size, time: 0 });
		return card.make([huge]);
	};
	for (const [mb, readLen] of [[1024, 9], [2048, 10]]) {
		const made = await withData(mb / 2);
		const raw = made.blob.slice(0, -512);
		const csd = await bytesOf(made.blob.slice(-480, -464));
		check(made.mb === mb && raw.size === 4095 * 512 * 2 ** readLen && (csd[5] & 15) === readLen
			&& ((csd[12] & 3) << 2 | csd[13] >> 6) === 9, mb + ' MB capacity, read and write lengths');
		const game = (await card.read(raw, 'big.img', opts)).games[0];
		check(game.files.get('system/apps/big/big.dat').size === mb / 2 * mib.size, mb + ' MB FAT16 file size');
		const rewrapped = await card.make([game]);
		check(equal(csd, await bytesOf(rewrapped.blob.slice(-480, -464))), mb + ' MB raw image reproduces the same CSD');
	}
	await refused(() => withData(2048), 'too-big', 'more than a 2 GB card holds');
}

// ---------------------------------------------------------------- real games

const games = [];
for (const input of process.argv.slice(2)) {
	let got;
	const t0 = performance.now();
	if (statSync(input).isDirectory()) {
		const entries = [], dirs = [];
		const walk = (d) => {
			for (const x of readdirSync(d, { withFileTypes: true })) {
				const p = join(d, x.name), path = join(basename(input), relative(input, p)).split(sep).join('/');
				if (x.isDirectory()) { dirs.push(path); walk(p); } else entries.push({ path, data: new Blob([readFileSync(p)]), time: Math.floor(statSync(p).mtimeMs / 1000) * 1000 });
			}
		};
		walk(input);
		got = await card.readFolder(entries, dirs, basename(input), opts);
	} else got = await card.read(new Blob([readFileSync(input)]), basename(input), opts);
	for (const p of got.problems) console.log('      ' + p.name + ': ' + p.error.code + ', ' + p.error.message);
	check(got.games.length > 0, basename(input) + ': ' + got.games.map((g) => g.name + ' (' + g.files.size + ' files)').join(', ') + ' in ' + Math.round(performance.now() - t0) + ' ms');
	for (const g of got.games) {
		if (!g.opaque) await readBack(await card.make([g]), wantOf(g), g.name);
		games.push(g);
	}
}
if (games.length > 1) {
	try {
		const made = await card.make(games);
		console.log('      one card: ' + made.mb + ' MB, ' + made.files + ' files, ' + made.free + ' bytes free');
		for (const n of made.notes) console.log('      ' + n);
		const fat = await card.readFat(made.blob.slice(0, made.blob.size - 512));
		check(fat.files.size === made.files, 'all ' + games.length + ' on one card: ' + made.files + ' files read back');
	} catch (e) {
		if (!(e instanceof card.CardError)) throw e;
		console.log('      one card: refused as "' + e.code + '", ' + e.message);
	}
}

rmSync(scratch, { recursive: true, force: true });
console.log(failed ? failed + ' check(s) failed' : 'all checks passed');
process.exitCode = failed ? 1 : 0;
