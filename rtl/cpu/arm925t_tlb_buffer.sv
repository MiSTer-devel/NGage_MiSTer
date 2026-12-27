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
// zap_mem_inv_block.sv; the changes made for this core are marked "ARM925T:"
// and are listed in rtl/cpu/NOTICE and docs/CPU.md.
//
// This RTL describes RAM with single cycle invalidate. Which rows are valid
// is kept as a generation number beside each row (see below), so all
// entries can be invalidated together with a single stamp write.
//

module arm925t_tlb_buffer #(
        parameter [31:0] DEPTH = 32,
        parameter [31:0] WIDTH = 32,  // Not including valid bit.
        // ARM925T: read (and write) every clock, ignoring
        // i_clken, so the data follows the read address through a hold.
        parameter logic READ_THROUGH = 1'b0
)(

        input logic                           i_clk,
        input logic                           i_reset,

        // Read enable/Clock enable.
        input logic                           i_clken,

        // Write data.
        input logic   [WIDTH-1:0]             i_wdata,

        // Write enable. Also required i_clken.
        input logic                           i_wen,

        // Invalidate entries in 1 cycle.
        input logic                           i_inv,

        // Read and write address.
        input logic   [$clog2(DEPTH)-1:0]     i_raddr,
        input logic   [$clog2(DEPTH)-1:0]     i_waddr,

        // Read data and valid.
        output logic [WIDTH-1:0]              o_rdata_pre,
        output logic                          o_rdav_pre,

        // Read data and valid.
        output logic [WIDTH-1:0]              o_rdata,
        output logic                          o_rdav
);

// ARM925T: the pre output is the synchronous RAM read, including a same-edge
// collision bypass. The caller still registers the translation/permission
// check. Invalidation clears every entry in one clock, also while held.
//
// Each write stamps its entry with the current generation. On each
// invalidation use the same write port to clear one stamp, at the old
// generation's index. This visits all DEPTH slots before a generation
// can be reused. Even consecutive invalidations, including while the
// CPU is held or the MMU is off, cannot revive an old translation.
// A coincident fill loses to invalidation, so it needs no stamp.
generate
if (1) begin : g_short
    localparam int GEN_W = $clog2(DEPTH);
    wire invalidate = i_reset || i_inv;
    logic [GEN_W-1:0] gen = '0;
    logic [GEN_W:0]   stamps [0:DEPTH-1];
    logic [GEN_W:0]   gen_q;     // the entry read: {written, its generation}
    logic             fwd;       // the read's own edge wrote its entry ...
    logic             fresh;     // no invalidation since the read
    wire              en = READ_THROUGH || i_clken;
    arm925t_ram #(.WIDTH(WIDTH), .DEPTH(DEPTH)) u_ram (
        .i_clk(i_clk), .i_rd_en(en), .i_wr_en(en && i_wen),
        .i_wr_data(i_wdata), .i_wr_addr(i_waddr), .i_rd_addr(i_raddr),
        .o_rd_data_pre(), .o_rd_data(o_rdata_pre)
    );
    // The written bit starts clear. Colliding reads use fwd, so we
    // never consume the RAM result of a simultaneous write.
    initial for (int i = 0; i < DEPTH; i++) stamps[i] = '0;
    always_ff @(posedge i_clk) begin
        if (invalidate || (en && i_wen))
            stamps[invalidate ? gen : i_waddr] <= {!invalidate, gen};
        if (en) gen_q <= stamps[i_raddr];
        if (invalidate) gen <= gen == GEN_W'(DEPTH-1) ? '0 : gen + 1'b1;
        if (en) fwd <= i_wen && i_waddr == i_raddr;
        if (invalidate) fresh <= 1'b0;
        else if (en) fresh <= 1'b1;
    end
    assign o_rdav_pre = fresh && (fwd || gen_q == {1'b1, gen});
    // The TLB consumes only the pre outputs. Keep the unused full outputs
    // defined as the same read instead of retaining dead pipeline registers.
    assign o_rdata = o_rdata_pre;
    assign o_rdav = o_rdav_pre;
end : g_short
endgenerate

endmodule

// ----------------------------------------------------------------------------
// EOF
// ----------------------------------------------------------------------------
