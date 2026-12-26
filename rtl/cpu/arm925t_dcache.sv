//
// (C)2016-2024 Revanth Kamaraj (krevanth) <revanth91kamaraj@gmail.com>
//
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
// zap_dcache.sv; the changes made for this core are marked "ARM925T:"
// and are listed in rtl/cpu/NOTICE and docs/CPU.md.
//
// This is the top level cache module that contains the MMU and cache.
// This is the data cache.
//

module arm925t_dcache #(
parameter logic [31:0] SPAGE_TLB_ENTRIES      = 32'd256,
parameter logic [31:0] SPAGE_TLB_WAYS         = 32'd2,   // ARM925T: ways of the small-page TLB (arm925t_tlb).
parameter logic [31:0] LPAGE_TLB_ENTRIES      = 32'd32,
parameter logic [31:0] SECTION_TLB_ENTRIES    = 32'd64,
parameter logic [31:0] FPAGE_TLB_ENTRIES      = 32'd64,
parameter logic [31:0] CACHE_LINE             = 32'd16,
parameter logic [3:0]  EXT_ABORT_FS           = 4'b1000, // ARM925T: see arm925t_dcache_fsm.
parameter logic [31:0] WAYS                   = 32'd2    // ARM925T: 1 or 2 (arm925t_cache_tag_ram).

)
(

// Clock and reset.
input   logic            i_clk,
input   logic            i_reset,

// RAM stall.
input   logic            i_stall,
output  logic            o_fill_busy,

// Signals to check (Provide 1 cycle before TLB+cache access).
input   logic   [31:0]   i_address_check,
input   logic            i_wr_check,
input   logic            i_rd_check,

// Address of TLB+Cache access
input   logic    [31:0]  i_address,

// Address of RAM read.
input   logic    [31:0]  i_address_nxt,

// Other control signals from/to processor.
input   logic            i_rd,
input   logic            i_wr, i_store,
input   logic [3:0]      i_ben,
input   logic [31:0]     i_dat,
input   logic            i_align_fault,  // ARM925T: alignment fault (see arm925t_core).
input   logic [31:0]     i_va,           // ARM925T: full address, for the FAR.
input   logic [5:0]      i_ldfmt,        // ARM925T: load format (see arm925t_core).
input logic [5:0] i_ldfmt_check,
// ARM925T: the short-port response registers, before the FSM response mux.
// Permission and hit are registered on the same check edge as the word.
output logic [31:0] o_short_data,
output logic o_short_hit,
// ARM925T: the FSM can acknowledge a hit in this clock (IDLE or a background-
// hit slot), registered. A short hit outside it is not accepted now.
output logic o_short_trust,   // o_short_live, and not the clock a fill ends (a register)
output logic  [31:0]     o_dat,
output  logic            o_ack,
output  logic            o_writeback_busy, // ARM925T: CP15 drain fence
output  logic            o_err,
output  logic [7:0]      o_fsr,
output  logic [31:0]     o_far,
output  logic            o_err2,
output  logic [3:0]      o_dbg_dcache, // ARM925T: per-transaction debug events
output  logic            o_dbg_tlb,    // accepted D-TLB walk beat (ACK or ERR)
input   logic [5:0]      i_reg_idx_bin,
output  logic [5:0]     o_lock_tag,
input logic [5:0] i_lock_owner_hold, i_lock_owner_advance,
input logic i_lock_owner_move,
output  logic           o_lock_any, o_lock_owner,
output  logic           o_lock_return, o_returning,   // ARM925T: arm925t_dcache_fsm
output  logic           o_ack_fast,      // ARM925T: arm925t_dcache_fsm
output  logic           o_err_fast,      // ARM925T: arm925t_dcache_fsm
output  logic           o_fill_busy_nxt, // ARM925T: arm925t_dcache_fsm
output  logic           o_fill_keep_nxt, // ARM925T: arm925t_dcache_fsm
output  logic           o_fill_kept,     // ARM925T: arm925t_dcache_fsm
output  logic [31:0]     o_reg_dat,
output  logic [63:0]     o_reg_idx,

// MMU controls from/to processor.
input   logic            i_mmu_en,
input   logic            i_writebuffer_en,
input   logic            i_swp,
input   logic            i_cache_en,
input   logic            i_cache_inv_req,
input   logic            i_cache_clean_req,
output logic             o_cache_inv_done,
output  logic            o_cache_clean_done,

// ARM925T: single-line clean/invalidate (arm925t_cache_tag_ram).
input   logic            i_line_req,
input   logic [1:0]      i_line_op,
input   logic            i_line_va,
input   logic [31:0]     i_line_addr,
input   logic            i_line_way,     // ARM925T: of an operation by index
output  logic            o_line_done,

input   logic                  i_user,
input   logic [1:0]            i_sr,
input   logic [31:0]           i_baddr,
input   logic [31:0]           i_dac_reg,
input  logic                   i_tlb_inv,

// Wishbone. Signals from all 4 modules are ORed.
output logic              o_wb_stb, o_wb_stb_nxt,
output logic              o_wb_cyc, o_wb_cyc_nxt,
output logic              o_wb_wen, o_wb_wen_nxt,
output logic  [3:0]       o_wb_sel, o_wb_sel_nxt,
output logic  [31:0]      o_wb_dat, o_wb_dat_nxt,
output logic  [31:0]      o_wb_adr, o_wb_adr_nxt,
output logic  [2:0]       o_wb_cti, o_wb_cti_nxt,
output logic  [1:0]       o_wb_bte, o_wb_bte_nxt, // ARM925T: fill burst order
input  logic [31:0]       i_wb_dat,
input  logic              i_wb_ack,
input  logic              i_wb_err

);

`include "arm925t_defines.svh"
`include "arm925t_localparams.svh"

localparam [3:0] SELECT_CCH = 4'b0001;
localparam [3:0] SELECT_TAG = 4'b0010;
localparam [3:0] SELECT_TLB = 4'b0100;
localparam [3:0] SELECT_POST = 4'b1000;

logic [3:0]                      wb_stb;
logic [3:0]                      wb_cyc, eligible_cyc;
logic [3:0]                      wb_wen;
logic [3:0]                      wb_sel [3:0];
logic [31:0]                     wb_dat [3:0];
logic [31:0]                     wb_adr [3:0];
logic [2:0]                      wb_cti [3:0];
logic [1:0]                      fill_bte;
logic [31:0]                     tlb_phy_addr;
logic [7:0]                      tlb_fsr;
logic [31:0]                     tlb_far;
logic                            tlb_fault;
logic                            tlb_cacheable, tlb_bufferable;
logic                            tlb_wt;        // ARM925T
logic                            tlb_busy, tlb_hit_ok, tlb_hit_ok_short;
logic tlb_hit_ready, tlb_idle_store_ok;
logic [CACHE_LINE*8-1:0]         tr_cache_line;    // the victim's line: chosen behind the registers, see way_line_ff
logic [31:0]                                       tr_cache_word;    // ARM925T: the short response's formatted hit word
logic [CACHE_LINE*8-1:0]         cf_cache_line;
logic [CACHE_LINE-1:0]           cf_cache_line_ben;
logic                            cf_cache_tag_wr_en;
logic [`ARM925T_CACHE_TAG_WDT-1:0]   tr_cache_tag, cf_cache_tag;
logic                            tr_cache_tag_valid;
logic                            tr_cache_hit_early;
// Keep W's hit at the same register boundary as its TLB permission.
// Retiming it into the individual way comparisons puts a second OR
// tree on the path to the issue enables.
(* dont_retime, preserve *) logic tr_cache_hit;
logic                            tr_cache_hit_dirty; // ARM925T
logic [(WAYS > 1 ? $clog2(WAYS) : 1)-1:0] tr_cache_way, cf_cache_way; // ARM925T
logic                            tr_cache_tag_dirty, cf_cache_tag_dirty;
logic [WAYS-1:0][CACHE_LINE*8-1:0] raw_way_line, way_line_ff;
logic [WAYS-1:0] fwd_way, fwd_way_ff;
logic [CACHE_LINE-1:0] fwd_ben_ff;
logic [31:0] fwd_dat_ff;
logic [CACHE_LINE*8-1:0] victim_line;
logic [WAYS-1:0][`ARM925T_CACHE_TAG_WDT-1:0] raw_way_tag, way_tag_ff;
logic [(WAYS > 1 ? $clog2(WAYS) : 1)-1:0] raw_victim, victim_ff;
logic [WAYS-1:0][31:0] raw_cache_words;
logic raw_cache_word_sel, raw_cache_tag_valid, raw_cache_hit, raw_cache_tag_dirty, raw_cache_hit_dirty;
logic victim_dirty_ff;
logic [(WAYS > 1 ? $clog2(WAYS) : 1)-1:0] raw_cache_way;
logic [(WAYS > 1 ? $clog2(WAYS) : 1)-1:0] cache_write_way;
logic ram_write, forward_store;
logic [31:0] compare_address;
logic                            cf_cache_clean_req, cf_cache_inv_req;
logic                            cf_line_req, tr_line_done;   // ARM925T
logic                            tr_cache_inv_done, tr_cache_clean_done;
logic [3:0]                      wb_ack;
logic [3:0]                      state_ff, state_nxt;
logic [31:0]                     cache_address;
logic                            hold;
logic                            idle, live_lookup, live_trust;
logic                            fill_busy;
logic [3:0]                      cf_dbg_dcache;
logic                            clean_line_event;
assign o_fill_busy = fill_busy;
assign o_short_data = tr_cache_word;
assign o_short_hit = tr_cache_hit && tlb_hit_ok_short;
// ARM925T: during a fill, the line it evicts keeps its tag until UNLOCK_REG
// and still gives a short hit, but its lookups are unsafe: the FSM withholds
// the ACK, and after installation the access misses. live_lookup is
// state_ff[IDLE] || hum_slot_ff, the only states with a hit ACK.
assign o_short_trust = live_trust;
localparam integer SET_W = $clog2(`ARM925T_CACHE_BYTES / WAYS / CACHE_LINE);
localparam integer LINE_W = $clog2(CACHE_LINE);
// The selected victim fans out to the whole write-back line.
// Compare both physical and virtual tags before choosing the way.
(* keep *) logic [WAYS-1:0] alias_way, probe_way;
always_comb for (int w=0; w<WAYS; w++) begin
    alias_way[w] = tlb_phy_addr[31:LINE_W] == way_tag_ff[w][`ARM925T_CACHE_TAG__PA];
    probe_way[w] = i_address_check[31:LINE_W+SET_W] == way_tag_ff[w][`ARM925T_CACHE_TAG__TAG];
end
wire victim_alias = (WAYS > 1 && victim_ff[0]) ? alias_way[WAYS-1] : alias_way[0];
wire victim_probe = i_address_check[LINE_W +: SET_W] == i_address[LINE_W +: SET_W] &&
                    ((WAYS > 1 && victim_ff[0]) ? probe_way[WAYS-1] : probe_way[0]);

logic [31:0]                     lookup_address;

// ARM925T: the RAMs look up what the CPU presents, in every clock. While a
// request waits (a fill, the restore states), the CPU holds it and puts
// its address on the lookup and check ports itself (arm925t_core: HOLD
// presents W on both), so the cache needs no multiplexer of its own in
// front of the RAMs' address registers and the tag compare. There was
// one until 2026-11-16 (the request's address while the FSM asked for a
// second lookup); it chose between two equal addresses whenever its result
// was used, and sat on the core's worst timing path with 109 loads.
assign lookup_address = i_address_nxt;
logic  [3:0]                     wb_err;
logic                            unused;

// Selection 2 of Wishbone CTI[2x3] is always on all CPU supported modes.
assign wb_cti[2] = CTI_EOB;

// wb_err[1] is unused.
assign unused = |{wb_err[1]};

// Basic cache FSM - serves as manager 0.
arm925t_dcache_fsm #(.CACHE_LINE(CACHE_LINE),
                 .EXT_ABORT_FS(EXT_ABORT_FS), .WAYS(WAYS) ) u_cache_fsm (
        .i_clk                  (i_clk),
        .i_reset                (i_reset),
        .i_address              (i_address),
        .i_address_check        (i_address_check),
        .i_idle_store_ok        (tlb_idle_store_ok),
        .i_hit_ok               (tlb_hit_ok),
        .i_cache_hit_early      (tr_cache_hit_early),
        .i_rd                   (i_rd),
        .i_wr                   (i_wr),
        .i_store                (i_store),
        .i_din                  (i_dat),
        .i_align_fault          (i_align_fault),
        .i_va                   (i_va),
        .i_ldfmt                (i_ldfmt),
        .o_idle                 (idle),
        .o_live_lookup          (live_lookup),
        .o_live_trust           (live_trust),
        .o_fill_busy            (fill_busy),
        .o_writeback_busy       (victim_writeback_busy),
        .i_ben                  (i_ben),
        .o_dat                  (o_dat),
        .o_ack                  (o_ack),
        .o_err                  (o_err),
        .o_fsr                  (o_fsr),
        .o_far                  (o_far),
        .i_cache_en             (i_cache_en),
        .i_writebuffer_en       (i_writebuffer_en && i_mmu_en),
        .i_bufferable           (tlb_bufferable),
        .i_swp                  (i_swp),
        .i_post_full            (post_full),
        .o_post_push            (post_push),
        .i_cache_inv            (i_cache_inv_req),
        .i_cache_clean          (i_cache_clean_req),
        .o_cache_inv_done       (o_cache_inv_done),
        .o_cache_clean_done     (o_cache_clean_done),
        .i_line_req             (i_line_req),
        .o_line_done            (o_line_done),
        .o_line_req             (cf_line_req),
        .i_line_done_tr         (tr_line_done),
        .i_cache_line           (tr_cache_line),
        .i_cache_word           (tr_cache_word),
        .i_cache_tag_dirty      (tr_cache_tag_dirty),
        .i_cache_tag            (tr_cache_tag),
        .i_victim_alias         (victim_alias),
        .i_victim_probe         (victim_probe),
        .i_cache_tag_valid      (tr_cache_tag_valid),
        .i_cache_hit            (tr_cache_hit),
        .i_cache_hit_dirty      (tr_cache_hit_dirty),
        .i_cache_way            (tr_cache_way),
        .o_cache_way            (cf_cache_way),
        .o_cache_tag            (cf_cache_tag),
        .o_cache_tag_dirty      (cf_cache_tag_dirty),
        .o_cache_tag_wr_en      (cf_cache_tag_wr_en),
        .o_cache_line           (cf_cache_line),
        .o_cache_line_ben       (cf_cache_line_ben),
        .o_cache_clean_req      (cf_cache_clean_req),
        .i_cache_clean_done     (tr_cache_clean_done),
        .o_cache_inv_req        (cf_cache_inv_req),
        .i_cache_inv_done       (tr_cache_inv_done),
        .i_phy_addr             (tlb_phy_addr),
        .i_fsr                  (tlb_fsr),
        .i_far                  (tlb_far),
        .i_fault                (tlb_fault),
        .i_cacheable            (tlb_cacheable),
        .i_wt                   (tlb_wt),
        .i_busy                 (tlb_busy),
        .i_tlb_hit_ready        (tlb_hit_ready),
        .o_err2                 (o_err2),
        .o_dbg_dcache           (cf_dbg_dcache),
        .o_address              (cache_address),
        .o_wb_cyc_nxt           (wb_cyc[0]),
        .o_hold                 (hold),
        .i_reg_idx_bin          (i_reg_idx_bin),
        .o_lock_tag             (o_lock_tag),
        .i_lock_owner_hold(i_lock_owner_hold),
        .i_lock_owner_advance(i_lock_owner_advance),
        .i_lock_owner_move(i_lock_owner_move),
        .o_lock_any             (o_lock_any),
        .o_lock_owner           (o_lock_owner),
        .o_lock_return          (o_lock_return),
        .o_returning            (o_returning),
        .o_ack_fast             (o_ack_fast),
        .o_err_fast             (o_err_fast),
        .o_fill_busy_nxt        (o_fill_busy_nxt),
        .o_fill_keep_nxt        (o_fill_keep_nxt),
        .o_fill_kept            (o_fill_kept),
        .o_reg_dat              (o_reg_dat),
        .o_reg_idx              (o_reg_idx),

        /* verilator lint_off PINCONNECTEMPTY */
        .o_wb_cyc_ff            (),
        .o_wb_stb_ff            (),
        .o_wb_adr_ff            (),
        .o_wb_dat_ff            (),
        .o_wb_sel_ff            (),
        .o_wb_wen_ff            (),
        .o_wb_cti_ff            (),
        /* verilator lint_on PINCONNECTEMPTY */

        .o_wb_stb_nxt           (wb_stb[0]),
        .o_wb_adr_nxt           (wb_adr[0]),
        .o_wb_dat_nxt           (wb_dat[0]),
        .o_wb_sel_nxt           (wb_sel[0]),
        .o_wb_wen_nxt           (wb_wen[0]),
        .o_wb_cti_nxt           (wb_cti[0]),
        .o_wb_bte_nxt           (fill_bte),
        .i_wb_dat               (i_wb_dat),
        .i_wb_ack               (wb_ack[0]),
        .i_wb_err               (wb_err[0])
);

// Buffered write misses have their own bus source. While entries remain,
// no later fill, page-table read or maintenance write may pass them. An
// already launched bus beat is held to completion by the existing arbiter.
logic post_push, post_full, post_busy, victim_writeback_busy;
assign o_writeback_busy = victim_writeback_busy || post_busy;
// A first push is an IDLE store with a completed translation. It
// cannot also request a fill, tag clean or walk. The registered queue
// count blocks all three starting on the next clock, through the last
// pop. Keep the live permission and tag checks out of arbitration.
assign eligible_cyc = {wb_cyc[3], wb_cyc[2:0] & {3{!post_busy}}};
assign wb_stb[3] = wb_cyc[3];
assign wb_wen[3] = 1'b1;
assign wb_cti[3] = CTI_EOB;
arm925t_store_queue u_post (
        .i_clk(i_clk), .i_reset(i_reset), .i_push(post_push),
        .i_address(tlb_phy_addr), .i_data(i_dat),
        .i_ben(i_ben),
        .o_full(post_full), .o_busy(post_busy),
        .o_cyc_nxt(wb_cyc[3]), .o_address_nxt(wb_adr[3]),
        .o_data_nxt(wb_dat[3]), .o_ben_nxt(wb_sel[3]),
        .i_take(wb_ack[3] || wb_err[3])
);

// Cache Tag RAM - As a manager - this performs cache clean - manager 1.
// Valid flags by sixteen sets: the lookup address comes late from execute,
// and a flag's read multiplexer stands between it and the RAMs' read edge.
arm925t_cache_tag_ram #(.CACHE_LINE(CACHE_LINE), .WAYS(WAYS),
                   .REG_COLLISION(1'b1),
                   .ACCEPTED_HIT_UPDATE(1'b1),
                   .VALID_GROUP(32'd16)) u_cache_tag_ram (
        .i_clk                  (i_clk),
        .i_reset                (i_reset),
        .i_address_nxt          (lookup_address),
        .i_address              (cache_address),
        .i_lookup_address       (compare_address),            // ARM925T
        .o_cache_hit_early      (tr_cache_hit_early),
        // Held/stale lookups must not update replacement state.
        .i_access               ((i_rd_check || i_wr_check) && idle),
        // ARM925T: only the accepted response updates LRU, including HUM. Its
        // way is registered; a younger check probe may be held or replayed.
        .i_accepted_hit         ((i_rd || i_wr) && o_ack && !o_err && !o_err2 && live_lookup && tr_cache_hit),
        .i_accepted_address     (i_address),
        .i_accepted_way         (tr_cache_way),
        .i_idle                 (1'b0),
        .o_cache_hit            (raw_cache_hit),
        .o_cache_hit_dirty      (raw_cache_hit_dirty),
        .o_cache_way            (raw_cache_way),
        .i_cache_way            (cache_write_way),
        .i_hold                 (hold || i_stall),
        .i_cache_en             (i_cache_en),
        .i_cache_line           (cf_cache_line),
        .o_cache_line           (),
        .o_cache_way_line       (raw_way_line),
        .o_cache_way_tag        (raw_way_tag),
        .o_cache_victim         (raw_victim),
        .o_cache_words          (raw_cache_words),
        .o_cache_word_sel       (raw_cache_word_sel),
        .i_cache_line_ben       (cf_cache_line_ben & {CACHE_LINE{ram_write}}),
        .i_cache_tag_wr_en      (cf_cache_tag_wr_en && ram_write),
        .i_cache_tag            (cf_cache_tag),
        .i_cache_tag_dirty      (cf_cache_tag_dirty),
        .o_cache_tag            (),
        .o_cache_tag_valid      (raw_cache_tag_valid),
        .o_cache_tag_dirty      (raw_cache_tag_dirty),
        .i_cache_inv_req        (cf_cache_inv_req),
        .o_cache_inv_done       (tr_cache_inv_done),
        .i_cache_clean_req      (cf_cache_clean_req),
        .o_cache_clean_done     (tr_cache_clean_done),
        .i_line_req             (cf_line_req),
        .i_line_op              (i_line_op),
        .i_line_va              (i_line_va),
        .i_line_addr            (i_line_addr),
        .i_line_way             (i_line_way),
        .o_line_done            (tr_line_done),

        /* verilator lint_off PINCONNECTEMPTY */
        .o_wb_cyc_ff            (),
        .o_wb_stb_ff            (),
        .o_wb_adr_ff            (),
        .o_wb_dat_ff            (),
        .o_wb_sel_ff            (),
        .o_wb_wen_ff            (),
        .o_wb_cti_ff            (),
        /* verilator lint_on PINCONNECTEMPTY */

        .o_wb_cyc_nxt           (wb_cyc[1]),
        .o_wb_stb_nxt           (wb_stb[1]),
        .o_wb_adr_nxt           (wb_adr[1]),
        .o_wb_dat_nxt           (wb_dat[1]),
        .o_wb_sel_nxt           (wb_sel[1]),
        .o_wb_wen_nxt           (wb_wen[1]),
        .o_wb_cti_nxt           (wb_cti[1]),
        .i_wb_dat               (i_wb_dat),
        .i_wb_ack               (wb_ack[1])
);

// ARM925T: compare the E-launched RAM result in M1, then capture M2.
// The FSM still classifies the ordered request after the registered TLB
// permission check. A store writes its registered way, never the younger
// probe's hit way. On a miss no speculative store write reaches the RAM.
assign compare_address = i_address_check;
// The FSM exposes its saved victim way. Stores while the lookup is live
// use the registered live hit way.
assign cache_write_way = live_lookup ? tr_cache_way : cf_cache_way;
assign ram_write = !live_lookup || tr_cache_hit;
assign forward_store = live_lookup && cf_cache_tag_wr_en && tr_cache_hit &&
                       compare_address[LINE_W +: SET_W] == cache_address[LINE_W +: SET_W];
// The RAM's collision register covers the E lookup sampled on this write
// edge. This merge covers the older M1 lookup already outside the RAM.
// The victim's line is registered for a write-back (tr_cache_line). Which
// way is the victim hangs on the access accepted in this very clock (the
// LRU bit it turns), so that choice sat in front of the line's 128
// registers behind the cache's answer (132 failing endpoints at seed 5, to
// -1.4 ns). Both ways' lines are registered instead, as the RAMs give
// them, and the registered choice picks one behind them, where only the
// FSM's write-back buffer reads the line. The store that W may be writing
// into the victim's line is merged behind the registers too (its word, its
// byte enables and a flag a way are registered: a store's line is its word
// four times), so W's store data no longer spreads over both ways' lines.
always_comb for (int w=0; w<WAYS; w++)
    fwd_way[w] = forward_store &&
        raw_way_tag[w][`ARM925T_CACHE_TAG__TAG] == cf_cache_tag[`ARM925T_CACHE_TAG__TAG];
always_comb begin
    // Choose the writeback address alongside the line. The pending
    // store's per-way tag compare already tells us whether it dirtied
    // the chosen line. Keep the wide tag mux off M1's victim decision.
    tr_cache_tag = (WAYS > 1 && victim_ff[0]) ? way_tag_ff[WAYS-1] : way_tag_ff[0];
    tr_cache_tag_dirty = victim_dirty_ff || fwd_way_ff[victim_ff];
    victim_line = (WAYS > 1 && victim_ff[0]) ? way_line_ff[WAYS-1] : way_line_ff[0];
    tr_cache_line = victim_line;
    for (int b=0; b<CACHE_LINE; b++)
        if (((WAYS > 1 && victim_ff[0]) ? fwd_way_ff[WAYS-1] : fwd_way_ff[0]) && fwd_ben_ff[b])
            tr_cache_line[8*b +: 8] = fwd_dat_ff[8*(b%4) +: 8];
end
`include "arm925t_load_format.svh"
generate if (1) begin : g_short_response
    // Merge the preceding store into the selected word alongside
    // the address check. Only matching store bytes are replaced.
    // Nothing after M/W can change a bypass operand during W.
    logic [WAYS-1:0][31:0] formatted;
    always_comb for(int w=0; w<WAYS; w++)
        formatted[w]=ld_transform(raw_cache_words[w], i_ldfmt_check);
    (* dont_retime *) logic [31:0] cached_ff;
    wire [31:0] byte_mask={{8{i_ben[3]}},{8{i_ben[2]}},{8{i_ben[1]}},{8{i_ben[0]}}};
    wire same_word=forward_store &&
        compare_address[LINE_W-1:2] == i_address[LINE_W-1:2];
    wire sel=WAYS > 1 && raw_cache_word_sel;
    wire [31:0] mask=ld_transform(byte_mask, i_ldfmt_check);
    wire [31:0] store=ld_transform(i_dat, i_ldfmt_check);
    // A transformed byte mask still has eight identical bits in
    // each lane, including sign extension. Decide the four owners
    // for each way before the hit is known, leaving one select
    // between the two ways, each with or without the forwarded
    // store, at the end of the word path.
    wire [3:0] store_byte={&mask[31:24],&mask[23:16],&mask[15:8],&mask[7:0]};
    (* keep *) wire [3:0] replace_way0=(same_word && !cache_write_way) ? store_byte : 4'b0;
    (* keep *) wire [3:0] replace_way1=(same_word &&  cache_write_way) ? store_byte : 4'b0;
    assign tr_cache_word=cached_ff;
    always_ff @(posedge i_clk) begin
        if (!hold && !i_stall) begin
            way_line_ff <= raw_way_line;
            fwd_way_ff <= fwd_way;
            fwd_ben_ff <= cf_cache_line_ben;
            fwd_dat_ff <= cf_cache_line[31:0];
            victim_ff <= raw_victim;
            way_tag_ff <= raw_way_tag;
            tr_cache_tag_valid <= raw_cache_tag_valid;
            victim_dirty_ff <= raw_cache_tag_dirty;
            tr_cache_hit <= raw_cache_hit;
            tr_cache_way <= raw_cache_way;
            tr_cache_hit_dirty <= raw_cache_hit_dirty ||
                (forward_store && raw_cache_hit && raw_cache_way == cache_write_way);
            for (int b=0; b<4; b++)
                cached_ff[8*b+:8] <= sel ?
                    (replace_way1[b] ? store[8*b+:8] : formatted[WAYS-1][8*b+:8]) :
                    (replace_way0[b] ? store[8*b+:8] : formatted[0][8*b+:8]);
        end
    end
end : g_short_response endgenerate

// TLB control module. Includes TLB RAM inside - Manager 2.
arm925t_tlb #(
        .CHECK_WALK            (1'b1),
        .LPAGE_TLB_ENTRIES      (LPAGE_TLB_ENTRIES),
        .SPAGE_TLB_ENTRIES      (SPAGE_TLB_ENTRIES),
        .SPAGE_TLB_WAYS         (SPAGE_TLB_WAYS),
        .SECTION_TLB_ENTRIES    (SECTION_TLB_ENTRIES),
        .FPAGE_TLB_ENTRIES      (FPAGE_TLB_ENTRIES)
)
u_tlb (
        .i_clk          (i_clk),
        .i_reset        (i_reset),
        .i_address      (i_address),
        .i_address_nxt  (i_address_nxt),
        .i_address_check(i_address_check),
        .i_idle         (idle),
        .i_access       (i_rd || i_wr),
        .i_access_done  (o_ack && (i_rd || i_wr) && !o_err2 && !i_stall),
        .i_wr_check     (i_wr_check),
        .i_rd_check     (i_rd_check),
        // Preserve all TLB reads and the permission-check result while
        // the CPU waits for a fill. Cache RAMs must still accept writes.
        .i_hold         (hold || i_stall || (fill_busy && (i_rd || i_wr) && !o_ack)),
        .i_user         (i_user),
        .i_sr           (i_sr),
        .i_dac_reg      (i_dac_reg),
        .i_baddr        (i_baddr),
        .i_mmu_en       (i_mmu_en),
        .i_inv          (i_tlb_inv),
        .i_walk_ok      (1'b1),         // ARM925T: WALK_GATE is the instruction side's
        .o_phy_addr     (tlb_phy_addr),
        .o_fsr          (tlb_fsr),
        .o_far          (tlb_far),
        .o_fault        (tlb_fault),
        .o_cacheable    (tlb_cacheable),
        .o_wt           (tlb_wt),
        .o_bufferable   (tlb_bufferable),
        .o_busy         (tlb_busy),
        .o_access_busy  (),
        .o_idle_store_ok(tlb_idle_store_ok),
        .o_hit_ready    (tlb_hit_ready),
        .o_hit_ok       (tlb_hit_ok),
        .o_hit_ok_short (tlb_hit_ok_short),
        .o_wb_stb_nxt   (wb_stb[2]),
        .o_wb_cyc_nxt   (wb_cyc[2]),
        .o_wb_adr_nxt   (wb_adr[2]),
        .o_wb_wen_nxt   (wb_wen[2]),
        .o_wb_sel_nxt   (wb_sel[2]),
        .o_wb_dat_nxt   (wb_dat[2]),
        .i_wb_dat       (i_wb_dat),
        .i_wb_ack       (wb_ack[2]),
        .i_wb_err       (wb_err[2])
);

// Sequential Block
// ARM925T: explicit whole-cache and line cleaning use the tag manager,
// while evictions use the cache FSM. Count each line at its last beat.
always_ff @(posedge i_clk)
        if (i_reset)
                clean_line_event <= 1'b0;
        else
                clean_line_event <= state_ff == SELECT_TAG && o_wb_stb &&
                    o_wb_wen && o_wb_cti == CTI_EOB && (i_wb_ack || i_wb_err);

assign o_dbg_dcache = cf_dbg_dcache | {1'b0, clean_line_event, 2'b0};
assign o_dbg_tlb = state_ff == SELECT_TLB && o_wb_cyc && o_wb_stb && (i_wb_ack || i_wb_err);

always_ff @ ( posedge i_clk )
begin
        if ( i_reset )
        begin
                state_ff <= SELECT_CCH;
                o_wb_stb <= 1'd0;
                o_wb_cyc <= 1'd0;
                o_wb_cti <= CTI_EOB;
                o_wb_bte <= 2'b00;
                o_wb_sel <= 'x;
                o_wb_wen <= 'x;
        end
        else
        begin
                state_ff <= state_nxt;
                o_wb_stb <= o_wb_stb_nxt;
                o_wb_cyc <= o_wb_cyc_nxt;
                o_wb_cti <= o_wb_cti_nxt;
                o_wb_bte <= o_wb_bte_nxt;
                o_wb_sel <= o_wb_sel_nxt;
                o_wb_wen <= o_wb_wen_nxt;
        end
end

// Capture the addresses and write words alongside the grant. The
// external arbiter takes its request from these registers, so the
// acknowledge can change the owner without selecting a 32-bit payload
// before the edge. Keep the unregistered ports for the cache benches.
(* dont_retime *) logic [31:0] manager_data [3:0];
(* dont_retime *) logic [31:0] manager_address [3:0];
always_ff @(posedge i_clk)
        for (int m=0; m<4; m++) begin
                manager_address[m] <= wb_adr[m];
                manager_data[m] <= wb_dat[m];
        end
always_comb begin
        o_wb_adr = 0;
        o_wb_dat = 0;
        for (int m=0; m<4; m++) begin
                o_wb_adr |= manager_address[m] & {32{state_ff[m]}};
                o_wb_dat |= manager_data[m] & {32{state_ff[m]}};
        end
end
// synthesis translate_off
logic [31:0] expected_address, expected_data;
always @(posedge i_clk) begin
        expected_address <= o_wb_adr_nxt;
        expected_data <= o_wb_dat_nxt;
        if (!i_reset && o_wb_stb) begin
                assert ($onehot(state_ff) && o_wb_adr == expected_address)
                        else $fatal(1,"Address and bus grant disagree");
                if (o_wb_wen)
                        assert (o_wb_dat == expected_data)
                                else $fatal(1,"Write data and bus grant disagree");
        end
end
// synthesis translate_on

// Next state logic.
always_comb
begin
        // Change state only if strobe is inactive or strobe has just completed.
        if ( !o_wb_stb || (o_wb_stb && (i_wb_ack || i_wb_err)) )
        begin
                casez(eligible_cyc)
                4'b1??? : state_nxt = SELECT_POST;
                4'b01?? : state_nxt = SELECT_TLB;
                4'b001? : state_nxt = SELECT_TAG;
                4'b0001 : state_nxt = SELECT_CCH;
                default: state_nxt = state_ff;
                endcase
        end
        else
        begin
            state_nxt = state_ff;
        end
end

// Route ACKs to respective managers.
always_comb
begin
        case(state_ff)
        SELECT_CCH      : {wb_err, wb_ack} = {3'd0, i_wb_err, 3'd0, i_wb_ack};
        SELECT_TAG      : {wb_err, wb_ack} = {2'd0, i_wb_err, 1'd0, 2'd0, i_wb_ack, 1'd0};
        SELECT_TLB      : {wb_err, wb_ack} = {1'd0, i_wb_err, 2'd0, 1'd0, i_wb_ack, 2'd0};
        SELECT_POST     : {wb_err, wb_ack} = {i_wb_err, 3'd0, i_wb_ack, 3'd0};
        default         : {wb_err, wb_ack } = {8{1'dx}};
        endcase
end

//
// ARM925T: the next CYC is any manager's when the bus may change hands
// (the condition the state machine uses), else the current manager's: the
// value the mux below would give, since the manager the priority select
// chooses has CYC whenever any has; one level after the acknowledge
// instead of through the select (timing).
//
assign o_wb_cyc_nxt = ( !o_wb_stb || (o_wb_stb && (i_wb_ack || i_wb_err)) ) ? (|eligible_cyc) : (|(state_ff & wb_cyc));

// Each manager asserts its strobe for the entire cycle, including
// the posted-store port. Use the same result instead of rebuilding
// the priority encoder between request generation and arbitration.
assign o_wb_stb_nxt = o_wb_cyc_nxt;
// synthesis translate_off
always @(posedge i_clk) if (!i_reset)
        assert (wb_stb == wb_cyc)
                else $fatal(1, "D-cache manager separated cycle and strobe");
// synthesis translate_on

// Combo signals for external MUXing.
always_comb
begin
        case(state_nxt)
        SELECT_POST:
        begin
                o_wb_adr_nxt = wb_adr[3];
                o_wb_dat_nxt = wb_dat[3];
                o_wb_cti_nxt = CTI_EOB;
                o_wb_bte_nxt = 2'b00;
                o_wb_sel_nxt = wb_sel[3];
                o_wb_wen_nxt = 1'b1;
        end
        SELECT_CCH:
        begin
                o_wb_adr_nxt = wb_adr[0];
                o_wb_dat_nxt = wb_dat[0];
                o_wb_cti_nxt = wb_cti[0];
                o_wb_bte_nxt = fill_bte;
                o_wb_sel_nxt = wb_sel[0];
                o_wb_wen_nxt = wb_wen[0];
        end
        SELECT_TAG:
        begin
                o_wb_adr_nxt = wb_adr[1];
                o_wb_dat_nxt = wb_dat[1];
                o_wb_cti_nxt = wb_cti[1];
                o_wb_bte_nxt = 2'b00;
                o_wb_sel_nxt = wb_sel[1];
                o_wb_wen_nxt = wb_wen[1];
        end
        SELECT_TLB:
        begin
                o_wb_adr_nxt = wb_adr[2];
                o_wb_dat_nxt = wb_dat[2];
                o_wb_cti_nxt = wb_cti[2];
                o_wb_bte_nxt = 2'b00;
                o_wb_sel_nxt = wb_sel[2];
                o_wb_wen_nxt = wb_wen[2];
        end
        default:
        begin
                o_wb_adr_nxt = 'x;
                o_wb_dat_nxt = 'x;
                o_wb_cti_nxt = 'x;
                o_wb_bte_nxt = 'x;
                o_wb_sel_nxt = 'x;
                o_wb_wen_nxt = 'x;
        end
        endcase
end

endmodule : arm925t_dcache

// ----------------------------------------------------------------------------
// END OF FILE
// ----------------------------------------------------------------------------
