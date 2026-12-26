// SPDX-License-Identifier: GPL-2.0-or-later
//
// The way into the flash images in SDRAM for everything but the CPU's reads:
// the NOR chips' own accesses (nor_flash's memory ports: program, erase, and
// reads while a chip is not simply reading its array) and the MiSTer side
// (the image loader, the C: and PMM saves, the clock's date). One access at
// a time goes to the SDRAM controller's second port. The CPU's array reads
// go from upp_bus to the controller's first port and never wait here.
//
// Where the images are in the module (byte addresses; upp_bus and the
// MiSTer-side blocks use the same map):
//   0x2000000  CS0: 16 MB on the QD, 8 MB on NEM-4
//   0x2800000  CS2 on NEM-4 (the half CS0 leaves free)
//   0x3000000  CS1, 8 MB; C: is its upper half
//   0x3FF0000  the PMM overlay: with pmm_overlay high, CS0's last 64 KB are
//              here and the image's own stay as loaded
// They hold what the CPU is to read: the loader decodes the scrambled part
// of CS0 (rtl/mister/flash_loader.sv).
//
// Requests hold, with their operands, until the clock their ack is high; the
// read data is valid in that clock. A chip access and a MiSTer-side one take
// turns when both wait. A chip's request dropped by reset is finished but
// not answered. A MiSTer-side client may withdraw its request (a new mount);
// one that has already started is then finished and its ack ignored.
//
// Every write a chip makes to CS1 or to the PMM overlay marks its 512-byte block for the
// save files. A mark and a MiSTer-side ack are never high together, and they
// come in the order the accesses were carried out: a mark after the ack of a
// block's first read means the read may have missed the write.
module flash_store #(
	parameter int HOSTS = 4
) (
	input  logic              clk,
	input  logic              reset,        // the chips'; the MiSTer side works through it
	input  logic              nem4,
	input  logic              pmm_overlay,

	// nor_flash CS0, CS1, CS2 (word addresses in the chip; CS0's top bit is
	// set on NEM-4, whose image is in the low half)
	input  logic [2:0]        chip_req,
	input  logic [2:0]        chip_we,
	input  logic [22:0]       cs0_addr,
	input  logic [21:0]       cs1_addr,
	input  logic [21:0]       cs2_addr,
	input  logic [2:0][15:0]  chip_wdata,
	output logic [15:0]       chip_rdata,
	output logic [2:0]        chip_ack,

	// the MiSTer side (word addresses in the module), the lowest first
	input  logic [HOSTS-1:0]       host_req,
	input  logic [HOSTS-1:0]       host_we,
	input  logic [HOSTS-1:0][25:2] host_addr,
	input  logic [HOSTS-1:0][31:0] host_wdata,
	input  logic [HOSTS-1:0][3:0]  host_be,
	output logic [31:0]            host_rdata,
	output logic [HOSTS-1:0]       host_ack,

	output logic              mark,         // a CS1 block was written
	output logic [13:0]       mark_blk,
	output logic              pmm_mark,
	output logic [6:0]        pmm_mark_blk,
	output logic              c_blank,      // no non-erased C: data since the image load

	// the SDRAM controller's second port
	output logic              sdr_req = 1'b0,
	output logic              sdr_we,
	output logic [25:2]       sdr_addr,
	output logic [31:0]       sdr_wdata,
	output logic [3:0]        sdr_be,
	input  logic              sdr_ack,
	input  logic [31:0]       sdr_rdata
);

	// ------------------------------------------------------------------
	// The chips' requests in the module
	// ------------------------------------------------------------------
	wire pmm = pmm_overlay && (&cs0_addr[22:15]);
	wire [2:0][25:1] chip_at = {
		{3'b101, cs2_addr},
		{3'b110, cs1_addr},
		{1'b1, pmm ? 2'b11 : {1'b0, cs0_addr[22] && !nem4}, cs0_addr[21:0]}
	};

	// ------------------------------------------------------------------
	// Taking turns. The choice is registered first and its operands in the
	// next clock, so neither sits in one path with the other.
	// ------------------------------------------------------------------
	localparam int HW = $clog2(HOSTS);
	typedef enum logic [1:0] { S_IDLE, S_LOAD, S_RUN } state_t;
	state_t state = S_IDLE;
	logic   own_host = 1'b0;            // of the access in progress; then the last one
	logic [1:0] chip;
	logic [HW-1:0] host;
	logic   abandon;                    // a reset came: finish, but do not answer
	logic   upper;                      // the halfword a chip asked for
	logic [31:0] rdata_q;
	logic [2:0]       chip_ack_q = '0;
	logic [HOSTS-1:0] host_ack_q = '0;

	wire [2:0]       chip_wait = chip_req & ~chip_ack_q & {3{!reset}};
	wire [HOSTS-1:0] host_wait = host_req & ~host_ack_q;
	wire             pick_host = (|host_wait) && (!own_host || !(|chip_wait));

	assign chip_ack   = chip_ack_q & {3{!reset}};
	assign host_ack   = host_ack_q;
	assign host_rdata = rdata_q;
	assign chip_rdata = upper ? rdata_q[31:16] : rdata_q[15:0];

	// what the access in progress is to
	wire to_cs1 = sdr_addr[25:23] == 3'b110;
	wire to_c   = to_cs1 && sdr_addr[22];
	wire to_pmm = &sdr_addr[25:16];
	wire erased = &(sdr_wdata | ~{{8{sdr_be[3]}}, {8{sdr_be[2]}}, {8{sdr_be[1]}}, {8{sdr_be[0]}}});

	// C: is blank until any data but FF is loaded or programmed in CS1's
	// upper half. Erases and core resets must not re-enable the fast format.
	// Both C:-only and full-image loads cross C:'s first word: re-arm there.
	// Firmware-half loads must never re-arm a mounted C: save.
	logic c_blank_q = 1'b1;
	assign c_blank = c_blank_q;

	always_ff @(posedge clk) begin
		chip_ack_q <= '0;
		host_ack_q <= '0;
		mark       <= 1'b0;
		pmm_mark   <= 1'b0;
		if (reset) abandon <= 1'b1;

		case (state)
			S_IDLE: begin
				abandon  <= 1'b0;
				chip     <= chip_wait[0] ? 2'd0 : chip_wait[1] ? 2'd1 : 2'd2;
				host     <= '0;
				for (int i = HOSTS - 1; i >= 0; i--)
					if (host_wait[i]) host <= HW'(i);
				if ((|chip_wait) || (|host_wait)) begin
					own_host <= pick_host;
					state    <= S_LOAD;
				end
			end

			S_LOAD: begin
				state <= S_IDLE;
				if (own_host) begin
					sdr_we    <= host_we[host];
					sdr_addr  <= host_addr[host];
					sdr_wdata <= host_wdata[host];
					sdr_be    <= host_be[host];
					if (host_req[host]) begin
						sdr_req <= 1'b1;
						state   <= S_RUN;
					end
				end else begin
					sdr_we    <= chip_we[chip];
					sdr_addr  <= chip_at[chip][25:2];
					sdr_wdata <= {2{chip_wdata[chip]}};
					sdr_be    <= chip_at[chip][1] ? 4'b1100 : 4'b0011;
					upper     <= chip_at[chip][1];
					if (chip_req[chip] && !reset && !abandon) begin
						sdr_req <= 1'b1;
						state   <= S_RUN;
					end
				end
			end

			default: if (sdr_ack) begin
				sdr_req <= 1'b0;
				rdata_q <= sdr_rdata;
				state   <= S_IDLE;
				if (own_host) host_ack_q[host] <= 1'b1;
				else if (!abandon && !reset) chip_ack_q[chip] <= 1'b1;
				if (sdr_we) begin
					mark     <= !own_host && to_cs1;
					pmm_mark <= !own_host && to_pmm;
					if (own_host && to_c && sdr_addr[21:2] == 20'd0 && sdr_be[0]) c_blank_q <= 1'b1;
					if (to_c && !erased) c_blank_q <= 1'b0;
				end
			end
		endcase
	end

	assign mark_blk     = sdr_addr[22:9];
	assign pmm_mark_blk = sdr_addr[15:9];

endmodule
