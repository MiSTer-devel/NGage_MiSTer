// SPDX-License-Identifier: GPL-2.0-or-later
//
// QD CBUS packets over MiSTer's HPS UART, 230400 8N1, active-low RTS/CTS.
// The length on the wire is big endian. Zero resets the controller, and
// the bridge echoes it after the last packet from the previous session.
// Keep the UART running across a CBUS reset so neither end loses framing.
module bt_serial #(
	parameter int CLK_HZ = 104_000_000,
	parameter int BAUD = 230400
) (
	input  logic        clk,
	input  logic        reset,
	input  logic        rxd,
	input  logic        cts_n,
	output logic        txd,
	output logic        rts_n,

	input  logic        restart,
	output logic        syncing,
	input  logic        write_word,
	input  logic [8:0]  write_addr,
	input  logic [15:0] wdata,
	input  logic        commit,
	output logic        ack,

	input  logic        read_word,
	output logic [15:0] rdata,
	output logic [9:0]  length,
	output logic        arrived
);
	localparam int DIV = (CLK_HZ + BAUD / 2) / BAUD;
	localparam int W = $clog2(DIV);

	logic [1:0] cts_sync, rx_sync;
	always_ff @(posedge clk) begin
		cts_sync <= {cts_sync[0], cts_n};
		rx_sync  <= {rx_sync[0], rxd};
	end

	// The driver waits for the commit acknowledgement before reusing
	// the buffer. Defer it until the UART has taken the last byte.
	logic [9:0] tx_len, pos;
	logic       sending, restart_pending;
	logic [15:0] tx_word;
	sdp_ram #(.AW(9), .DW(16)) tx_ram (
		.clk(clk), .we(write_word), .waddr(write_addr), .wdata(wdata),
		.raddr(pos[9:1] - 9'd1), .rdata(tx_word)
	);
	wire [7:0] tx_byte = pos == 0 ? {6'd0, tx_len[9:8]} :
	                     pos == 1 ? tx_len[7:0] :
	                     pos[0] ? tx_word[7:0] : tx_word[15:8];

	logic [W-1:0] tx_div;
	logic [3:0] tx_bits;
	logic [9:0] tx_shift;
	assign txd = tx_shift[0];

	always_ff @(posedge clk) begin
		ack <= 1'b0;
		if (restart && !syncing) restart_pending <= 1'b1;
		if (!sending && (restart_pending || commit)) begin
			restart_pending <= 1'b0;
			tx_len  <= restart_pending ? 10'd0 : wdata[9:0];
			sending <= 1'b1;
			pos     <= 0;
		end
		if (tx_bits != 0) begin
			tx_div <= tx_div - 1'd1;
			if (tx_div == 0) begin
				tx_shift <= {1'b1, tx_shift[9:1]};
				tx_bits  <= tx_bits - 1'd1;
				tx_div   <= W'(DIV - 1);
			end
		end else if (sending && !cts_sync[1]) begin
			tx_shift <= {1'b1, tx_byte, 1'b0};
			tx_bits  <= 10;
			tx_div   <= W'(DIV - 1);
			pos      <= pos + 1'd1;
			if (pos == tx_len + 10'd1) begin
				sending <= 1'b0;
				ack <= tx_len != 0 && !syncing;
			end
		end
		if (reset) begin
			sending <= 1'b0;
			restart_pending <= 1'b0;
			pos <= 0;
			tx_bits <= 0;
			tx_shift <= '1;
			ack <= 1'b0;
		end
	end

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

	wire [7:0] din;
	wire [9:0] room;
	wire valid, full;
	logic fault;
	wire take = valid && length == 0 && !fault;
	upp_fifo #(.AW(9), .DW(8)) fifo (
		.clk(clk), .flush(reset), .push(stop_bit && rx_sync[1]), .din(shift),
		.pop(take), .dout(din), .valid(valid), .room(room), .full(full), .empty()
	);
	assign rts_n = reset || fault || room < 10'd256;

	// Assemble one whole packet before signalling the phone. The next
	// packet waits in the FIFO until the last CBUS word has been read.
	logic [9:0] count, left;
	logic [7:0] high_byte;
	logic [8:0] index;
	wire payload = count >= 2;
	wire last = payload && left == 1;
	wire [15:0] header = {high_byte, din};
	wire advance = read_word && length != 0;
	wire [8:0] next_word = index + 1'd1;
	wire consumed = advance && {next_word, 1'b0} >= length;
	wire [8:0] addr = advance && !consumed ? next_word : index;
	wire [15:0] rx_word;
	sdp_ram #(.AW(9), .DW(16)) rx_ram (
		.clk(clk), .we(take && payload && (count[0] || last)),
		.waddr(count[9:1] - 9'd1), .wdata(count[0] ? header : {din, 8'd0}),
		.raddr(addr), .rdata(rx_word)
	);
	assign rdata = length == 0 ? 16'd0 : rx_word;

	always_ff @(posedge clk) begin
		arrived <= 1'b0;
		if (advance) index <= next_word;
		if (consumed || restart) begin
			index  <= 0;
			length <= 0;
		end
		if (restart) syncing <= 1'b1;
		// A byte lost to overrun or bad framing would shift all subsequent
		// lengths. Stop accepting packets until a clean transport reset.
		if (stop_bit && (!rx_sync[1] || full)) fault <= 1'b1;
		if (take) begin
			count <= count + 1'd1;
			high_byte <= din;
			if (count == 1) begin
				if (header == 0) begin
					syncing <= 1'b0;
					count <= 0;
				end else if (header < 4 || header > 520) fault <= 1'b1;
				else left <= header[9:0];
			end else if (payload) begin
				left <= left - 1'd1;
				if (last) begin
					count <= 0;
					if (!syncing && !restart) begin
						length  <= count - 10'd1;
						arrived <= 1'b1;
					end
				end
			end
		end
		if (reset) begin
			fault <= 1'b0;
			syncing <= 1'b0;
			count <= 0;
			index <= 0;
			length <= 0;
			arrived <= 1'b0;
		end
	end
endmodule
