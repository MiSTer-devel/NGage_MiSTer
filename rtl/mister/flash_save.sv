// SPDX-License-Identifier: GPL-2.0-or-later
//
// A writable flash window backed by one hps_io block device. A mount
// restores 4 KiB at a time while the guest is held in reset. A legacy C:
// file stores the window in the upper half of a full-chip image.
// Keep changes in DDR3 across guest resets. Opening the OSD or requesting
// a manual save drains the dirty pages through the same 4 KiB buffer.
module flash_save #(
	parameter logic [28:0] BASE_ADDR  = 29'h0648_0000,      // 0x32400000 / 8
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

	// into DDR3: ngage_mem's loader port
	output logic        ld_we = 1'b0,
	output logic [28:0] ld_addr,
	output logic [63:0] ld_din,
	output logic [7:0]  ld_be,
	input  logic        ld_busy,

	// ngage_mem's save port (ddram_flash)
	input  logic        mark,
	input  logic [BLOCK_BITS-1:0] mark_blk,
	output logic        bk_req = 1'b0,
	output logic [BLOCK_BITS-1:0] bk_blk,
	input  logic        bk_taken,
	input  logic        bk_valid,
	input  logic [63:0] bk_data,

	input  logic        detach,
	input  logic        save_now,      // one clock on menu opening or manual save
	output logic        loading = 1'b0,
`ifdef NGAGE_DEBUG
	output logic        saving_on,
	output logic        unsaved,
`endif
	output logic        present,       // an image is mounted and in DDR3
	output logic        active,
	output logic [1:0]  note = 2'd0    // pulse: 1 mounted, 2 wrong size, 3 read-only
);

	// DDR3 reads and dirty marks use 512-byte blocks. Each HPS request
	// transfers a complete page of eight blocks, including unchanged bytes.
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
	logic [8:0] beat;                 // copy beat in the 4 KiB buffer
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

	// Clear each bit on load and only at the FIRST DDR3 read of a save.
	// A guest write during any of the eight bursts must dirty the page
	// again. ddram_flash never asserts mark and bk_taken together.
	wire start_page = bk_taken && beat == 9'd0;
	logic bm_q;
	sdp_ram #(.AW(PAGE_BITS), .DW(1)) bitmap (
		.clk(clk), .we(dirty_mark || start_page || st == S_LREQ),
		.waddr(dirty_mark ? mark_page : page), .wdata(dirty_mark), .raddr(page), .rdata(bm_q)
	);

	// ------------------------------------------------------------------
	// The buffer: 4 KB as 512 beats of four 16-bit lanes. Written by the
	// HPS (load) or by block reads; read for the DDR3 copy or by the HPS.
	// ------------------------------------------------------------------
	logic [3:0]  bf_we;
	logic [8:0]  bf_wa, bf_ra;
	logic [63:0] bf_wd, bf_q;
	logic [1:0]  lane_q;

	always_comb begin
		bf_we = 4'b0000;
		bf_wa = sd_buff_addr[10:2];
		bf_wd = {4{sd_buff_dout}};
		// (a request here is 4 KB at most: words past it are dropped)
		if (st == S_LXFER && sd_ack && sd_buff_wr && sd_buff_addr[12:11] == 2'b00) begin
			bf_we = 4'b0001 << sd_buff_addr[1:0];
		end else if (st == S_RDATA && bk_valid) begin
			bf_we = 4'b1111;
			bf_wa = beat;
			bf_wd = bk_data;
		end
		bf_ra = (st == S_LCOPY) ? beat : sd_buff_addr[10:2];
	end

	genvar l;
	generate
		for (l = 0; l < 4; l++) begin : g_lane
			sdp_ram #(.AW(9), .DW(16)) buffer (
				.clk(clk), .we(bf_we[l]), .waddr(bf_wa), .wdata(bf_wd[16 * l +: 16]),
				.raddr(bf_ra), .rdata(bf_q[16 * l +: 16])
			);
		end
	endgenerate

	always_ff @(posedge clk) lane_q <= sd_buff_addr[1:0];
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
	assign bk_blk    = {page, beat[8:6]};
	assign sd_blk_cnt = 6'd7;
	assign ld_be     = 8'hFF;
	assign ld_din    = bf_q;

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
		if (bk_taken) bk_req <= 1'b0;
		if (ld_we && !ld_busy) ld_we <= 1'b0;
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
					beat <= 9'd0;
					cph  <= 2'd0;
					st   <= S_LCOPY;
				end
			end
			S_LCOPY: begin
				case (cph)
					2'd0: cph <= 2'd1;                    // the buffer reads the beat
					2'd1: begin
						ld_we   <= 1'b1;
						ld_addr <= BASE_ADDR + 29'({page, beat});
						cph     <= 2'd2;
					end
					default: begin
						if (!ld_we || !ld_busy) begin
							cph  <= 2'd0;
							beat <= beat + 9'd1;
							if (&beat) begin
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
					beat   <= 9'd0;
					bk_req <= 1'b1;
					st     <= S_RD;
				end else st <= S_NEXT;
			end

			// Gather eight 64-beat DDR3 bursts before issuing one HPS write.
			S_RD: if (bk_taken) st <= S_RDATA;
			S_RDATA: if (bk_valid) begin
				beat <= beat + 9'd1;
				if (&beat) st <= S_WREQ;
				else if (&beat[5:0]) begin
					bk_req <= 1'b1;
					st     <= S_RD;
				end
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
			ld_we   <= 1'b0;
			sd_rd   <= 1'b0;
			sd_wr   <= 1'b0;
			bk_req  <= 1'b0;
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
			bk_req   <= 1'b0;
			ld_we    <= 1'b0;
			sd_lba   <= 32'd0;
			q_wp     <= '0;
			q_rp     <= '0;
			q_ovf    <= 1'b0;
			last_v   <= 1'b0;
			scanning <= 1'b0;
		end
	end

endmodule
