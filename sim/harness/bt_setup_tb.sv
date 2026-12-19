// SPDX-License-Identifier: GPL-2.0-or-later
module bt_setup_tb (
	input  logic clk, reset, host, guest, stop,
	input  logic rxd, cts_n, dsr_n, controller_reset,
	output logic txd, rts_n,
	output logic [15:0] status,
	output logic setup, linked, restart, failed, lost
);
	localparam int CLK_HZ = 16 * 230400;
	logic bridge;
	wire bt_tx, bt_rts_n, setup_tx;
	assign txd = setup ? setup_tx : bt_tx;
	assign rts_n = !setup && bt_rts_n;
	always_ff @(posedge clk)
		if (reset || restart) bridge <= !reset && linked;

	bt_setup #(.CLK_HZ(CLK_HZ)) handshake (.txd(setup_tx), .*);
	bt_module #(.CLK_HZ(CLK_HZ), .RESET_CLKS(50)) bt (
		.clk(clk), .reset(reset || restart), .bridge(bridge),
		.uart_rxd(rxd), .uart_cts_n(cts_n), .uart_txd(bt_tx), .uart_rts_n(bt_rts_n),
		.rd(1'b0), .wr(controller_reset), .rn(5'h06), .wdata(16'd1),
		.rdata(status), .busy(), .irq()
	);
endmodule
