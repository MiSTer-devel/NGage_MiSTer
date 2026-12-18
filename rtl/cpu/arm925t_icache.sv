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
// zap_cache.sv; the changes made for this core are marked "ARM925T:"
// and are listed in rtl/cpu/NOTICE and docs/CPU.md.
//
// This is the top level cache module that contains the MMU and cache.
// ARM925T: instruction fetches and page-table walks only issue word reads.
//

module arm925t_icache #( // INSTRUCTION CACHE

parameter [31:0] SPAGE_TLB_ENTRIES      = 32'd256,
parameter [31:0] SPAGE_TLB_WAYS         = 32'd2,   // ARM925T: ways of the small-page TLB (arm925t_tlb).
parameter [31:0] LPAGE_TLB_ENTRIES      = 32'd32,
parameter [31:0] SECTION_TLB_ENTRIES    = 32'd64,
parameter [31:0] FPAGE_TLB_ENTRIES      = 32'd64,
parameter [31:0] CACHE_LINE             = 32'd16,
parameter [31:0] WAYS                   = 32'd2, // ARM925T: 1 or 2 (arm925t_cache_tag_ram).
parameter [31:0] CPSR_MODE              = 32'd4

)
(

// Clock and reset.
input   logic            i_clk,
input   logic            i_reset,

// RAM stall.
input   logic            i_stall,

// Signals to check (Provide 1 cycle before TLB+cache access).
input   logic   [31:0]   i_address_check,

// Address of TLB+Cache access
input   logic    [31:0]  i_address,

// Address of RAM read.
input   logic    [31:0]  i_address_nxt,

// Other control signals from/to processor.
input   logic            i_rd,
output logic  [31:0]     o_dat,
// ARM925T: raw F1 word, captured/translated in F2; o_hit qualifies that packet.
output logic [31:0] o_data_early,
output logic o_hit,
output  logic            o_ack,
output  logic            o_err,
output  logic [7:0]      o_fsr,
output  logic [31:0]     o_far,
output  logic            o_err2,
output  logic            o_fill_pending, o_fill_done, o_fill_fault,
input   logic            i_walk_ok,     // ARM925T, WALK_GATE (arm925t_core): the tables may be walked for this fetch
// [0] demand completion, [1] demand wait, [2] wait selected onto this
// wrapper's bus, [3] I-TLB walk beat (ACK or ERR).
output  logic [3:0]      o_dbg_icache,

// MMU controls from/to processor.
input   logic            i_mmu_en,
input   logic            i_cache_en,
input   logic            i_cache_inv_req,
output logic             o_cache_inv_done,

input   logic [CPSR_MODE:0]    i_cpsr,
input   logic [1:0]            i_sr,
input   logic [31:0]           i_baddr,
input   logic [31:0]           i_dac_reg,
input   logic                  i_tlb_inv,

// Wishbone. A page-table walk takes priority over a new fill.
output logic              o_wb_stb,
output logic              o_wb_cyc,
output logic              o_wb_wen,
output logic  [3:0]       o_wb_sel,
output logic  [31:0]      o_wb_dat,
output logic  [31:0]      o_wb_adr,
output logic  [2:0]       o_wb_cti,
output logic  [1:0]       o_wb_bte,
input  logic [31:0]       i_wb_dat,
input  logic              i_wb_ack,
input  logic              i_wb_err,
input  logic              i_wb_no_late_error

);

`include "arm925t_defines.svh"
`include "arm925t_localparams.svh"

localparam [1:0] SELECT_CCH = 2'b01;
localparam [1:0] SELECT_TLB = 2'b10;

logic [1:0]                      state_ff, state_nxt;
logic [1:0]                      wb_cyc;
logic [31:0]                     wb_adr [1:0];
logic [2:0]                      cache_cti;
logic [1:0]                      cache_bte;
logic [31:0]                     tlb_phy_addr;
logic [7:0]                      tlb_fsr;
logic [31:0]                     tlb_far;
logic                            tlb_fault;
logic                            tlb_cacheable;
logic                            tlb_busy;
logic [WAYS-1:0][31:0]           tr_cache_words;   // ARM925T
logic                            tr_cache_word_sel; // ARM925T
logic [CACHE_LINE*8-1:0]         cf_cache_line;
logic [CACHE_LINE-1:0]           cf_cache_line_ben;
logic                            cf_cache_tag_wr_en;
logic [`ARM925T_CACHE_TAG_WDT-1:0]   cf_cache_tag;
logic                            tr_cache_hit;                  // ARM925T
logic [(WAYS > 1 ? $clog2(WAYS) : 1)-1:0] tr_cache_way, cf_cache_way; // ARM925T

logic [WAYS-1:0][31:0] raw_cache_words;
logic raw_cache_word_sel, raw_cache_hit;
logic [(WAYS > 1 ? $clog2(WAYS) : 1)-1:0] raw_cache_way;
logic                            cf_cache_inv_req;
logic                            tr_cache_inv_done;
logic [31:0]                     cache_address;
logic                            hold;
logic                            idle, tlb_fill_ok;
assign o_dbg_icache[2] = o_dbg_icache[1] && state_ff == SELECT_CCH;
assign o_dbg_icache[3] = state_ff == SELECT_TLB && o_wb_cyc && o_wb_stb && (i_wb_ack || i_wb_err);

// Demand fills and uncached fetches.
arm925t_icache_fsm #(.CACHE_LINE(CACHE_LINE), .WAYS(WAYS)) u_cache_fsm (
        .i_clk                  (i_clk),
        .i_reset                (i_reset),
        .i_address              (i_address),
        .i_address_check        (i_address_check),
        .i_stall                (i_stall),
        .i_rd                   (i_rd),
        .o_idle                 (idle),
        .o_dat                  (o_dat),
        .o_ack                  (o_ack),
        .o_err                  (o_err),
        .o_fsr                  (o_fsr),
        .o_far                  (o_far),
        .i_cache_en             (i_cache_en),
        .i_cache_inv            (i_cache_inv_req),
        .o_cache_inv_done       (o_cache_inv_done),
        .i_cache_words          (tr_cache_words),
        .i_cache_word_sel       (tr_cache_word_sel),
        .i_cache_hit            (tr_cache_hit),
        .i_cache_way            (tr_cache_way),
        .o_cache_way            (cf_cache_way),
        .o_cache_tag            (cf_cache_tag),
        .o_cache_tag_wr_en      (cf_cache_tag_wr_en),
        .o_cache_line           (cf_cache_line),
        .o_cache_line_ben       (cf_cache_line_ben),
        .o_cache_inv_req        (cf_cache_inv_req),
        .i_cache_inv_done       (tr_cache_inv_done),
        .i_phy_addr             (tlb_phy_addr),
        .i_fsr                  (tlb_fsr),
        .i_far                  (tlb_far),
        .i_fault                (tlb_fault),
        .i_fill_ok              (tlb_fill_ok),
        .i_cacheable            (tlb_cacheable),
        .i_busy                 (tlb_busy),
        .o_err2                 (o_err2),
        .o_fill_pending         (o_fill_pending),
        .o_fill_done            (o_fill_done),
        .o_fill_fault           (o_fill_fault),
        .o_dbg_icache           (o_dbg_icache[1:0]),
        .o_address              (cache_address),
        .o_wb_cyc_nxt           (wb_cyc[0]),
        .o_hold                 (hold),

        .o_wb_adr_nxt           (wb_adr[0]),
        .o_wb_cti_nxt           (cache_cti),
        .o_wb_bte_nxt           (cache_bte),
        .i_wb_dat               (i_wb_dat),
        .i_wb_ack               (state_ff[0] && i_wb_ack),
        .i_wb_err               (state_ff[0] && i_wb_err),
        .i_wb_no_late_error     (i_wb_no_late_error)
);

// Mix the low bits of the tag into the set. Otherwise jumps spaced
// one way apart compete for the same two slots even in a tiny working
// set. The complete virtual tag remains in the RAM, so the original
// index can be recovered by XORing the same bits again. Only the
// read-only cache uses this permutation. The TLB, fill comparison and
// bus still see the unmodified virtual or physical address.
localparam integer TAG_LSB = $clog2(`ARM925T_CACHE_BYTES / WAYS);
localparam integer OFFSET = $clog2(CACHE_LINE);
localparam integer MIX = TAG_LSB - OFFSET < 4 ? TAG_LSB - OFFSET : 4;
function automatic logic [31:0] cache_index(input logic [31:0] va);
        cache_index = va;
        cache_index[OFFSET +: MIX] = va[OFFSET +: MIX] ^ va[TAG_LSB +: MIX];
endfunction

// The I-cache never writes a hit. A fill writes the way saved at
// the miss, and the FSM already waits out a stall before installing
// it. A lookup or its translation fault need not drive the RAM WEs.
// synthesis translate_off
always @(posedge i_clk) if (!i_reset && (cf_cache_tag_wr_en || |cf_cache_line_ben)) begin
        assert (!hold && !i_stall && !idle)
                else $fatal(1,"Instruction cache write outside an active fill");
end
// synthesis translate_on

// The shared tag RAM never has a dirty line on the instruction side.
// ARM925T: the cache and the TLB are read together, then registers compare/selection.
// Valid flags by sixteen sets, as in the D-cache (arm925t_cache_tag_ram's VALID_GROUP).
arm925t_cache_tag_ram #(.CACHE_LINE(CACHE_LINE), .WAYS(WAYS), .TRACK_DIRTY(1'b0),
                   .VALID_GROUP(32'd16), .REG_COLLISION(1'b1)) u_cache_tag_ram     (
        .i_clk                  (i_clk),
        .i_accepted_hit         (1'b0),
        .i_accepted_address     (32'd0),
        .i_accepted_way         ('0),
        .i_reset                (i_reset),
        .i_address_nxt          (cache_index(i_address_nxt)),
        .i_address              (cache_index(cache_address)),
        .i_lookup_address       (cache_index(i_address_check)),
        /* verilator lint_off PINCONNECTEMPTY */
        .o_cache_hit_early      (),
        /* verilator lint_on PINCONNECTEMPTY */            // ARM925T
        .i_access               (idle),
        .i_idle                 (1'b0),
        .o_cache_hit            (raw_cache_hit),
        /* verilator lint_off PINCONNECTEMPTY */
        .o_cache_tag_dirty      (),
        .o_cache_hit_dirty      (),                     // never dirty
        .o_cache_way_line       (),                     // the D-cache's
        .o_cache_way_tag        (),
        .o_cache_victim         (),
        /* verilator lint_on PINCONNECTEMPTY */
        .o_cache_way            (raw_cache_way),
        .i_cache_way            (cf_cache_way),
        .i_hold                 (hold || i_stall),
        .i_cache_en             (i_cache_en),
        .i_cache_line           (cf_cache_line),
        .o_cache_line           (),
        .o_cache_words          (raw_cache_words),
        .o_cache_word_sel       (raw_cache_word_sel),
        .i_cache_line_ben       (cf_cache_line_ben),
        .i_cache_tag_wr_en      (cf_cache_tag_wr_en),
        .i_cache_tag            (cf_cache_tag),
        .i_cache_tag_dirty      (1'b0),
        .o_cache_tag            (),
        .o_cache_tag_valid      (),
        .i_cache_inv_req        (cf_cache_inv_req),
        .o_cache_inv_done       (tr_cache_inv_done),
        .i_cache_clean_req      (1'b0),
        .o_cache_clean_done     (),
        .i_line_req             (1'd0),         // ARM925T: D-side only
        .i_line_op              (2'd0),
        .i_line_va              (1'd0),
        .i_line_addr            (32'd0),
        .i_line_way             ('0),
        /* verilator lint_off PINCONNECTEMPTY */
        .o_line_done            (),
        /* verilator lint_on PINCONNECTEMPTY */

        /* verilator lint_off PINCONNECTEMPTY */
        .o_wb_cyc_ff            (),
        .o_wb_stb_ff            (),
        .o_wb_adr_ff            (),
        .o_wb_dat_ff            (),
        .o_wb_sel_ff            (),
        .o_wb_wen_ff            (),
        .o_wb_cti_ff            (),
        /* verilator lint_on PINCONNECTEMPTY */

        .o_wb_cyc_nxt           (),
        .o_wb_stb_nxt           (),
        .o_wb_adr_nxt           (),
        .o_wb_dat_nxt           (),
        .o_wb_sel_nxt           (),
        .o_wb_wen_nxt           (),
        .o_wb_cti_nxt           (),
        .i_wb_dat               (32'd0),
        .i_wb_ack               (1'b0)
);

// ARM925T: the read runs in parallel with the TLB. Tag/way/word selection is captured
// on the permission-check edge, without changing the shared compare logic.
// Misses and uncached responses continue through the FSM's normal response.
assign o_data_early = raw_cache_word_sel ? raw_cache_words[(WAYS > 1) ? 1 : 0] : raw_cache_words[0];
assign o_hit = idle && i_cache_en && tlb_cacheable &&
               tr_cache_hit && !tlb_busy && !tlb_fault;
always_ff @(posedge i_clk) begin
        if (!hold && !i_stall) begin
                tr_cache_words <= raw_cache_words;
                tr_cache_word_sel <= raw_cache_word_sel;
                tr_cache_hit <= raw_cache_hit;
                tr_cache_way <= raw_cache_way;
        end
end

// Translation and page-table walks. The CPU authorizes each walk.
arm925t_tlb #(
        .LPAGE_TLB_ENTRIES      (LPAGE_TLB_ENTRIES),
        .SPAGE_TLB_ENTRIES      (SPAGE_TLB_ENTRIES),
        .SPAGE_TLB_WAYS         (SPAGE_TLB_WAYS),
        .SECTION_TLB_ENTRIES    (SECTION_TLB_ENTRIES),
        .FPAGE_TLB_ENTRIES      (FPAGE_TLB_ENTRIES),
        .MMU_OFF_CACHEABLE      (1'd1)          // ARM925T: fetches with the MMU off are cacheable
)
u_tlb (
        .i_clk          (i_clk),
        .i_reset        (i_reset),
        .i_address      (i_address),
        .i_address_nxt  (i_address_nxt),
        .i_address_check(i_address_check),
        .i_idle         (idle),
        .i_access       (i_rd),
        .i_access_done  (o_ack && i_rd && !o_err2 && !i_stall),
        .i_wr_check     (1'b0),
        .i_rd_check     (1'b1),
        .i_hold         (hold || i_stall),
        .i_user         (i_cpsr == USR),
        .i_sr           (i_sr),
        .i_dac_reg      (i_dac_reg),
        .i_baddr        (i_baddr),
        .i_mmu_en       (i_mmu_en),
        .i_inv          (i_tlb_inv),
        .i_walk_ok      (i_walk_ok),
        .o_phy_addr     (tlb_phy_addr),
        .o_fsr          (tlb_fsr),
        .o_far          (tlb_far),
        .o_fault        (tlb_fault),
        /* verilator lint_off PINCONNECTEMPTY */
        .o_wt           (),
        .o_bufferable   (),
        .o_hit_ok       (tlb_fill_ok),
        .o_hit_ok_short (),
        /* verilator lint_on PINCONNECTEMPTY */
        .o_cacheable    (tlb_cacheable),
        .o_busy         (),
        .o_access_busy  (tlb_busy),
        .o_idle_store_ok(),
        .o_hit_ready    (),
        .o_wb_stb_nxt   (),
        .o_wb_cyc_nxt   (wb_cyc[1]),
        .o_wb_adr_nxt   (wb_adr[1]),
        .o_wb_wen_nxt   (),
        .o_wb_sel_nxt   (),
        .o_wb_dat_nxt   (),
        .i_wb_dat       (i_wb_dat),
        .i_wb_ack       (state_ff[1] && i_wb_ack),
        .i_wb_err       (state_ff[1] && i_wb_err)
);

// Hold the grant until the last beat. Keep ACK off the address mux
// by registering each address alongside the one-hot grant.
wire release_bus = !o_wb_stb || ((i_wb_ack || i_wb_err) && o_wb_cti == CTI_EOB);
always_comb begin
        state_nxt = state_ff;
        if (release_bus) begin
                if (wb_cyc[1])      state_nxt = SELECT_TLB;
                else if (wb_cyc[0]) state_nxt = SELECT_CCH;
        end
end

(* dont_retime *) logic [31:0] manager_address [1:0];
always_ff @(posedge i_clk) begin
        manager_address[0] <= wb_adr[0];
        manager_address[1] <= wb_adr[1];
        if (i_reset) begin
                state_ff <= SELECT_CCH;
                o_wb_cyc <= 1'b0;
                o_wb_cti <= CTI_EOB;
                o_wb_bte <= 2'b00;
        end else begin
                state_ff <= state_nxt;
                o_wb_cyc <= release_bus ? (|wb_cyc) : (|(state_ff & wb_cyc));
                o_wb_cti <= state_nxt == SELECT_CCH ? cache_cti : CTI_EOB;
                o_wb_bte <= state_nxt == SELECT_CCH ? cache_bte : 2'b00;
        end
end

assign o_wb_adr = (manager_address[0] & {32{state_ff[0]}}) |
                  (manager_address[1] & {32{state_ff[1]}});
assign o_wb_stb = o_wb_cyc;
assign o_wb_sel = {4{o_wb_cyc}};
assign o_wb_wen = 1'b0;
assign o_wb_dat = 32'd0;

// synthesis translate_off
logic [31:0] expected_address;
always @(posedge i_clk) begin
        expected_address <= state_nxt == SELECT_CCH ? wb_adr[0] : wb_adr[1];
        if (!i_reset && o_wb_stb)
                assert ($onehot(state_ff) && o_wb_adr == expected_address)
                        else $fatal(1,"Address and bus grant disagree");
end
// synthesis translate_on

endmodule : arm925t_icache

// ----------------------------------------------------------------------------
// END OF FILE
// ----------------------------------------------------------------------------
