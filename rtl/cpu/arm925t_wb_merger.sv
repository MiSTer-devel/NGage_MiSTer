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
// zap_wb_merger.sv; the changes made for this core are marked "ARM925T:"
// and are listed in rtl/cpu/NOTICE and docs/CPU.md.
//
// ARM925T: arbitrate the caches' registered Wishbone ports. Start a
// transfer one clock later and step the line locally, so no cache manager
// or ACK-to-grant mux drives the external address in a single cycle.

module arm925t_wb_merger #(
        parameter logic [31:0] CODE_CACHE_LINE = 16,
        parameter logic [31:0] DATA_CACHE_LINE = 16
) (

// Clock and reset
input logic             i_clk,
input logic             i_reset,

// Wishbone bus 1
input logic             i_c_wb_stb,
input logic             i_c_wb_cyc,
input logic             i_c_wb_wen,
input logic [3:0]       i_c_wb_sel,
input logic [31:0]      i_c_wb_dat,
input logic [31:0]      i_c_wb_adr,
input logic [2:0]       i_c_wb_cti,
input logic [1:0]       i_c_wb_bte, // ARM925T: I-cache critical-word-first
output logic            o_c_wb_ack,
output logic            o_c_wb_err,
output logic            o_c_wb_no_late_error,
output logic            o_dbg_data_owner, // registered grant, observation only

// Wishbone bus 2
input logic             i_d_wb_stb,
input logic             i_d_wb_cyc,
input logic             i_d_wb_wen,
input logic [3:0]       i_d_wb_sel,
input logic [31:0]      i_d_wb_dat_ff, // data port registers its words beside the grant
input logic [31:0]      i_d_wb_adr,
input logic [2:0]       i_d_wb_cti,
input logic [1:0]       i_d_wb_bte, // ARM925T: critical-word-first fill
output logic            o_d_wb_ack,
output logic            o_d_wb_err,

// Common bus
output logic            o_wb_cyc,
output logic            o_wb_stb,
output logic            o_wb_wen,
output logic [3:0]      o_wb_sel,
output logic [31:0]     o_wb_dat,
(* dont_retime *) output logic [31:0] o_wb_adr,
output logic [2:0]      o_wb_cti,
output logic [1:0]      o_wb_bte,
input logic             i_wb_ack,
input logic             i_wb_err,
input logic             i_wb_no_late_error

);

`include "arm925t_defines.svh"
`include "arm925t_localparams.svh"

// The caches keep a request until its response. A terminal response
// consumes the current owner's registered request. The opposite port
// can start immediately, even if the previous owner will request again.
typedef enum logic {CODE = 1'd0, DATA = 1'd1} owner_t;
(* preserve, dont_retime *) owner_t state_ff;
wire response = i_wb_ack || i_wb_err;
wire last_beat = response && o_wb_cti == CTI_EOB;
wire available = !o_wb_stb || last_beat;
wire want_d = i_d_wb_stb && (!o_wb_stb || state_ff == CODE);
wire want_c = i_c_wb_stb && (!o_wb_stb || state_ff == DATA);
wire take_d = want_d && (!want_c || state_ff == DATA);
wire request = want_d || want_c;
assign o_dbg_data_owner = state_ff == DATA;
assign o_c_wb_ack = state_ff == CODE && response;
assign o_c_wb_err = state_ff == CODE && i_wb_err;
assign o_c_wb_no_late_error = state_ff == CODE && i_wb_no_late_error;
assign o_d_wb_ack = state_ff == DATA && response;
assign o_d_wb_err = state_ff == DATA && i_wb_err;
assign o_wb_cyc = o_wb_stb;
assign o_wb_dat = state_ff == DATA ? i_d_wb_dat_ff : i_c_wb_dat;

// Both caches issue whole lines for every burst. Line fills wrap
// from the critical word, line writes start at word zero. Neither
// changes the address above the line. Singles keep every address bit.
localparam integer CW = $clog2(CODE_CACHE_LINE/4);
localparam integer DW = $clog2(DATA_CACHE_LINE/4);
localparam integer BW = CW > DW ? CW : DW;
localparam integer C_LAST = CODE_CACHE_LINE/4-1;
localparam integer D_LAST = DATA_CACHE_LINE/4-1;
logic [BW-1:0] remaining;
wire [31:0] next_c = {o_wb_adr[31:CW+2], o_wb_adr[CW+1:2]+1'b1, 2'b00};
wire [31:0] next_d = {o_wb_adr[31:DW+2], o_wb_adr[DW+1:2]+1'b1, 2'b00};

always_ff @(posedge i_clk) begin
        if (i_reset) begin
                state_ff <= CODE;
                o_wb_stb <= 0;
                o_wb_wen <= 0;
                o_wb_sel <= 0;
                o_wb_adr <= 0;
                o_wb_cti <= CTI_EOB;
                o_wb_bte <= 0;
                remaining <= 0;
        end else if (available) begin
                o_wb_stb <= request;
                if (request) begin
                        state_ff <= take_d ? DATA : CODE;
                        o_wb_wen <= take_d ? i_d_wb_wen : i_c_wb_wen;
                        o_wb_sel <= take_d ? i_d_wb_sel : i_c_wb_sel;
                        o_wb_adr <= take_d ? i_d_wb_adr : i_c_wb_adr;
                        o_wb_cti <= take_d ? i_d_wb_cti : i_c_wb_cti;
                        o_wb_bte <= take_d ? i_d_wb_bte : i_c_wb_bte;
                        remaining <= take_d ? D_LAST[BW-1:0] : C_LAST[BW-1:0];
                end else if (last_beat)
                        state_ff <= state_ff == DATA ? CODE : DATA;
        end else if (response) begin
                o_wb_adr <= state_ff == DATA ? next_d : next_c;
                o_wb_cti <= remaining == 1 ? CTI_EOB : CTI_BURST;
                remaining <= remaining - 1'b1;
        end
end

// synthesis translate_off
always @(posedge i_clk) if (!i_reset) begin
        assert (i_c_wb_cyc == i_c_wb_stb && i_d_wb_cyc == i_d_wb_stb)
                else $fatal(1,"CPU bus cycle without strobe");
        if (o_wb_stb && state_ff == CODE)
                assert (i_c_wb_stb && {o_wb_adr,o_wb_cti,o_wb_bte,o_wb_wen,o_wb_sel} ==
                        {i_c_wb_adr,i_c_wb_cti,i_c_wb_bte,i_c_wb_wen,i_c_wb_sel})
                        else $fatal(1,"Instruction bus beat diverged from its owner");
        if (o_wb_stb && state_ff == DATA)
                assert (i_d_wb_stb && {o_wb_adr,o_wb_cti,o_wb_bte,o_wb_wen,o_wb_sel} ==
                        {i_d_wb_adr,i_d_wb_cti,i_d_wb_bte,i_d_wb_wen,i_d_wb_sel})
                        else $fatal(1,"Data bus beat diverged from its owner");
end
// synthesis translate_on
endmodule : arm925t_wb_merger

// ----------------------------------------------------------------------------
// END OF FILE
// ----------------------------------------------------------------------------
