// SPDX-License-Identifier: GPL-2.0-or-later
//
// The page around card.js: takes dropped or chosen archives, folders and
// card dumps, lists the games found in them, and hands out the card made
// from them (one for all, or one a game) as a download.
(function () {
	'use strict';

	const { read, readFolder, make, loadArc, readFixQD, CardError } = window.NGageCard;
	const $ = (id) => document.getElementById(id);
	const status = $('status'), bar = $('bar'), ask = $('ask'), list = $('games'), problems = $('problems');
	const mode = $('mode'), cards = $('cards'), done = $('done'), notes = $('notes'), template = $('card');
	const patch = $('patch'), fixqd = $('fixqd');
	let moduleData;
	const blank = cards.firstElementChild.cloneNode(true);
	const askText = ask.textContent;
	const count = (n) => n.toLocaleString('en-US');
	const mb = (bytes) => (bytes < 1048576 ? (bytes / 1048576).toFixed(2) : (bytes / 1048576).toFixed(1)) + ' MB';
	const plural = (n, word) => n + ' ' + word + (n === 1 ? '' : 's');
	const games = [];
	const waiting = [];              // what was dropped while something else was being read
	let busy = false, links = [];

	// 7-Zip (the 7z-wasm package) reads the archives; without it folders and card images still work
	let arc = null;
	const arcReady = !window.SevenZip ? Promise.resolve()
		: fetch('vendor/7zz.wasm').then((r) => (r.ok ? r.arrayBuffer() : Promise.reject(new Error('7zz.wasm'))))
			.then((wasm) => { arc = loadArc(window.SevenZip, wasm); }, () => {});

	function say(text, isError) {
		status.textContent = text;
		status.classList.toggle('is-error', !!isError);
	}

	function explain(error, name) {
		const self = 'Unpack it yourself and drop the game\'s folder.';
		switch (error.code) {
			case 'blz': return name + ' is a BLZ package, which the phone unpacks with its BLZ installer. No card can be made from it here.';
			case 'sis': return name + ' is a SIS installer, which is installed on the phone and not put on a card as it is.';
			case 'no-system': return name + ' has no System folder in it, so it is not a game card\'s files.';
			case 'not-game': return name + ' is not a game archive, a game\'s folder or a card dump.';
			case 'damaged': return name + ' is cut short or damaged (' + error.message + '). Get it again.';
			case 'unsupported': return name + ' cannot be read here: ' + error.message + '. ' + self;
			case 'too-large': return name + ' is ' + error.message + '. ' + self;
			case 'names': return name + ': ' + error.message + '.';
			case 'clash': return name + ' is not on the card: ' + error.message + '. Give it a card of its own.';
			case 'too-big': return name + ' does not fit: ' + error.message + '.';
			case 'fixqd': return error.message;
			default: return name + ' could not be read: ' + error.message;
		}
	}

	function complain(lines) {
		problems.replaceChildren(...lines.map((text) => Object.assign(document.createElement('li'), { textContent: text })));
		problems.hidden = !lines.length;
	}

	const oneCard = () => mode.querySelector('input:checked').value === 'one';

	function showCard(made, what) {
		const card = template.content.firstElementChild.cloneNode(true);
		card.querySelector('h2').textContent = made.save;
		card.querySelector('.role').textContent = made.mb + ' MB card, ' + what;
		card.querySelector('.meta').textContent = count(made.blob.size) + ' bytes'
			+ (made.kept ? ', the card as it was read' : ', ' + mb(made.free) + ' free');
		const link = card.querySelector('.save');
		link.href = URL.createObjectURL(made.blob);
		link.download = made.save;
		link.textContent = 'Save ' + made.save;
		links.push(link.href);
		return card;
	}

	// The list of games and the card or cards for it. Returns what could not be done.
	async function render() {
		const wrong = [];
		list.replaceChildren(...games.map((g) => {
			const li = document.createElement('li');
			const text = document.createElement('div');
			text.append(Object.assign(document.createElement('span'), { className: 'game-name', textContent: g.name }),
				Object.assign(document.createElement('span'), { className: 'game-meta', textContent: mb(g.size) + ', ' + plural(g.files.size, 'file') + (g.from !== g.name ? ', from ' + g.from : '') }));
			for (const n of g.notes) text.append(Object.assign(document.createElement('span'), { className: 'game-meta', textContent: n }));
			const remove = Object.assign(document.createElement('button'), { type: 'button', className: 'link', textContent: 'Remove' });
			remove.setAttribute('aria-label', 'Remove ' + g.name);
			remove.addEventListener('click', () => { if (!busy) { games.splice(games.indexOf(g), 1); change(); } });
			li.append(text, remove);
			return li;
		}));
		list.hidden = !games.length;
		mode.hidden = games.length < 2;
		const shared = games.length > 1 && oneCard();
		patch.hidden = !games.length || (!shared && games.some((g) => g.dump));
		if (patch.hidden) fixqd.checked = false;
		links.forEach((url) => URL.revokeObjectURL(url));
		links = [];
		const out = [], told = [];
		cards.replaceChildren(blank.cloneNode(true));
		done.hidden = true;
		const options = {};
		if (fixqd.checked) {
			try {
				if (!moduleData) {
					const response = await fetch('FixQD-0.666.zip');
					if (!response.ok) throw new Error('HTTP ' + response.status);
					moduleData = await readFixQD(await response.blob(), arc);
				}
				options.fixqd = moduleData;
			} catch {
				return ['Could not load and verify FixQD. Try again or uncheck Add FixQD to make a normal card.'];
			}
		}
		if (shared || games.length === 1) {
			try {
				const made = await make(games, undefined, options);
				out.push(showCard(made, games.length === 1 ? games[0].name : plural(games.length, 'game')));
				told.push(...made.notes);
			} catch (e) {
				if (!(e instanceof CardError)) throw e;
				if (e.code === 'fixqd') return [e.message];
				wrong.push(e.code === 'clash' ? 'These games cannot share one card: ' + e.message + '. Remove one of them, or make a card each.'
					: 'These games do not fit one card: ' + e.message + '. Remove some, or make a card each.');
			}
		} else {
			for (const g of games) {
				try {
					const made = await make([g], undefined, options);
					out.push(showCard(made, g.name));
					told.push(...made.notes.map((n) => g.name + ': ' + n));
				} catch (e) {
					if (!(e instanceof CardError)) throw e;
					wrong.push(explain(e, g.name));
				}
			}
		}
		cards.replaceChildren(...(out.length ? out : [blank.cloneNode(true)]));
		notes.replaceChildren(...told.map((text) => Object.assign(document.createElement('li'), { textContent: text })));
		done.hidden = !told.length;
		return wrong;
	}

	function ready() {
		if (!games.length) return 'Waiting for a game.';
		const n = cards.querySelectorAll('.save').length;
		if (!n) return 'No card could be made.';
		return n === 1 ? 'The card is ready. Save it, then copy it to the MiSTer.' : n + ' cards are ready. Save them, then copy them to the MiSTer.';
	}

	// after a game was removed or the choice of cards changed (while games
	// are being read the card is made at the end of that anyway)
	async function change() {
		if (busy) return;
		busy = true;
		mode.disabled = fixqd.disabled = true;
		try {
			const wrong = await render();
			complain(wrong);
			say(ready(), !!wrong.length && !cards.querySelector('.save'));
		} finally {
			mode.disabled = fixqd.disabled = false;
			busy = false;
			if (waiting.length) take([]);
		}
	}

	// items: [{ file }] and [{ entries, dirs, name }] (a folder)
	async function take(items) {
		waiting.push(...items);
		if (busy || !waiting.length) return;
		busy = true;
		mode.disabled = fixqd.disabled = true;
		bar.hidden = false;
		const wrong = [];
		try {
			await arcReady;
			let last = performance.now();
			const tick = async (part) => {
				bar.value = part;
				if (performance.now() - last < 60) return;
				await new Promise((resolve) => setTimeout(resolve));
				last = performance.now();
			};
			const opts = { arc, tick };
			while (waiting.length) {
				const it = waiting.shift();
				const name = it.file ? it.file.name : it.name;
				bar.value = 0;
				say('Reading ' + name);
				await new Promise((resolve) => setTimeout(resolve));
				let found;
				try {
					found = it.file ? await read(it.file, name, opts) : await readFolder(it.entries, it.dirs, name, opts);
				} catch (e) {
					wrong.push(name + ' could not be read: ' + e.message);
					continue;
				}
				wrong.push(...found.problems.map((p) => explain(p.error, p.name)));
				for (const g of found.games) {
					// on a shared card a game is taken only when the card can still be made with it
					if (oneCard() && games.length) {
						say('Adding ' + g.name);
						try {
							await make([...games, g]);
						} catch (e) {
							if (!(e instanceof CardError)) throw e;
							wrong.push(explain(e, g.name));
							continue;
						}
					}
					games.push(g);
				}
			}
			say('Making the card');
			wrong.push(...await render());
			complain(wrong);
			say(ready(), !!wrong.length && !cards.querySelector('.save'));
		} catch (e) {
			complain(wrong);
			say('Something went wrong: ' + e.message, true);
		} finally {
			mode.disabled = fixqd.disabled = false;
			waiting.length = 0;
			bar.hidden = true;
			busy = false;
		}
	}

	$('file').addEventListener('change', (e) => {
		const items = Array.from(e.target.files, (file) => ({ file }));
		e.target.value = '';
		take(items);
	});
	// a chosen folder: its files carry their paths from the folder's name on
	$('folder').addEventListener('change', (e) => {
		const files = Array.from(e.target.files);
		if (!files.length) return;
		const entries = files.map((file) => ({ path: file.webkitRelativePath || file.name, data: file, size: file.size, time: file.lastModified }));
		e.target.value = '';
		take([{ entries, dirs: [], name: entries[0].path.split('/')[0] }]);
	});
	mode.addEventListener('change', change);
	fixqd.addEventListener('change', change);
	$('clear').addEventListener('click', () => { if (!busy) { games.length = 0; change(); } });

	// A dropped folder is walked here; the entries must be taken from the
	// drop event at once, before anything is awaited.
	const fileOf = (entry) => new Promise((resolve, reject) => entry.file(resolve, reject));
	async function walk(entry, path, entries, dirs) {
		if (entry.isFile) {
			const file = await fileOf(entry);
			entries.push({ path, data: file, size: file.size, time: file.lastModified });
			return;
		}
		dirs.push(path);
		const reader = entry.createReader();
		for (;;) {
			const batch = await new Promise((resolve, reject) => reader.readEntries(resolve, reject));
			if (!batch.length) break;
			for (const e of batch) await walk(e, path + '/' + e.name, entries, dirs);
		}
	}
	async function dropped(transfer) {
		const taken = Array.from(transfer.items || [], (item) => (item.kind === 'file' && item.webkitGetAsEntry ? item.webkitGetAsEntry() : null));
		const files = Array.from(transfer.files);
		if (!taken.some((entry) => entry && entry.isDirectory)) return files.map((file) => ({ file }));
		const items = [];
		for (const entry of taken) {
			if (!entry) continue;
			if (entry.isFile) items.push({ file: await fileOf(entry) });
			else {
				const entries = [], dirs = [];
				await walk(entry, entry.name, entries, dirs);
				items.push({ entries, dirs, name: entry.name });
			}
		}
		return items;
	}

	// A game can be dropped anywhere on the page.
	let depth = 0;
	const over = (on) => {
		document.body.classList.toggle('is-over', on);
		ask.textContent = on ? 'Let go to put it on the card' : askText;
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
		dropped(e.dataTransfer).then(take, (error) => say('The folder could not be read: ' + error.message, true));
	});
})();
