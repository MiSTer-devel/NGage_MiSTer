// SPDX-License-Identifier: GPL-2.0-or-later
// Shorten the phone reset to one clock. Exercise setup and the first
// CBUS reset through the same UART pins at 16 clocks per bit.
module bt_setup_tb (
	input  logic clk, reset, host, guest, stop, osd_open,
	input  logic [10:0] ps2_key,
	input  logic [9:0] joy,
	input  logic rxd, cts_n, dsr_n, controller_reset,
	output logic txd, rts_n,
	output logic [15:0] status,
	output logic setup, linked, restart, failed, lost,
	input  logic [7:0] x, y,
	output logic visible,
	output logic [15:0] rgb
);
	localparam int CLK_HZ = 16 * 230400;
	logic bridge, tx_valid, tx_ready, rx_valid, rx_error;
	logic [7:0] tx_byte, rx_byte;
	always_ff @(posedge clk)
		if (reset || restart) bridge <= !reset && linked;

	bt_setup #(.CLK_HZ(CLK_HZ)) ui (.*);
	bt_module #(.CLK_HZ(CLK_HZ), .RESET_CLKS(50)) bt (
		.clk(clk), .reset(reset || restart), .bridge(bridge),
		.uart_rxd(rxd), .uart_cts_n(cts_n), .uart_txd(txd), .uart_rts_n(rts_n),
		.setup(setup), .setup_tx_valid(tx_valid), .setup_tx_byte(tx_byte),
		.uart_tx_ready(tx_ready), .uart_rx_byte(rx_byte),
		.uart_rx_valid(rx_valid), .uart_rx_error(rx_error),
		.rd(1'b0), .wr(controller_reset), .rn(5'h06), .wdata(16'd1),
		.rdata(status), .busy(), .irq()
	);
endmodule
