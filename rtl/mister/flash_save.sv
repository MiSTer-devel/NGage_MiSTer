// SPDX-License-Identifier: GPL-2.0-or-later
//
// A writable flash window backed by one hps_io block device. A mount
// restores 4 KiB at a time while the guest is held in reset. A legacy C:
// file stores the window in the upper half of a full-chip image.
// Keep changes in SDRAM across guest resets. Opening the OSD or requesting
// a manual save drains the dirty pages through the same 4 KiB buffer.
module flash_save #(
	parameter logic [25:0] BASE_ADDR  = 26'h340_0000,     // in the SDRAM module (rtl/mem/flash_store.sv)
	parameter int          BLOCK_BITS = 13,               // 4 MiB window
	parameter bit          LEGACY_FULL_IMAGE = 1
) (
	input  logic        clk,
	input  logic        reset,

	// hps_io, this slot
	input  logic        img_mounted,
	input  logic        img_readonly,
	input  logic [63:0] img_size,
	output logic [31:0] sd_lba,
	output logic [5:0]  sd_blk_cnt,
	output logic        sd_rd = 1'b0,
	output logic        sd_wr = 1'b0,
	input  logic        sd_ack,
	input  logic [12:0] sd_buff_addr,
	input  logic [15:0] sd_buff_dout,
	output logic [15:0] sd_buff_din,
	input  logic        sd_buff_wr,

	// the window, a word at a time, and the guest's changes to it (flash_store)
	output logic        mem_req = 1'b0,
	output logic        mem_we,
	output logic [25:2] mem_addr,
	output logic [31:0] mem_wdata,
	input  logic        mem_ack,
	input  logic [31:0] mem_rdata,
	input  logic        mark,
	input  logic [BLOCK_BITS-1:0] mark_blk,

	input  logic        detach,
	input  logic        save_now,      // one clock on menu opening or manual save
	output logic        loading = 1'b0,
`ifdef NGAGE_DEBUG
	output logic        saving_on,
	output logic        unsaved,
`endif
	output logic        present,       // an image is mounted and in SDRAM
	output logic        active,
	output logic [1:0]  note = 2'd0    // pulse: 1 mounted, 2 wrong size, 3 read-only
);

	// Dirty marks name 512-byte blocks. Each HPS request transfers a
	// complete page of eight blocks, including unchanged bytes.
	localparam int PAGE_BITS = BLOCK_BITS - 3;
	localparam logic [63:0] IMAGE_BYTES = 64'd512 << BLOCK_BITS;
	typedef enum logic [3:0] {
		S_OFF, S_LREQ, S_LXFER, S_LCOPY, S_IDLE, S_NEXT, S_QPOP, S_SCAN,
		S_CHECK, S_RD, S_RDATA, S_WREQ, S_WXFER
	} state_t;
	state_t st = S_OFF;
	logic ro = 1'b0, attached = 1'b0, pending = 1'b0;
	logic full_image = 1'b0;          // the legacy payload starts one window later
	logic [PAGE_BITS-1:0] page;
	logic [9:0] word;                 // copy word in the 4 KiB buffer
	logic [1:0] cph;                  // copy phase
	wire [31:0] page_lba = 32'({full_image, page, 3'b000});
`ifndef NGAGE_DEBUG
	logic saving_on;
`endif
	wire dirty_mark = mark && saving_on;
	wire [PAGE_BITS-1:0] mark_page = PAGE_BITS'(mark_blk >> 3);

	// Queue pages in first-change order. If it fills, the bitmap still
	// holds every dirty page. Scan it after draining the queue.
	logic [PAGE_BITS-1:0] q_wp = '0, q_rp = '0;
	logic q_ovf = 1'b0, scanning = 1'b0;
	logic last_v = 1'b0;
	logic [PAGE_BITS-1:0] last_page, q_head;
	wire q_full = (q_wp + PAGE_BITS'(1)) == q_rp;
	wire q_empty = q_wp == q_rp;
	wire q_push = dirty_mark && !(last_v && last_page == mark_page) && !q_full;

	sdp_ram #(.AW(PAGE_BITS), .DW(PAGE_BITS)) queue (
		.clk(clk), .we(q_push), .waddr(q_wp), .wdata(mark_page), .raddr(q_rp), .rdata(q_head)
	);

	// Clear each bit on load and only at the FIRST word read of a save.
	// A guest write during the rest of the page must dirty it again.
	// flash_store never asserts mark and mem_ack together, and gives them
	// in the order the accesses were made.
	wire start_page = st == S_RDATA && mem_ack && word == 10'd0;
	logic bm_q;
	sdp_ram #(.AW(PAGE_BITS), .DW(1)) bitmap (
		.clk(clk), .we(dirty_mark || start_page || st == S_LREQ),
		.waddr(dirty_mark ? mark_page : page), .wdata(dirty_mark), .raddr(page), .rdata(bm_q)
	);

	// ------------------------------------------------------------------
	// The buffer: 4 KB as 1024 words of two 16-bit lanes. Written by the
	// HPS (load) or by the page's reads; read for the copy to SDRAM or by
	// the HPS.
	// ------------------------------------------------------------------
	logic [1:0]  bf_we;
	logic [9:0]  bf_wa, bf_ra;
	logic [31:0] bf_wd, bf_q;
	logic        lane_q;

	always_comb begin
		bf_we = 2'b00;
		bf_wa = sd_buff_addr[10:1];
		bf_wd = {2{sd_buff_dout}};
		// (a request here is 4 KB at most: words past it are dropped)
		if (st == S_LXFER && sd_ack && sd_buff_wr && sd_buff_addr[12:11] == 2'b00) begin
			bf_we = 2'b01 << sd_buff_addr[0];
		end else if (st == S_RDATA && mem_ack) begin
			bf_we = 2'b11;
			bf_wa = word;
			bf_wd = mem_rdata;
		end
		bf_ra = (st == S_LCOPY) ? word : sd_buff_addr[10:1];
	end

	genvar l;
	generate
		for (l = 0; l < 2; l++) begin : g_lane
			sdp_ram #(.AW(10), .DW(16)) buffer (
				.clk(clk), .we(bf_we[l]), .waddr(bf_wa), .wdata(bf_wd[16 * l +: 16]),
				.raddr(bf_ra), .rdata(bf_q[16 * l +: 16])
			);
		end
	endgenerate

	always_ff @(posedge clk) lane_q <= sd_buff_addr[0];
	assign sd_buff_din = bf_q[16 * lane_q +: 16];

	// ------------------------------------------------------------------
	// Control
	// ------------------------------------------------------------------
	assign saving_on = attached && !ro && !loading;
`ifdef NGAGE_DEBUG
	assign unsaved   = saving_on && pending;
`endif
	assign present   = attached && !loading;
	assign active    = loading || (pending && st != S_IDLE);
	assign sd_blk_cnt = 6'd7;
	assign mem_addr  = BASE_ADDR[25:2] | 24'({page, word});
	assign mem_wdata = bf_q;

	always_ff @(posedge clk) begin
		note <= 2'd0;

		if (dirty_mark) begin
			pending <= 1'b1;
			if (q_push) begin
				q_wp      <= q_wp + PAGE_BITS'(1);
				last_v    <= 1'b1;
				last_page <= mark_page;
			end else if (q_full) begin
				q_ovf <= 1'b1;
			end
		end
		if (start_page) last_v <= 1'b0;
		if (mem_ack) mem_req <= 1'b0;
		if (detach) attached <= 1'b0;

		case (st)
			// the image, 4 KB at a time
			S_LREQ: begin
				sd_rd  <= 1'b1;
				sd_lba <= page_lba;
				if (sd_ack) begin
					sd_rd <= 1'b0;
					st    <= S_LXFER;
				end
			end
			S_LXFER: begin
				if (!sd_ack) begin
					word <= 10'd0;
					cph  <= 2'd0;
					st   <= S_LCOPY;
				end
			end
			S_LCOPY: begin
				case (cph)
					2'd0: cph <= 2'd1;                    // the buffer reads the word
					2'd1: begin
						mem_req <= 1'b1;
						mem_we  <= 1'b1;
						cph     <= 2'd2;
					end
					default: begin
						if (mem_ack) begin
							cph  <= 2'd0;
							word <= word + 10'd1;
							if (&word) begin
								page <= page + PAGE_BITS'(1);
								if (&page) begin
									loading <= 1'b0;
									pending <= 1'b0;
									st      <= S_IDLE;
								end else begin
									st <= S_LREQ;
								end
							end
						end
					end
				endcase
			end

			S_IDLE: begin
				if (saving_on && save_now) begin
					scanning <= 1'b0;
					st <= S_NEXT;
				end
			end

			// Finish a bitmap pass before returning to queued changes. A mark
			// on the final clock is not visible in q_empty until the next one.
			S_NEXT: begin
				if (scanning && !(&page)) begin
					page <= page + PAGE_BITS'(1);
					st   <= S_SCAN;
				end else if (!q_empty) begin
					scanning <= 1'b0;
					st <= S_QPOP;
				end else if (q_ovf) begin
					q_ovf    <= 1'b0;
					scanning <= 1'b1;
					page     <= '0;
					st       <= S_SCAN;
				end else if (!dirty_mark) begin
					pending <= 1'b0;
					st      <= S_IDLE;
				end
			end
			S_QPOP: begin
				page <= q_head;
				q_rp <= q_rp + PAGE_BITS'(1);
				st   <= S_SCAN;
			end
			S_SCAN: st <= S_CHECK;   // registered bitmap read
			S_CHECK: begin
				if (bm_q) begin
					word <= 10'd0;
					st   <= S_RD;
				end else st <= S_NEXT;
			end

			// Gather the page before issuing one HPS write.
			S_RD: begin
				mem_req <= 1'b1;
				mem_we  <= 1'b0;
				st      <= S_RDATA;
			end
			S_RDATA: if (mem_ack) begin
				word <= word + 10'd1;
				st   <= (&word) ? S_WREQ : S_RD;
			end
			S_WREQ: begin
				sd_wr  <= 1'b1;
				sd_lba <= page_lba;
				if (sd_ack) begin
					sd_wr <= 1'b0;
					st    <= S_WXFER;
				end
			end
			S_WXFER: if (!sd_ack) st <= S_NEXT;

			default: ;
		endcase

		// A new mount drops pending work for the old backing file.
		if (img_mounted) begin
			mem_req <= 1'b0;
			sd_rd   <= 1'b0;
			sd_wr   <= 1'b0;
			pending <= 1'b0;
			q_wp    <= '0;
			q_rp    <= '0;
			q_ovf   <= 1'b0;
			last_v  <= 1'b0;
			scanning <= 1'b0;
			if (img_size == IMAGE_BYTES || (LEGACY_FULL_IMAGE && img_size == (IMAGE_BYTES << 1))) begin
				full_image <= img_size == (IMAGE_BYTES << 1);
				ro       <= img_readonly;
				attached <= 1'b1;
				loading  <= 1'b1;
				page     <= '0;
				note     <= img_readonly ? 2'd3 : 2'd1;
				st       <= S_LREQ;
			end else begin
				attached <= 1'b0;
				loading  <= 1'b0;
				if (img_size != 64'd0) note <= 2'd2;
				st       <= S_OFF;
			end
		end

		if (reset) begin
			st       <= S_OFF;
			full_image <= 1'b0;
			page     <= '0;
			ro       <= 1'b0;
			attached <= 1'b0;
			pending  <= 1'b0;
			loading  <= 1'b0;
			sd_rd    <= 1'b0;
			sd_wr    <= 1'b0;
			mem_req  <= 1'b0;
			sd_lba   <= 32'd0;
			q_wp     <= '0;
			q_rp     <= '0;
			q_ovf    <= 1'b0;
			last_v   <= 1'b0;
			scanning <= 1'b0;
		end
	end

endmodule
