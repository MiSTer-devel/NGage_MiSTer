// SPDX-License-Identifier: GPL-2.0-or-later
//
// Samsung K8S2815ETA (128 Mbit, CS0) / K8S6415ETA (64 Mbit, CS1) NOR flash as
// the N-Gage QD's firmware sees it: a 16-bit word device with the AMD command
// set. The array lives in an external memory reached through a request port
// (served by an SDRAM or DDR3 controller); this module adds the command
// decoder, the embedded program and erase operations and their status reads.
//
// Commands (word addresses; only A10-A0 and DQ7-DQ0 are decoded in the
// unlock cycles, as on AMD parts):
//   F0                       reset to reading the array (any time but during
//                            an operation; also clears a failed program)
//   555/AA 2AA/55 555/90     autoselect: +00 manufacturer, +01 device,
//                            +02 sector protection (none), +0E/+0F extra IDs
//   55/98 (or 555/98)        CFI query
//   555/AA 2AA/55 555/A0 PA/PD           word program
//   555/AA 2AA/55 555/80 555/AA 2AA/55 555/10   chip erase
//   555/AA 2AA/55 555/80 555/AA 2AA/55 SA/30    sector erase; more SA/30
//                            within the erase window add sectors
//   B0 / 30                  erase suspend / resume (any address)
//   555/AA 2AA/55 555/20     unlock bypass: then xxx/A0 PA/PD programs,
//                            xxx/80 xxx/10 or SA/30 erases, xxx/90 xxx/00 leaves
//   555/AA 2AA/55 555/C0     burst configuration [taken and ignored: the
//                            burst interface is not modelled]
//   xxx/60 xxx/60 BA/60      Samsung block lock (A6 = 0) or unlock (A6 = 1)
//                            of the sector at BA; autoselect +02 there reads
//                            1 while it is locked. A locked sector is not
//                            programmed or erased (the command is dropped).
//                            The firmware's LFFS driver medint.pdd
//                            (0x50380020) writes 60 at the block twice, then
//                            60 at block + 0x84 (A6 = 1) and F0, and faults
//                            unless +02 then reads 0 in every block; so the
//                            third cycle carries A6 [the cycle count is
//                            inferred from the driver].
// Programming can only clear bits (new = old & data).
//
// Status (reads in a bank that is busy; DQ15-DQ8 read 0):
//   program:        DQ7 = not data bit 7, DQ6 toggles each read, DQ5 = 1 if
//                   the program asked for a 0 to become 1 (PROGRAM_FAIL_DQ5;
//                   then only F0 returns to the array), DQ2 = 1
//   erase:          DQ7 = 0, DQ6 toggles, DQ3 = 0 in the erase window and 1
//                   after it, DQ2 toggles on reads in a selected sector
//   erase suspended: reads in a selected sector give DQ7 = 1, DQ6 steady,
//                   DQ2 toggling; everything else reads the array, and words
//                   outside the selected sectors may be programmed.
// Other banks read the array during an operation (read-while-write).
//
// Timing: an operation lasts at least its busy time and at least as long as
// its memory accesses take: PROGRAM_CLKS a word, SECTOR_ERASE_CLKS a sector
// (chip erase = every sector in turn), ERASE_WINDOW_CLKS for more sectors.
// c_blank certifies that CS1's upper half (C:) is still erased: sector
// erases there skip memory, and programs wait only for memory, holding the
// bus write until it lands. Both retain one busy status read before returning
// array data: medint.pdd waits to see DQ7=0 and DQ3=1 before checking erase
// completion. A timer could expire before that first poll and hang the driver.
// Tie c_blank low on CS0. The array owner clears it on the first C: data.
// Scalar bus requests and replies advance only on flash_ce. An idle array
// read starts on the first enabled edge. Other requests decode on the next.
// Hold req and payload until the enabled edge with ack high. The memory
// port, busy timers and wide line handshake run on every clk edge.
// When the chip is idle in read-array mode (bus_array high), a 16-byte line
// read (bus_lreq / bus_laddr) goes straight to the array's line port
// (mem_lreq / mem_laddr) and returns two 64-bit beats on bus_lrvalid /
// bus_lrbeat / bus_lrdata.
// rst_n is the RP# pin: it stops any operation (a sector being erased is left
// part-erased) and returns to reading the array.
//
// Facts the research leaves open, behind parameters and marked [assumed]:
//   * the sector map: TOP_BOOT, eight 4K-word parameter sectors at the top
//     ("T" in the part number) and 32K-word main sectors elsewhere;
//   * BANKS_LOG2 = 4: sixteen equal banks for read-while-write;
//   * the busy times (typical figures for 1.8 V NOR of the time), and the
//     CFI timing, voltage and burst fields derived from them;
//   * DEVICE_ID2/3, the extra autoselect words;
//   * autoselect and CFI answer at every address, not per bank;
//   * LOCKED_AT_RESET = 0: every sector unlocked at power-up and on RP# (the
//     QEMU model never locks and the firmware runs; on some Samsung parts
//     every block powers up locked).
module nor_flash #(
	parameter int          AW                = 23,          // word address bits: 23 = 16 MB, 22 = 8 MB
	parameter logic [15:0] MANUFACTURER      = 16'h00EC,
	parameter logic [15:0] DEVICE_ID         = 16'h22F8,
	parameter logic [15:0] DEVICE_ID2        = 16'h0000,
	parameter logic [15:0] DEVICE_ID3        = 16'h0000,
	parameter bit          TOP_BOOT          = 1'b1,
	parameter bit          NEM4_C_DRIVE      = 1'b0,
	parameter int          BANKS_LOG2        = 4,
	parameter int          CLK_HZ            = 104_000_000,
	parameter int          PROGRAM_CLKS      = CLK_HZ / 100_000,      // 10 us
	parameter int          SECTOR_ERASE_CLKS = CLK_HZ / 10 * 7,       // 0.7 s
	parameter int          ERASE_WINDOW_CLKS = CLK_HZ / 20_000,       // 50 us
	parameter bit          PROGRAM_FAIL_DQ5  = 1'b1,
	parameter bit          LOCKED_AT_RESET   = 1'b0
) (
	input  logic          clk,
	input  logic          flash_ce,
	input  logic          reset,
	input  logic          rst_n,
	input  logic          c_blank,
	input  logic          nem4,

	input  logic          bus_req,
	input  logic          bus_we,
	input  logic [AW-1:0] bus_addr,
	input  logic [15:0]   bus_wdata,
	(* preserve, dont_retime *) output logic [15:0] bus_rdata,
	(* preserve, dont_retime *) output logic bus_ack,
	output logic          bus_array,
	input  logic          bus_lreq,
	input  logic [AW-1:2] bus_laddr,
	output logic          bus_ltaken,
	output logic          bus_lrvalid,
	output logic          bus_lrbeat,
	output logic [63:0]   bus_lrdata,

	output logic          mem_req,
	output logic          mem_we,
	output logic [AW-1:0] mem_addr,
	output logic [15:0]   mem_wdata,
	input  logic [15:0]   mem_rdata,
	input  logic          mem_ack,
	output logic          mem_lreq,
	output logic [AW-1:2] mem_laddr,
	input  logic          mem_ltaken,
	input  logic          mem_lrvalid,
	input  logic          mem_lrbeat,
	input  logic [63:0]   mem_lrdata,

	// an embedded operation is running (RY/BY# inverted)
	output logic          busy
);

	localparam int NMAIN = (1 << (AW - 15)) - 1;   // 32K-word sectors
	localparam int TOP_END = NMAIN + 8;             // QD's eight 4K-word sectors
	localparam int NSECT = TOP_END + (NEM4_C_DRIVE ? 4 : 0);
	localparam int SW = $clog2(NSECT + 1);
	localparam int NBANKS = 1 << BANKS_LOG2;

	// CFI timing fields: 2^n us a word, 2^n ms a sector and the chip
	localparam int PROG_US  = (PROGRAM_CLKS / (CLK_HZ / 1_000_000) < 1) ? 1 : PROGRAM_CLKS / (CLK_HZ / 1_000_000);
	localparam int SERASE_MS = (SECTOR_ERASE_CLKS / (CLK_HZ / 1000) < 1) ? 1 : SECTOR_ERASE_CLKS / (CLK_HZ / 1000);
	localparam logic [7:0] CFI_PROG   = 8'($clog2(PROG_US));
	localparam logic [7:0] CFI_SERASE = 8'($clog2(SERASE_MS));
	localparam logic [7:0] CFI_CERASE = 8'($clog2(SERASE_MS) + $clog2(NSECT));

	// ------------------------------------------------------------------
	// Sector map
	// ------------------------------------------------------------------
	localparam logic [SW-1:0] NMAIN_S = NMAIN[SW-1:0];
	localparam logic [SW-1:0] NSECT_S = NSECT[SW-1:0];
	localparam logic [SW-1:0] EIGHT_S = 8;
	localparam logic [SW-1:0] SEVEN_S = 7;
	localparam logic [SW-1:0] UPPER_FIRST = SW'(1 << (AW - 16));
	localparam logic [AW-16:0] C_MID_BLOCK = (AW-15)'('h5F);  // CS1 + 0x5F0000
	wire upper_half_only = nem4 && AW == 23;
	wire c_mid_sectors = nem4 && NEM4_C_DRIVE;

	function automatic logic [SW-1:0] sector_of(input logic [AW-1:0] a);
		logic [SW-1:0] blk;
		blk = '0;
		blk[AW-16:0] = a[AW-1:15];
		if (c_mid_sectors && a[AW-1:15] == C_MID_BLOCK) return SW'(TOP_END) + SW'(a[14:13]);
		if (TOP_BOOT) begin
			if (&a[AW-1:15]) return NMAIN_S + SW'({a[14:13], a[12] && !nem4});
			return blk;
		end else begin
			if (a[AW-1:15] == '0) return {{(SW-3){1'b0}}, a[14:12]};
			return blk + SEVEN_S;
		end
	endfunction

	function automatic logic is_small(input logic [SW-1:0] s);
		return TOP_BOOT ? (s >= NMAIN_S) : (s < EIGHT_S);
	endfunction

	function automatic logic [AW-1:0] sector_base(input logic [SW-1:0] s);
		logic [AW-1:0] b;
		logic [SW-1:0] d;
		b = '0;
		if (c_mid_sectors && s >= SW'(TOP_END))
			return {C_MID_BLOCK, 2'(s - SW'(TOP_END)), 13'd0};
		if (TOP_BOOT) begin
			d = s - NMAIN_S;
			if (s >= NMAIN_S) b = {{(AW-15){1'b1}}, d[2:0], 12'd0};
			else              b[AW-1:15] = s[AW-16:0];
		end else begin
			d = s - SEVEN_S;
			if (s < EIGHT_S) b[14:12] = s[2:0];
			else             b[AW-1:15] = d[AW-16:0];
		end
		return b;
	endfunction

	function automatic logic [BANKS_LOG2-1:0] bank_of(input logic [AW-1:0] a);
		return a[AW-1 -: BANKS_LOG2];
	endfunction

	function automatic logic [15:0] status(input logic dq7, input logic dq6, input logic dq5,
			input logic dq3, input logic dq2);
		return {8'h00, dq7, dq6, dq5, 1'b0, dq3, dq2, 2'b00};
	endfunction

	function automatic logic [15:0] autoselect(input logic [7:0] a, input logic locked);
		case (a)
			8'h00:   return nem4 ? 16'h0001 : MANUFACTURER;
			8'h01:   return nem4 ? 16'h257E : DEVICE_ID;
			8'h02:   return {15'd0, locked};
			8'h03:   return nem4 ? 16'h0042 : 16'h0000;
			8'h0E:   return nem4 ? 16'h2502 : DEVICE_ID2;
			8'h0F:   return nem4 ? 16'h2500 : DEVICE_ID3;
			default: return 16'h0000;
		endcase
	endfunction

	function automatic logic [7:0] cfi(input logic [7:0] a);
		logic [15:0] nm1;
		nm1 = upper_half_only ? 16'd126 : 16'(NMAIN - 1);
		if (c_mid_sectors) begin
			case (a)
				8'h2C: return 8'd4;
				8'h2D: return 8'd94;  // 95 main blocks
				8'h31, 8'h39: return 8'd3;
				8'h33, 8'h3B: return 8'h40;  // 16 KiB
				8'h35: return 8'd30;  // 31 main blocks
				8'h38: return 8'h01;  // 64 KiB
				8'h32, 8'h34, 8'h36, 8'h37, 8'h3A, 8'h3C: return 8'd0;
				default: ;
			endcase
		end
		case (a)
			8'h10: return 8'h51;            // "QRY"
			8'h11: return 8'h52;
			8'h12: return 8'h59;
			8'h13: return 8'h02;            // AMD/Fujitsu standard command set
			8'h15: return 8'h40;            // primary extended table at 0x40
			8'h1B: return 8'h17;            // Vcc 1.7 V to 1.95 V
			8'h1C: return 8'h19;
			8'h1F: return CFI_PROG;
			8'h21: return CFI_SERASE;
			8'h22: return CFI_CERASE;
			8'h23: return 8'h04;            // maxima: 16 times typical
			8'h25: return 8'h04;
			8'h26: return 8'h04;
			8'h27: return upper_half_only ? 8'd23 : 8'(AW + 1);
			8'h28: return 8'h01;            // x16 only
			8'h2C: return 8'h02;            // two erase block regions
			8'h2D: return TOP_BOOT ? nm1[7:0] : 8'h07;
			8'h2E: return TOP_BOOT ? nm1[15:8] : 8'h00;
			8'h2F: return TOP_BOOT ? 8'h00 : 8'h20;
			8'h30: return TOP_BOOT ? 8'h01 : 8'h00;
			8'h31: return TOP_BOOT ? (nem4 ? 8'h03 : 8'h07) : nm1[7:0];
			8'h32: return TOP_BOOT ? 8'h00 : nm1[15:8];
			8'h33: return TOP_BOOT ? (nem4 ? 8'h40 : 8'h20) : 8'h00;
			8'h34: return TOP_BOOT ? 8'h00 : 8'h01;
			8'h40: return 8'h50;            // "PRI" 1.3
			8'h41: return 8'h52;
			8'h42: return 8'h49;
			8'h43: return 8'h31;
			8'h44: return 8'h33;
			8'h46: return 8'h02;            // erase suspend: read and program
			8'h47: return 8'h01;
			8'h49: return 8'h04;
			8'h4B: return 8'h01;            // burst mode
			8'h4F: return TOP_BOOT ? 8'h03 : 8'h02;
			default: return 8'h00;
		endcase
	endfunction

	// ------------------------------------------------------------------
	// State
	// ------------------------------------------------------------------
	localparam logic [1:0] M_READ = 2'd0;
	localparam logic [1:0] M_AUTO = 2'd1;
	localparam logic [1:0] M_CFI  = 2'd2;
	localparam logic [1:0] M_STATUS = 2'd3;  // NEM-4 PMM's Intel-style commands

	// command sequence
	localparam logic [3:0] C_IDLE   = 4'd0;
	localparam logic [3:0] C_U1     = 4'd1;   // after 555/AA
	localparam logic [3:0] C_U2     = 4'd2;   // after 2AA/55
	localparam logic [3:0] C_PROG   = 4'd3;   // next write programs
	localparam logic [3:0] C_E1     = 4'd4;   // after 80
	localparam logic [3:0] C_E2     = 4'd5;   // after 80 AA
	localparam logic [3:0] C_E3     = 4'd6;   // after 80 AA 55
	localparam logic [3:0] C_BERASE = 4'd7;   // unlock bypass, after 80
	localparam logic [3:0] C_BEXIT  = 4'd8;   // unlock bypass, after 90
	localparam logic [3:0] C_LOCK   = 4'd9;   // after 60
	localparam logic [3:0] C_LOCK2  = 4'd10;  // after 60 60
	localparam logic [3:0] C_PMM_ERASE = 4'd11;
	localparam logic [3:0] C_PMM_PROG  = 4'd12;

	localparam logic [1:0] P_IDLE = 2'd0;
	localparam logic [1:0] P_RUN  = 2'd1;
	localparam logic [1:0] P_FAIL = 2'd2;

	localparam logic [1:0] E_IDLE   = 2'd0;
	localparam logic [1:0] E_WINDOW = 2'd1;
	localparam logic [1:0] E_RUN    = 2'd2;
	localparam logic [1:0] E_SUSP   = 2'd3;

	localparam logic [1:0] S_FIND  = 2'd0;    // erase: looking for the next sector
	localparam logic [1:0] S_WRITE = 2'd1;    // writing its words
	localparam logic [1:0] S_WAIT  = 2'd2;    // waiting out its busy time

	localparam logic [1:0] SRC_BUS   = 2'd0;
	localparam logic [1:0] SRC_PROG  = 2'd1;
	localparam logic [1:0] SRC_ERASE = 2'd2;

	logic [1:0]        mode;
	logic [3:0]        cseq;
	logic              bypass;
	logic              amd_program_tail;
	logic [1:0]        pmm_erase_sector;
	logic              tog6, tog2;
	logic              fast_toggle;           // phase shared by fast status reads

	// program engine
	logic [1:0]        p_state;
	logic [AW-1:0]     p_addr;
	logic [15:0]       p_data, p_old;
	logic [1:0]        p_step;                // 0 read, 1 write, 2 memory done
	logic [31:0]       p_timer;
	logic              p_fast;                // the bus write waits for memory
	logic              p_poll;                // fast program owes one busy read

	// erase engine
	logic [1:0]        e_state;
	logic              e_fast;                // blank erase owes one busy read
	// Keep sector locks and erase selections in rows of 16. A validity
	// bit per row resets the map without clearing the RAM. A command
	// reads a whole row beside its address, then changes one bit on
	// the existing delayed sector-write edge.
	localparam int RW = SW - 4;
	localparam int ROWS = 1 << RW;
	typedef logic [15:0] row_t;
	// The first parameter sector is the last number in a regular
	// row. Keep it with the other small sectors in the extra row,
	// using its otherwise unused bit 15. This lets the address select
	// the row before the model-specific sector size is known.
	localparam logic [RW-1:0] TOP_ROW = RW'((NMAIN+1) >> 4);
	function automatic logic [RW-1:0] row_of(input logic [SW-1:0] sec);
		return TOP_BOOT && sec == NMAIN_S ? TOP_ROW : sec[SW-1:4];
	endfunction
	logic [ROWS-1:0] lock_valid, sel_valid;
	logic chip_erase;
	logic sec_set_q, lock_set_q, lock_v_q;
	logic [SW-1:0] sec_q;
	row_t old_lock, old_sel;
	wire [RW-1:0] wr_row = row_of(sec_q);
	wire [15:0] bit_mask = 16'b1 << sec_q[3:0];

	// Chip erase selects every unlocked sector in the active map.
	// A lock change during suspend must preserve that snapshot. In
	// this mode the stored selection bit records whether the lock
	// has changed since the erase started.
	function automatic logic selected(input logic [SW-1:0] sec,
	                                  input logic locked, marked);
		if (!chip_erase) return marked;
		if (upper_half_only && sec < UPPER_FIRST) return 1'b0;
		if (sec >= SW'(TOP_END)) return c_mid_sectors && !(locked ^ marked);
		if (c_mid_sectors && sec == SW'(C_MID_BLOCK)) return 1'b0;
		if (nem4 && is_small(sec) && sec[0] != NMAIN_S[0]) return 1'b0;
		return !(locked ^ marked);
	endfunction

	logic [NBANKS-1:0] bank_sel;
	logic [SW-1:0] e_sector;
	wire [SW-1:0] bus_sec = sector_of(bus_addr);
	wire param_block = (&bus_addr[AW-1:15]) ||
	                   (c_mid_sectors && bus_addr[AW-1:15] == C_MID_BLOCK);
	wire [RW-1:0] bus_row = TOP_BOOT ? (param_block ? TOP_ROW : RW'(bus_addr >> 19)) :
	                                 bus_sec[SW-1:4];
	// Advance the map row with the erase counter. The parameter
	// sector remap then stays off the RAM-to-selection path.
	logic [RW-1:0] scan_row;
	wire [SW-1:0] start_sector = upper_half_only ? UPPER_FIRST : '0;
	wire [SW-1:0] next_sector = e_sector + 1'd1;
	wire [15:0] scan_lock, scan_sel, bus_lock, bus_sel;
	wire lock_wr = lock_set_q;
	wire mark_wr = sec_set_q || (lock_set_q && chip_erase);
	wire [15:0] next_locks = (old_lock & ~bit_mask) | ({16{lock_v_q}} & bit_mask);
	wire [15:0] next_marks = lock_set_q && chip_erase ?
	                          old_sel ^ (bit_mask & (old_lock ^ {16{lock_v_q}})) :
	                          old_sel | (bit_mask & ~old_lock);

	nor_sector_ram #(.AW(RW), .DEFAULT_BIT(LOCKED_AT_RESET)) lock_bits (
		.clk(clk), .wr(lock_wr), .wr_addr(wr_row), .wr_data(next_locks),
		.valid(lock_valid), .bus_addr(bus_row), .scan_addr(scan_row),
		.bus_data(bus_lock), .scan_data(scan_lock));
	nor_sector_ram #(.AW(RW), .DEFAULT_BIT(1'b0)) erase_bits (
		.clk(clk), .wr(mark_wr), .wr_addr(wr_row), .wr_data(next_marks),
		.valid(sel_valid), .bus_addr(bus_row), .scan_addr(scan_row),
		.bus_data(bus_sel), .scan_data(scan_sel));
	// synthesis translate_off
	always @(posedge clk) if (!reset && bus_req)
		assert (bus_row == row_of(bus_sec)) else $fatal(1, "Sector row mismatch");
	always @(posedge clk) if (!reset && e_state != E_IDLE)
		assert (scan_row == row_of(e_sector)) else $fatal(1, "Erase row mismatch");
	// synthesis translate_on
	wire scan_selected = selected(e_sector, scan_lock[e_sector[3:0]], scan_sel[e_sector[3:0]]);
	logic [1:0]        e_step;
	logic [AW-1:0]     e_ptr;
	logic [15:0]       e_left;
	logic [31:0]       e_timer;

	// memory port
	logic              m_active;
	logic [1:0]        m_src;
	logic              m_stale;               // its owner was reset meanwhile

	// a bus read waiting for the array
	logic              b_wait;
	(* preserve, dont_retime *) logic [AW-1:0] b_addr;
	// DDR and fast programming finish on arbitrary system clocks.
	// Hold a completion until the next scalar response slot.
	logic              return_pending = 1'b0;
	logic [15:0]       return_data;

	// a wide line read in flight on the array's line port
	logic [1:0]        l_pend = 2'd0;
	logic              l_stale = 1'b0;
	wire               l_active = l_pend != 2'd0;

	wire alive = ~reset & rst_n;
	wire array_idle = alive && mode == M_READ && cseq == C_IDLE &&
	                  p_state == P_IDLE && e_state == E_IDLE &&
	                  !b_wait && !m_active && !l_active;

	assign bus_array   = array_idle;
	assign mem_lreq    = bus_lreq && (array_idle || (!alive && !m_active && !l_active));
	assign mem_laddr   = bus_laddr;
	assign bus_ltaken  = mem_lreq && mem_ltaken;
	assign bus_lrvalid = l_active && mem_lrvalid;
	assign bus_lrbeat  = mem_lrbeat;
	assign bus_lrdata  = (!alive || l_stale) ? 64'hFFFF_FFFF_FFFF_FFFF : mem_lrdata;

	// ------------------------------------------------------------------
	// Decisions on the current bus request
	// ------------------------------------------------------------------
	// Capture the request once. The master holds it through the slot
	// with ACK high, so d_v alone authorizes the command in the next slot.
	wire                  rq_pend = bus_req && !bus_ack && !b_wait && !return_pending &&
	                                !bus_lreq && !l_active && !p_fast;
	wire                  rq_fast = alive && !bus_we && mode == M_READ && p_state == P_IDLE && e_state == E_IDLE;
	logic                 d_v = 1'b0;
	(* preserve, dont_retime *) logic                 d_we, d_sel, d_lock;
	(* preserve, dont_retime *) row_t                 d_locks, d_marks;
	(* preserve, dont_retime *) logic [AW-1:0]        d_addr;
	(* preserve, dont_retime *) logic [15:0]          d_wdata;
	(* preserve, dont_retime *) logic [SW-1:0]        d_sec;

	// Hold the erase window from accepting a write until decoding it.
	// The master may still hold req for a system clock after ACK.
	wire bus_wr_now = (flash_ce && rq_pend && bus_we) || (d_v && d_we);

	wire [BANKS_LOG2-1:0] rq_bank = bank_of(d_addr);
	wire [SW-1:0]         rq_sec  = d_sec;
	wire                  rq_lock = d_lock;
	wire                  rq_sel  = d_sel;
	wire                  rq_blank = c_blank && d_addr[AW-1];
	wire                  rq_ul1  = d_addr[10:0] == 11'h555 || (nem4 && d_addr[9:0] == 10'h155);
	wire                  rq_ul2  = d_addr[10:0] == 11'h2AA || (nem4 && d_addr[9:0] == 10'h2AA);
	wire                  rq_pmm  = upper_half_only && (&d_addr[AW-1:15]);
	wire                  rq_reset = rq_cmd == 8'hF0 || (nem4 && rq_cmd == 8'hFF);
	wire [7:0]            rq_cmd  = d_wdata[7:0];

	wire prog_status  = p_state != P_IDLE && rq_bank == bank_of(p_addr);
	wire erase_status = (e_state == E_WINDOW || e_state == E_RUN) && bank_sel[rq_bank];
	wire susp_status  = e_state == E_SUSP && rq_sel;

	// may a program start at the request's address now?
	wire prog_ok = p_state == P_IDLE && (e_state == E_IDLE || (e_state == E_SUSP && !rq_sel));
	wire idle_ok = p_state == P_IDLE && e_state == E_IDLE;

	assign busy = p_state != P_IDLE || e_state == E_WINDOW || e_state == E_RUN;

	// synthesis translate_off
	// All registers named by the scalar-port exceptions in NGage.sdc
	// must be stable on every edge between consecutive flash enables.
	wire [2*AW+SW+67:0] slot_regs = {d_locks, d_marks, d_we, d_sel, d_lock, d_addr, d_wdata, d_sec, b_addr, bus_ack, bus_rdata};
	logic [2*AW+SW+67:0] prev_slot;
	logic prev_ce = 1'b1;
	always_ff @(posedge clk) begin
		if (!prev_ce) assert (slot_regs === prev_slot) else $fatal(1, "NOR changed outside flash slot");
		if (!reset && flash_ce && d_v)
			assert (bus_req && !bus_ack && !return_pending) else $fatal(1, "NOR lost pending command");
		prev_slot <= slot_regs;
		prev_ce <= flash_ce;
	end
	// synthesis translate_on

	// ------------------------------------------------------------------
	// Everything
	// ------------------------------------------------------------------
	task automatic start_program(input logic pmm_command);
		p_state <= P_RUN;
		p_addr  <= d_addr;
		p_data  <= d_wdata;
		p_step  <= 2'd0;
		p_timer <= rq_blank ? 32'd0 : 32'(PROGRAM_CLKS);
		p_fast  <= rq_blank || pmm_command;
		p_poll  <= rq_blank && !pmm_command;
		bus_ack <= !(rq_blank || pmm_command);
		mode    <= pmm_command ? M_STATUS : M_READ;
	endtask

	task automatic start_chip_erase();
		chip_erase <= 1'b1;
		sel_valid <= '0;
		bank_sel <= '1;
		e_state  <= E_RUN;
		mode     <= M_READ;
	endtask

	task automatic start_sector_erase(input logic pmm_command);
		// Known blank C: skips the timer, array writes and suspend/resume,
		// but must expose busy once, with the erase window already closed.
		sec_set_q         <= 1'b1;        // mark the sector unless locked
		sec_q             <= rq_sec;
		bank_sel[rq_bank] <= 1'b1;
		e_state           <= rq_blank || pmm_command ? E_RUN : E_WINDOW;
		e_fast            <= rq_blank;
		mode              <= pmm_command ? M_STATUS : M_READ;
	endtask

	task automatic sector_bits();
		sec_set_q  <= 1'b0;
		lock_set_q <= 1'b0;
		old_lock <= d_locks;
		old_sel  <= d_marks;
		if (mark_wr) sel_valid[wr_row] <= 1'b1;
		if (lock_wr) lock_valid[wr_row] <= 1'b1;
	endtask

	task automatic bus_write();
		if (p_state == P_FAIL) begin
			if (rq_reset) begin
				p_state <= P_IDLE;
				cseq    <= C_IDLE;
				mode    <= M_READ;
			end
		end else if (p_state == P_RUN) begin
			// commands are ignored while a word is programmed
		end else if (e_state == E_WINDOW) begin
			if (rq_cmd == 8'h30) begin
				sec_set_q         <= 1'b1;
				sec_q             <= rq_sec;
				bank_sel[rq_bank] <= 1'b1;
				e_timer           <= 32'(ERASE_WINDOW_CLKS);
			end else if (rq_cmd == 8'hB0) begin
				e_state <= E_SUSP;
			end else begin
				// anything else ends the window and the erase with it
				e_state  <= E_IDLE;
				sel_valid  <= '0;
				chip_erase <= 1'b0;
				bank_sel <= '0;
				cseq     <= C_IDLE;
			end
		end else if (e_state == E_RUN) begin
			if (rq_cmd == 8'hB0 && !e_fast) e_state <= E_SUSP;
		end else if (rq_reset && cseq != C_PROG && cseq != C_PMM_PROG) begin
			cseq <= C_IDLE;
			mode <= M_READ;
			amd_program_tail <= 1'b0;
		end else begin
			// reading the array (or erase-suspend read): command sequences
			case (cseq)
				C_IDLE: begin
					if (bypass) begin
						case (rq_cmd)
							8'hA0: cseq <= C_PROG;
							8'h80: if (idle_ok) cseq <= C_BERASE;
							8'h90: cseq <= C_BEXIT;
							default: ;
						endcase
					end else if (rq_ul1 && rq_cmd == 8'hAA) begin
						cseq <= C_U1;
						amd_program_tail <= 1'b0;
					end else if (nem4 && rq_cmd == 8'h70) begin
						mode <= M_STATUS;
					end else if (nem4 && rq_cmd == 8'h50) begin
						mode <= M_READ;
					end else if (rq_pmm && rq_cmd == 8'h40) begin
						cseq <= C_PMM_PROG;
					end else if (rq_pmm && rq_cmd == 8'h20) begin
						cseq <= amd_program_tail ? C_IDLE : C_PMM_ERASE;
						pmm_erase_sector <= d_addr[14:13];
						amd_program_tail <= 1'b0;
					end else if (rq_cmd == 8'h98 && (d_addr[7:0] == 8'h55 || rq_ul1)) begin
						mode <= M_CFI;
					end else if (rq_cmd == 8'h30 && e_state == E_SUSP) begin
						e_state <= E_RUN;
						mode    <= M_READ;
					end else if (rq_cmd == 8'h60) begin
						cseq <= C_LOCK;
					end
				end
				C_U1: cseq <= (rq_ul2 && rq_cmd == 8'h55) ? C_U2 : C_IDLE;
				C_U2: begin
					cseq <= C_IDLE;
					if (rq_ul1) begin
						case (rq_cmd)
							8'h90: mode <= M_AUTO;
							8'h98: mode <= M_CFI;
							8'hA0: cseq <= C_PROG;
							8'h80: if (idle_ok) cseq <= C_E1;
							8'h20: if (idle_ok) begin bypass <= 1'b1; mode <= M_READ; end
							default: ;            // C0 burst configuration and the rest
						endcase
					end
				end
				C_PROG: begin
					cseq <= C_IDLE;
					if (prog_ok && !rq_lock) begin
						start_program(1'b0);
						amd_program_tail <= rq_pmm;
					end
				end
				C_PMM_PROG: begin
					cseq <= C_IDLE;
					if (rq_pmm && prog_ok && !rq_lock) start_program(1'b1);
				end
				C_PMM_ERASE: begin
					cseq <= C_IDLE;
					if (rq_pmm && idle_ok && rq_cmd == 8'hD0 && d_addr[14:13] == pmm_erase_sector)
						start_sector_erase(1'b1);
				end
				C_LOCK: cseq <= (rq_cmd == 8'h60) ? C_LOCK2 : C_IDLE;
				C_LOCK2: begin
					cseq <= C_IDLE;
					if (rq_cmd == 8'h60) begin
						lock_set_q <= 1'b1;
						lock_v_q   <= ~d_addr[6];
						sec_q      <= rq_sec;
					end
				end
				C_E1: cseq <= (rq_ul1 && rq_cmd == 8'hAA) ? C_E2 : C_IDLE;
				C_E2: cseq <= (rq_ul2 && rq_cmd == 8'h55) ? C_E3 : C_IDLE;
				C_E3: begin
					cseq <= C_IDLE;
					if (rq_cmd == 8'h10 && rq_ul1) start_chip_erase();
					else if (rq_cmd == 8'h30) start_sector_erase(1'b0);
				end
				C_BERASE: begin
					cseq <= C_IDLE;
					if (rq_cmd == 8'h10) start_chip_erase();
					else if (rq_cmd == 8'h30) start_sector_erase(1'b0);
				end
				C_BEXIT: begin
					cseq <= C_IDLE;
					if (rq_cmd == 8'h00) begin
						bypass <= 1'b0;
						mode   <= M_READ;
					end
				end
				default: cseq <= C_IDLE;
			endcase
		end
	endtask

	always_ff @(posedge clk) begin
		if (flash_ce) bus_ack <= 1'b0;

		// ---- the sector bit a command named a clock ago ----
		sector_bits();

		// ---- scalar bus requests and replies ----
		if (flash_ce) begin
			d_v     <= rq_pend && !d_v && !rq_fast;
			d_we    <= bus_we;
			d_addr  <= bus_addr;
			d_wdata <= bus_wdata;
			d_sec   <= bus_sec;
			d_sel   <= selected(bus_sec, bus_lock[bus_sec[3:0]], bus_sel[bus_sec[3:0]]);
			d_lock  <= bus_lock[bus_sec[3:0]];
			d_locks <= bus_lock;
			d_marks <= bus_sel;
			if (return_pending) begin
				bus_ack <= 1'b1;
				bus_rdata <= alive ? return_data : 16'hFFFF;
				return_pending <= 1'b0;
			end else if (rq_pend && !d_v && rq_fast) begin
				b_wait <= 1'b1;
				b_addr <= bus_addr;
			end else if (d_v) begin
				if (!alive) begin
					bus_rdata <= 16'hFFFF;
					bus_ack   <= 1'b1;
				end else if (d_we) begin
					bus_ack <= 1'b1;
					bus_write();
				end else if (mode == M_STATUS) begin
					bus_rdata <= {8'd0, !busy || p_state == P_FAIL, 2'd0, p_state == P_FAIL, 4'd0};
					bus_ack   <= 1'b1;
				end else if (prog_status) begin
					if (p_poll) begin
						bus_rdata <= status(~p_data[7], fast_toggle, 1'b0, 1'b0, 1'b1);
						fast_toggle <= ~fast_toggle;
						p_poll  <= 1'b0;
						p_state <= P_IDLE;
					end else begin
						bus_rdata <= status(~p_data[7], tog6, p_state == P_FAIL, 1'b0, 1'b1);
						tog6 <= ~tog6;
					end
					bus_ack   <= 1'b1;
				end else if (erase_status) begin
					if (e_fast) begin
						bus_rdata <= status(1'b0, fast_toggle, 1'b0, 1'b1, rq_sel ? fast_toggle : 1'b1);
						fast_toggle <= ~fast_toggle;
						e_fast   <= 1'b0;
						e_state  <= E_IDLE;
						sel_valid  <= '0;
						chip_erase <= 1'b0;
						bank_sel <= '0;
					end else begin
						bus_rdata <= status(1'b0, tog6, 1'b0, e_state == E_RUN, rq_sel ? tog2 : 1'b1);
						tog6 <= ~tog6;
						if (rq_sel) tog2 <= ~tog2;
					end
					bus_ack   <= 1'b1;
				end else if (susp_status) begin
					bus_rdata <= status(1'b1, tog6, 1'b0, 1'b1, tog2);
					tog2      <= ~tog2;
					bus_ack   <= 1'b1;
				end else if (mode == M_AUTO) begin
					bus_rdata <= autoselect(d_addr[7:0], rq_lock);
					bus_ack   <= 1'b1;
				end else if (mode == M_CFI) begin
					bus_rdata <= {8'h00, cfi(d_addr[7:0])};
					bus_ack   <= 1'b1;
				end else begin
					b_wait <= 1'b1;
					b_addr <= d_addr;
				end
			end
		end

		// ---- the program engine's busy time ----
		if (p_state == P_RUN) begin
			if (p_timer != 32'd0) p_timer <= p_timer - 32'd1;
			if (p_step == 2'd2 && p_timer == 32'd0) begin
				if (!p_poll) p_state <= (PROGRAM_FAIL_DQ5 && (p_old & p_data) != p_data) ? P_FAIL : P_IDLE;
				if (p_fast) return_pending <= 1'b1;
				p_fast <= 1'b0;
			end
		end

		// ---- the erase engine ----
		case (e_state)
			E_IDLE: begin
				// Only an idle chip can accept a new erase. Stage
				// the initial state without waiting for command decode.
				e_timer  <= 32'(ERASE_WINDOW_CLKS);
				e_sector <= start_sector;
				scan_row <= row_of(start_sector);
				e_step   <= S_FIND;
			end
			E_WINDOW: begin
				if (bus_wr_now) ;               // bus_write() decides
				else if (e_timer == 32'd0) e_state <= E_RUN;
				else e_timer <= e_timer - 32'd1;
			end
			E_RUN: if (!e_fast) begin
				case (e_step)
					S_FIND: begin
						if (e_sector == NSECT_S) begin
							e_state  <= E_IDLE;
							sel_valid  <= '0;
							chip_erase <= 1'b0;
							bank_sel <= '0;
						end else begin
							// Prime the write engine for every candidate. Only
							// S_WRITE consumes the address, count and busy time.
							// Advance the scan here even on a hit, so only the
							// step bit depends on the map read.
							e_ptr    <= sector_base(e_sector);
							e_left   <= is_small(e_sector) ? (nem4 ? 16'd8192 : 16'd4096) : 16'd32768;
							e_timer  <= 32'(SECTOR_ERASE_CLKS);
							e_sector <= next_sector;
							scan_row <= row_of(next_sector);
							if (scan_selected) e_step <= S_WRITE;
						end
					end
					default: begin
						if (e_timer != 32'd0) e_timer <= e_timer - 32'd1;
						if (e_step == S_WAIT && e_timer == 32'd0)
							e_step <= S_FIND;
					end
				endcase
			end
			default: ;
		endcase

		// ---- the memory port ----
		if (!m_active) begin
			if (b_wait) begin
				m_active  <= 1'b1;
				m_src     <= SRC_BUS;
				mem_req   <= 1'b1;
				mem_we    <= 1'b0;
				mem_addr  <= b_addr;
			end else if (p_state == P_RUN && p_step != 2'd2) begin
				m_active  <= 1'b1;
				m_src     <= SRC_PROG;
				mem_req   <= 1'b1;
				mem_we    <= p_step == 2'd1;
				mem_addr  <= p_addr;
				mem_wdata <= p_old & p_data;
			end else if (e_state == E_RUN && !e_fast && e_step == S_WRITE && e_left != 16'd0) begin
				m_active  <= 1'b1;
				m_src     <= SRC_ERASE;
				mem_req   <= 1'b1;
				mem_we    <= 1'b1;
				mem_addr  <= e_ptr;
				mem_wdata <= 16'hFFFF;
			end
		end else if (mem_ack) begin
			m_active <= 1'b0;
			mem_req  <= 1'b0;
			m_stale  <= 1'b0;
			if (!m_stale) begin
				case (m_src)
					SRC_BUS: begin
						return_data    <= mem_rdata;
						return_pending <= 1'b1;
						b_wait    <= 1'b0;
					end
					SRC_PROG: begin
						if (p_step == 2'd0) begin
							p_old  <= mem_rdata;
							p_step <= 2'd1;
						end else begin
							p_step <= 2'd2;
						end
					end
					default: begin
						e_ptr  <= e_ptr + 1'd1;
						e_left <= e_left - 16'd1;
						if (e_left == 16'd1) e_step <= S_WAIT;
					end
				endcase
			end
		end

		// ---- the line read port ----
		if (bus_ltaken) begin
			l_pend  <= 2'd2;
			l_stale <= !alive;
		end else if (mem_lrvalid && l_active) begin
			l_pend <= l_pend - 2'd1;
			if (l_pend == 2'd1) l_stale <= 1'b0;
		end

		// ---- reset: stop everything; a memory access in flight finishes ----
		if (!alive) begin
			mode     <= M_READ;
			cseq     <= C_IDLE;
			bypass   <= 1'b0;
			amd_program_tail <= 1'b0;
			p_state  <= P_IDLE;
			p_fast   <= 1'b0;
			p_poll   <= 1'b0;
			e_state  <= E_IDLE;
			e_fast   <= 1'b0;
			fast_toggle <= 1'b0;
			sel_valid  <= '0;
			chip_erase <= 1'b0;
			bank_sel <= '0;
			lock_valid <= '0;
			sec_set_q  <= 1'b0;
			lock_set_q <= 1'b0;
			b_wait   <= 1'b0;
			if (m_active && !mem_ack) m_stale <= 1'b1;
			if (l_active && !(mem_lrvalid && l_pend == 2'd1)) l_stale <= 1'b1;
		end
		if (reset) begin
			m_active <= 1'b0;
			mem_req  <= 1'b0;
			m_stale  <= 1'b0;
			l_pend   <= 2'd0;
			l_stale  <= 1'b0;
			d_v      <= 1'b0;
			return_pending <= 1'b0;
			if (flash_ce) bus_ack <= 1'b0;
		end
	end

endmodule
