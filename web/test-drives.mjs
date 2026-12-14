// SPDX-License-Identifier: GPL-2.0-or-later
// No installed npm packages or firmware required for make pmm-check.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const { newPhone } = createRequire(import.meta.url)('./unpack.js');
const pair = newPhone();
const names = ['boot0.vhd', 'boot1.vhd'];
assert.deepEqual(Object.keys(pair).sort(), names);
assert.ok(Buffer.alloc(4 << 20, 0xff).equals(pair['boot0.vhd']));
assert.equal(pair['boot1.vhd'].length, 64 << 10);
// First catalogue only, with group 212/3 set to 105 and the two network defaults.
// The firmware chooses the rest of the layout on the first boot.
assert.equal(createHash('sha256').update(pair['boot1.vhd']).digest('hex'),
	'714f1c62dea5e962b0017c1643cab6ef7ad753b50ac27ec1fda3a3fd1cbd8f6b');

const dir = mkdtempSync(join(tmpdir(), 'ngage-drives-'));
function run(tool, ...args) {
	const path = fileURLToPath(new URL('../tools/' + tool + '.py', import.meta.url));
	const result = spawnSync('python3', ['-I', path, ...args], { encoding: 'utf8' });
	if (result.error) throw result.error;
	return result;
}
try {
	const create = run('mkphone', dir);
	assert.equal(create.status, 0, create.stderr);
	assert.deepEqual(readdirSync(dir).sort(), names);
	for (const name of names) assert.ok(readFileSync(join(dir, name)).equals(pair[name]), name);
	const check = run('mkpmm', '--check', join(dir, 'boot1.vhd'));
	assert.equal(check.status, 0, check.stderr);

	// Supplying just one fresh file can erase the other drive on the next boot.
	for (const name of names) {
		for (const path of names) rmSync(join(dir, path), { force: true });
		writeFileSync(join(dir, name), 'existing');
		const result = run('mkphone', dir);
		assert.notEqual(result.status, 0);
		assert.match(result.stderr, /erasing saves/);
		assert.deepEqual(readdirSync(dir), [name]);
		assert.equal(readFileSync(join(dir, name), 'utf8'), 'existing');
	}
	console.log('Browser and CLI agree on the blank drive and settings. Existing files preserved.');
} finally {
	rmSync(dir, { recursive: true, force: true });
}
