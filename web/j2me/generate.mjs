// SPDX-License-Identifier: GPL-2.0-or-later
// Rebuild the full catalog with Jasmin on PATH. Give each original and its
// tested copy the same filename and keep both directories outside web/.
// From web/, run node j2me/generate.mjs /path/to/originals /path/to/tested
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { unzipSync } from 'fflate';
import { calcPatch } from 'fast-myers-diff';
import { fields, rebuild } from '../j2me.js';

const [, , originals, tested] = process.argv;
if (!originals || !tested) throw new Error('Usage: node j2me/generate.mjs ORIGINALS TESTED');
const base64 = (bytes) => Buffer.from(bytes).toString('base64');
const sha = (bytes) => createHash('sha256').update(bytes).digest('hex');
const read = (bytes) => unzipSync(bytes, { filter: (f) => !f.name.endsWith('/') });
const header = 'META-INF/MANIFEST.MF';
const helpers = {};

const source = (name) => readFileSync(new URL('src/' + name + '.j', import.meta.url), 'utf8');
// Inline both paths in Castlevania to avoid an extra call for every tile.
function drawRegion(stack, locals, ...body) {
	return `.method public static drawRegion(Ljavax/microedition/lcdui/Graphics;Ljavax/microedition/lcdui/Image;IIIIIIII)V
    .limit stack ${stack}
    .limit locals ${locals}
${body.join('\n')}
.end method\n`;
}
const clip = source('clip'), region = source('region');
const methods = {
	clip: drawRegion(5, 14, clip),
	region: drawRegion(9, 19, region),
	castle: drawRegion(7, 19, source('castle'), clip, 'general:', region),
};

// Keep the exact helper variants tested on the phone firmware. In particular,
// Wolfenstein RPG needs ordinary clipped draws even when using ARGB pixels.
const variants = {
	doom: ['opaque', 'clip', 'screen'],
	basic: ['opaque', 'clip', 'screen', 'platform'],
	castle: ['alpha', 'castle', 'screen', 'platform'],
	doom2: ['alpha', 'region', 'screen', 'platform', 'pixels'],
	wolf: ['alpha', 'clip', 'screen', 'platform'],
	slug: ['map-fields', 'opaque', 'clip', 'screen', 'platform', 'map'],
};

const scratch = mkdtempSync(join(tmpdir(), 'ngage-j2me-'));
const compiled = new Map();
function assemble(name, source, id = name) {
	const path = join(scratch, name + '.j');
	writeFileSync(path, source);
	execFileSync('jasmin', ['-d', scratch, path]);
	const data = readFileSync(join(scratch, name + '.class'));
	compiled.set(sha(data), id);
}
try {
	for (const name of ['DGC', 'GowTile', 'LTile']) assemble(name, source(name));
	for (const [id, parts] of Object.entries(variants)) {
		assemble('DSH', '.class public DSH\n.super java/lang/Object\n' + parts.map((part) => methods[part] ?? source(part)).join('\n'), id);
	}
} finally {
	rmSync(scratch, { recursive: true });
}

function recipe(original, target) {
	const before = read(original), after = read(target);
	const old = fields(before[header]), attrs = fields(after[header]);
	const manifest = Object.fromEntries([...attrs].filter(([key, value]) => old.get(key) !== value));
	const edits = {}, add = {};
	for (const [path, bytes] of Object.entries(after)) {
		if (path === header || Buffer.from(bytes).equals(before[path] || new Uint8Array())) continue;
		assert(path.endsWith('.class'), 'Refusing to distribute changes to ' + path);
		if (!before[path]) {
			const id = compiled.get(sha(bytes));
			assert(id, 'Missing Jasmin source for ' + path);
			helpers[id] = base64(bytes);
			add[path] = id;
		} else {
			edits[path] = Array.from(calcPatch(before[path], bytes), ([start, end, data]) => [start, end, base64(data)]);
		}
	}
	const fix = { name: attrs.get('MIDlet-Name'), version: attrs.get('MIDlet-Version'), manifest, edits, add };
	const result = rebuild(original, fix, helpers);
	assert.deepEqual(read(result), after);
	return { ...fix, output: sha(result) };
}

const builds = {};
for (const file of readdirSync(originals).filter((f) => /\.jar$/i.test(f)).sort()) {
	const original = readFileSync(join(originals, file));
	const fix = recipe(original, readFileSync(join(tested, file)));
	builds[sha(original)] = fix;
	console.log(fix.name, fix.version);
}
assert(Object.keys(builds).length);
const json = JSON.stringify({ builds, helpers }, null, 2).replace(/\[\s+(\d+),\s+(\d+),\s+("[^"]*")\s+\]/g, '[$1, $2, $3]');
writeFileSync(new URL('patches.json', import.meta.url), json + '\n');
