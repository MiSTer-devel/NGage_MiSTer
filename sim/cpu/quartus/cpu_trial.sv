// SPDX-License-Identifier: GPL-3.0-or-later
//
// Standalone Quartus trial of the CPU (rtl/cpu): resources
// and timing at the core clock. Every CPU input comes from a pin through a
// register and every bus output goes through a register to a pin, so no
// logic can be optimised away and only the CPU's own paths (plus one
// register at each side) are timed. See run.sh.
module cpu_trial (
	input  logic        clk,
	input  logic        rst_in,
	input  logic        irq_in,
	input  logic        fiq_in,
	input  logic [31:0] rdata_in,
	input  logic        ack_in,
	input  logic        err_in,
	input  logic        no_late_error_in,
	output logic        req_o,
	output logic        we_o,
	output logic        burst_o,
	output logic [1:0]  bte_o,
	output logic [31:0] addr_o,
	output logic [31:0] wdata_o,
	output logic [3:0]  be_o
);
	logic      reset, irq, fiq, ack, err, no_late_error;
	logic [31:0] rdata;
	wire        bus_req, bus_we, bus_burst;
	wire [31:0] bus_addr, bus_wdata;
	wire [3:0]  bus_be;
	wire [1:0]  bus_bte;

	always_ff @(posedge clk) begin
		reset <= rst_in;
		irq   <= irq_in;
		fiq   <= fiq_in;
		rdata <= rdata_in;
		ack   <= ack_in;
		err   <= err_in;
		no_late_error <= no_late_error_in;
		req_o   <= bus_req;
		we_o    <= bus_we;
		burst_o <= bus_burst;
		bte_o   <= bus_bte;
		addr_o  <= bus_addr;
		wdata_o <= bus_wdata;
		be_o    <= bus_be;
	end

	arm925t cpu (
		.clk       (clk),
		.reset     (reset),
		.irq       (irq),
		.fiq       (fiq),
		.bus_req   (bus_req),
		.bus_we    (bus_we),
		.bus_addr  (bus_addr),
		.bus_be    (bus_be),
		.bus_wdata (bus_wdata),
		.bus_burst (bus_burst),
		.bus_bte   (bus_bte),
		.bus_rdata (rdata),
		.bus_ack   (ack),
		.bus_err   (err),
		.bus_no_late_error(no_late_error),
		// This trial has no debugger.
		.dbg_pc(),
		.dbg_wb_valid(),
		.dbg_wfi(),
		.dbg_wb_dvalid(),
		.dbg_wb_uop_last(),
		.dbg_wb_dabt(),
		.dbg_wb_pabt(),
		.dbg_wb_und(),
		.dbg_wb_swi(),
		.dbg_wb_irq(),
		.dbg_wb_fiq(),
		.dbg_wb_pc(),
		.dbg_wb_cpsr(),
		.dbg_wb_cpsr_nxt(),
		.dbg_stall(),
		.dbg_dcache(),
		.dbg_icache(),
		.dbg_d_done(),
		.dbg_d_we(),
		.dbg_d_va(),
		.dbg_d_sel(),
		.dbg_d_wdata(),
		.dbg_d_rdata()
	);
endmodule
