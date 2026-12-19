// SPDX-License-Identifier: GPL-2.0-or-later
// HPS UART, 8N1. A byte transfers on the rising edge with valid and ready.
module bt_uart #(
	parameter int CLK_HZ = 104_000_000,
	parameter int BAUD = 230400
) (
	input  logic clk, reset,
	input  logic rxd, cts_n,
	output logic txd,
	input  logic tx_valid,
	input  logic [7:0] tx_byte,
	output logic tx_ready,
	output logic [7:0] rx_byte,
	output logic rx_valid, rx_error
);
	localparam int DIV = (CLK_HZ + BAUD / 2) / BAUD;
	localparam int W = $clog2(DIV);

	logic [1:0] cts_sync, rx_sync;
	always_ff @(posedge clk) begin
		cts_sync <= {cts_sync[0], cts_n};
		rx_sync  <= {rx_sync[0], rxd};
	end

	logic [W-1:0] tx_div;
	logic [3:0] tx_bits;
	logic [9:0] tx_shift;
	assign txd = tx_shift[0];

	always_ff @(posedge clk) begin
		if (tx_bits != 0) begin
			tx_div <= tx_div - 1'd1;
			if (tx_div == 0) begin
				tx_shift <= {1'b1, tx_shift[9:1]};
				tx_bits  <= tx_bits - 1'd1;
				tx_div   <= W'(DIV - 1);
			end
		end else if (tx_valid && tx_ready) begin
			tx_shift <= {1'b1, tx_byte, 1'b0};
			tx_bits  <= 10;
			tx_div   <= W'(DIV - 1);
		end
		if (reset) begin
			tx_bits <= 0;
			tx_shift <= '1;
		end
	end
	assign tx_ready = tx_bits == 0 && !cts_sync[1];

	// Sample at the middle of each bit. Leave room for the HPS FIFO
	// to drain after withdrawing permission to send.
	logic [W-1:0] rx_div;
	logic [3:0] rx_bit;
	logic [7:0] shift;
	wire stop_bit = rx_bit == 10 && rx_div == 0;
	always_ff @(posedge clk) begin
		if (rx_bit == 0) begin
			if (!rx_sync[1]) begin
				rx_div <= W'(DIV / 2 - 1);
				rx_bit <= 1;
			end
		end else if (rx_div == 0) begin
			rx_div <= W'(DIV - 1);
			rx_bit <= rx_bit + 1'd1;
			if (rx_bit == 10 || (rx_bit == 1 && rx_sync[1])) rx_bit <= 0;
			else shift <= {rx_sync[1], shift[7:1]};
		end else rx_div <= rx_div - 1'd1;
		if (reset) rx_bit <= 0;
	end

	assign rx_valid = stop_bit && rx_sync[1];
	assign rx_error = stop_bit && !rx_sync[1];
	assign rx_byte = shift;
endmodule
