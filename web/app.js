// SPDX-License-Identifier: GPL-2.0-or-later
//
// Build both ROM downloads once the firmware and language pack are available.
(function () {
	'use strict';

	const { unpack, images, PACKAGE, ARCHIVE, FIRMWARE, PACK } = window.NGageUnpack;
	const $ = (id) => document.getElementById(id);
	const status = $('status'), bar = $('bar'), input = $('file'), ask = $('ask');
	const cards = { 'boot0.rom': $('card0'), 'boot1.rom': $('card1') };
	const askText = ask.textContent;
	const count = (n) => n.toLocaleString('en-US');
	const have = {};                    // the flash files so far: firmware, pack
	let busy = false;

	$('new-phone').addEventListener('click', () => {
		const data = window.fflate.zipSync(window.NGageUnpack.newPhone());
		const link = document.createElement('a');
		link.href = URL.createObjectURL(new Blob([data], { type: 'application/zip' }));
		link.download = 'NGage-drives.zip';
		link.click();
		setTimeout(() => URL.revokeObjectURL(link.href), 30000);
	});

	function say(text, isError) {
		status.textContent = text;
		status.classList.toggle('is-error', !!isError);
	}

	function explain(error, name) {
		const want = 'Drop ' + ARCHIVE.name + ' or ' + PACKAGE.name + '.';
		switch (error.code) {
			case 'not-package': return name + ' is in an unrecognized format. ' + want;
			case 'other-version': return name + (error.version ? ' contains firmware ' + error.version + '. This tool requires QD 4.10. '
				: ' has no QD 4.10 firmware. ') + want;
			case 'no-pack': return name + ' is missing the 4.10 language pack. ' + want;
			case 'damaged': return name + ' is incomplete or damaged. Download it again. ' + ARCHIVE.name + ' is ' + count(ARCHIVE.size)
				+ ' bytes. The EXE is ' + count(PACKAGE.size) + ' bytes.';
			case 'mismatch': return 'The firmware in ' + name + ' does not match QD 4.10. Download it again.';
			case 'unsupported': return name + ' uses an unsupported compression format. ' + want;
			default: return 'Could not read ' + name + '. ' + error.message;
		}
	}

	function show(file) {
		const card = cards[file.save];
		const link = card.querySelector('.save');
		if (link.href) URL.revokeObjectURL(link.href);
		link.href = URL.createObjectURL(new Blob([file.bytes], { type: 'application/octet-stream' }));
		link.download = file.save;
		link.hidden = false;
		card.querySelector('.meta').textContent = count(file.bytes.length) + ' bytes, firmware 4.10'
			+ (have.pack.variant ? ', ' + have.pack.variant : '') + ' (' + have.pack.source + ')'
			+ (file.checked ? ', checked' : '');
		card.classList.remove('is-ready');
		void card.offsetWidth; // so the card comes out of the slot again
		card.classList.add('is-ready');
	}

	async function take(files) {
		if (busy || !files.length) return;
		busy = true;
		bar.hidden = false;
		try {
			for (const file of files) {
				bar.value = 0;
				say('Unpacking ' + file.name);
				try {
					// the file itself, not its bytes: the archive is read in pieces
					const out = await unpack(file, (f) => { bar.value = f; }, file.name);
					out.forEach((part) => { have[part.part] = part; });
					if (have.firmware && have.pack) {
						say('Making the boot files');
						(await images(have.firmware, have.pack)).forEach(show);
					}
				} catch (error) {
					say(explain(error, file.name), true);
					return;
				}
			}
			if (have.firmware && have.pack) say('Save both ROMs in games/NGage/.');
			else if (have.firmware) say(FIRMWARE.source + ' loaded. Add a 4.10 language pack such as ' + PACK.source + '.');
			else say(have.pack.source + ' loaded. Add the firmware file ' + FIRMWARE.source + '.');
		} finally {
			bar.hidden = true;
			busy = false;
			input.value = '';
		}
	}

	input.addEventListener('change', () => take(Array.from(input.files)));

	// A file can be dropped anywhere on the page.
	let depth = 0;
	const over = (on) => {
		document.body.classList.toggle('is-over', on);
		if (on) ask.textContent = 'Drop to unpack';
		else ask.textContent = askText;
	};
	const hasFiles = (e) => e.dataTransfer && Array.from(e.dataTransfer.types).includes('Files');
	window.addEventListener('dragenter', (e) => {
		if (!hasFiles(e)) return;
		e.preventDefault();
		if (++depth === 1) over(true);
	});
	window.addEventListener('dragover', (e) => {
		if (!hasFiles(e)) return;
		e.preventDefault();
		e.dataTransfer.dropEffect = 'copy';
	});
	window.addEventListener('dragleave', (e) => {
		if (!hasFiles(e)) return;
		if (--depth <= 0) { depth = 0; over(false); }
	});
	window.addEventListener('drop', (e) => {
		if (!hasFiles(e)) return;
		e.preventDefault();
		depth = 0;
		over(false);
		take(Array.from(e.dataTransfer.files));
	});
})();
