// SPDX-License-Identifier: GPL-2.0-or-later
//
// Build the static site from web/ alone. The browser creates the drives.
import { cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { zipSync } from 'fflate';

const site = ['index.html', 'cards.html', 'style.css', 'favicon.svg', 'app.js', 'unpack.js', 'card.js', 'cards.js'];
const sevenZip = ['7zz.umd.js', '7zz.wasm', 'License.txt', 'unRarLicense.txt'];

rmSync('public', { recursive: true, force: true });
mkdirSync('public/vendor', { recursive: true });
for (const f of site) cpSync(f, 'public/' + f);
for (const f of sevenZip) cpSync('node_modules/7z-wasm/' + f, 'public/vendor/' + f);
cpSync('node_modules/fflate/umd/index.js', 'public/vendor/fflate.js');
cpSync('node_modules/fflate/LICENSE', 'public/vendor/fflate-LICENSE.txt');

// The optional patch download includes zg's corresponding source.
const fixqd = { 'System/Recogs/FixQD.mdl': readFileSync('fixqd/FixQD.mdl') };
for (const file of ['COPYING', 'README.md', 'common/inc/CommonEngine.hpp', 'common/inc/SharedData.hpp',
	'common/inc/SysUtilEx.hpp', 'fixqd/group/bld.inf', 'fixqd/group/fixqd.mmp', 'fixqd/group/runme.cmd',
	'fixqd/inc/FixQD.hpp', 'fixqd/src/FixQD.cpp']) {
	fixqd['FixQD-source/' + file] = readFileSync('fixqd/' + file);
}
writeFileSync('public/FixQD-0.666.zip', zipSync(fixqd, { mtime: new Date(2006, 0, 25) }));
console.log('Built the firmware and card pages in public/');
