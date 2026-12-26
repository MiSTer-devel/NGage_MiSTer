//
// (C)2016-2024 Revanth Kamaraj (krevanth) <revanth91kamaraj@gmail.com>
//
// This program is free software; you can redistribute it and/or
// modify it under the terms of the GNU General Public License
// as published by the Free Software Foundation; either version 3
// of the License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program; if not, write to the Free Software
// Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA
// 02110-1301, USA.
//
// Part of the N-Gage QD core's ARM925T (rtl/cpu). Derived from ZAP's
// zap_cache_tag_ram.sv; the changes made for this core are marked "ARM925T:"
// and are listed in rtl/cpu/NOTICE and docs/CPU.md.
//
// This is the tag RAM and data RAM unit. The tag RAM holds both the
// virtual tag and the physical address. The physical address is used to
// avoid translation during clean operations. The cache data RAM is also
// present in this unit. This unit has a dedicated memory interface
// because it can perform global clean and flush by itself without
// depending on the cache controller.
//
// ARM925T: WAYS ways (1 or 2). Each way is a tag RAM and a data RAM of
// 16 KiB, all read together at the set index of
// i_address_nxt. The hit (o_cache_hit) and the way of interest
// (o_cache_way: the way holding i_lookup_address, else the way a fill
// would take: an invalid way, else the least recently used) are found
// here. o_cache_words are the ways' words at the lookup address, chosen
// from the lines by the address bits (registers) before the hit chooses
// the way (o_cache_word_sel, the hit on way 1), so that the late select
// passes one 32-bit mux and the FSM can format each word in parallel
// with the compares; o_cache_line is the victim's line for a write-back;
// o_cache_tag, o_cache_tag_valid and o_cache_tag_dirty are the victim's
// too, all chosen from registers alone, so the
// FSM's miss decision does not wait for the compares (a hit is a hit
// whatever they say); o_cache_hit_dirty is the hit way's dirty bit. A
// write while the FSM is idle (i_idle) is a store hit: it goes to the way
// that hits, to no way on a miss, so the FSM presents it whatever the
// compares say and they gate the write enables directly. Any other write
// goes to i_cache_way, which the FSM returns from
// o_cache_way (buffered across a fill). One LRU bit per set, the TI925T's
// fixed LRU (TI SPRU671), updated on hits and fills; it is read with the
// set, pipelined and forwarded like the valid bits, so that the way of
// interest is one level of logic past the tag compares. Metadata lives in
// synchronous M10Ks: VALID_GROUP valid banks and sixteen dirty banks per way,
// plus one LRU RAM. A group of VALID_GROUP sets has a live flag, cleared
// atomically on invalidate; the first install rewrites the whole group,
// without epoch rollover.
// Dirty banking retains the original 16-line-per-clock maintenance scan.
// The RAMs are read on the first edge (ZAP's short read) with their collision
// bypass; ZAP's three-stage forwarding form was removed on 2026-10-25.
// ACCEPTED_HIT_UPDATE retains the short D-port's accepted-response LRU owner,
// independently of a younger/held lookup. A whole-cache clean
// walks the lines of every way; a single-line operation by VA finds the
// way holding the tag, one by index takes i_line_way.
//

`include "arm925t_defines.svh"

module arm925t_cache_tag_ram #(

parameter logic ACCEPTED_HIT_UPDATE = 1'b0,
// ARM925T: the read/write set collision as a register loaded on
// the RAM address registers' own edge, not compared after them.
parameter logic REG_COLLISION = 1'b0,
parameter logic TRACK_DIRTY = 1'b1, // The instruction cache is read-only.
parameter logic [31:0] CACHE_LINE = 32'd16,
parameter logic [31:0] WAYS       = 32'd2,    // ARM925T: 1 or 2.
// ARM925T: the sets of a way that share a live flag and a word of the valid
// RAM (a lane each): a power of two. The flags are read through a
// multiplexer from the set index before the RAMs' read edge, LINES /
// VALID_GROUP wide, and the lanes through one VALID_GROUP wide behind the
// RAM; the D-cache's lookup address is the later of the two.
parameter logic [31:0] VALID_GROUP = 32'd4,
// ARM925T: the valid and dirty banks of a way in one byte-lane RAM each
// group (a bank per byte lane, byte enables): the banks share their read
// and write addresses, so the RAM ports are the same; one M10K holds four
// banks instead of one each (always).
// ARM925T: a way's data byte lanes in one byte-enabled RAM (arm925t_ram_bytes)
// instead of one RAM per byte; the lanes share the clock enable and the
// read and write addresses. The D-cache only (its stores write bytes;
// Quartus already merges the I-cache's lanes).
localparam logic       DATA_PACK  = TRACK_DIRTY

)(

input   logic                            i_clk,
input   logic                            i_reset,
input   logic    [31:0]                  i_address_nxt,
input   logic    [31:0]                  i_address,
input   logic                            i_hold,
input   logic                            i_cache_en,
input   logic    [CACHE_LINE*8-1:0]      i_cache_line,
input   logic    [CACHE_LINE-1:0]        i_cache_line_ben,
output  logic    [CACHE_LINE*8-1:0]      o_cache_line,
output  logic    [WAYS-1:0][31:0]        o_cache_words,     // ARM925T: each way's word at the lookup address
output  logic                             o_cache_word_sel,  // ARM925T: the hit way's word is o_cache_words[1]
// Each way's line and tag as the RAMs give them, and the way that
// o_cache_line, o_cache_tag and the victim's flags are of: for a user that
// registers both ways and chooses afterwards (the D-cache's victim line).
output  logic    [WAYS-1:0][CACHE_LINE*8-1:0]       o_cache_way_line,
output  logic    [WAYS-1:0][`ARM925T_CACHE_TAG_WDT-1:0] o_cache_way_tag,
output  logic    [(WAYS > 1 ? $clog2(WAYS) : 1)-1:0] o_cache_victim,
input   logic                            i_cache_tag_wr_en,
input   logic    [`ARM925T_CACHE_TAG_WDT-1:0]i_cache_tag,
input   logic                            i_cache_tag_dirty,

output  logic    [`ARM925T_CACHE_TAG_WDT-1:0] o_cache_tag,
output  logic                             o_cache_tag_valid,
output  logic                             o_cache_tag_dirty,

//
// ARM925T: the access being looked up (the FSM's i_address, three cycles
// after i_address_nxt, as the RAMs' outputs) and whether it is an access
// at all (for the LRU); the hit and the way of interest for it; the way
// a write (i_cache_tag_wr_en, i_cache_line_ben at i_address) goes to.
//
input   logic    [31:0]                   i_lookup_address,
(* dont_retime *) output logic o_cache_hit_early,
input   logic                             i_access,
input   logic                             i_accepted_hit,
input   logic [31:0]                      i_accepted_address,
input   logic [(WAYS > 1 ? $clog2(WAYS) : 1)-1:0] i_accepted_way,
input   logic                             i_idle,
output  logic                             o_cache_hit,
output  logic                             o_cache_hit_dirty,
output  logic    [(WAYS > 1 ? $clog2(WAYS) : 1)-1:0] o_cache_way,
input   logic    [(WAYS > 1 ? $clog2(WAYS) : 1)-1:0] i_cache_way,

input   logic                             i_cache_clean_req,

/* verilator lint_off UNOPTFLAT */
output  logic                             o_cache_clean_done,
/* verilator lint_on UNOPTFLAT */

input   logic                             i_cache_inv_req,

/* verilator lint_off UNOPTFLAT */
output  logic                             o_cache_inv_done,
/* verilator lint_on UNOPTFLAT */

//
// ARM925T: single-line operation. While i_line_req is high, clean
// (i_line_op[0]) and/or invalidate (i_line_op[1]) the line at
// i_line_addr's index; with i_line_va, the way whose tag matches
// i_line_addr, if any (an operation by VA), else way i_line_way, whatever
// it holds (by index). o_line_done answers until i_line_req falls.
//
input   logic                             i_line_req,
input   logic    [1:0]                    i_line_op,
input   logic                             i_line_va,
input   logic    [31:0]                   i_line_addr,
input   logic    [(WAYS > 1 ? $clog2(WAYS) : 1)-1:0] i_line_way,
output  logic                             o_line_done,

//
// Cache clean operations occur through these ports.
// Bus access ports.
//
output  logic                             o_wb_cyc_ff, o_wb_cyc_nxt,
output  logic                             o_wb_stb_ff, o_wb_stb_nxt,
output  logic     [31:0]                  o_wb_adr_ff, o_wb_adr_nxt,
output  logic     [31:0]                  o_wb_dat_ff, o_wb_dat_nxt,
output  logic     [3:0]                   o_wb_sel_ff, o_wb_sel_nxt,
output  logic                             o_wb_wen_ff, o_wb_wen_nxt,
output  logic     [2:0]                   o_wb_cti_ff, o_wb_cti_nxt,
input logic      [31:0]                   i_wb_dat,
input logic                               i_wb_ack

);

// ----------------------------------------------------------------------------

`include "arm925t_localparams.svh"

// ARM925T: lines of a way (sets), lines of all ways, and their widths.
localparam [31:0] LINES     = `ARM925T_CACHE_BYTES / WAYS / CACHE_LINE;
localparam [31:0] LINES_ALL = `ARM925T_CACHE_BYTES / CACHE_LINE;
// CP15 reports 256 D-cache sets per way. For each index visit the
// four physical sets with matching address bits [11:4].
localparam [31:0] INDEX_LINES = TRACK_DIRTY ? 32'd256 : LINES;
localparam [31:0] INDEX_MASK = INDEX_LINES - 32'd1;
localparam [31:0] SET_W     = $clog2(LINES);
localparam [31:0] WAY_W     = WAYS > 1 ? $clog2(WAYS) : 32'd1;
localparam [31:0] FLAT_W    = $clog2(LINES_ALL);      // A line of any way: {way, set}.
localparam [31:0] VG_W      = $clog2(VALID_GROUP);    // A set's lane in its valid group.

localparam [31:0] NUMBER_OF_DIRTY_BLOCKS = LINES_ALL/16; // Keep cache size > 16 bytes.

// States.
typedef enum logic [12:0] {
        IDLE                           = 13'b0_0000_0000_0001,
        CACHE_CLEAN_GET_ADDRESS        = 13'b0_0000_0000_0010,
        CACHE_CLEAN_WRITE_PRE_PRE_WAIT = 13'b0_0000_0000_0100,
        CACHE_CLEAN_WRITE_PRE_WAIT     = 13'b0_0000_0000_1000,
        CACHE_CLEAN_WRITE_PRE          = 13'b0_0000_0001_0000,
        CACHE_CLEAN_WRITE              = 13'b0_0000_0010_0000,
        CACHE_INV                      = 13'b0_0000_0100_0000,
        LINE_W0                        = 13'b0_0000_1000_0000, // ARM925T: line operation
        LINE_W1                        = 13'b0_0001_0000_0000,
        LINE_W2                        = 13'b0_0010_0000_0000,
        LINE_W3                        = 13'b0_0100_0000_0000,
        LINE_CHECK                     = 13'b0_1000_0000_0000,
        LINE_INV                       = 13'b1_0000_0000_0000,
        `ARM925T_DEFAULT_XX
} t_state;

// Padding widths.
localparam [31:0] BLK_CTR_PAD = 32 - $clog2(NUMBER_OF_DIRTY_BLOCKS) - 1;
localparam [31:0] ADR_CTR_PAD = 32 - $clog2(CACHE_LINE/4) - 1;
localparam [31:0] ZERO_WDT    = $clog2(CACHE_LINE/4) + 1;

// ----------------------------------------------------------------------------

// Metadata arrays are synchronous block RAMs. Only group-initialized flags
// remain flops, so reset does not require a sweep of the dirty RAM.
logic [15:0] dirty_scan;
logic [WAYS-1:0] dirty_group_live;
logic dirty_found;
logic [3:0] first_dirty;
logic [WAYS-1:0][15:0] dirty_group_q;
logic valid_write_en;
logic [SET_W-1:0] valid_write_set;
logic [WAYS-1:0] valid_write_way;
logic valid_write_data;
logic [SET_W-1:0] dirty_write_set;
logic [SET_W-5:0] dirty_read_group;
logic [3:0] dirty_read_bit_ff;
logic [WAYS-1:0] dirty_s1_raw, valid_s1_raw;
logic [SET_W-1:0] hit_upd_set;
logic [WAY_W-1:0] hit_upd_way;
logic [`ARM925T_CACHE_TAG_WDT-1:0]             tag_ram_wr_data;
logic                                      tag_ram_wr_en;
logic [SET_W-1:0]                          tag_ram_wr_addr;     // The set written.
logic [WAYS-1:0]                           wr_sel;              // ARM925T: the way written, one-hot (none: no write).
logic [SET_W-1:0]                          rd_set;   // The set read, in every way.
logic [FLAT_W-1:0]                         rd_flat_ff, rd_flat_nxt;           // ARM925T: the clean walk's or line operation's line.
logic [WAY_W-1:0]                          rd_way;                            // ARM925T: its way.
logic [SET_W-1:0]                          lk_set;              // ARM925T: the lookup's set.
logic                                      take;                // ARM925T: a write-back beat is acknowledged
logic [$clog2(CACHE_LINE/4):0]             adr_ctr_inc;         // ARM925T: the next beat, from registers
logic                                      beat_cur_ok, beat_inc_ok;
logic [2:0]                                cti_cur, cti_inc;
logic [31:0]                               wb_word_cur, wb_word_inc;
logic                                      tag_ram_clear;
logic                                      tag_ram_clean;
t_state                                    state_ff, state_nxt;
logic [$clog2(NUMBER_OF_DIRTY_BLOCKS):0]   blk_ctr_ff, blk_ctr_nxt;
logic [$clog2(CACHE_LINE/4):0]             adr_ctr_ff, adr_ctr_nxt;
logic [WAYS-1:0]                           dirty_q;   // ARM925T: per way, aligned with the RAMs' reads.
logic [WAYS-1:0]                           valid_q;
logic [WAYS-1:0]                           hit;                 // ARM925T: per way.
logic [WAY_W-1:0]                          sel, victim;         // ARM925T: the way of interest; the way a fill takes.
logic [WAYS-1:0][`ARM925T_CACHE_TAG_WDT-1:0]   tag_q;               // ARM925T: the tag RAMs' outputs.
logic [WAYS-1:0][CACHE_LINE*8-1:0]         line_q;              // ARM925T: the data RAMs' outputs.
logic [`ARM925T_CACHE_TAG_WDT-1:0]             walk_tag;            // ARM925T: the walk's or line operation's line.
logic [$clog2(CACHE_LINE)-3:0]             lk_word;             // ARM925T: the lookup's word in its line.
logic [CACHE_LINE*8-1:0]                   walk_line;
logic                                      lru_q; // ARM925T: the set's LRU bit, aligned with the RAMs' reads.
logic                                      hit_upd_en;          // ARM925T: a hit updates the LRU bit of lk_set.
logic                                      hit_pend_en, hit_pend_val; // ARM925T: that update, written a cycle later.
logic [SET_W-1:0]                          hit_pend_set;
logic                                      cache_clean_done_nxt, cache_clean_done_ff;
logic                                      line_mode_ff, line_mode_nxt;   // ARM925T
logic                                      line_hit_ff, line_hit_nxt;     // ARM925T
logic                                      line_done_ff, line_done_nxt;   // ARM925T
logic                                      line_clear;                    // ARM925T
logic                                      pend_en, pend_dirty;           // ARM925T: write-behind
logic [SET_W-1:0]                          pend_addr;                     // ARM925T
logic [WAYS-1:0]                           pend_sel;                      // ARM925T: its way, one-hot

localparam [31:0] TAG_W = 32 - $clog2(CACHE_LINE) - SET_W;
// (Plain vectors for the compares: sv2v writes an operator between two
// slices of the tag arrays out as one line of 200,000 characters.)
logic [WAYS-1:0][TAG_W-1:0] tag_va;                             // each way's tag, its address part
logic [TAG_W-1:0]           lk_tag, line_tag;                   // the same bits of the lookup's and the line operation's address
assign lk_tag   = i_lookup_address[31 -: TAG_W];
assign line_tag = i_line_addr[31 -: TAG_W];

logic                                      unused;
logic [BLK_CTR_PAD-1:0]                    dummy;
logic [CACHE_LINE*8-32-1:0]                line_dummy;
logic                                      cache_unused0;
logic                                      cache_unused1;
logic [WAYS-1:0][CACHE_LINE*8-1:0]         w_dummy;
logic [WAYS-1:0][`ARM925T_CACHE_TAG_WDT-1:0]   w_dummy_1;

initial
begin
        assert ( WAYS == 1 || WAYS == 2 ) else
        $fatal(2, "arm925t_cache_tag_ram: WAYS must be 1 or 2.");
        assert ( VALID_GROUP == (32'd1 << VG_W) && VALID_GROUP >= 2 && VALID_GROUP < LINES ) else
        $fatal(2, "arm925t_cache_tag_ram: VALID_GROUP must be a power of two below the sets of a way.");
end

assign cache_unused0 = |{i_address[31: $clog2(CACHE_LINE)+SET_W], i_address[$clog2(CACHE_LINE)-1:0],
                         i_lookup_address[$clog2(CACHE_LINE)-1:0]};
assign cache_unused1 = |{i_address_nxt[31: $clog2(CACHE_LINE)+SET_W], i_address_nxt[$clog2(CACHE_LINE)-1:0]};
assign        unused = |{dummy, line_dummy, i_wb_dat, cache_unused0, cache_unused1, w_dummy, w_dummy_1,
                          pend_dirty};   // (read by the dirty RAMs only, which the I-cache has not)

// ARM925T: a line of any way as an index into valid and dirty.
function automatic [FLAT_W-1:0] flat ( input [WAY_W-1:0] w, input [SET_W-1:0] s );
        return FLAT_W'({w, s});
endfunction : flat

// ----------------------------------------------------------------------------

// Compare at most three set bits per LUT on the way into the
// D-cache RAMs. Each consumer registers the parts on its own read
// enable, then combines them with the appropriate write enables.
localparam integer SET_PARTS = (SET_W + 2) / 3;
wire [SET_PARTS-1:0] same_set;
for (genvar i=0; i<SET_PARTS; i++) begin : g_set_match
        localparam int LO = 3*i;
        localparam int HI = LO+2 < SET_W ? LO+2 : SET_W-1;
        assign same_set[i] = rd_set[HI:LO] == tag_ram_wr_addr[HI:LO];
end

// ARM925T: one tag RAM and one data RAM per way, read at the same set.
if (1) begin : g_short_ram
        // ARM925T: one descriptor for the entire cache. The RAM read and
        // write data capture are unchanged; equality belongs AFTER this
        // edge, not after A's adder and before 32 byte-lane registers.
        (* dont_retime *) logic [SET_W-1:0] rd_addr_q, wr_addr_q;
        logic [WAYS-1:0] tag_en_q;
        logic [WAYS-1:0][CACHE_LINE-1:0] byte_en_q;
        logic [`ARM925T_CACHE_TAG_WDT-1:0] tag_data_q;
        logic [CACHE_LINE*8-1:0] line_data_q;
        (* dont_retime *) logic [SET_PARTS-1:0] collision_q;
        wire collision = REG_COLLISION ? &collision_q : rd_addr_q == wr_addr_q;
        always_ff @(posedge i_clk) if (!i_hold) begin
                rd_addr_q <= rd_set;
                wr_addr_q <= tag_ram_wr_addr;
                collision_q <= same_set;
                tag_data_q <= tag_ram_wr_data;
                line_data_q <= i_cache_line;
                for (int w=0; w<WAYS; w++) begin
                        tag_en_q[w] <= tag_ram_wr_en && wr_sel[w];
                        byte_en_q[w] <= i_cache_line_ben & {CACHE_LINE{wr_sel[w]}};
                end
        end
        // Instruction fills arrive as write strobes. The D-cache can
        // present a store across a hold and still needs the hold gate.
        wire write_ready = !TRACK_DIRTY || !i_hold;
        for (genvar w=0; w<WAYS; w++) begin : g_way
                logic [`ARM925T_CACHE_TAG_WDT-1:0] tag_read;
                // Use the port's module-level RAM template: Quartus 17
                // maps inline arrays in this enclosing cache to registers.
                arm925t_ram #(.WIDTH(`ARM925T_CACHE_TAG_WDT), .DEPTH(LINES), .SHORT_RAW(1'b1)) u_tag (
                    .i_clk(i_clk), .i_rd_en(!i_hold),
                    .i_wr_en(write_ready && tag_ram_wr_en && wr_sel[w]), .i_wr_data(tag_ram_wr_data),
                    .i_wr_addr(tag_ram_wr_addr), .i_rd_addr(rd_set),
                    .o_rd_data(tag_read), .o_rd_data_pre());
                assign tag_q[w] = collision && tag_en_q[w] ? tag_data_q : tag_read;
                logic [CACHE_LINE*8-1:0] packed_read;
                if (DATA_PACK) begin : g_packed_data
                        arm925t_ram_bytes #(.BYTES(CACHE_LINE), .DEPTH(LINES)) u_data (
                            .i_clk(i_clk), .i_clken(!i_hold),
                            .i_wr_en(i_cache_line_ben & {CACHE_LINE{wr_sel[w]}}),
                            .i_wr_data(i_cache_line),
                            .i_wr_addr(tag_ram_wr_addr), .i_rd_addr(rd_set),
                            .o_rd_data(packed_read));
                end else begin : g_byte_data
                        assign packed_read = '0;
                end
                for (genvar b=0; b<CACHE_LINE; b++) begin : g_byte
                        logic [7:0] data_read;
                        if (DATA_PACK) begin : g_packed
                                assign data_read = packed_read[8*b +: 8];
                        end else begin : g_ram
                        arm925t_ram #(.WIDTH(32'd8), .DEPTH(LINES), .SHORT_RAW(1'b1)) u_data (
                            .i_clk(i_clk), .i_rd_en(!i_hold),
                            .i_wr_en(write_ready && i_cache_line_ben[b] && wr_sel[w]),
                            .i_wr_data(i_cache_line[8*b +: 8]),
                            .i_wr_addr(tag_ram_wr_addr), .i_rd_addr(rd_set),
                            .o_rd_data(data_read), .o_rd_data_pre());
                        end
                        assign line_q[w][8*b +: 8] = collision && byte_en_q[w][b] ?
                                line_data_q[8*b +: 8] : data_read;
                end
                assign w_dummy[w] = line_q[w];
                assign w_dummy_1[w] = tag_q[w];
        end
end : g_short_ram

// ----------------------------------------------------------------------------

//
// ARM925T: the hit and the way of interest for the access at
// i_lookup_address, whose set the RAMs' outputs hold. The outputs the FSM
// sees are that way's: on a hit the line it reads or writes, on a miss the
// line a fill replaces (its tag and dirty bit decide a write-back).
//
assign lk_set  = i_lookup_address[`ARM925T_VA__CACHE_INDEX];
assign lk_word = i_lookup_address[$clog2(CACHE_LINE)-1:2];

// Each way's word at the lookup address, from registers: the way is
// chosen after, by the hit.
always_comb
begin
        for ( int w = 0; w < WAYS; w++ )
        begin
                o_cache_words[w] = line_q[w][32 * lk_word +: 32];
        end
end

always_comb
begin
        for ( int w = 0; w < WAYS; w++ )
        begin
                tag_va[w] = tag_q[w][TAG_W-1:0];
                hit[w] = valid_q[w] && (tag_va[w] == lk_tag);
        end
end

// ARM925T: compare one stage early for the background-hit ACK. The
// second-stage tag includes RAM forwarding through the preceding edge;
// metadata's write-behind update needs its matching pending-valid bypass.
// A current hit write cannot change tag identity. A current fill write
// changes only the reserved victim/filling lines, which the D-cache FSM
// excludes from HUM. Maintenance never enables a HUM slot.
always_ff @(posedge i_clk)
        if (i_reset) o_cache_hit_early <= 1'b0;
        else if (!i_hold)
                o_cache_hit_early <= |hit;

assign o_cache_way_line = line_q;
assign o_cache_way_tag  = tag_q;
assign o_cache_victim   = victim;

if ( WAYS == 1 )
begin : g_direct
        assign victim            = 1'd0;
        assign sel               = 1'd0;
        assign lru_q             = 1'd0;
        assign hit_pend_en       = 1'd0;
        assign hit_pend_val      = 1'd0;
        assign hit_pend_set      = '0;
        assign o_cache_tag       = tag_q[0];
        assign o_cache_line      = line_q[0];
        assign o_cache_word_sel  = 1'd0;
        assign o_cache_tag_valid = valid_q[0];
        assign o_cache_tag_dirty = dirty_q[0];
        assign o_cache_hit_dirty = dirty_q[0];
        assign walk_tag          = tag_q[0];
        assign walk_line         = line_q[0];
end
else
begin : g_lru
        //
        // The LRU bit of a set names the way to fill next: after a hit or a
        // fill, the other way. The bit is read with the set the RAMs read
        // and pipelined three deep with the pending updates forwarded (as
        // the valid bits are), so that the victim is a register's worth of
        // logic at the output. Both updates are written a cycle behind
        // (write-behind, as the tag writes): the hit's through hit_pend_*,
        // the fill's through pend_*. The hit, the later event, wins a set.
        //
        assign victim            = !valid_q[0] ? 1'd0 : !valid_q[1] ? 1'd1 :
            (ACCEPTED_HIT_UPDATE && i_accepted_hit && hit_upd_set == lk_set) ? ~i_accepted_way : lru_q;
        assign sel               = hit[1] ? 1'd1 : hit[0] ? 1'd0 : victim;
        assign hit_upd_en        = ACCEPTED_HIT_UPDATE ? i_accepted_hit : i_access && o_cache_hit;
        assign hit_upd_set       = ACCEPTED_HIT_UPDATE ? i_accepted_address[`ARM925T_VA__CACHE_INDEX] : lk_set;
        assign hit_upd_way       = ACCEPTED_HIT_UPDATE ? i_accepted_way : sel;

        // Explicit 2:1 muxes: a variable part-select of the packed arrays
        // became a multiply by the tag width in the generated netlist, and
        // Quartus put it in a DSP block on the hit path. The tag, valid,
        // dirty bits and the line are the victim's (registers only); the
        // hit chooses only between the two words, and only way 1's hit
        // matters for that (on a miss the word is not used).
        assign o_cache_tag       = victim ? tag_q[1]   : tag_q[0];
        assign o_cache_line      = victim ? line_q[1]  : line_q[0];
        assign o_cache_word_sel  = hit[1];
        // Allocation always takes an invalid way first.
        assign o_cache_tag_valid = &valid_q;
        assign o_cache_tag_dirty = victim ? dirty_q[1] : dirty_q[0];
        assign o_cache_hit_dirty = hit[1] ? dirty_q[1] : dirty_q[0];
        assign walk_tag          = rd_way ? tag_q[1]  : tag_q[0];
        assign walk_line         = rd_way ? line_q[1] : line_q[0];

        // The pending updates (last cycle's, registered), forwarded into the
        // reads in flight at every stage; the hit's wins a set.
        function automatic logic lru_fwd ( input [SET_W-1:0] set, input logic prev );
                return set == hit_pend_set && hit_pend_en              ? hit_pend_val :
                       set == pend_addr    && pend_en && (|pend_sel) ? pend_sel[0]  :
                       prev;
        endfunction

        always_ff @ ( posedge i_clk )
        begin
                if ( i_reset )
                begin
                        hit_pend_en <= 1'd0;
                end
                else
                begin
                        hit_pend_en <= hit_upd_en && (!i_hold || (ACCEPTED_HIT_UPDATE && i_accepted_hit));
                end

                hit_pend_set <= hit_upd_set;
                hit_pend_val <= ~hit_upd_way;
        end

        // One RAM write port. Hits take priority; an independent coincident
        // fill waits in one entry. The exclusive install slot bounds this
        // backlog. A newer hit to that set supersedes the deferred fill.
        (* ramstyle = "M10K" *) logic lru_mem [LINES-1:0];
        logic lru_read, lru_read_fwd, lru_read_value;
        logic [SET_W-1:0] lru_read_set_q,lru_write_set_q;
        logic defer_en, defer_val;
        logic [SET_W-1:0] defer_set;
        logic lru_wr_en, lru_wr_val;
        logic [SET_W-1:0] lru_wr_set;
        wire fill_update = pend_en && (|pend_sel);
        assign lru_wr_en = hit_pend_en || fill_update || defer_en;
        assign lru_wr_set = hit_pend_en ? hit_pend_set : fill_update ? pend_addr : defer_set;
        assign lru_wr_val = hit_pend_en ? hit_pend_val : fill_update ? pend_sel[0] : defer_val;
        always_ff @(posedge i_clk) begin
                if (lru_wr_en) lru_mem[lru_wr_set] <= lru_wr_val;
                if (!i_hold || tag_ram_clear || line_clear) begin
                        lru_read <= lru_mem[rd_set];
                        lru_read_fwd <= lru_wr_en;
                        lru_read_set_q<=rd_set;lru_write_set_q<=lru_wr_set;
                        lru_read_value <= lru_wr_val;
                end
                if (i_reset || tag_ram_clear) defer_en <= 1'b0;
                else begin
                        if (lru_wr_en && lru_wr_set == defer_set) defer_en <= 1'b0;
                        if (hit_pend_en && fill_update && hit_pend_set != pend_addr) begin
                                defer_en <= 1'b1;
                                defer_set <= pend_addr;
                                defer_val <= pend_sel[0];
                        end
                end
        end
        wire lru_first = lru_read_fwd && lru_read_set_q==lru_write_set_q ? lru_read_value : lru_read;
        if (1) begin : g_short
                logic hit_en,tag_en,deferred_en,hit_value,tag_value,deferred_value;
                logic [SET_W-1:0] read_set,hit_set,tag_set,deferred_set;
                always_ff @(posedge i_clk) if (!i_hold || tag_ram_clear || line_clear) begin
                        read_set<=rd_set;hit_set<=hit_upd_set;tag_set<=tag_ram_wr_addr;deferred_set<=defer_set;
                        hit_en<=hit_upd_en;tag_en<=tag_ram_wr_en&&(|wr_sel);deferred_en<=defer_en;
                        hit_value<=~hit_upd_way;tag_value<=wr_sel[0];deferred_value<=defer_val;
                end
                assign lru_q = hit_en && hit_set==read_set ? hit_value :
                    tag_en && tag_set==read_set ? tag_value :
                    deferred_en && deferred_set==read_set ? deferred_value : lru_first;
        end : g_short

end

assign o_cache_hit       = |hit;
assign o_cache_way       = sel;

// The way a write goes to: idle, the way that hits (a store hit); else the
// way the FSM buffered with the address (a fill, a clean, a write-through).
always_comb
begin
        for ( int w = 0; w < WAYS; w++ )
        begin
                wr_sel[w]    = i_idle ? hit[w] : ( i_cache_way == WAY_W'(w) );
        end
end

// ----------------------------------------------------------------------------

//
// ARM925T: the valid and dirty bits are written one cycle after the tag RAM
// (write-behind), so that the late write enable from the D-cache FSM drives
// one register instead of the enables of every valid and dirty flop
// (timing). The reads in flight take the live write only into the output
// stage (the lookup two behind the writer, which is at the output in the
// cycle after the write) and the pending write, from pend_*, into every
// stage; upstream forwarded the live write into all three stages, so the
// live enable, a function of the tag compare, sat in front of each. Same
// cycles. Tag writes happen only in IDLE, where no clean, clear or line
// operation is active. Maintenance reads the same registered metadata.
//
always_ff @ ( posedge i_clk )
begin
        if ( i_reset )
        begin
                pend_en <= 1'd0;
        end
        else
        begin
                pend_en <= tag_ram_wr_en && !i_hold;
        end

        pend_addr  <= tag_ram_wr_addr;
        pend_sel   <= wr_sel;
        pend_dirty <= i_cache_tag_dirty;
end

// ARM925T: valid bits are VALID_GROUP interleaved RAM banks per way. One
// live flag per group of VALID_GROUP sets acts as a non-wrapping generation:
// invalidate clears those flags in the original single clock. The next
// install in a dead group writes all the group's bank entries, setting only
// the installed line. No stale RAM bit can become live again; there is no
// epoch rollover.
always_comb begin
        valid_write_en = pend_en || line_clear;
        valid_write_set = pend_addr;
        valid_write_way = pend_sel;
        valid_write_data = 1'b1;
        if (line_clear) begin
                valid_write_set = rd_flat_ff[SET_W-1:0];
                for (int w=0; w<WAYS; w++) valid_write_way[w] = rd_way == WAY_W'(w);
                valid_write_data = 1'b0;
        end
        // (The dirty write's way, enable and data are formed per way below.)
        dirty_write_set = pend_addr;
        if (tag_ram_clean || line_clear) dirty_write_set = rd_flat_ff[SET_W-1:0];
end
// The next access's address comes late, and it is the group to read only
// in IDLE. Settle every other group first (the scan's, a line operation's,
// or zero for a clean about to start), so that the address passes one gate
// here and not rd_set's select as well.
wire dirty_read_next = state_ff == IDLE && !i_cache_clean_req;
wire dirty_read_scan = !line_mode_ff && state_ff != IDLE && state_ff != CACHE_INV;
(* keep *) wire [SET_W-5:0] dirty_read_other = state_ff == IDLE ? '0 :
        dirty_read_scan ? blk_ctr_nxt[SET_W-5:0] : rd_flat_ff[SET_W-1:4];
wire [SET_W-1:0] next_set = i_address_nxt[`ARM925T_VA__CACHE_INDEX];
assign dirty_read_group = ({(SET_W-4){dirty_read_next}} & next_set[SET_W-1:4]) | dirty_read_other;
// Encode the RAM output while checking whether its group is live.
// The walk can advance as soon as it knows the group is empty.
wire [WAY_W-1:0] scan_way = WAY_W'(blk_ctr_ff >> (SET_W-4));
assign dirty_scan = dirty_group_q[scan_way];
assign first_dirty = 4'(pri_enc(dirty_scan));
assign dirty_found = dirty_group_live[scan_way] && |dirty_scan;
always_ff @(posedge i_clk) if (!i_hold || tag_ram_clean || line_clear) dirty_read_bit_ff <= rd_set[3:0];

// Sample metadata forwarding on the same edges as the banks.
// The D-cache already compares the addresses on the RAM's input
// side for the tag and byte lanes. Capture metadata's comparison on
// its own enables, which also run during maintenance holds. Keep the
// I-cache address adder and prediction mux clear of this comparison.
logic [SET_W-1:0] meta_v_read, meta_v_write, meta_v_pending;
logic [SET_W-1:0] meta_d_write, meta_now_v_write;
// Sample the dirty group with its lane RAMs. Moving the read
// mux before this edge puts it on the last write-back ACK path.
(* dont_retime *) logic [SET_W-5:0] meta_d_read;
logic [WAYS-1:0] meta_now_v_en, meta_now_d_en, meta_pending_en;
logic meta_now_dirty, write_match_q, pending_match_q;
(* dont_retime *) logic [SET_PARTS-1:0] v_match_q, d_match_q;
wire now_v_match = REG_COLLISION ? &v_match_q : meta_now_v_write == meta_v_read;
wire write_match = REG_COLLISION ? write_match_q :
        meta_v_write[SET_W-1:VG_W] == meta_v_read[SET_W-1:VG_W];
wire pending_match = REG_COLLISION ? pending_match_q :
        meta_v_pending[SET_W-1:VG_W] == meta_v_read[SET_W-1:VG_W];

always_ff @(posedge i_clk) begin
        if (!i_hold || tag_ram_clear || line_clear) begin
                meta_v_read <= rd_set;
                meta_v_write <= valid_write_set;
                meta_v_pending <= pend_addr;
                meta_pending_en <= pend_sel & {WAYS{pend_en}};
                meta_now_v_write <= tag_ram_wr_addr;
                meta_now_v_en <= wr_sel & {WAYS{tag_ram_wr_en}};
                v_match_q <= same_set;
                write_match_q <= rd_set[SET_W-1:VG_W] == valid_write_set[SET_W-1:VG_W];
                pending_match_q <= rd_set[SET_W-1:VG_W] == pend_addr[SET_W-1:VG_W];
        end
        if (!i_hold || tag_ram_clean || line_clear) begin
                meta_d_read <= dirty_read_group;
                meta_d_write <= dirty_write_set;
                d_match_q <= same_set;
                meta_now_d_en <= wr_sel & {WAYS{tag_ram_wr_en}};
                meta_now_dirty <= i_cache_tag_dirty;
        end
        if (i_reset) begin
                meta_now_v_en <= 0;
                meta_now_d_en <= 0;
                meta_pending_en <= 0;
        end
end

for (genvar w=0; w<WAYS; w++) begin : g_metadata
        logic [LINES/VALID_GROUP-1:0] valid_live;
        // Split the D-cache live flag mux across the read edge.
        // Low address bits arrive first. Select one of four adjacent
        // flags before registering and use only the upper bits after.
        localparam integer EARLY = REG_COLLISION && SET_W > VG_W + 2 ? 2 : 0;
        localparam integer ROWS = (LINES/VALID_GROUP) >> EARLY;
        logic [ROWS-1:0] valid_flags;
        // A lookup which stalls across an install or invalidation must
        // keep the flag it actually read. Refresh the row samples every
        // clock and retain only that one bit while the lookup is held.
        logic valid_held, saved_valid;
        wire valid_live_q = valid_held ? saved_valid :
                valid_flags[meta_v_read[SET_W-1:VG_W+EARLY]];
        always_ff @(posedge i_clk) begin
                valid_held <= i_reset || (i_hold && !tag_ram_clear && !line_clear);
                saved_valid <= !i_reset && valid_live_q;
        end
        for (genvar r=0; r<ROWS; r++) begin : g_row
                wire [2**EARLY-1:0] flags = valid_live[r*(2**EARLY) +: 2**EARLY];
                logic selected;
                if (EARLY == 0) begin : g_all
                        assign selected = flags[0];
                end else begin : g_quarter
                        assign selected = flags[rd_set[VG_W +: 2]];
                end
                always_ff @(posedge i_clk) valid_flags[r] <= selected;
        end
        logic [VALID_GROUP-1:0] valid_collision, valid_forward;
        logic [VG_W-1:0] valid_read_bit;
        always_ff @(posedge i_clk) begin
                if (i_reset || tag_ram_clear || !i_cache_en) valid_live <= '0;
                else if (pend_en && pend_sel[w]) valid_live[pend_addr[SET_W-1:VG_W]] <= 1'b1;
                if (!i_hold || tag_ram_clear || line_clear) begin
                        valid_read_bit <= rd_set[VG_W-1:0];
                end
        end
        logic [VALID_GROUP-1:0] valid_lane_we, valid_lane_wd, valid_lane_q;
        if (1) begin : g_valid_lanes
                arm925t_cache_metadata_lanes #(.DEPTH(LINES/VALID_GROUP), .LANES(VALID_GROUP)) valid_rams (
                        .i_clk(i_clk), .i_read_en(!i_hold || tag_ram_clear || line_clear),
                        .i_write(valid_write_en && valid_write_way[w]),
                        .i_write_en(valid_lane_we), .i_write_data(valid_lane_wd),
                        .i_read_address(rd_set[SET_W-1:VG_W]),
                        .i_write_address(valid_write_set[SET_W-1:VG_W]), .o_data(valid_lane_q)
                );
        end : g_valid_lanes
        for (genvar b=0; b<VALID_GROUP; b++) begin : g_valid_bank
                logic collision, forward_bit;
                // Only an install can revive a dead group. Read that
                // bit at the pending address while the maintenance
                // operation checks its way. A line clear always writes
                // a single zero, even in a group that is already dead.
                wire selected = pend_addr[VG_W-1:0] == b[VG_W-1:0];
                wire install_bank = pend_en && pend_sel[w] &&
                        (selected || !valid_live[pend_addr[SET_W-1:VG_W]]);
                wire clear_bank = rd_way == WAY_W'(w) && rd_flat_ff[VG_W-1:0] == b[VG_W-1:0];
                wire write_bank = line_clear ? clear_bank : install_bank;
                wire write_bit = selected && valid_write_data;
                if (1) begin : g_packed
                        assign valid_lane_we[b] = write_bank; assign valid_lane_wd[b] = write_bit;
                end : g_packed
                always_ff @(posedge i_clk) begin
                        if (!i_hold || tag_ram_clear || line_clear) begin
                                collision <= write_bank;
                                forward_bit <= write_bit;
                        end
                end
                assign valid_collision[b] = collision;
                assign valid_forward[b] = forward_bit;
        end
        // Pick the set's bit from the RAM and from the write's registers
        // side by side. The RAM's bit is the later one, and forwarding
        // each lane before the pick put a gate more in front of the hit.
        (* keep *) wire valid_ram_bit = valid_lane_q[valid_read_bit];
        wire valid_forwarded = valid_collision[valid_read_bit] && write_match;
        assign valid_s1_raw[w] = (valid_live_q || (meta_pending_en[w] && pending_match)) &&
                (valid_forwarded ? valid_forward[valid_read_bit] : valid_ram_bit);

        // Sixteen banks preserve the old 16-line-per-clock clean scanner.
        // No serial walk is introduced for clean/test-and-clean. Each bank
        // has a synchronous read and one update port; no array read mux.
        if (TRACK_DIRTY) begin : g_dirty
        (* dont_retime *) logic [LINES/16-1:0] dirty_initialized;
        logic dirty_held, saved_dirty;
        // ARM925T: a dirty write has two sources, the pending tag write
        // (pend_*) and the walk's or line operation's line (rd_flat_ff),
        // registers both; which it is (dirty_walk) is known last, a clean
        // waiting for the bus's acknowledge of the write-back's last beat.
        // Whether this way is written, its group's initialized flag and the
        // lanes are formed for each source, and dirty_walk chooses between
        // the results: one level in front of the RAM's enables, where it
        // was the select in front of the flag's read multiplexer. The RAM's
        // write enable is the same choice (dirty_write_here), not the
        // sixteen chosen lanes ORed again.
        wire dirty_walk = tag_ram_clean || line_clear;   // a clear by the walk or a line operation
        wire pend_here = pend_en && pend_sel[w];
        wire walk_here = rd_way == WAY_W'(w);
        wire pend_initialized = dirty_initialized[pend_addr[SET_W-1:4]];
        wire walk_initialized = dirty_initialized[rd_flat_ff[SET_W-1:4]];
        // Prepare the RAM write enable for either bus response. Only
        // the accepted final beat clears a dirty line. A wait must
        // preserve any pending write, even on the last word.
        wire writing_back = state_ff == CACHE_CLEAN_WRITE;
        wire clear_ack = writing_back && !(o_wb_stb_ff ? beat_inc_ok : beat_cur_ok);
        wire clear_wait = writing_back && !beat_cur_ok;
        (* keep *) wire write_ack = (line_clear || clear_ack) ? walk_here : pend_here;
        (* keep *) wire write_wait = (line_clear || clear_wait) ? walk_here : pend_here;
        wire dirty_write_here = i_wb_ack ? write_ack : write_wait;
        // synthesis translate_off
        always @(posedge i_clk) if (!i_reset)
                assert (dirty_write_here == (dirty_walk ? walk_here : pend_here))
                        else $fatal(1,"Dirty write lost its way or beat");
        // synthesis translate_on
        always_ff @(posedge i_clk) begin
                if (i_reset) dirty_initialized <= '0;
                else if (dirty_walk) begin
                        if (walk_here) dirty_initialized[rd_flat_ff[SET_W-1:4]] <= 1'b1;
                end
                else if (pend_here) dirty_initialized[pend_addr[SET_W-1:4]] <= 1'b1;
                dirty_held <= i_reset || (i_hold && !tag_ram_clean && !line_clear);
                saved_dirty <= !i_reset && dirty_group_live[w];
        end
        logic [15:0] dirty_lane_we, dirty_lane_wd, dirty_lane_q;
        if (1) begin : g_dirty_lanes
                arm925t_cache_metadata_lanes #(.DEPTH(LINES/16), .LANES(16)) dirty_rams (
                        .i_clk(i_clk), .i_read_en(!i_hold || tag_ram_clean || line_clear),
                        .i_write(dirty_write_here),
                        .i_write_en(dirty_lane_we), .i_write_data(dirty_lane_wd),
                        .i_read_address(dirty_read_group),
                        .i_write_address(dirty_write_set[SET_W-1:4]), .o_data(dirty_lane_q)
                );
        end : g_dirty_lanes
        wire same_row = meta_d_write[SET_W-1:4] == meta_d_read;
        // The first write to a group sets its initialized bit on this
        // read edge. Reading that updated table includes a same-row
        // write, just like forwarding it into the old table. Only reset
        // clears a bit. On a stall, freeze the selected bit as above.
        assign dirty_group_live[w] = dirty_held ? saved_dirty : dirty_initialized[meta_d_read];
        for (genvar b=0; b<16; b++) begin : g_bank
                logic read_bit, collision, forward_bit;
                wire pend_bank = pend_here && (!pend_initialized || pend_addr[3:0] == b[3:0]);
                wire walk_bank = walk_here && (!walk_initialized || rd_flat_ff[3:0] == b[3:0]);
                wire write_bank = dirty_walk ? walk_bank : pend_bank;
                wire write_bit = !dirty_walk && pend_addr[3:0] == b[3:0] && pend_dirty;   // the walk writes zero
                if (1) begin : g_packed
                        assign dirty_lane_we[b] = write_bank; assign dirty_lane_wd[b] = write_bit;
                        assign read_bit = dirty_lane_q[b];
                end : g_packed
                always_ff @(posedge i_clk) begin
                        if (!i_hold || tag_ram_clean || line_clear) begin
                                collision <= write_bank;
                                forward_bit <= write_bit;
                        end
                end
                assign dirty_group_q[w][b] = collision && same_row ? forward_bit : read_bit;
        end
        end else begin : g_read_only
                assign dirty_group_live[w] = 1'b0;
                assign dirty_group_q[w] = 16'b0;
        end
        assign dirty_s1_raw[w] = dirty_group_live[w] && dirty_group_q[w][dirty_read_bit_ff];
        if (1) begin : g_short
                assign valid_q[w] = (meta_now_v_en[w] && now_v_match) || valid_s1_raw[w];
                assign dirty_q[w] = meta_now_d_en[w] && (&d_match_q) ? meta_now_dirty : dirty_s1_raw[w];
        end : g_short
end

// ----------------------------------------------------------------------------

always_ff @ ( posedge i_clk )
begin
        if ( i_reset )
        begin
                o_wb_cyc_ff             <= 0;
                o_wb_stb_ff             <= 0;
                o_wb_wen_ff             <= 'x;
                o_wb_sel_ff             <= 'x;
                o_wb_dat_ff             <= 'x;
                o_wb_cti_ff             <= CTI_EOB;
                o_wb_adr_ff             <= 'x;
                adr_ctr_ff              <= 0;
                blk_ctr_ff              <= 0;
                cache_clean_done_ff     <= 0;
                rd_flat_ff              <= 0;
                line_mode_ff            <= 0;
                line_hit_ff             <= 0;
                line_done_ff            <= 0;

                // STATE
                state_ff                <= IDLE;
        end
        else
        begin
                o_wb_cyc_ff             <= o_wb_cyc_nxt;
                o_wb_stb_ff             <= o_wb_stb_nxt;
                o_wb_wen_ff             <= o_wb_wen_nxt;
                o_wb_sel_ff             <= o_wb_sel_nxt;
                o_wb_dat_ff             <= o_wb_dat_nxt;
                o_wb_cti_ff             <= o_wb_cti_nxt;
                o_wb_adr_ff             <= o_wb_adr_nxt;
                adr_ctr_ff              <= adr_ctr_nxt;
                blk_ctr_ff              <= blk_ctr_nxt;
                cache_clean_done_ff     <= cache_clean_done_nxt;
                rd_flat_ff              <= rd_flat_nxt;
                line_mode_ff            <= line_mode_nxt;
                line_hit_ff             <= line_hit_nxt;
                line_done_ff            <= line_done_nxt;

                // STATE
                state_ff                <= state_nxt;
        end
end

// ----------------------------------------------------------------------------

// The set the RAMs read: the next access in IDLE, else the walk's or line
// operation's line (ARM925T: and its way, for that line's outputs).
assign rd_set = state_ff == IDLE ? next_set : rd_flat_ff [SET_W-1:0];

assign rd_way = WAY_W'(rd_flat_ff >> SET_W);

// ARM925T: the write-back's next beat is chosen by the acknowledge between
// the current beat and the next, both formed from registers (timing).
assign take        = i_wb_ack && o_wb_stb_ff;
assign adr_ctr_inc = adr_ctr_ff + {{(ZERO_WDT-1){1'd0}}, 1'd1};
assign beat_cur_ok = {{ADR_CTR_PAD{1'd0}}, adr_ctr_ff}  <= ((CACHE_LINE/4) - 1);
assign beat_inc_ok = {{ADR_CTR_PAD{1'd0}}, adr_ctr_inc} <= ((CACHE_LINE/4) - 1);
assign cti_cur     = ({{ADR_CTR_PAD{1'd0}}, adr_ctr_ff}  != (CACHE_LINE/4)-1) ? CTI_BURST : CTI_EOB;
assign cti_inc     = ({{ADR_CTR_PAD{1'd0}}, adr_ctr_inc} != (CACHE_LINE/4)-1) ? CTI_BURST : CTI_EOB;
assign wb_word_cur = walk_line[32 * adr_ctr_ff[$clog2(CACHE_LINE/4)-1:0]  +: 32];
assign wb_word_inc = walk_line[32 * adr_ctr_inc[$clog2(CACHE_LINE/4)-1:0] +: 32];

// A line clean is the tag manager's only bus request. It cannot
// cross a line. Hold the physical tag through the burst and let
// the acknowledgement choose only the beat, data and last flag.
localparam integer BEAT_W = $clog2(CACHE_LINE/4);
wire [BEAT_W-1:0] beat = take ? adr_ctr_inc[BEAT_W-1:0] : adr_ctr_ff[BEAT_W-1:0];
wire beat_valid = take ? beat_inc_ok : beat_cur_ok;
wire cleaning = state_ff == CACHE_CLEAN_WRITE && beat_valid;
assign o_wb_cyc_nxt = cleaning;
assign o_wb_stb_nxt = cleaning;
assign o_wb_wen_nxt = cleaning;
assign o_wb_sel_nxt = {4{cleaning}};
assign o_wb_adr_nxt = cleaning ? {walk_tag[`ARM925T_CACHE_TAG__PA], beat, 2'b00} : 32'd0;
assign o_wb_dat_nxt = cleaning ? (take ? wb_word_inc : wb_word_cur) : 32'd0;
assign o_wb_cti_nxt = cleaning ? (take ? cti_inc : cti_cur) : CTI_EOB;

always_comb
begin:blk1

        // --------------------------------------------------
        // Local Vars Section
        // --------------------------------------------------

        // --------------------------------------------------
        // Defaults Value Section
        // (Done to avoid combo loops/incomplete assignments).
        // --------------------------------------------------

        line_dummy              = {(CACHE_LINE*8-32){1'd0}};

        dummy                   = '0;
        state_nxt               = state_ff;
        // pri_enc returns 31 for an empty block. Preserve that next
        // address even on a skip without an adder behind the encoder.
        rd_flat_nxt = dirty_found ?
                {blk_ctr_ff[$clog2(NUMBER_OF_DIRTY_BLOCKS)-1:0], first_dirty} :
                {blk_ctr_ff[$clog2(NUMBER_OF_DIRTY_BLOCKS)-1:0] + 1'b1, 4'hf};
        tag_ram_wr_addr         = i_address[`ARM925T_VA__CACHE_INDEX];
        tag_ram_wr_en           = 0;
        tag_ram_clear           = 0;
        tag_ram_clean           = 0;
        adr_ctr_nxt             = adr_ctr_ff;
        blk_ctr_nxt             = blk_ctr_ff;
        cache_clean_done_nxt    = cache_clean_done_ff;
        o_cache_inv_done        = 0;
        line_mode_nxt           = line_mode_ff;
        line_hit_nxt            = line_hit_ff;
        line_done_nxt           = line_done_ff & i_line_req;
        line_clear              = 0;

        tag_ram_wr_data         = i_cache_tag; // ARM925T: enable qualifies the payload.
        o_cache_clean_done      = cache_clean_done_ff;
        o_line_done             = line_done_ff;

        // --------------------------------------------------
        // FSM Code Section
        // --------------------------------------------------

        case ( state_ff )

        IDLE:
        begin
                tag_ram_wr_addr = i_address     [`ARM925T_VA__CACHE_INDEX];
                tag_ram_wr_en   = i_cache_tag_wr_en;
                tag_ram_wr_data = i_cache_tag;

                cache_clean_done_nxt = 1'd0;

                if ( i_cache_clean_req && !cache_clean_done_ff )
                begin
                        tag_ram_wr_en = 0;
                        blk_ctr_nxt   = 0;

                        state_nxt     = CACHE_CLEAN_GET_ADDRESS;
                end
                else if ( i_cache_inv_req && !cache_clean_done_ff )
                begin
                        tag_ram_wr_en = 0;
                        state_nxt     = CACHE_INV;
                end
                else if ( i_line_req && !line_done_ff )
                begin
                        // ARM925T: read the line's tag, data, valid, dirty.
                        tag_ram_wr_en       = 0;
                        rd_flat_nxt         = flat ( i_line_way, i_line_addr[`ARM925T_VA__CACHE_INDEX] );
                        // By-VA names an actual line. By-index names a
                        // reported set: start with its first physical colour.
                        if (!i_line_va && INDEX_LINES < LINES)
                                rd_flat_nxt = flat (i_line_way,
                                    i_line_addr[`ARM925T_VA__CACHE_INDEX] & INDEX_MASK[SET_W-1:0]);
                        line_mode_nxt       = 1'd1;
                        state_nxt           = LINE_W0;
                end
        end

        // ARM925T: wait for the pipelined RAMs (as for a clean).
        LINE_W0: begin rd_flat_nxt = rd_flat_ff; state_nxt = LINE_W1; end
        LINE_W1: begin rd_flat_nxt = rd_flat_ff; state_nxt = LINE_W2; end
        LINE_W2: begin rd_flat_nxt = rd_flat_ff; state_nxt = LINE_W3; end
        LINE_W3: begin rd_flat_nxt = rd_flat_ff; state_nxt = LINE_CHECK; end

        LINE_CHECK:
        begin
                // ARM925T: the way: by VA, the one holding the tag; by
                // index, i_line_way (already in rd_flat_ff).
                rd_flat_nxt  = rd_flat_ff;
                line_hit_nxt = 1'd0;

                for ( int w = 0; w < WAYS; w++ )
                begin
                        if ( valid_q[w] &&
                             ( i_line_va ? (tag_va[w] == line_tag)
                                         : WAY_W'(w) == rd_way ) )
                        begin
                                line_hit_nxt = 1'd1;
                                rd_flat_nxt  = flat ( WAY_W'(w), rd_flat_ff[SET_W-1:0] );
                        end
                end

                adr_ctr_nxt = 0;

                if ( i_line_op[0] && line_hit_nxt && dirty_q[WAY_W'(rd_flat_nxt >> SET_W)] )
                begin
                        // Write the line back (CACHE_CLEAN_WRITE returns to LINE_INV).
                        state_nxt = CACHE_CLEAN_WRITE;
                end
                else
                begin
                        state_nxt = LINE_INV;
                end
        end

        LINE_INV:
        begin
                rd_flat_nxt         = rd_flat_ff;
                line_clear          = i_line_op[1] && line_hit_ff;
                line_mode_nxt       = 1'd0;
                line_done_nxt       = 1'd1;
                state_nxt           = IDLE;
                // ARM925T: c0 still reports the phone's 8 KB D-cache.
                // Its index loop must clean/invalidate added sets too.
                // Reuse the maintenance read/write pipeline, preserving the
                // selected way and low set bits. No live hit-path logic.
                if (!i_line_va && INDEX_LINES < LINES &&
                    (rd_flat_ff & FLAT_W'(LINES - INDEX_LINES)) != FLAT_W'(LINES - INDEX_LINES))
                begin
                        rd_flat_nxt   = rd_flat_ff + FLAT_W'(INDEX_LINES);
                        line_mode_nxt = 1'd1;
                        line_done_nxt = 1'd0;
                        state_nxt     = LINE_W0;
                end
        end

        CACHE_CLEAN_GET_ADDRESS:
        begin
                if ( !dirty_found )
                begin
                        // Move to next block.
                        {dummy, blk_ctr_nxt} = {dummy, blk_ctr_ff} + 32'd1;

                        if ( {{BLK_CTR_PAD{1'd0}}, blk_ctr_ff} == NUMBER_OF_DIRTY_BLOCKS - 1 )
                        begin
                                state_nxt            = IDLE;
                                cache_clean_done_nxt = 1'd1;
                        end
                end
                else
                begin
                        // Go to state.
                        state_nxt = CACHE_CLEAN_WRITE_PRE_PRE_WAIT;
                end

                adr_ctr_nxt     = 0; // Initialize address counter.
        end

        CACHE_CLEAN_WRITE_PRE_PRE_WAIT:
        begin
                state_nxt = CACHE_CLEAN_WRITE_PRE_WAIT;
        end

        CACHE_CLEAN_WRITE_PRE_WAIT: // Since RAM is pipelined.
        begin
                state_nxt       = CACHE_CLEAN_WRITE_PRE;
        end

        CACHE_CLEAN_WRITE_PRE: // Since RAM is pipelined.
        begin
                state_nxt       = CACHE_CLEAN_WRITE;
        end

        CACHE_CLEAN_WRITE:
        begin
                // ARM925T: a single-line write-back keeps reading its line.
                if ( line_mode_ff )
                begin
                        rd_flat_nxt = rd_flat_ff;
                end

                adr_ctr_nxt = take ? adr_ctr_inc : adr_ctr_ff;

                if ( !beat_valid )
                begin
                        // Remove dirty marking. BUG FIX.
                        tag_ram_clean = 1;

                        // Go to new state (ARM925T: back to the line operation).
                        state_nxt = line_mode_ff ? LINE_INV : CACHE_CLEAN_GET_ADDRESS;
                end
        end

        CACHE_INV:
        begin
                tag_ram_clear    = 1'd1;
                state_nxt        = IDLE;
                o_cache_inv_done = 1'd1;
        end

        // ------------------------------------------------------
        // Default Section (To simplify synthesis)
        // ------------------------------------------------------

        default: // Cannot happen.
        begin
                // Assigning X here can simplify synthesis.

                line_dummy              = 'x;

                dummy                   = 'x;
                state_nxt               = XX;
                rd_flat_nxt             = 'x;
                tag_ram_wr_addr         = 'x;
                tag_ram_wr_en           = 'x;
                tag_ram_clear           = 'x;
                tag_ram_clean           = 'x;
                adr_ctr_nxt             = 'x;
                blk_ctr_nxt             = 'x;
                cache_clean_done_nxt    = 'x;
                o_cache_inv_done        = 'x;

                tag_ram_wr_data         = 'x;
                o_cache_clean_done      = 'x;
        end
        endcase
end:blk1

// -----------------------------------------------------------------------------

// Priority encoder. Bit 0 is prioritized.
function automatic  [4:0] pri_enc ( input [15:0] in );
                casez ( in )
                16'b???????????????1: return 5'd0;
                16'b??????????????10: return 5'd1;
                16'b?????????????100: return 5'd2;
                16'b????????????1000: return 5'd3;
                16'b???????????10000: return 5'd4;
                16'b??????????100000: return 5'd5;
                16'b?????????1000000: return 5'd6;
                16'b????????10000000: return 5'd7;
                16'b???????100000000: return 5'd8;
                16'b??????1000000000: return 5'd9;
                16'b?????10000000000: return 5'd10;
                16'b????100000000000: return 5'd11;
                16'b???1000000000000: return 5'd12;
                16'b??10000000000000: return 5'd13;
                16'b?100000000000000: return 5'd14;
                16'b1000000000000000: return 5'd15;
                default             : return 5'b11111;
                endcase
endfunction : pri_enc

// -----------------------------------------------------------------------------

endmodule : arm925t_cache_tag_ram

// ----------------------------------------------------------------------------
// END OF FILE
// ----------------------------------------------------------------------------

// A separate inference boundary is intentional. Quartus 17 loses ramstyle
// on scalar memories inside nested generate loops after sv2v elaboration,
// and otherwise implements the small dirty banks as registers.
// ARM925T: LANES one-bit banks with shared read and write
// addresses in one RAM, each bank in its own byte lane with its own write
// enable (byte enables), so Quartus packs four banks into an M10K. The
// unused bits of each byte are written zero. i_write is the RAM's write
// enable, which the caller gives as it knows it (a write always has a lane,
// so it is the lanes' enables ORed, without the OR behind a late choice).
module arm925t_cache_metadata_lanes #(
        parameter integer DEPTH = 32,
        parameter integer LANES = 4
) (
        input logic i_clk,
        input logic i_read_en,
        input logic i_write,
        input logic [LANES-1:0] i_write_en,
        input logic [LANES-1:0] i_write_data,
        input logic [$clog2(DEPTH)-1:0] i_read_address,
        input logic [$clog2(DEPTH)-1:0] i_write_address,
        output logic [LANES-1:0] o_data
);
        logic [LANES-1:0][7:0] wdata, q;
        always_comb for (int l = 0; l < LANES; l++) wdata[l] = {7'd0, i_write_data[l]};
        always_comb for (int l = 0; l < LANES; l++) o_data[l] = q[l][0];
        // Intel's primitive directly (see arm925t_ram_bytes): four lanes per M10K.
        localparam integer W = 8*LANES, BYTES = LANES;
        altsyncram #(
                .operation_mode("DUAL_PORT"), .ram_block_type("M10K"), .intended_device_family("Cyclone V"),
                .lpm_type("altsyncram"), .power_up_uninitialized("FALSE"),
                .width_a(W), .widthad_a($clog2(DEPTH)), .numwords_a(DEPTH),
                .width_b(W), .widthad_b($clog2(DEPTH)), .numwords_b(DEPTH),
                .width_byteena_a(BYTES), .byte_size(8),
                .address_reg_b("CLOCK0"), .outdata_reg_b("UNREGISTERED"),
                .clock_enable_input_a("NORMAL"), .clock_enable_input_b("NORMAL"),
                .clock_enable_output_b("BYPASS"), .rdcontrol_reg_b("CLOCK0"),
                .read_during_write_mode_mixed_ports("OLD_DATA"),
                .address_aclr_b("NONE"), .outdata_aclr_b("NONE")
        ) u_ram (
                .clock0(i_clk), .clocken0(1'b1), .wren_a(i_write), .address_a(i_write_address), .data_a(wdata),
                .byteena_a(i_write_en), .address_b(i_read_address), .rden_b(i_read_en), .q_b(q)
        );
endmodule
