// SPDX-License-Identifier: GPL-2.0-or-later
// Temporary setup screen between the OSD action and the QD reset.
// Linux draws 16 rows of 8 scanlines. Only changed rows cross the UART.
// A row is a command byte (80..8f) then 8 x 32 bytes, MSB first.
module bt_setup #(
	parameter int CLK_HZ = 104_000_000
) (
	input  logic clk, reset,
	input  logic host, guest, stop, osd_open,
	input  logic [10:0] ps2_key,
	input  logic [9:0] joy,
	input  logic rxd, cts_n, dsr_n,
	output logic txd,
	output logic setup, linked, restart, failed, lost,
	input  logic [7:0] x, y,
	output logic visible,
	output logic [15:0] rgb
);
	logic tx_valid, tx_ready, rx_valid, rx_error;
	logic [7:0] tx_byte, rx_byte;
	bt_uart #(.CLK_HZ(CLK_HZ)) uart (
		.clk(clk), .reset(!setup), .rxd(rxd), .cts_n(cts_n), .txd(txd),
		.tx_valid(tx_valid), .tx_byte(tx_byte), .tx_ready(tx_ready),
		.rx_byte(rx_byte), .rx_valid(rx_valid), .rx_error(rx_error)
	);

	logic [11:0] addr;
	logic drawing;
	wire [7:0] line = y - 8'd40;
	// Each 32-byte scanline has 22 visible bytes. Put the column first so
	// Quartus can fit the 128 lines into three 1 KiB banks without a multiply.
	(* max_depth = 1024 *) logic [7:0] screen [0:22*128-1];
	logic [7:0] bits;
	always_ff @(posedge clk) begin
		if (setup && drawing && rx_valid && addr[4:0] < 5'd22)
			screen[{addr[4:0], addr[11:5]}] <= rx_byte;
		bits <= screen[{x[7:3], line[6:0]}];
	end

	// video_out presents the next coordinate a pixel period in advance.
	logic [2:0] col;
	logic inside_row, accent;
	always_ff @(posedge clk) begin
		col <= ~x[2:0];
		inside_row <= !line[7];
		accent <= line[6:3] == 0 || line[6:3] == 13;
		rgb <= inside_row && bits[col] ? (accent ? 16'h573F : 16'hFFFF) : 16'h08C4;
	end

	// Requests repeat until Linux draws the first screen. Silence before
	// that screen means the optional bridge is missing. The UI sends a
	// heartbeat while the user edits the address or waits for the network.
	localparam int PERIOD = CLK_HZ/4;
	localparam int CW = $clog2(PERIOD);
	logic [CW-1:0] divider;
	logic [5:0] idle;
	logic joining, key_q, requested_q, stop_q;
	logic [9:0] joy_q;
	logic [1:0] dsr_sync;
	logic carrier;
	wire [9:0] press = joy & ~joy_q;
	wire action = host || guest;
	wire timeout = idle == (visible ? 6'd60 : 6'd16);
	always_ff @(posedge clk) begin
		dsr_sync <= {dsr_sync[0], dsr_n};
		key_q <= ps2_key[10];
		joy_q <= joy;
		requested_q <= action;
		stop_q <= stop;
		restart <= 0;
		failed <= 0;
		lost <= 0;
		if (tx_ready) tx_valid <= 0;
		if (setup) begin
			divider <= divider - 1'd1;
			if (divider == 0) begin
				divider <= CW'(PERIOD-1);
				idle <= idle + 1'd1;
				if (!visible) begin
					tx_byte <= joining ? 8'hF9 : 8'hF8;
					tx_valid <= 1;
				end
			end
			// PS/2 make codes, with bit 7 for extended keys. D0..D9
			// represent the d-pad and the first six gamepad buttons.
			if (visible && !osd_open) begin
				for (int i = 0; i < 10; i++) if (press[i]) begin
					tx_valid <= 1;
					tx_byte <= 8'hD0 + 8'(i);
				end
				if (ps2_key[10] != key_q && ps2_key[9] && !ps2_key[7]) begin
					tx_valid <= 1;
					tx_byte <= {ps2_key[8], ps2_key[6:0]};
				end
			end
			if (rx_valid) begin
				idle <= 0;
				if (drawing) begin
					addr <= addr + 1'd1;
					if (&addr[7:0]) drawing <= 0;
				end else if (rx_byte[7:4] == 4'h8) begin
					drawing <= 1;
					addr <= {rx_byte[3:0], 8'd0};
				end else case (rx_byte)
					8'hF1: visible <= 1;
					8'hF2: if (visible) begin
						visible <= 0;
						setup <= 0;
						linked <= 1;
						restart <= 1;
					end
					8'hF3: begin
						visible <= 0;
						setup <= 0;
					end
					default: ; // F4 keeps the prompt alive
				endcase
			end
			if (rx_error || timeout) begin
				setup <= 0;
				visible <= 0;
				failed <= 1;
			end
		end else begin
			tx_valid <= 0;
			if (action && !requested_q && !linked) begin
				setup <= 1;
				joining <= guest;
				drawing <= 0;
				divider <= 0;
				idle <= 0;
			end
		end
		// A guest losing its socket must not reset a live game.
		carrier <= linked && !dsr_sync[1];
		if (linked && carrier && dsr_sync[1]) lost <= 1;
		if (stop && !stop_q) begin
			setup <= 0;
			visible <= 0;
			restart <= linked;
			linked <= 0;
		end
		if (reset) begin
			setup <= 0;
			linked <= 0;
			visible <= 0;
			restart <= 0;
			failed <= 0;
			lost <= 0;
		end
	end
endmodule
