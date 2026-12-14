/* The kernel table of QDBench: written by mkcases.py as cases.c, read by bench.c. */

typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
typedef unsigned long long u64;

/*
 * Addresses in the table are the payload bench's own (sim/cpu/payload-bench):
 * its RAM at 0x80000000, a program's code at its link address 0x10000000, ROM
 * files where the original N-Gage's firmware has them. bench.c moves each to
 * where the thing is on this machine.
 */
#define BENCH_RAM 0x80000000u
#define BENCH_RAM_SIZE 0x40000u
#define LINK_BASE 0x10000000u
#define LINK_SPAN 0x100000u

/* a stretch of memory to set up before a kernel runs, or to compare after it */
struct blob {
	u32 addr, size;
	const u8 *data;		/* 0: a write of size bytes of value, or a check by CRC-32 against value */
	u32 value;
	const u16 *rel;		/* offsets of the words in it that are addresses */
	u16 nrel;
	u16 again;		/* a write the kernel changes and the next window needs afresh */
};

struct piece { u32 off, size; const u8 *data; };
struct import { u32 off; u16 dll, ordinal; };

/* the parts of one program's code that the kernels use, at their own offsets */
struct image {
	u32 lo, span;		/* the offsets covered, whole pages */
	u32 at;			/* where the span goes in the code chunk */
	const struct piece *pieces;
	const u32 *relocs;	/* words that hold link addresses */
	const struct import *imports;
	u16 npieces, nrelocs, nimports;
};

/* a file of the ROM, and where the original N-Gage's firmware has it */
struct romdll { const char *name; u32 base, size; };

enum { K_FUNCTION, K_LOOP };

struct kcase {
	const char *name;
	u8 kind;
	signed char image;	/* -1: the entry is ROM code, in file dll */
	u8 dll;
	u8 nwrites, nchecks, nguard;
	u32 entry;		/* offset in the image or in the ROM file; bit 0 set: Thumb */
	u32 shim;		/* loops: the offset just behind the loop, where the way back goes */
	u32 iterations;		/* calls a window */
	u32 units;		/* pixels, products... a window */
	u32 reg[16];		/* function: r0-r2; loop: r0-r12, sp, lr */
	u32 stride[3];
	const struct blob *writes, *checks;
	const u8 *guard;	/* ROM code: the bytes expected at the entry */
};

extern const struct image images[];
extern const struct romdll romdlls[];
extern const struct kcase cases[];
extern const u32 nimages, nromdlls, ncases, code_chunk_size;
