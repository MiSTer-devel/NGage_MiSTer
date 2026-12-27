// SPDX-License-Identifier: GPL-3.0-or-later
// Ordered FIFO for permission-checked physical write misses. The requester
// acknowledges a CPU store only on i_push. Errors complete buffered writes,
// matching TI925T's documented buffered-abort behavior. A source arbiter
// must keep later memory transactions behind o_busy (including the last
// pop/new-push bubble). CYC/payload describe the next registered bus beat.
module arm925t_store_queue #(
	parameter integer AW = 4
) (
	input logic i_clk, i_reset, i_push, i_take,
	input logic [31:0] i_address, i_data,
	input logic [3:0] i_ben,
	output logic o_full, o_busy, o_cyc_nxt,
	output logic [31:0] o_address_nxt, o_data_nxt,
	output logic [3:0] o_ben_nxt
);
	localparam integer DEPTH = 1 << AW;
	// Keep the sixteen posted words in a distributed RAM. Register
	// the payload every clock so the cache's late permission and
	// capacity decision only gates a single valid bit. The newest
	// entry and the one just written bypass the asynchronous read,
	// including a simultaneous pop and push on a one-word queue.
	logic pending, committed;
	logic [AW-1:0] pending_slot, committed_slot;
	logic [67:0] pending_word, committed_word;
	wire [67:0] stored_word;
	logic [AW-1:0] head, tail, read_index;
	logic [AW:0] count, count_nxt;
	assign read_index = head + {{(AW - 1) {1'b0}}, i_take};
	assign {o_address_nxt, o_data_nxt, o_ben_nxt} = pending && pending_slot == read_index ? pending_word :
		committed && committed_slot == read_index ? committed_word : stored_word;
	altdpram #(
		.width                             (68),
		.widthad                           (AW),
		.numwords                          (DEPTH),
		.intended_device_family            ("Cyclone V"),
		.ram_block_type                    ("MLAB"),
		.indata_reg                        ("INCLOCK"),
		.wraddress_reg                     ("INCLOCK"),
		.wrcontrol_reg                     ("INCLOCK"),
		.rdaddress_reg                     ("UNREGISTERED"),
		.rdcontrol_reg                     ("UNREGISTERED"),
		.outdata_reg                       ("UNREGISTERED"),
		.indata_aclr                       ("OFF"),
		.wraddress_aclr                    ("OFF"),
		.wrcontrol_aclr                    ("OFF"),
		.rdaddress_aclr                    ("OFF"),
		.rdcontrol_aclr                    ("OFF"),
		.outdata_aclr                      ("OFF"),
		.outdata_sclr                      ("OFF"),
		.read_during_write_mode_mixed_ports("DONT_CARE")
	) entries (
		.inclock       (i_clk),
		.inclocken     (1'b1),
		.outclock      (1'b0),
		.outclocken    (1'b1),
		.aclr          (1'b0),
		.sclr          (1'b0),
		.wren          (pending),
		.rden          (1'b1),
		.byteena       (1'b1),
		.wraddressstall(1'b0),
		.rdaddressstall(1'b0),
		.wraddress     (pending_slot),
		.data          (pending_word),
		.rdaddress     (read_index),
		.q             (stored_word)
	);
	always_ff @(posedge i_clk) begin
		pending <= !i_reset && i_push;
		pending_slot <= tail;
		pending_word <= {i_address, i_data, i_ben};
		committed <= !i_reset && pending;
		committed_slot <= pending_slot;
		committed_word <= pending_word;
	end
	// Do not forward the CPU's live tag/address/data cone to the bus mux.
	// A newly enqueued first entry launches on the following clock.
	assign o_cyc_nxt = count > {{AW{1'b0}}, i_take};
	assign o_busy = count != 0;
	always_comb begin
		count_nxt = count;
		case ({
			i_push, i_take
		})
			2'b10:   count_nxt = count + 1'b1;
			2'b01:   count_nxt = count - 1'b1;
			default: ;
		endcase
	end
	always_ff @(posedge i_clk) begin
		if (i_reset) begin
			head   <= '0;
			tail   <= '0;
			count  <= '0;
			o_full <= 1'b0;
		end else begin
			count  <= count_nxt;
			o_full <= count_nxt == {1'b1, {AW{1'b0}}};
			if (i_push) begin
				tail <= tail + 1'b1;
			end
			if (i_take) head <= head + 1'b1;
		end
	end
endmodule
