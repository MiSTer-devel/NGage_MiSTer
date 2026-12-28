// SPDX-License-Identifier: GPL-2.0-or-later
//
// The debug recorders' way into DDR3 (NGAGE_DEBUG only): dbg_trace's dumps
// and dbg_runtime's rings, which tools on the HPS read through /dev/mem. The
// core itself keeps nothing in DDR3. Single 64-bit beats; a client holds its
// command until its busy is low in a clock, and one read is outstanding at
// most, dbg_runtime's.
module dbg_ddram (
	input  logic        clk,
	input  logic        reset,

	input  logic        tr_we,
	input  logic [28:0] tr_addr,
	input  logic [63:0] tr_din,
	input  logic [7:0]  tr_be,
	output logic        tr_busy,

	input  logic        kt_we,
	input  logic        kt_rd,
	input  logic [28:0] kt_addr,
	input  logic [63:0] kt_din,
	output logic        kt_busy,
	output logic        kt_valid,
	output logic [63:0] kt_data,

	input  logic        ddram_busy,
	output logic [7:0]  ddram_burstcnt,
	output logic [28:0] ddram_addr,
	input  logic [63:0] ddram_dout,
	input  logic        ddram_dout_ready,
	output logic        ddram_rd,
	output logic [63:0] ddram_din,
	output logic [7:0]  ddram_be,
	output logic        ddram_we
);
	// The owner changes only in a clock its command is not up, so a command
	// that DDR3 keeps waiting is not changed.
	logic own_kt = 1'b0;
	always_ff @(posedge clk) begin
		if (own_kt ? !(kt_we || kt_rd) : !tr_we) own_kt <= !tr_we && (kt_we || kt_rd);
		if (reset) own_kt <= 1'b0;
	end

	assign ddram_burstcnt = 8'd1;
	assign ddram_rd   = own_kt && kt_rd;
	assign ddram_we   = own_kt ? kt_we : tr_we;
	assign ddram_addr = own_kt ? kt_addr : tr_addr;
	assign ddram_din  = own_kt ? kt_din : tr_din;
	assign ddram_be   = own_kt ? 8'hFF : tr_be;
	assign tr_busy    = own_kt || ddram_busy;
	assign kt_busy    = !own_kt || ddram_busy;
	assign kt_valid   = ddram_dout_ready;
	assign kt_data    = ddram_dout;
endmodule
