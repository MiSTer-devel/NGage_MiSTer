/*
 * QDBench: the payload bench's kernels (sim/cpu/payload-bench), timed on an
 * N-Gage QD from an ordinary application. The same file runs on the phone and
 * on the core.
 *
 * A kernel is the game's or the benchmark's own code, set to work on the
 * bench's own input; its result is compared with the bench's expected one
 * before anything is timed. One "window" is what the bench times: 16 matrix
 * products, a picture's worth of pixels, and so on. A result line gives how
 * many windows ran in how many 1/64 s ticks, and how many ticks the same
 * calls take with nothing behind them. report.py turns that into processor
 * clocks a window.
 *
 * Built as QDProbe is (tools/phoneprobe): no SDK, system calls by ordinal
 * through that program's entry.S, no writable static data. The kernels' code
 * goes into a chunk at the offsets it has in its own program, so it lies in
 * a page as it does when the game runs it; the bench's RAM is a second chunk.
 */
#include "cases.h"

/* ---- the system, as far as this program uses it (stubs: ../phoneprobe/entry.S) ---- */

struct TPtrC16 { u32 len_type; const u16 *ptr; };
struct TPtrC8 { u32 len_type; const u8 *ptr; };
struct RHandle { int handle; };
struct RFile { int session; int subsession; };
enum { EFileWrite = 0x200 };

unsigned User_TickCount(void);
void User_After(int microseconds);
int User_InfoPrint(const struct TPtrC16 *text);
void User_IMB_Range(void *start, void *end);
int UserHal_TickPeriod(int *microseconds);
int RChunk_CreateLocal(struct RHandle *chunk, int size, int max, int owner);
int RChunk_CreateLocalCode(struct RHandle *chunk, int size, int max, int owner);
u8 *RChunk_Base(const struct RHandle *chunk);
int RFs_Connect(struct RHandle *fs, int slots);
int RFs_MkDirAll(struct RHandle *fs, const struct TPtrC16 *path);
int RFile_Replace(struct RFile *f, struct RHandle *fs, const struct TPtrC16 *name, unsigned mode);
int RFile_Write(struct RFile *f, const struct TPtrC8 *data);
int RFile_Flush(struct RFile *f);
void RFsBase_Close(struct RFile *f);

/* the three loops the clock is read from (../phoneprobe/kernels.S) */
typedef u32 kernel(u32 iters, u32 a, u32 b, u32 c);
kernel k_loop, k_loop_add4, k_loop_add8;

/* tramp.S */
u32 k_ctx(u32 windows, const u32 *regs, u32 *saved_sp);
extern const u32 k_ctx_ret[];

#define VERSION "1"
#ifndef APPNAME
#define APPNAME "QDBench"	/* build.sh also makes QDBenchQ: a quarter of the time a kernel, one pass */
#endif
#define APPDIR "?:\\System\\Apps\\" APPNAME "\\"
#define ROM_BASE 0x50000000u
#define KEEP_SIZE 0x4000u		/* behind the bench's RAM: copies of what a window needs afresh */
#define SCRATCH_SIZE 0x1000u
#ifndef TARGET
#define TARGET 512u			/* ticks a kernel is timed over: 8 s, a tick is 0.2 % of it */
#endif
#ifndef PASSES
#define PASSES 2u			/* other threads only add time: report.py keeps the faster reading */
#endif
#define UNDEFINED 0xe7f000f0u		/* fills the code chunk where no kernel's code is */
#define MAX_IMAGES 8
#define MAX_DLLS 4
#define MAX_AGAIN 8

struct env {
	struct RHandle fs;
	struct RFile out;
	int out_ok;
	u32 tick_us;
	u8 *arena;			/* the bench's RAM, BENCH_RAM_SIZE */
	u8 *keep;
	u8 *scratch;
	u8 *code;
	u32 rom_size;
	u32 image_base[MAX_IMAGES];	/* where link address 0x10000000 of each program is */
	u8 image_ok[MAX_IMAGES];
	u32 dll[MAX_DLLS];		/* each ROM file's header, 0: not in this ROM */
	u32 lines;
	char drive;
	int n;
	char line[320];
};

/* a kernel made ready to run */
struct run {
	const struct kcase *c;
	u32 entry, null;		/* the kernel, and a return in its place */
	u32 reg[16];
	u32 *shim;			/* loops: the way back, behind the loop */
	u32 nagain;
	struct { u32 *to; const u32 *from; u32 words; } again[MAX_AGAIN];
};

void *memset(void *p, int c, u32 n)
{
	u8 *b = p;
	while (n--)
		*b++ = (u8)c;
	return p;
}

void *memcpy(void *to, const void *from, u32 n)
{
	u8 *d = to;
	const u8 *s = from;
	while (n--)
		*d++ = *s++;
	return to;
}

static void copyw(u32 *to, const u32 *from, u32 words)
{
	while (words--)
		*to++ = *from++;
}

/* ---- the result file ---- */

static void s(struct env *x, const char *t)
{
	while (*t && x->n < (int)sizeof x->line - 2)
		x->line[x->n++] = *t++;
}

static void digits(struct env *x, u64 v)
{
	char b[24];
	int i = 0;
	do {
		b[i++] = (char)('0' + (u32)(v % 10));
		v /= 10;
	} while (v);
	while (i && x->n < (int)sizeof x->line - 2)
		x->line[x->n++] = b[--i];
}

static void u(struct env *x, u64 v)
{
	s(x, " ");
	digits(x, v);
}

static void d(struct env *x, int v)
{
	s(x, v < 0 ? " -" : " ");
	digits(x, v < 0 ? (u32)-v : (u32)v);
}

static void h(struct env *x, u32 v)
{
	int i;
	if (x->n < (int)sizeof x->line - 12)
		x->line[x->n++] = ' ';
	for (i = 28; i >= 0 && x->n < (int)sizeof x->line - 2; i -= 4)
		x->line[x->n++] = "0123456789abcdef"[(v >> i) & 15];
}

static void end(struct env *x)
{
	struct TPtrC8 des;
	x->line[x->n++] = '\r';
	x->line[x->n++] = '\n';
	if (x->out_ok) {
		des.len_type = (u32)x->n | (1u << 28);
		des.ptr = (const u8 *)x->line;
		RFile_Write(&x->out, &des);
		RFile_Flush(&x->out);
	}
	x->n = 0;
	x->lines++;
}

/* a path "?:\..." as a 16-bit descriptor in buf, with the drive letter put in */
static void path(struct TPtrC16 *des, u16 *buf, char drive, const char *t)
{
	int n = 0;
	while (t[n]) {
		buf[n] = (u8)t[n];
		n++;
	}
	if (drive)
		buf[0] = (u8)drive;
	des->len_type = (u32)n | (1u << 28);
	des->ptr = buf;
}

static void show(const char *t)
{
	struct TPtrC16 des;
	u16 buf[48];
	path(&des, buf, 0, t);
	User_InfoPrint(&des);
	User_After(300000);	/* let it be drawn before the next loop is timed */
}

/* ---- the ROM: a file's header by its name, an export by its ordinal ---- */

static int in_rom(const struct env *x, u32 a, u32 size)
{
	return a >= ROM_BASE && a - ROM_BASE <= x->rom_size && size <= x->rom_size - (a - ROM_BASE) && !(a & 3);
}

static int same_name(const u16 *have, u32 n, const char *want)
{
	u32 i;
	for (i = 0; i < n; i++) {
		u32 a = have[i], b = (u8)want[i];
		if (!b)
			return 0;
		if (a - 'A' < 26)
			a += 32;
		if (b - 'A' < 26)
			b += 32;
		if (a != b)
			return 0;
	}
	return !want[n];
}

static u32 rom_walk(const struct env *x, u32 dir, const char *name, int depth)
{
	u32 p, last;

	if (!in_rom(x, dir, 4) || !in_rom(x, dir, 4 + *(const u32 *)dir))
		return 0;
	p = dir + 4;
	last = p + *(const u32 *)dir;
	while (p + 10 <= last) {
		u32 addr = *(const u32 *)(p + 4);
		u32 att = *(const u8 *)(p + 8), nlen = *(const u8 *)(p + 9);
		if (att & 0x10) {
			u32 r = depth < 8 ? rom_walk(x, addr, name, depth + 1) : 0;
			if (r)
				return r;
		} else if (same_name((const u16 *)(p + 10), nlen, name) && in_rom(x, addr, 0x64)) {
			return addr;
		}
		p += (10 + 2 * nlen + 3) & ~3u;
	}
	return 0;
}

static u32 rom_file(const struct env *x, const char *name)
{
	u32 list = *(const u32 *)(ROM_BASE + 0x94);	/* TRomHeader::iRomRootDirectoryList */
	return in_rom(x, list, 12) ? rom_walk(x, *(const u32 *)(list + 8), name, 0) : 0;
}

static u32 rom_export(const struct env *x, u32 header, u32 ordinal)
{
	u32 count, dir;
	if (!header)
		return 0;
	count = *(const u32 *)(header + 0x3c);		/* TRomImageHeader::iExportDirCount, iExportDir */
	dir = *(const u32 *)(header + 0x40);
	if (!ordinal || ordinal > count || !in_rom(x, dir, 4 * count))
		return 0;
	return ((const u32 *)dir)[ordinal - 1];
}

/* ---- from the bench's addresses to this machine's ---- */

static u32 fix(const struct env *x, const struct kcase *c, u32 v)
{
	u32 i;
	if (v - BENCH_RAM < BENCH_RAM_SIZE)
		return v - BENCH_RAM + (u32)x->arena;
	if (c->image >= 0 && v - LINK_BASE < LINK_SPAN)
		return v - LINK_BASE + x->image_base[(int)c->image];
	for (i = 0; i < nromdlls; i++)
		if (v - romdlls[i].base < romdlls[i].size && x->dll[i])
			return v - romdlls[i].base + x->dll[i];
	return v;
}

/* the kernels' code into its chunk, with the addresses in it put right */
static void build_code(struct env *x)
{
	u32 *p = (u32 *)x->code, i, j;

	for (i = 0; i < code_chunk_size / 4; i++)
		p[i] = UNDEFINED;
	p[0] = 0xe12fff1e;			/* bx lr: what a function's "nothing" is */
	*(u16 *)(x->code + 16) = 0x4770;	/* and the same in Thumb */
	*(u16 *)(x->code + 18) = 0x46c0;
	for (i = 0; i < nimages; i++) {
		const struct image *im = &images[i];
		u32 base = (u32)x->code + im->at - im->lo;

		x->image_base[i] = base;
		x->image_ok[i] = 1;
		for (j = 0; j < im->npieces; j++)
			memcpy((void *)(base + im->pieces[j].off), im->pieces[j].data, im->pieces[j].size);
		for (j = 0; j < im->nrelocs; j++)
			*(u32 *)(base + im->relocs[j]) += base - LINK_BASE;
		for (j = 0; j < im->nimports; j++) {
			u32 a = rom_export(x, x->dll[im->imports[j].dll], im->imports[j].ordinal);
			*(u32 *)(base + im->imports[j].off) = a;
			if (!a)
				x->image_ok[i] = 0;
		}
	}
	for (i = 0; i < ncases; i++) {
		const struct kcase *c = &cases[i];
		if (c->kind == K_LOOP) {
			u32 *w = (u32 *)(x->image_base[(int)c->image] + c->shim);
			w[0] = 0xe59fd000;	/* ldr sp, [pc]: the caller's stack (k_ctx puts it in w[2]) */
			w[1] = 0xe59ff000;	/* ldr pc, [pc]: and back into k_ctx */
			w[2] = 0;
			w[3] = (u32)k_ctx_ret;
		}
	}
	User_IMB_Range(p, p + code_chunk_size / 4);
	/* and push what the data cache still holds of it out to memory */
	for (j = 0; j < 4; j++)
		for (i = 0; i < BENCH_RAM_SIZE; i += 16)
			(void)*(volatile u32 *)(x->arena + i);
}

static int prepare(const struct env *x, const struct kcase *c, struct run *r)
{
	u32 i;

	r->c = c;
	r->nagain = 0;
	r->shim = 0;
	if (c->image < 0) {
		if (!x->dll[c->dll])
			return 0;
		r->entry = x->dll[c->dll] + c->entry;
		for (i = 0; i < c->nguard; i++)
			if (((const u8 *)(r->entry & ~1u))[i] != c->guard[i])
				return 0;
	} else {
		if (!x->image_ok[(int)c->image])
			return 0;
		r->entry = x->image_base[(int)c->image] + c->entry;
		if (c->kind == K_LOOP)
			r->shim = (u32 *)(x->image_base[(int)c->image] + c->shim);
	}
	r->null = (c->entry & 1) ? (u32)x->code + 17 : (u32)x->code;
	for (i = 0; i < 16; i++)
		r->reg[i] = fix(x, c, c->reg[i]);
	return 1;
}

/* the bench's input, as its guest program writes it before a window */
static void load(struct env *x, struct run *r)
{
	const struct kcase *c = r->c;
	u32 *keep = (u32 *)x->keep;
	u32 i, j;

	r->nagain = 0;
	for (i = 0; i < c->nwrites; i++) {
		const struct blob *b = &c->writes[i];
		u32 *to = (u32 *)fix(x, c, b->addr);

		if (b->data) {
			copyw(to, (const u32 *)b->data, b->size / 4);
			for (j = 0; j < b->nrel; j++)
				to[b->rel[j] / 4] = fix(x, c, to[b->rel[j] / 4]);
		} else {
			memset(to, (int)b->value, b->size);
		}
		if (b->again && r->nagain < MAX_AGAIN &&
		    (u32)((u8 *)keep - x->keep) + b->size <= KEEP_SIZE) {
			copyw(keep, to, b->size / 4);
			r->again[r->nagain].to = to;
			r->again[r->nagain].from = keep;
			r->again[r->nagain].words = b->size / 4;
			r->nagain++;
			keep += b->size / 4;
		}
	}
}

static u32 crc32(const u8 *p, u32 n)
{
	u32 c = 0xffffffffu, k;
	while (n--) {
		c ^= *p++;
		for (k = 0; k < 8; k++)
			c = (c >> 1) ^ (0xedb88320u & (0u - (c & 1)));
	}
	return ~c;
}

/* 0 when memory is what the bench expects; otherwise which check failed and where */
static u32 verify(struct env *x, const struct run *r, u32 *where)
{
	const struct kcase *c = r->c;
	u32 i, j;

	for (i = 0; i < c->nchecks; i++) {
		const struct blob *b = &c->checks[i];
		const u32 *have = (const u32 *)fix(x, c, b->addr);

		*where = 0;
		if (!b->data) {
			if (crc32((const u8 *)have, b->size) != b->value)
				return i + 1;
		} else if (b->size <= SCRATCH_SIZE) {
			u32 *want = (u32 *)x->scratch;
			copyw(want, (const u32 *)b->data, b->size / 4);
			for (j = 0; j < b->nrel; j++)
				want[b->rel[j] / 4] = fix(x, c, want[b->rel[j] / 4]);
			for (j = 0; j < b->size / 4; j++)
				if (have[j] != want[j]) {
					*where = 4 * j;
					return i + 1;
				}
		} else {
			return i + 1;
		}
	}
	return 0;
}

/* ---- running and timing ---- */

typedef void fn3(u32, u32, u32);

/* n windows of a kernel, or of the same calls with nothing behind them */
static __attribute__((noinline)) void windows(const struct run *r, u32 n, int nothing)
{
	const struct kcase *c = r->c;

	if (c->kind == K_LOOP) {
		u32 regs[16];
		copyw(regs, r->reg, 15);
		regs[15] = nothing ? (u32)r->shim : r->entry;
		k_ctx(n, regs, r->shim + 2);
	} else {
		fn3 *f = (fn3 *)(nothing ? r->null : r->entry);
		while (n--) {
			u32 a = r->reg[0], b = r->reg[1], e = r->reg[2], i;
			for (i = 0; i < r->nagain; i++)
				copyw(r->again[i].to, r->again[i].from, r->again[i].words);
			for (i = c->iterations; i; i--) {
				f(a, b, e);
				a += c->stride[0];
				b += c->stride[1];
				e += c->stride[2];
			}
		}
	}
}

/* ticks n windows take, started on a tick's edge */
static u32 timed(const struct run *r, u32 n, int nothing)
{
	u32 t0 = User_TickCount(), t1;
	do
		t1 = User_TickCount();
	while (t1 == t0);
	windows(r, n, nothing);
	return User_TickCount() - t1;
}

/* one line:  k NAME PASS : ok WINDOWS UNITS TICKS TICKS-OF-NOTHING */
static void bench(struct env *x, const struct kcase *c, u32 pass)
{
	struct run r;
	u32 n = 1, t, where = 0, bad;

	s(x, "k ");
	s(x, c->name);
	u(x, pass);
	s(x, " :");
	if (!prepare(x, c, &r)) {
		s(x, " skip");
		end(x);
		return;
	}
	load(x, &r);
	windows(&r, 1, 0);
	bad = verify(x, &r, &where);
	if (bad) {
		s(x, " bad");
		u(x, bad);
		u(x, where);
		end(x);
		return;
	}
	load(x, &r);
	for (;;) {
		t = timed(&r, n, 0);
		if (t >= 6 || n >= 0x04000000u)
			break;
		n *= t < 2 ? 8 : 2;
	}
	if (t) {
		u64 want = (u64)n * TARGET / t;
		n = want < 1 ? 1 : want > 0x40000000u ? 0x40000000u : (u32)want;
	}
	t = timed(&r, n, 0);
	s(x, " ok");
	u(x, n);
	u(x, c->units);
	u(x, t);
	u(x, timed(&r, n, 1));
	end(x);
}

static u32 timed_loop(kernel *k, u32 iters)
{
	u32 t0 = User_TickCount(), t1;
	do
		t1 = User_TickCount();
	while (t1 == t0);
	k(iters, 0, 0, 0);
	return User_TickCount() - t1;
}

/* a line as QDProbe writes it:  name p1 p2 : iters units ticks ps */
static void measure(struct env *x, const char *name, u32 p1, kernel *k)
{
	u32 iters = 1, ticks;

	for (;;) {
		ticks = timed_loop(k, iters);
		if (ticks >= 6 || iters >= 0x10000000u)
			break;
		iters *= ticks < 2 ? 8 : 2;
	}
	if (ticks) {
		u64 want = (u64)iters * 256 / ticks;
		iters = want > 0xe0000000u ? 0xe0000000u : want < 1 ? 1 : (u32)want;
		ticks = timed_loop(k, iters);
	}
	s(x, name);
	u(x, p1);
	u(x, 0);
	s(x, " :");
	u(x, iters);
	u(x, 1);
	u(x, ticks);
	u(x, (u64)ticks * x->tick_us * 1000000u / iters);
	end(x);
}

/* the three loops report.py reads the clock from */
static void clockloops(struct env *x)
{
	measure(x, "cpu.loop", 0, k_loop);
	measure(x, "cpu.loop_add", 4, k_loop_add4);
	measure(x, "cpu.loop_add", 8, k_loop_add8);
}

/* wait until the phone has stopped doing other things: two readings of the
   plain loop in a row within 2 % of the fastest seen (at most 90 s) */
static void settle(struct env *x)
{
	u32 iters = 1, t, best = 0xffffffffu, prev = 0, n = 0, t0 = User_TickCount();

	for (;;) {
		t = timed_loop(k_loop, iters);
		if (t >= 8 || iters >= 0x08000000u)
			break;
		iters *= t < 2 ? 8 : 2;
	}
	iters = (u32)((u64)iters * 48 / (t ? t : 1));
	do {
		t = timed_loop(k_loop, iters);
		n++;
		if (t < best)
			best = t;
		if (prev && t * 50 <= best * 51 && prev * 50 <= best * 51)
			break;
		prev = t;
	} while (User_TickCount() - t0 < 90 * 64);
	s(x, "settle"); u(x, n); u(x, best); u(x, t); u(x, User_TickCount() - t0); end(x);
}

void probe_main(void)
{
	struct env x;
	struct RHandle chunk;
	struct TPtrC16 des;
	u16 nm[64];
	u32 t0, i, pass, size;
	int r, us = 0;

	memset(&x, 0, sizeof x);
	t0 = User_TickCount();
	if (RFs_Connect(&x.fs, -1) != 0)
		return;
	for (x.drive = 'E'; x.drive >= 'C' && !x.out_ok; x.drive -= 2) {
		path(&des, nm, x.drive, APPDIR);
		RFs_MkDirAll(&x.fs, &des);
		path(&des, nm, x.drive, APPDIR "result.txt");
		if (RFile_Replace(&x.out, &x.fs, &des, EFileWrite) == 0)
			x.out_ok = 1;
	}
	x.drive += 2;
	if (!x.out_ok) {
		show(APPNAME ": no result file");
		return;
	}
	show(APPNAME " started");
	s(&x, "qdbench " VERSION); u(&x, ncases); u(&x, TARGET); end(&x);
	UserHal_TickPeriod(&us);
	x.tick_us = us > 0 ? (u32)us : 15625;
	s(&x, "tick_us"); u(&x, x.tick_us); end(&x);

	size = BENCH_RAM_SIZE + KEEP_SIZE + SCRATCH_SIZE;
	r = RChunk_CreateLocal(&chunk, (int)size, (int)size, 0);
	s(&x, "datachunk"); d(&x, r); u(&x, size);
	if (r == 0) {
		x.arena = RChunk_Base(&chunk);
		x.keep = x.arena + BENCH_RAM_SIZE;
		x.scratch = x.keep + KEEP_SIZE;
		h(&x, (u32)x.arena);
		memset(x.arena, 0, size);
	}
	end(&x);
	r = RChunk_CreateLocalCode(&chunk, (int)code_chunk_size, (int)code_chunk_size, 0);
	s(&x, "codechunk"); d(&x, r);
	if (r != 0) {
		r = RChunk_CreateLocal(&chunk, (int)code_chunk_size, (int)code_chunk_size, 0);
		d(&x, r);
	}
	if (r == 0) {
		x.code = RChunk_Base(&chunk);
		h(&x, (u32)x.code);
	}
	end(&x);
	if (!x.arena || !x.code || nimages > MAX_IMAGES || nromdlls > MAX_DLLS) {
		show(APPNAME ": no memory");
		RFsBase_Close(&x.out);
		return;
	}

	x.rom_size = *(const u32 *)(ROM_BASE + 0x90);
	if (x.rom_size > 0x02000000u)
		x.rom_size = 0;
	for (i = 0; i < nromdlls; i++) {
		x.dll[i] = rom_file(&x, romdlls[i].name);
		s(&x, "rom "); s(&x, romdlls[i].name); h(&x, x.dll[i]); end(&x);
	}
	build_code(&x);
	for (i = 0; i < nimages; i++) {
		s(&x, "image"); u(&x, i); h(&x, x.image_base[i] + images[i].lo); u(&x, x.image_ok[i]); end(&x);
	}

	settle(&x);
	for (pass = 1; pass <= PASSES; pass++) {
		show(pass == 1 ? APPNAME ": first pass" : APPNAME ": second pass");
		clockloops(&x);
		for (i = 0; i < ncases; i++)
			bench(&x, &cases[i], pass);
	}
	clockloops(&x);
	s(&x, "done"); u(&x, x.lines); u(&x, User_TickCount() - t0); end(&x);
	RFsBase_Close(&x.out);
	show(APPNAME " finished");
	User_After(1500000);
}
