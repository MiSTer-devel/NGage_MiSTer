// SPDX-License-Identifier: GPL-2.0-or-later
// Only rebuild exact copies of games we have tested. A title and version
// can identify several different ports, even for the same phone.
(function (root) {
	'use strict';

	const node = typeof module !== 'undefined' && module.exports;
	const { unzipSync, zipSync, strFromU8, strToU8 } = node ? require('fflate') : root.fflate;
	const { builds, helpers } = node ? require('./j2me/patches.json') : root.NGagePatches;
	const manifest = 'META-INF/MANIFEST.MF';
	const decode = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));

	// Each range refers to the unmodified class file. Offsets never depend
	// on the compression or position of a member in its ZIP container.
	function edit(bytes, ranges) {
		const parts = [];
		let pos = 0;
		for (const [start, end, data] of ranges) {
			parts.push(bytes.subarray(pos, start), decode(data));
			pos = end;
		}
		parts.push(bytes.subarray(pos));
		const result = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
		pos = 0;
		for (const part of parts) {
			result.set(part, pos);
			pos += part.length;
		}
		return result;
	}

	function fields(bytes) {
		const items = new Map();
		for (const line of strFromU8(bytes).replace(/\r\n?/g, '\n').replace(/\n /g, '').split('\n')) {
			const at = line.indexOf(':');
			if (at > 0) items.set(line.slice(0, at), line.slice(at + 1).trim());
		}
		return items;
	}

	function rebuild(bytes, fix, library = helpers) {
		const files = unzipSync(bytes);
		const attributes = fields(files[manifest]);
		for (const [key, value] of Object.entries(fix.manifest)) attributes.set(key, value);
		const header = Array.from(attributes, ([k, v]) => k + ': ' + v + '\r\n').join('');
		const out = { [manifest]: strToU8(header) };
		for (const path of Object.keys(files).sort()) {
			if (path === manifest || path.endsWith('/')) continue;
			const changes = fix.edits[path];
			out[path] = changes ? edit(files[path], changes) : files[path];
		}
		for (const [path, id] of Object.entries(fix.add)) out[path] = decode(library[id]);
		// A fixed local DOS timestamp makes the output checksum reproducible.
		return zipSync(out, { level: 9, mtime: new Date(2004, 0, 1) });
	}

	if (node) module.exports = { builds, helpers, fields, rebuild };
	else root.NGageJ2ME = { builds, rebuild };
})(globalThis);
