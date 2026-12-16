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

	wire tx_ready, rx_valid, rx_error;
	wire [7:0] rx_byte;
	bt_uart #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) uart (
		.clk(clk), .reset(reset), .rxd(rxd), .cts_n(cts_n), .txd(txd),
		.tx_valid(sending), .tx_byte(tx_byte), .tx_ready(tx_ready),
		.rx_byte(rx_byte), .rx_valid(rx_valid), .rx_error(rx_error)
	);

	always_ff @(posedge clk) begin
		ack <= 1'b0;
		if (restart && !syncing) restart_pending <= 1'b1;
		if (!sending && (restart_pending || commit)) begin
			restart_pending <= 1'b0;
			tx_len  <= restart_pending ? 10'd0 : wdata[9:0];
			sending <= 1'b1;
			pos     <= 0;
		end
		if (sending && tx_ready) begin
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
			ack <= 1'b0;
		end
	end

	wire [7:0] din;
	wire [9:0] room;
	wire valid, full;
	logic fault;
	wire take = valid && length == 0 && !fault;
	upp_fifo #(.AW(9), .DW(8)) fifo (
		.clk(clk), .flush(reset), .push(rx_valid), .din(rx_byte),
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
		if (rx_error || (rx_valid && full)) fault <= 1'b1;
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
