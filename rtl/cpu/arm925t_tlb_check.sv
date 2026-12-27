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
// zap_tlb_check.sv; the changes made for this core are marked "ARM925T:"
// and are listed in rtl/cpu/NOTICE and docs/CPU.md.
//
// Examines TLB entries to authorize access.
//

`include "arm925t_defines.svh"

module arm925t_tlb_check #(

        parameter logic [31:0] LPAGE_TLB_ENTRIES   = 32'd32,
        parameter logic [31:0] SPAGE_TLB_ENTRIES   = 32'd256,
        parameter logic [31:0] SECTION_TLB_ENTRIES = 32'd64,
        parameter logic [31:0] FPAGE_TLB_ENTRIES   = 32'd64,
        // ARM925T: ways of the small-page TLB (1, 2 or 4), each of
        // SPAGE_TLB_ENTRIES sets (arm925t_tlb).
        parameter logic [31:0] SPAGE_TLB_WAYS      = 32'd2,
        // ARM925T: accesses with the MMU off are cacheable (1 for the
        // instruction side: with the MMU off and the I-cache on, every
        // instruction fetch is cacheable; data accesses are not).
        parameter logic        MMU_OFF_CACHEABLE   = 1'd0

)
(
input logic                              i_clk,          // Clock signal.
input logic                              i_clkena,       // Clock enable.

input logic                              i_mmu_en,       // MMU enable.

input logic [31:0]                       i_va,           // Virtual address.
input logic                              i_rd,           // Read request.
input logic                              i_wr,           // Write request.

input   logic                  i_user,
input logic [1:0]                        i_sr,           // Status Register.
input logic [15:0]                       i_se_domain, i_lp_domain, i_fp_domain,
input logic [SPAGE_TLB_WAYS-1:0][15:0]   i_sp_domain,
input logic [31:0]                       i_dac_reg,      // Domain Access Control Register.

input logic [SPAGE_TLB_WAYS-1:0][`ARM925T_SPAGE_TLB_WDT-1:0] i_sptlb_rdata, // Small page TLB, a read per way.
input logic [SPAGE_TLB_WAYS-1:0]         i_sptlb_rdav,   // TLB entry valid, per way.

input logic [`ARM925T_LPAGE_TLB_WDT  -1:0]   i_lptlb_rdata,  // Large page TLB read data.
input logic                              i_lptlb_rdav,   // Large page TLB valid.

input logic [`ARM925T_SECTION_TLB_WDT-1:0]   i_setlb_rdata,  // Small page TLB read data.
input logic                              i_setlb_rdav,   // Small page TLB valid.

input logic [`ARM925T_FPAGE_TLB_WDT-1:0]     i_fptlb_rdata,  // Fine page TLB read data.
input logic                              i_fptlb_rdav,   // Fine page TLB valid.

(* dont_retime *) output logic           o_store_ok,
(* dont_retime, preserve *) output logic o_hit_ok,       // ARM925T: translated, permitted cache hit (WB stores only).
// ARM925T: o_hit_ok's copy for the D-cache's short hit, kept a register of
// its own (no retiming, no merging): the CPU's W hit starts at a flop.
(* dont_retime, preserve *) output logic o_hit_ok_short,
output logic                            o_walk,         // Signal page walk.
output logic [31:0]                     o_walk_va,      // ARM925T: the address o_walk is for.
output logic [7:0]                      o_fsr,          // FSR. 0 means all OK.
output logic [31:0]                     o_far,          // Fault Address Register.
output logic                            o_cacheable,    // Cacheble stats of the PTE.
output logic                            o_bufferable,
output logic                            o_wt,           // ARM925T: C=1 B=0, write-through.
// Keep translation in the check stage. Moving a register before
// the physical address mux puts it ahead of the dirty alias test.
(* dont_retime *) output logic [31:0]    o_phy_addr      // Physical address.
);

`include "arm925t_localparams.svh"

localparam logic APSR_BAD = 1'd0;
localparam logic APSR_OK  = 1'd1;

function automatic is_apsr_ok ( input user, input rd, input wr, input [3:0] apsr);
        casez (apsr)
                APSR_NA_NA: return APSR_BAD;               // No access.
                APSR_RO_RO: return !wr;                    // Reads allowed for all.
                APSR_RO_NA: return !user && rd;            // Only kernel reads.
                APSR_RW_NA: return !user;                  // Only kernel access.
                APSR_RW_RO: return !user | (user && rd);   // User RO, Kernel RW.
                APSR_RW_RW: return APSR_OK;                // Grant all the time.
                default   : return APSR_BAD;               // Deny all the time.
        endcase
endfunction : is_apsr_ok

// ARM925T: return the access decision alongside the fault code.
// Domain bit 0 permits a lookup. Bit 1 of a permitted domain makes
// it a manager, bypassing the AP check. Translation faults and
// external aborts take precedence even in a manager domain.
typedef struct packed {
        logic denied;
        logic [7:0] fsr;
} check_t;
// Prepare the four AP decisions while the TLB RAM is reading.
wire [3:0] ap_ok;
genvar k;
generate
for (k=0; k<4; k++) begin : g_ap
        assign ap_ok[k] = is_apsr_ok(i_user,i_rd,i_wr,{k[1:0],i_sr});
end
endgenerate
wire unused = &{1'b0, i_lptlb_rdata[1:0], i_setlb_rdata[19:12],
                i_setlb_rdata[9], i_setlb_rdata[4], i_fptlb_rdata[1:0]};
function automatic check_t permission(input logic [3:0] domain, input logic [15:0] select_domain,
        input logic [1:0] ap, kind, input logic section,
        input logic [15:0][1:0] domains, input logic [3:0] rights);
        logic [1:0] dac;
        logic [3:0] code;
        logic bad, granted;

        // The RAM returns all sixteen selects alongside the AP bits.
        // Changes to the domain register need no TLB rewrite.
        dac = 0;
        for (int k=0; k<16; k++)
                dac |= {2{select_domain[k]}} & domains[k];
        granted = dac[0] && (dac[1] || rights[ap]);
        bad = kind[1] == kind[0] || !granted;
        case (kind)
                2'b00: code = section ? FSR_SECTION_TRANSLATION_FAULT : FSR_PAGE_TRANSLATION_FAULT;
                2'b11: code = section ? FSR_L1_EXTERNAL_ABORT : FSR_L2_EXTERNAL_ABORT;
                default: if (!dac[0])
                        code = section ? FSR_SECTION_DOMAIN_FAULT : FSR_PAGE_DOMAIN_FAULT;
                else
                        code = section ? FSR_SECTION_PERMISSION_FAULT : FSR_PAGE_PERMISSION_FAULT;
        endcase
        permission.denied = bad;
        permission.fsr = bad ? {domain,code} : 8'd0;
endfunction

// synthesis translate_off
always @(posedge i_clk) begin
        if (i_setlb_rdav) assert (i_se_domain == (16'b1 << i_setlb_rdata[`ARM925T_SECTION_TLB__DAC_SEL]));
        if (i_lptlb_rdav) assert (i_lp_domain == (16'b1 << i_lptlb_rdata[`ARM925T_LPAGE_TLB__DAC_SEL]));
        if (i_fptlb_rdav) assert (i_fp_domain == (16'b1 << i_fptlb_rdata[`ARM925T_FPAGE_TLB__DAC_SEL]));
        for (int w=0; w<SPAGE_TLB_WAYS; w++)
                if (i_sptlb_rdav[w]) assert (i_sp_domain[w] == (16'b1 << i_sptlb_rdata[w][`ARM925T_SPAGE_TLB__DAC_SEL]));
end
// synthesis translate_on

logic [3:1] match;

// 0: Small Page. ARM925T: one match and one set of results per way; the
// ways of a set never hold the same page (a page is installed only after
// a miss in every way), so at most one of them matches.
logic [SPAGE_TLB_WAYS-1:0]       match_sp;
check_t [SPAGE_TLB_WAYS-1:0] check_sp;
logic [SPAGE_TLB_WAYS-1:0][31:0] phy_sp;
logic [SPAGE_TLB_WAYS-1:0]       cacheable_sp, wt_sp, bufferable_sp;

genvar w;
generate
for (w = 0; w < SPAGE_TLB_WAYS; w++) begin : g_sp_way
        assign match_sp[w] = (i_sptlb_rdata[w][`ARM925T_SPAGE_TLB__TAG] == i_va[`ARM925T_VA__SPAGE_TAG]) && i_sptlb_rdav[w];
        wire [3:0][1:0] ap = i_sptlb_rdata[w][`ARM925T_SPAGE_TLB__AP];
        assign check_sp[w] = permission(i_sptlb_rdata[w][`ARM925T_SPAGE_TLB__DAC_SEL], i_sp_domain[w],
                ap[i_va[`ARM925T_VA__SPAGE_AP_SEL]], i_sptlb_rdata[w][1:0], 1'b0, i_dac_reg, ap_ok);
        assign phy_sp[w]        = {i_sptlb_rdata[w][`ARM925T_SPAGE_TLB__BASE], i_va[11:0]};
        assign cacheable_sp[w]  = i_sptlb_rdata[w][3];
        assign wt_sp[w]         = i_sptlb_rdata[w][3:2] == 2'b10;
        assign bufferable_sp[w] = i_sptlb_rdata[w][2];
end : g_sp_way
endgenerate

// 1: Large Page
assign  match[1] = (i_lptlb_rdata[`ARM925T_LPAGE_TLB__TAG] == i_va[`ARM925T_VA__LPAGE_TAG]) && i_lptlb_rdav;

// 2: Section
assign  match[2] = (i_setlb_rdata[`ARM925T_SECTION_TLB__TAG] == i_va[`ARM925T_VA__SECTION_TAG]) && i_setlb_rdav;

// 3: Fine Page
assign  match[3] = (i_fptlb_rdata[`ARM925T_FPAGE_TLB__TAG] == i_va[`ARM925T_VA__FPAGE_TAG]) && i_fptlb_rdav;

logic [7:0] fsr_nxt;
logic [31:0] far_nxt, phy_addr_nxt;
logic walk_nxt, cacheable_nxt, wt_nxt, bufferable_nxt;
logic store_ok_nxt, hit_ok_nxt;

// ARM925T: the background-hit permission is registered with the normal
// TLB check. It remains meaningful while the walker waits for cache IDLE.
always_ff @(posedge i_clk)
        if (i_clkena) begin
                o_fsr <= fsr_nxt;
                o_far <= far_nxt;
                o_phy_addr <= phy_addr_nxt;
                o_walk <= walk_nxt;
                o_walk_va <= i_va;
                o_cacheable <= cacheable_nxt;
                o_wt <= wt_nxt;
                o_bufferable <= bufferable_nxt;
                // A buffered write-through hit can also update the data RAM.
                // Keep its permission beside the check, under the same hold.
                o_store_ok <= store_ok_nxt;
                o_hit_ok <= hit_ok_nxt;
                o_hit_ok_short <= hit_ok_nxt;
        end

// Each matched entry contributes its own base and page offset. Keep
// the no-hit test out of those selects: it qualifies only the VA path.
// As before, inactive lookups and walks pass through the VA unchanged.
wire translate = i_mmu_en && (i_rd || i_wr);
wire use_va = !translate || (!(|match_sp) && !(|match));
always_comb begin : physical_address
        phy_addr_nxt = use_va ? i_va : '0;
        for (int unsigned w = 0; w < SPAGE_TLB_WAYS; w++)
                if (translate && match_sp[w])
                        phy_addr_nxt |= phy_sp[w];
        if (translate && match[1])
                phy_addr_nxt |= {i_lptlb_rdata[`ARM925T_LPAGE_TLB__BASE], i_va[15:0]};
        if (translate && match[2])
                phy_addr_nxt |= {i_setlb_rdata[`ARM925T_SECTION_TLB__BASE], i_va[19:0]};
        if (translate && match[3])
                phy_addr_nxt |= {i_fptlb_rdata[`ARM925T_FPAGE_TLB__BASE], i_va[9:0]};
end

// ARM925T: combine the permissions in parallel with the walk decision.
// A missing translation has no matching cacheable descriptor. The
// cache never needs to wait for the walk and fault codes to be merged.
// Keep all matched faults even if software left overlapping entries.
// Large and fine pages reach this check only as translations.
// Section and small page entries can also hold a cached fault.
wire [3:0][1:0] lp_ap = i_lptlb_rdata[`ARM925T_LPAGE_TLB__AP];
check_t check_lp, check_se, check_fp;
assign check_lp = permission(i_lptlb_rdata[`ARM925T_LPAGE_TLB__DAC_SEL], i_lp_domain,
        lp_ap[i_va[`ARM925T_VA__LPAGE_AP_SEL]], 2'b01, 1'b0, i_dac_reg, ap_ok);
assign check_se = permission(i_setlb_rdata[`ARM925T_SECTION_TLB__DAC_SEL], i_se_domain,
        i_setlb_rdata[`ARM925T_SECTION_TLB__AP], i_setlb_rdata[1:0], 1'b1, i_dac_reg, ap_ok);
assign check_fp = permission(i_fptlb_rdata[`ARM925T_FPAGE_TLB__DAC_SEL], i_fp_domain,
        i_fptlb_rdata[`ARM925T_FPAGE_TLB__AP], 2'b01, 1'b0, i_dac_reg, ap_ok);
always_comb begin : tlb_match_logic
        logic [7:0] faults;
        logic cached, buffered, write_through, denied;

        faults = ({8{match[1]}} & check_lp.fsr) |
                 ({8{match[2]}} & check_se.fsr) |
                 ({8{match[3]}} & check_fp.fsr);
        denied = (match[1] && check_lp.denied) ||
                 (match[2] && check_se.denied) ||
                 (match[3] && check_fp.denied);
        cached = (match[1] && i_lptlb_rdata[3]) ||
                 (match[2] && i_setlb_rdata[3]) ||
                 (match[3] && i_fptlb_rdata[3]);
        buffered = (match[1] && i_lptlb_rdata[2]) ||
                   (match[2] && i_setlb_rdata[2]) ||
                   (match[3] && i_fptlb_rdata[2]);
        write_through = (match[1] && i_lptlb_rdata[3:2] == 2'b10) ||
                        (match[2] && i_setlb_rdata[3:2] == 2'b10) ||
                        (match[3] && i_fptlb_rdata[3:2] == 2'b10);
        for (int unsigned w = 0; w < SPAGE_TLB_WAYS; w++) begin
                faults |= {8{match_sp[w]}} & check_sp[w].fsr;
                denied |= match_sp[w] && check_sp[w].denied;
                cached |= match_sp[w] && cacheable_sp[w];
                buffered |= match_sp[w] && bufferable_sp[w];
                write_through |= match_sp[w] && wt_sp[w];
        end

        far_nxt        = i_va;
        fsr_nxt        = translate ? faults : '0;
        walk_nxt       = translate && !(|match_sp) && !(|match);
        cacheable_nxt  = use_va ? MMU_OFF_CACHEABLE : cached;
        bufferable_nxt = translate && buffered;
        wt_nxt         = translate && write_through;
        store_ok_nxt   = translate ? (cached && !denied) : MMU_OFF_CACHEABLE;
        hit_ok_nxt     = store_ok_nxt && !(i_wr && wt_nxt);
end : tlb_match_logic

endmodule : arm925t_tlb_check

// ----------------------------------------------------------------------------
// END OF FILE
// ----------------------------------------------------------------------------
