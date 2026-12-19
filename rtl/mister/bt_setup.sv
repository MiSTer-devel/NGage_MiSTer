// SPDX-License-Identifier: GPL-2.0-or-later
// Main opens the network and UART before pulsing Host or Join. Send one
// request, then require F1 F2 before switching the phone to the bridge.
module bt_setup #(
	parameter int CLK_HZ = 104_000_000
) (
	input  logic clk, reset,
	input  logic host, guest, stop,
	input  logic rxd, cts_n, dsr_n,
	output logic txd,
	output logic setup, linked, restart, failed, lost
);
	logic tx_valid, tx_ready, rx_valid, rx_error;
	logic [7:0] tx_byte, rx_byte;
	bt_uart #(.CLK_HZ(CLK_HZ)) uart (
		.clk(clk), .reset(!setup), .rxd(rxd), .cts_n(cts_n), .txd(txd),
		.tx_valid(tx_valid), .tx_byte(tx_byte), .tx_ready(tx_ready),
		.rx_byte(rx_byte), .rx_valid(rx_valid), .rx_error(rx_error)
	);

	typedef enum logic [2:0] {IDLE, SEND, WAIT_F1, WAIT_F2, ACTIVE} state_t;
	state_t state;
	assign setup = state != IDLE && state != ACTIVE;
	assign linked = state == ACTIVE;
	assign tx_valid = state == SEND;

	wire expected = (state == WAIT_F1 && rx_byte == 8'hF1) ||
	                (state == WAIT_F2 && rx_byte == 8'hF2);
	localparam int TIMEOUT = 4 * CLK_HZ;
	logic [$clog2(TIMEOUT)-1:0] timer;
	logic requested_q;
	logic [2:0] dsr_sync;
	always_ff @(posedge clk) begin
		requested_q <= host || guest;
		dsr_sync <= {dsr_sync[1:0], dsr_n};
		restart <= 0;
		failed <= 0;
		lost <= 0;
		if (reset || stop) begin
			state <= IDLE;
			restart <= !reset && linked;
		end else if (linked) begin
			// Losing the socket must not reset a running game.
			lost <= dsr_sync[1] && !dsr_sync[2];
		end else if (!setup) begin
			if ((host || guest) && !requested_q) begin
				state <= SEND;
				tx_byte <= guest ? 8'hF9 : 8'hF8;
				timer <= $bits(timer)'(TIMEOUT - 1);
			end
		end else begin
			timer <= timer - 1'd1;
			if (timer == 0 || rx_error || (rx_valid && !expected)) begin
				state <= IDLE;
				failed <= 1;
			end else if (tx_valid && tx_ready) state <= WAIT_F1;
			else if (rx_valid) begin
				if (state == WAIT_F1) state <= WAIT_F2;
				else begin
					state <= ACTIVE;
					restart <= 1;
				end
			end
		end
	end
endmodule
