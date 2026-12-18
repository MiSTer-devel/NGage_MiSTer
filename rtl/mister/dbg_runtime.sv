// SPDX-License-Identifier: GPL-2.0-or-later
//
// Read-only host diagnostics (tools/ngage_runtime_diag.py). The only read
// from the loader is the previous session header at power-on. All other
// traffic is single-beat writes. No capture signal feeds back to the CPU.
module dbg_runtime #(
	parameter int CLOCK_HZ = 104_000_000
) (
	input  logic        clk, reset, cpu_reset,
	input  logic        sti_we,
	input  logic [3:0]  sti_be,
	input  logic [31:0] sti_data,
	input  logic [31:0] fetch_pc, wb_pc, cpsr,
	input  logic        retire,
	input  logic [2:0]  fault,
	input  logic        bus_req, bus_ack, bus_err, bus_we,
	input  logic [31:0] bus_addr, bus_wdata, bus_rdata,
	input  logic [3:0]  bus_sel,
	input  logic [31:0] irq_src, irq_mask, fiq_mask, keys,
	input  logic [23:0] status,

	output logic        ld_rd, ld_we,
	output logic [28:0] ld_addr,
	output logic [63:0] ld_din,
	input  logic        ld_busy, ld_valid,
	input  logic [63:0] ld_data,
	output logic [15:0] count,
	output logic [7:0]  dropped
);
	localparam logic [28:0] BASE = 29'h0663_E000; // 0x331f0000 / 8
	localparam logic [31:0] MAGIC = 32'h3354474E; // NGT3
	localparam int PERIOD = CLOCK_HZ / 4;

	// Each FIFO item keeps a whole committed STI write. The reader selects
	// the active lanes in ascending order, including for sparse byte masks.
	logic [31:0] cycles, losses;
	logic [15:0] generation;
	logic was_reset;
	logic [8:0] wp, rp;
	logic [83:0] head, item;
	wire full = wp[8] != rp[8] && wp[7:0] == rp[7:0];
	wire push = sti_we && |sti_be && !reset;
	sdp_ram #(.AW(8), .DW(84)) fifo (
		.clk(clk), .we(push && !full), .waddr(wp[7:0]),
		.wdata({generation, cycles, sti_be, sti_data}), .raddr(rp[7:0]), .rdata(head)
	);
	assign dropped = losses[7:0];

	always_ff @(posedge clk) begin
		if (reset) begin
			cycles <= 0;
			generation <= 0;
			was_reset <= 1;
			wp <= 0;
			losses <= 0;
			count <= 0;
		end else begin
			cycles <= cycles + 1'd1;
			was_reset <= cpu_reset;
			if (cpu_reset && !was_reset) generation <= generation + 1'd1;
			if (push && full && !(&losses)) losses <= losses + 1'd1;
			if (push && !full) begin
				wp <= wp + 1'd1;
				count <= count + 16'(sti_be[0]) + 16'(sti_be[1]) + 16'(sti_be[2]) + 16'(sti_be[3]);
			end
		end
	end

	// Keep the first exception and the kernel's fault record across warm
	// resets. Register the bus taps before address decoding or counting.
	logic beat, err, wr, pending, retired;
	logic [3:0] sel;
	logic [31:0] addr, data, pc, psr;
	logic [2:0] exc;
	always_ff @(posedge clk) begin
		beat <= !cpu_reset && bus_req && (bus_ack || bus_err);
		err <= bus_err;
		wr <= bus_we;
		sel <= bus_sel;
		addr <= bus_addr;
		data <= bus_we ? bus_wdata : bus_rdata;
		pending <= !cpu_reset && bus_req && !bus_ack && !bus_err;
		retired <= !cpu_reset && retire;
		pc <= wb_pc;
		psr <= cpsr;
		exc <= cpu_reset ? 3'd0 : fault;
	end

	logic [31:0] instructions, beats, errors, wait_now, wait_max;
	logic [31:0] first_pc, first_psr, first_addr, first_cycle;
	logic [2:0] first_exc, panic_mask;
	logic [31:0] panic0, panic1, panic2;
	always_ff @(posedge clk) begin
		if (reset) begin
			instructions <= 0;
			beats <= 0;
			errors <= 0;
			wait_now <= 0;
			wait_max <= 0;
			first_exc <= 0;
			first_pc <= 0;
			first_psr <= 0;
			first_addr <= 0;
			first_cycle <= 0;
			panic_mask <= 0;
			panic0 <= 0;
			panic1 <= 0;
			panic2 <= 0;
		end else begin
			if (retired) instructions <= instructions + 1'd1;
			if (beat) beats <= beats + 1'd1;
			if (beat && err) errors <= errors + 1'd1;
			wait_now <= pending ? wait_now + 1'd1 : 0;
			if (wait_now > wait_max) wait_max <= wait_now;
			if (|exc && first_exc == 0) begin
				first_exc <= exc;
				first_pc <= pc;
				first_psr <= psr;
				first_addr <= addr;
				first_cycle <= cycles - 1'd1;
			end
			if (beat && wr && !err && &sel) begin
				case (addr)
					32'h0C0047F0: begin panic0 <= data; panic_mask <= 3'b001; end
					32'h0C0047F4: begin panic1 <= data; panic_mask[1] <= 1; end
					32'h0C0047F8: begin panic2 <= data; panic_mask[2] <= 1; end
					default: ;
				endcase
			end
		end
	end

	typedef enum logic [3:0] {
		READ_HEADER, WAIT_HEADER, CLEAR_HEAD, PUBLISH, IDLE, POP,
		INVALIDATE, PREPARE, WRITE_WORD, SEAL, UPDATE_HEAD
	} state_t;
	state_t state = READ_HEADER;
	logic [31:0] session, text_seq, snap_seq;
	logic [31:0] timer;
	logic snapshot;
	logic [5:0] idx;
	logic [28:0] slot;
	logic [63:0] fields [0:15];
	wire capture = state == IDLE && timer == 0;

	// Freeze insertion only while copying the two short histories. The
	// counters and fault latches above and the STI FIFO continue to run.
	logic [3:0] pc_wp, bus_wp;
	logic [4:0] pc_used, bus_used;
	logic [63:0] pc_q;
	logic [95:0] bus_q;
	wire record_pc = !snapshot && retired;
	wire record_bus = !snapshot && beat;
	sdp_ram #(.AW(4), .DW(64)) pcs (
		.clk(clk), .we(record_pc), .waddr(pc_wp), .wdata({psr, pc}),
		.raddr(idx[3:0]), .rdata(pc_q)
	);
	sdp_ram #(.AW(4), .DW(96)) bus (
		.clk(clk), .we(record_bus), .waddr(bus_wp),
		.wdata({26'd0, err, wr, sel, data, addr}), .raddr(idx[4:1]), .rdata(bus_q)
	);
	always_ff @(posedge clk) begin
		if (reset) begin
			pc_wp <= 0;
			bus_wp <= 0;
			pc_used <= 0;
			bus_used <= 0;
		end else begin
			if (record_pc) begin
				pc_wp <= pc_wp + 1'd1;
				if (pc_used < 16) pc_used <= pc_used + 1'd1;
			end
			if (record_bus) begin
				bus_wp <= bus_wp + 1'd1;
				if (bus_used < 16) bus_used <= bus_used + 1'd1;
			end
		end
	end

	// Snapshot words 16..31 hold PCs, 32..63 bus beats. Capture one
	// clock after freezing the pointers, so the final writes are included.
	always_ff @(posedge clk) begin
		if (snapshot && state == INVALIDATE && !ld_we) begin
			fields[0]  <= {session, snap_seq};
			fields[1]  <= {CLOCK_HZ, cycles};
			fields[2]  <= {fetch_pc, 16'd0, generation};
			fields[3]  <= {psr, pc};
			fields[4]  <= {beats, instructions};
			fields[5]  <= {wait_max, wait_now};
			fields[6]  <= {losses, errors};
			fields[7]  <= {irq_src, 8'd0, status};
			fields[8]  <= {fiq_mask, irq_mask};
			fields[9]  <= {first_pc, keys};
			fields[10] <= {first_cycle, first_psr};
			fields[11] <= {panic0, first_addr};
			fields[12] <= {panic2, panic1};
			fields[13] <= {32'd0, 3'd0, bus_used, 3'd0, pc_used, bus_wp, pc_wp, 2'd0, panic_mask, first_exc};
			fields[14] <= {data, addr};
			fields[15] <= {57'd0, pending, beat, wr, sel};
		end
	end

	// Each command has a gap before the next, releasing LD_TEXT to other
	// loader clients. Invalidate the seal before reuse and publish last.
	wire [31:0] seq = snapshot ? snap_seq : text_seq;
	wire [28:0] seal_addr = slot + (snapshot ? 29'd127 : 29'd3);
	always_ff @(posedge clk) begin
		if (reset) begin
			state <= READ_HEADER;
			timer <= PERIOD - 1;
			snapshot <= 0;
			rp <= 0;
			text_seq <= 1;
			snap_seq <= 1;
			ld_we <= 0;
			ld_rd <= 0;
		end else begin
			if (timer != 0) timer <= timer - 1'd1;
			if (ld_we || ld_rd) begin
				if (!ld_busy) begin
					ld_we <= 0;
					ld_rd <= 0;
					case (state)
						READ_HEADER: state <= WAIT_HEADER;
						CLEAR_HEAD: state <= PUBLISH;
						PUBLISH: state <= IDLE;
						INVALIDATE: state <= PREPARE;
						WRITE_WORD: begin
							idx <= idx + 1'd1;
							state <= idx == (snapshot ? 6'd63 : 6'd2) ? SEAL : PREPARE;
						end
						SEAL: if (snapshot) begin
							snapshot <= 0;
							snap_seq <= snap_seq + 1'd1;
							state <= IDLE;
						end else state <= UPDATE_HEAD;
						UPDATE_HEAD: begin
							text_seq <= text_seq + 1'd1;
							state <= IDLE;
						end
						default: ;
					endcase
				end
			end else begin
				case (state)
					READ_HEADER: begin ld_addr <= BASE; ld_rd <= 1; end
					WAIT_HEADER: if (ld_valid) begin
						session <= ld_data[31:0] == MAGIC ? ld_data[63:32] + 1'd1 : 32'd1;
						state <= CLEAR_HEAD;
					end
					CLEAR_HEAD: begin ld_addr <= BASE + 1'd1; ld_din <= 0; ld_we <= 1; end
					PUBLISH: begin ld_addr <= BASE; ld_din <= {session, MAGIC}; ld_we <= 1; end
					IDLE: if (capture) begin
						timer <= PERIOD - 1;
						snapshot <= 1;
						slot <= BASE + (snap_seq[0] ? 29'h1E80 : 29'h1E00);
						state <= INVALIDATE;
					end else if (rp != wp) state <= POP;
					POP: begin
						item <= head;
						rp <= rp + 1'd1;
						slot <= BASE + 29'h20 + {17'd0, text_seq[9:0], 2'd0};
						state <= INVALIDATE;
					end
					INVALIDATE: begin ld_addr <= seal_addr; ld_din <= 0; ld_we <= 1; idx <= 0; end
					PREPARE: state <= WRITE_WORD; // synchronous history RAM read
					WRITE_WORD: begin
						ld_addr <= slot + 29'(idx);
						ld_we <= 1;
						if (snapshot) begin
							if (idx < 16) ld_din <= fields[idx[3:0]];
							else if (idx < 32) ld_din <= pc_q;
							else ld_din <= idx[0] ? {32'd0, bus_q[95:64]} : bus_q[63:0];
						end else case (idx)
							0: ld_din <= {session, text_seq};
							1: ld_din <= {16'd0, item[83:36]};
							default: ld_din <= {28'd0, item[35:0]};
						endcase
					end
					SEAL: begin ld_addr <= seal_addr; ld_din <= {~seq, seq}; ld_we <= 1; end
					UPDATE_HEAD: begin ld_addr <= BASE + 1'd1; ld_din <= {losses, text_seq}; ld_we <= 1; end
					default: ;
				endcase
			end
		end
	end
endmodule
