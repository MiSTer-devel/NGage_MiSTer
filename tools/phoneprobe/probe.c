/*
 * QDProbe: measurements of an N-Gage QD from an ordinary application.
 *
 * The same file runs on the phone and on the core; a line of the result is a
 * loop, how often it ran and how many 1/64 s ticks that took. What the
 * figures say about the processor (clock, cycle counts, cache and TLB
 * geometry, what a miss costs) is worked out afterwards, by report.py.
 *
 * Built as a Symbian OS 6.1 application DLL without the SDK: the system's
 * functions are called by ordinal through the stubs in entry.S, and its
 * classes are the plain structures below. No writable static data (a DLL of
 * that system cannot have any): all state is in struct ctx on the stack and
 * in two chunks.
 */

typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
typedef unsigned long long u64;

/* ---- the system, as far as the probe uses it ---- */

struct TPtrC16 { u32 len_type; const u16 *ptr; };	/* type 1 in the top four bits */
struct TPtrC8 { u32 len_type; const u8 *ptr; };
struct TPtr8 { u32 len_type; int maxlen; u8 *ptr; };	/* type 2 */
#define DES_LEN(d) ((d).len_type & 0x0fffffff)

struct RHandle { int handle; };				/* RChunk, RFs */
struct RFile { int session; int subsession; };

enum { EFileWrite = 0x200, EFileShareAny = 2 };

unsigned User_TickCount(void);
unsigned User_FastCounter(void);
void User_After(int microseconds);
int User_InfoPrint(const struct TPtrC16 *text);
void User_IMB_Range(void *start, void *end);
int UserHal_MachineInfo(struct TPtr8 *info);
int UserHal_MemoryInfo(struct TPtr8 *info);
int UserHal_TickPeriod(int *microseconds);
int RChunk_CreateLocal(struct RHandle *chunk, int size, int max, int owner);
int RChunk_CreateLocalCode(struct RHandle *chunk, int size, int max, int owner);
u8 *RChunk_Base(const struct RHandle *chunk);
void RHandleBase_Close(struct RHandle *h);
void *Mem_Copy(void *to, const void *from, int length);
int RFs_Connect(struct RHandle *fs, int slots);
int RFs_Delete(struct RHandle *fs, const struct TPtrC16 *name);
int RFs_MkDirAll(struct RHandle *fs, const struct TPtrC16 *path);
int RFile_Replace(struct RFile *f, struct RHandle *fs, const struct TPtrC16 *name, unsigned mode);
int RFile_Open(struct RFile *f, struct RHandle *fs, const struct TPtrC16 *name, unsigned mode);
int RFile_Write(struct RFile *f, const struct TPtrC8 *data);
int RFile_Read(const struct RFile *f, struct TPtr8 *data);
int RFile_Flush(struct RFile *f);
void RFsBase_Close(struct RFile *f);
int HAL_Get(int attribute, int *value);

/* ---- the kernels (kernels.S) ---- */

typedef u32 kernel(u32 iters, u32 a, u32 b, u32 c);
kernel k_loop, k_loop_add4, k_loop_add8, k_nt4, k_tk4, k_brpat, k_brrand, k_brrand_ref;
kernel k_mul4, k_mla4, k_umull4, k_smull4, k_smlal4;
kernel k_ldr_use4, k_ldr_nouse4, k_ldrb_use4, k_ldrb_nouse4, k_ldrsh_use4, k_str4;
kernel k_stmldm, k_call_bx, k_call_mov, k_ldrpc, k_shreg4, k_thumb_loop;
kernel k_chase4, k_rd_stride, k_wr_stride, k_ldst_stride, k_stld_stride;
kernel k_wburst, k_wburst_ref, k_sled, k_sum32;
extern const u32 sled_stub[4], sled_stub_b[4];

/* ---- state ---- */

#define VERSION "2"
#ifndef APPNAME
#define APPNAME "QDProbe"	/* build.sh also makes QDQuick: -DQUICK, the open questions only */
#endif
#ifdef QUICK
#define MODE "quick"
#else
#define MODE "full"
#endif
#define APPDIR "?:\\System\\Apps\\" APPNAME "\\"
#define KB 1024u
#define MB (1024u * 1024u)
#define ROM_BASE 0x50000000u
#define ROM_PROBE (ROM_BASE + 0x100000u)	/* 128 KB of the ROM image, read as data */
#define SCRATCH (64 * KB)			/* at the top of the data chunk */
#define IO_BLOCK 4096u

struct ctx {
	struct RHandle fs;
	struct RFile out;
	int out_ok;
	u32 tick_us;
	u8 *data;		/* data chunk: test area, then SCRATCH */
	u32 data_size;		/* size of the test area */
	u8 *scratch;
	u8 *code;		/* code chunk: the sled, its branch in a stub's third word */
	u8 *code_b;		/* a second one, the branch in the second word */
	u32 code_size;
	u32 rom_size;
	u32 tests;
	char drive;
	int n;
	char line[320];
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

/* ---- the result file ---- */

static void s(struct ctx *x, const char *t)
{
	while (*t && x->n < (int)sizeof x->line - 2)
		x->line[x->n++] = *t++;
}

static void digits(struct ctx *x, u64 v)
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

static void u(struct ctx *x, u64 v)
{
	s(x, " ");
	digits(x, v);
}

static void d(struct ctx *x, int v)
{
	s(x, v < 0 ? " -" : " ");
	digits(x, v < 0 ? (u32)-v : (u32)v);
}

static void h(struct ctx *x, u32 v)
{
	int i;
	if (x->n < (int)sizeof x->line - 12)
		x->line[x->n++] = ' ';
	for (i = 28; i >= 0 && x->n < (int)sizeof x->line - 2; i -= 4)
		x->line[x->n++] = "0123456789abcdef"[(v >> i) & 15];
}

static void end(struct ctx *x)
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

/* ---- timing ---- */

/* ticks a kernel takes, started on a tick's edge */
static u32 timed(kernel *k, u32 iters, u32 a, u32 b, u32 c)
{
	u32 t0 = User_TickCount(), t1;
	do
		t1 = User_TickCount();
	while (t1 == t0);
	k(iters, a, b, c);
	return User_TickCount() - t1;
}

/*
 * One result line:  name p1 p2 : iters units ticks ps
 * The kernel runs iters times, doing units things each time (loads, stubs,
 * instructions of the kind measured); ps is picoseconds a unit.
 */
static void measure(struct ctx *x, const char *name, u32 p1, u32 p2,
		    kernel *k, u32 a, u32 b, u32 c, u32 units, u32 target)
{
	u32 iters = 1, ticks;
	u64 want;

	for (;;) {
		ticks = timed(k, iters, a, b, c);
		if (ticks >= 6 || iters >= 0x10000000u)
			break;
		iters *= ticks < 2 ? 8 : 2;
	}
	if (ticks) {
		want = (u64)iters * target / ticks;
		if (want > 0xe0000000u)
			want = 0xe0000000u;
		if (want < 1)
			want = 1;
		iters = (u32)want;
		ticks = timed(k, iters, a, b, c);
	}
	s(x, name);
	u(x, p1);
	u(x, p2);
	s(x, " :");
	u(x, iters);
	u(x, units);
	u(x, ticks);
	u(x, (u64)ticks * x->tick_us * 1000000u / ((u64)iters * units));
	end(x);
	x->tests++;
}

/* ---- data-side helpers ---- */

/*
 * A ring of count nodes in the data chunk; node i is at
 * base + i * stride + ((i * 16) & wobble), and its first word points at the
 * next node in order, or at the next in a scrambled order.
 */
static u32 ring(u8 *base, u32 count, u32 stride, u32 wobble, int scrambled)
{
	u32 j, prev = 0, first = 0;
	for (j = 0; j <= count; j++) {
		u32 i = j == count ? 0 : scrambled ? (u32)((u64)j * 65521u % count) : j;
		u32 at = (u32)base + i * stride + ((i * 16) & wobble);
		if (j == 0)
			first = at;
		else
			*(u32 *)prev = at;
		prev = at;
	}
	return first;
}

static void chase(struct ctx *x, const char *name, u32 count, u32 stride,
		  u32 wobble, int scrambled, u32 target)
{
	u32 span = (count - 1) * stride + (wobble ? 4096 : 0) + 4;
	if (span > x->data_size)
		return;
	measure(x, name, stride, count, k_chase4,
		ring(x->data, count, stride, wobble, scrambled), 0, 0, 4, target);
}

/* wait until the phone has stopped doing other things: two readings of the
   plain loop in a row within 2 % of the fastest seen (at most 90 s) */
static void settle(struct ctx *x)
{
	u32 iters = 1, t, best = 0xffffffffu, prev = 0, n = 0, t0 = User_TickCount();

	for (;;) {
		t = timed(k_loop, iters, 0, 0, 0);
		if (t >= 8 || iters >= 0x08000000u)
			break;
		iters *= t < 2 ? 8 : 2;
	}
	iters = (u32)((u64)iters * 48 / (t ? t : 1));
	do {
		t = timed(k_loop, iters, 0, 0, 0);
		n++;
		if (t < best)
			best = t;
		if (prev && t * 50 <= best * 51 && prev * 50 <= best * 51)
			break;
		prev = t;
	} while (User_TickCount() - t0 < 90 * 64);
	s(x, "settle"); u(x, n); u(x, best); u(x, t); u(x, User_TickCount() - t0); end(x);
}

static u32 k_memcpy(u32 iters, u32 to, u32 from, u32 length)
{
	while (iters--)
		Mem_Copy((void *)to, (const void *)from, (int)length);
	return 0;
}

static u32 k_tickcount(u32 iters, u32 a, u32 b, u32 c)
{
	(void)a; (void)b; (void)c;
	while (iters--)
		User_TickCount();
	return 0;
}

/* ---- the groups ---- */

static void info(struct ctx *x)
{
	u8 buf[160];
	struct TPtr8 des;
	int i, v, r;
	u32 t0, t1, f0, f1;
	const u32 *rom = (const u32 *)ROM_BASE;

	s(x, "tick_us"); u(x, x->tick_us); end(x);

	memset(buf, 0, sizeof buf);
	des.len_type = 2u << 28; des.maxlen = sizeof buf; des.ptr = buf;
	r = UserHal_MachineInfo(&des);
	s(x, "machineinfo"); d(x, r); u(x, DES_LEN(des)); s(x, " :");
	for (i = 0; i < (int)DES_LEN(des) && i < 96; i += 4)
		h(x, *(u32 *)(buf + i));
	end(x);

	memset(buf, 0, sizeof buf);
	des.len_type = 2u << 28; des.maxlen = sizeof buf; des.ptr = buf;
	r = UserHal_MemoryInfo(&des);
	s(x, "memoryinfo"); d(x, r); u(x, DES_LEN(des)); s(x, " :");
	for (i = 0; i < (int)DES_LEN(des) && i < 32; i += 4)
		u(x, *(u32 *)(buf + i));
	end(x);

	s(x, "hal");
	for (i = 0; i < 100; i++) {
		v = 0;
		if (HAL_Get(i, &v) == 0) {
			u(x, (u32)i);
			s(x, "=");
			h(x, (u32)v);
			if (x->n > 240) {
				end(x);
				s(x, "hal");
			}
		}
	}
	end(x);

	/* the ROM header's data fields */
	for (i = 0x80; i < 0xe4; i += 0x20) {
		int j;
		s(x, "romheader"); h(x, ROM_BASE + (u32)i); s(x, " :");
		for (j = 0; j < 0x20; j += 4)
			h(x, rom[(i + j) / 4]);
		end(x);
	}
	x->rom_size = rom[0x90 / 4];

	/* what the fast counter counts in 64 ticks */
	t0 = User_TickCount();
	do t1 = User_TickCount(); while (t1 == t0);
	f0 = User_FastCounter();
	do t0 = User_TickCount(); while (t0 - t1 < 64);
	f1 = User_FastCounter();
	s(x, "fastcounter"); h(x, f0); h(x, f1); u(x, f1 - f0); end(x);
}

/* the three loops report.py reads the clock from */
static void clockloops(struct ctx *x)
{
	measure(x, "cpu.loop", 0, 0, k_loop, 0, 0, 0, 1, 128);
	measure(x, "cpu.loop_add", 4, 0, k_loop_add4, 0, 0, 0, 1, 128);
	measure(x, "cpu.loop_add", 8, 0, k_loop_add8, 0, 0, 0, 1, 128);
}

/* multiplies by multipliers of other shapes: p1 is the index into v */
static void mulx(struct ctx *x)
{
	static const u32 v[] = { 0xff, 0xffff, 0xffffff, 0xffffffffu, 0x80000000u, 0x00800000u };
	u32 i;
	for (i = 0; i < sizeof v / sizeof *v; i++) {
		measure(x, "cpu.mul_by", i, 0, k_mul4, 0x12345, v[i], 0, 1, 128);
		measure(x, "cpu.umull_by", i, 0, k_umull4, 0x12345, v[i], 0, 1, 128);
		measure(x, "cpu.smull_by", i, 0, k_smull4, 0x12345, v[i], 0, 1, 128);
	}
}

static void cpu(struct ctx *x)
{
	enum { T = 128 };
	u32 *w = (u32 *)x->scratch;

	w[0] = 0x12345678;
	w[1] = (u32)&w[1];
	clockloops(x);
	measure(x, "cpu.thumb_loop", 0, 0, k_thumb_loop, 0, 0, 0, 1, T);
	measure(x, "cpu.branch_not_taken", 4, 0, k_nt4, 0, 0, 0, 1, T);
	measure(x, "cpu.branch_taken", 4, 0, k_tk4, 0, 0, 0, 1, T);
	measure(x, "cpu.branch_pattern", 0, 0, k_brpat, 0, 0, 0, 1, T);		/* never */
	measure(x, "cpu.branch_pattern", 1, 0, k_brpat, 0xffffffffu, 0, 0, 1, T);	/* always */
	measure(x, "cpu.branch_pattern", 2, 0, k_brpat, 0x55555555u, 0, 0, 1, T);	/* alternating */
	measure(x, "cpu.branch_pattern", 3, 0, k_brpat, 0x9d2c5681u, 0, 0, 1, T);	/* 32-bit pattern */
	measure(x, "cpu.branch_random", 0, 0, k_brrand, 0xace1ace1u, 0x80200003u, 0, 1, T);
	measure(x, "cpu.branch_random_ref", 0, 0, k_brrand_ref, 0xace1ace1u, 0x80200003u, 0, 1, T);
	measure(x, "cpu.mul", 8, 0, k_mul4, 0x12345, 0x7f, 0, 1, T);
	measure(x, "cpu.mul", 16, 0, k_mul4, 0x12345, 0x7fff, 0, 1, T);
	measure(x, "cpu.mul", 24, 0, k_mul4, 0x12345, 0x7fffff, 0, 1, T);
	measure(x, "cpu.mul", 32, 0, k_mul4, 0x12345, 0x7fffffff, 0, 1, T);
	measure(x, "cpu.mul_neg", 8, 0, k_mul4, 0x12345, 0xffffff80u, 0, 1, T);
	measure(x, "cpu.mla", 8, 0, k_mla4, 0x12345, 0x7f, 0, 1, T);
	measure(x, "cpu.mla", 32, 0, k_mla4, 0x12345, 0x7fffffff, 0, 1, T);
	measure(x, "cpu.umull", 8, 0, k_umull4, 0x12345, 0x7f, 0, 1, T);
	measure(x, "cpu.umull", 32, 0, k_umull4, 0x12345, 0x7fffffff, 0, 1, T);
	measure(x, "cpu.smull", 8, 0, k_smull4, 0x12345, 0x7f, 0, 1, T);
	measure(x, "cpu.smull", 32, 0, k_smull4, 0x12345, 0x7fffffff, 0, 1, T);
	measure(x, "cpu.smlal", 32, 0, k_smlal4, 0x12345, 0x7fffffff, 0, 1, T);
	measure(x, "cpu.ldr_use", 4, 0, k_ldr_use4, (u32)w, 0, 0, 1, T);
	measure(x, "cpu.ldr_nouse", 4, 0, k_ldr_nouse4, (u32)w, 0, 0, 1, T);
	measure(x, "cpu.ldrb_use", 4, 0, k_ldrb_use4, (u32)w, 0, 0, 1, T);
	measure(x, "cpu.ldrb_nouse", 4, 0, k_ldrb_nouse4, (u32)w, 0, 0, 1, T);
	measure(x, "cpu.ldrsh_use", 4, 0, k_ldrsh_use4, (u32)w, 0, 0, 1, T);
	measure(x, "cpu.ldr_chase", 4, 0, k_chase4, (u32)&w[1], 0, 0, 1, T);
	measure(x, "cpu.str", 4, 0, k_str4, (u32)w, 0, 0, 1, T);
	measure(x, "cpu.stm_ldm", 8, 0, k_stmldm, 0, 0, 0, 1, T);
	measure(x, "cpu.call_bx", 0, 0, k_call_bx, 0, 0, 0, 1, T);
	measure(x, "cpu.call_mov", 0, 0, k_call_mov, 0, 0, 0, 1, T);
	measure(x, "cpu.ldr_pc", 0, 0, k_ldrpc, (u32)&w[2], 0, 0, 1, T);
	measure(x, "cpu.shift_reg", 4, 0, k_shreg4, 0x12345, 7, 0, 1, T);
	measure(x, "cpu.exec_call", 0, 0, k_tickcount, 0, 0, 0, 1, T);
}

static void dcache(struct ctx *x)
{
	enum { T = 64, R = 128 * KB };
	static const u16 strides[] = { 4, 8, 16, 32, 64, 128, 256 };
	static const u8 sizes[] = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 14, 16, 18, 20, 24, 32, 48, 64 };
	static const u8 k4k[] = { 1, 2, 3, 4, 5, 6, 8, 12, 16, 24, 32, 48 };
	static const u8 k64k[] = { 2, 3, 4, 5, 8, 16, 24 };
	static const u16 spacings[] = { 512, 1024, 2048, 8192, 16384, 32768 };
	static const u8 k256[] = { 16, 32, 33, 34, 40, 48, 64, 65, 66, 72, 96, 128 };
	static const u8 k1k[] = { 8, 9, 16, 17, 24, 32, 33, 64, 65, 72 };
	u32 i;

	/* line length: one load every stride bytes over 128 KB, far more than any cache */
	for (i = 0; i < sizeof strides / sizeof *strides; i++)
		chase(x, "d.stride", R / strides[i], strides[i], 0, 0, T);
	/* the same lines in a scrambled order: nothing can read ahead */
	chase(x, "d.scrambled", R / 16, 16, 0, 1, T);
	chase(x, "d.scrambled", R / 32, 32, 0, 1, T);
	/* size: a load every 16 bytes over a growing area */
	for (i = 0; i < sizeof sizes; i++)
		chase(x, "d.size", sizes[i] * KB / 16, 16, 0, 0, T);
	/* ways: loads a fixed distance apart, which share a set when the distance
	   is a multiple of a way's size */
	for (i = 0; i < sizeof k4k; i++)
		chase(x, "d.ways", k4k[i], 4096, 0, 0, T);
	for (i = 0; i < sizeof k64k; i++)
		chase(x, "d.ways", k64k[i], 65536, 0, 0, T);
	for (i = 0; i < sizeof spacings / sizeof *spacings; i++) {
		chase(x, "d.ways", 3, spacings[i], 0, 0, T);
		chase(x, "d.ways", 5, spacings[i], 0, 0, T);
	}
	for (i = 0; i < sizeof k256; i++)
		chase(x, "d.ways", k256[i], 256, 0, 0, T);
	for (i = 0; i < sizeof k1k; i++)
		chase(x, "d.ways", k1k[i], 1024, 0, 0, T);
}

static void dtlb(struct ctx *x)
{
	static const u16 pages[] = { 4, 8, 16, 24, 32, 40, 48, 56, 60, 62, 63, 64, 65, 66,
				     68, 72, 80, 96, 128, 192, 256, 384 };
	u32 i;
	/* one load a page, each in a line of its own set: only the TLB can miss */
	for (i = 0; i < sizeof pages / sizeof *pages; i++)
		chase(x, "d.tlb", pages[i], 4096, 0xff0, 0, 64);
}

static void memory(struct ctx *x)
{
	enum { T = 64, R = 128 * KB };
	static const u16 strides[] = { 4, 16, 32, 64, 256 };
	static const u8 bursts[] = { 1, 2, 3, 4, 6, 8, 12, 16, 24, 32 };
	u32 i, frame = 176 * 208 * 2;
	u32 a = (u32)x->data;

	for (i = 0; i < sizeof strides / sizeof *strides; i++) {
		u32 st = strides[i];
		measure(x, "m.read_ram", st, 0, k_rd_stride, a, R / st, st, R / st, T);
		if (x->rom_size >= 2 * MB)
			measure(x, "m.read_rom", st, 0, k_rd_stride, ROM_PROBE, R / st, st, R / st, T);
		measure(x, "m.write_ram", st, 0, k_wr_stride, a, R / st, st, R / st, T);
	}
	measure(x, "m.write_hit", 16, 0, k_wr_stride, a, 64, 16, 64, T);
	measure(x, "m.read_hit", 16, 0, k_rd_stride, a, 64, 16, 64, T);
	for (i = 1; i < 4; i++) {
		u32 st = strides[i];
		measure(x, "m.load_store", st, 0, k_ldst_stride, a, R / st, st, R / st, T);
		measure(x, "m.store_load", st, 0, k_stld_stride, a, R / st, st, R / st, T);
	}
	measure(x, "m.burst_ref", 0, 0, k_wburst_ref, a, R / 16 / 8, 8, R / 16 / 8, T);
	for (i = 0; i < sizeof bursts; i++)
		measure(x, "m.burst", bursts[i], 0, k_wburst, a, R / 16 / bursts[i], bursts[i],
			R / 16 / bursts[i], T);
	/* the system's Mem::Copy: a picture's worth, and 64 bytes that stay cached */
	measure(x, "m.memcopy", frame, 0, k_memcpy, a, a + x->data_size / 2, frame, 1, T);
	measure(x, "m.memcopy", 64, 0, k_memcpy, a, a + 4096, 64, 1, T);
}

/* stubs of a sled: code is its chunk, bias the distance from a stub's start
   to where its branch's PC points (16 for the first sled, 12 for the second) */
static void sled(struct ctx *x, const char *name, const u8 *code, u32 bias, u32 count, u32 stride)
{
	if (!code || (count - 1) * stride + 16 > x->code_size)
		return;
	measure(x, name, stride, count, k_sled, (u32)code, count, stride - bias, count, 64);
}

static void icache(struct ctx *x)
{
	enum { R = 128 * KB };
	static const u16 strides[] = { 16, 32, 64, 128, 256 };
	static const u8 sizes[] = { 1, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 24, 28, 32, 40, 48, 64, 128 };
	static const u8 k8k[] = { 1, 2, 3, 4, 5, 8, 16, 32, 48 };
	static const u8 kfew[] = { 2, 3, 4, 5, 8, 16 };
	static const u8 k1k[] = { 8, 16, 17, 24, 32, 33, 48, 64, 65, 72, 96 };
	static const u8 k256[] = { 32, 64, 65, 66, 72, 96, 128, 129, 160 };
	static const u8 pages[] = { 4, 8, 16, 24, 32, 40, 48, 56, 60, 62, 63, 64, 65, 66,
				    68, 72, 80, 96, 120 };
	u32 i;

	for (i = 0; i < sizeof strides / sizeof *strides; i++)
		sled(x, "i.stride", x->code, 16, R / strides[i], strides[i]);
	for (i = 0; i < sizeof sizes; i++)
		sled(x, "i.size", x->code, 16, sizes[i] * KB / 16, 16);
	for (i = 0; i < sizeof k8k; i++)
		sled(x, "i.ways", x->code, 16, k8k[i], 8192);
	for (i = 0; i < sizeof kfew; i++) {
		sled(x, "i.ways", x->code, 16, kfew[i], 4096);
		sled(x, "i.ways", x->code, 16, kfew[i], 16384);
		sled(x, "i.ways", x->code, 16, kfew[i], 65536);
	}
	for (i = 0; i < sizeof k1k; i++)
		sled(x, "i.ways", x->code, 16, k1k[i], 1024);
	for (i = 0; i < sizeof k256; i++)
		sled(x, "i.ways", x->code, 16, k256[i], 256);
	for (i = 0; i < sizeof pages; i++)
		sled(x, "i.tlb", x->code, 16, pages[i], 4096 + 16);
}

/*
 * The code cache's line length. The first sled's stub branches from its
 * third word, so the two words fetched behind the branch reach into the
 * next 16 bytes; the second sled's stub ("j") branches from its second word
 * and they stay inside the stub. With 32-byte lines a stub every 32 bytes
 * costs twice a stub every 16 in both sleds; with 16-byte lines it costs
 * the same in the second.
 */
static void iline(struct ctx *x)
{
	enum { R = 128 * KB };
	static const u16 strides[] = { 16, 32, 48, 64, 128, 256 };
	static const u16 n16[] = { 512, 1024, 1152, 1280, 1536, 2048 };
	static const u16 n32[] = { 256, 512, 576, 640, 768, 1024 };
	static const u8 k[] = { 1, 2, 3, 4, 5, 8 };
	u32 i;

	if (!x->code || !x->code_b)
		return;
	/* after this the code cache holds lines of the first sled only: nothing
	   stale can stand at the second sled's addresses */
	k_sled(4, (u32)x->code, 2048, 0);
	sled(x, "i.stride", x->code, 16, R / 16, 16);
	sled(x, "i.stride", x->code, 16, R / 32, 32);
	sled(x, "i.ways", x->code, 16, 3, 8192);
	sled(x, "i.ways", x->code, 16, 4, 8192);
	for (i = 0; i < sizeof strides / sizeof *strides; i++)
		sled(x, "j.stride", x->code_b, 12, R / strides[i], strides[i]);
	for (i = 0; i < sizeof n16 / sizeof *n16; i++)
		sled(x, "j.size", x->code_b, 12, n16[i], 16);
	for (i = 0; i < sizeof n32 / sizeof *n32; i++)
		sled(x, "j.size", x->code_b, 12, n32[i], 32);
	for (i = 0; i < sizeof k; i++)
		sled(x, "j.ways", x->code_b, 12, k[i], 8192);
	sled(x, "j.ways", x->code_b, 12, 3, 16384);
	sled(x, "j.ways", x->code_b, 12, 4, 16384);
}

/* three loads that share a set, at other distances and other places: on the
   phone they cost 39 clocks each 4 KB apart and 30 from 8 KB on */
static void dscan(struct ctx *x)
{
	static const u8 pages[] = { 1, 2, 3, 4, 5, 6, 7, 15, 16, 17 };
	u32 i;
	for (i = 0; i < sizeof pages; i++)
		chase(x, "d.three", 3, pages[i] * 4096u, 0, 0, 64);
	for (i = 1; i <= 3; i++)
		if (i * 256 * KB + 3 * 4096 <= x->data_size)
			measure(x, "d.three_at", i * 256, 4096, k_chase4,
				ring(x->data + i * 256 * KB, 3, 4096, 0, 0), 0, 0, 4, 64);
}

/* what a call costs when the code cache holds none of its code: 2048 stubs
   of the first sled (32 KB, every line of the cache twice over), then
   nothing (0), User::TickCount (1) or Mem::Copy of 64 bytes (2), whose code
   is in the ROM, in flash */
static u32 k_cold(u32 iters, u32 entry, u32 what, u32 scratch)
{
	while (iters--) {
		k_sled(1, entry, 2048, 0);
		if (what == 1)
			User_TickCount();
		else if (what == 2)
			Mem_Copy((void *)scratch, (const void *)(scratch + 256), 64);
	}
	return 0;
}

static void cold(struct ctx *x)
{
	u32 i;
	if (!x->code)
		return;
	for (i = 0; i < 3; i++)
		measure(x, "i.cold", i, 0, k_cold, (u32)x->code, i, (u32)x->scratch + 1024, 1, 256);
}

/* write, read back and delete a file of length bytes; ticks and wrong bytes */
static void storage(struct ctx *x, char drive, const char *name, u32 length)
{
	struct TPtrC16 des;
	struct TPtrC8 wr;
	struct TPtr8 rd;
	struct RFile f;
	u16 nm[64];
	u8 *buf = x->scratch + 8 * KB, *back = buf + IO_BLOCK;
	u32 i, off, t0, t1, t2, t3, wrong = 0;
	int r;

	path(&des, nm, drive, name);
	for (i = 0; i < IO_BLOCK; i++)
		buf[i] = (u8)(i * 7 + (i >> 8) * 13 + 1);
	t0 = User_TickCount();
	r = RFile_Replace(&f, &x->fs, &des, EFileWrite);
	for (off = 0; r == 0 && off < length; off += IO_BLOCK) {
		buf[0] = (u8)(off / IO_BLOCK);
		wr.len_type = IO_BLOCK | (1u << 28);
		wr.ptr = buf;
		r = RFile_Write(&f, &wr);
	}
	if (r == 0)
		r = RFile_Flush(&f);
	RFsBase_Close(&f);
	t1 = User_TickCount();
	s(x, "io.write "); x->line[x->n++] = drive; u(x, length); d(x, r); u(x, t1 - t0); end(x);
	if (r == 0) {
		r = RFile_Open(&f, &x->fs, &des, 0);
		t2 = User_TickCount();
		for (off = 0; r == 0 && off < length; off += IO_BLOCK) {
			rd.len_type = 2u << 28; rd.maxlen = IO_BLOCK; rd.ptr = back;
			r = RFile_Read(&f, &rd);
			buf[0] = (u8)(off / IO_BLOCK);
			if (DES_LEN(rd) != IO_BLOCK)
				wrong += IO_BLOCK;
			else
				for (i = 0; i < IO_BLOCK; i++)
					wrong += back[i] != buf[i];
		}
		t3 = User_TickCount();
		RFsBase_Close(&f);
		s(x, "io.read "); x->line[x->n++] = drive; u(x, length); d(x, r); u(x, t3 - t2);
		u(x, wrong); end(x);
	}
	t0 = User_TickCount();
	r = RFs_Delete(&x->fs, &des);
	t1 = User_TickCount();
	s(x, "io.delete "); x->line[x->n++] = drive; d(x, r); u(x, t1 - t0); end(x);
}

/* the word sum of each megabyte of the ROM image: which firmware this is */
static void romsums(struct ctx *x)
{
	u32 off, size = x->rom_size;
	if (size < MB || size > 64 * MB)
		return;
	for (off = 0; off + MB <= size; off += MB) {
		if (!(off & (8 * MB - 1))) {
			if (off)
				end(x);
			s(x, "romsum"); h(x, ROM_BASE + off); s(x, " :");
		}
		h(x, k_sum32(1, ROM_BASE + off, MB / 4, 0));
	}
	end(x);
}

/* a chunk of copies of a 16-byte stub; 0 when there is no memory for it */
static u8 *make_sled(struct ctx *x, const char *label, const u32 *stub, u32 size)
{
	struct RHandle c;
	u32 *p, i;
	int r = RChunk_CreateLocalCode(&c, (int)size, (int)size, 0);

	s(x, label); d(x, r);
	if (r != 0) {
		r = RChunk_CreateLocal(&c, (int)size, (int)size, 0);
		d(x, r);
	}
	if (r != 0) {
		end(x);
		return 0;
	}
	p = (u32 *)RChunk_Base(&c);
	for (i = 0; i < size / 4; i++)
		p[i] = stub[i & 3];
	User_IMB_Range(p, p + size / 4);
	/* and push what the data cache still holds of it out to memory */
	for (i = 0; i < 4; i++)
		k_rd_stride(1, (u32)x->data, x->data_size / 16, 16);
	h(x, (u32)p); end(x);
	return (u8 *)p;
}

void probe_main(void)
{
	struct ctx x;
	struct RHandle dchunk;
	struct TPtrC16 des;
	u16 nm[64];
	u32 t0, size, i;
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
	s(&x, "qdprobe " VERSION " " MODE); end(&x);
	UserHal_TickPeriod(&us);
	x.tick_us = us > 0 ? (u32)us : 15625;

	/* the data chunk: as much as there is, up to 2 MB, and the scratch area */
	for (size = 2 * MB; size >= MB / 2; size /= 2) {
		r = RChunk_CreateLocal(&dchunk, (int)(size + SCRATCH), (int)(size + SCRATCH), 0);
		if (r == 0)
			break;
	}
	s(&x, "datachunk"); d(&x, r); u(&x, size);
	if (r == 0) {
		x.data = RChunk_Base(&dchunk);
		x.data_size = size;
		x.scratch = x.data + size;
		h(&x, (u32)x.data);
		for (i = 0; i < size + SCRATCH; i += 4)
			*(u32 *)(x.data + i) = 0;
	}
	end(&x);
	if (!x.data) {
		show(APPNAME ": no memory");
		RFsBase_Close(&x.out);
		return;
	}

	/* the two sleds: 512 KB of a 16-byte stub each */
	x.code_size = 512 * KB;
	x.code = make_sled(&x, "codechunk", sled_stub, x.code_size);
	x.code_b = make_sled(&x, "codechunk_b", sled_stub_b, x.code_size);

	info(&x);
	settle(&x);
#ifdef QUICK
	clockloops(&x);
	mulx(&x);
	show(APPNAME " 1/3: code cache");
	iline(&x);
	show(APPNAME " 2/3: data cache");
	dscan(&x);
	show(APPNAME " 3/3: cold calls");
	cold(&x);
	clockloops(&x);
#else
	show(APPNAME " 1/7: processor");
	cpu(&x);
	mulx(&x);
	show(APPNAME " 2/7: data cache");
	dcache(&x);
	dscan(&x);
	show(APPNAME " 3/7: code cache");
	icache(&x);
	iline(&x);
	cold(&x);
	show(APPNAME " 4/7: data TLB");
	dtlb(&x);
	show(APPNAME " 5/7: memory");
	memory(&x);
	/* the processor's figures once more: another thread's work only ever adds
	   time, so the smaller of two readings taken minutes apart is the loop's */
	cpu(&x);
	mulx(&x);
	show(APPNAME " 6/7: files");
	storage(&x, x.drive, APPDIR "io.tmp", 128 * KB);
	if (x.drive != 'C')
		storage(&x, 'C', "?:\\qdprobe.tmp", 64 * KB);
#endif
	show(APPNAME ": ROM");
	romsums(&x);
	s(&x, "done"); u(&x, x.tests); u(&x, User_TickCount() - t0); end(&x);
	RFsBase_Close(&x.out);
	show(APPNAME " finished");
	User_After(1500000);
}
