// SPDX-License-Identifier: GPL-2.0-or-later
//
// F3 loads CS0. F4 loads CS1 followed by CS2 for NEM-4. The ROM lengths
// select the flash layout. Keep the CPU in reset until both lengths agree.
//
// The images go into the SDRAM module (map in rtl/mem/flash_store.sv), one
// halfword at a time as hps_io sends them. NEM-4's CS2 and the upper half of
// the QD's CS0 have the same place there: a file that reaches it takes it
// from the other, which then has to be loaded again.
//
// The scrambled area. The phone's cellular software (NOS) is stored
// scrambled in CS0 and the UPP_WD2 decodes it on array reads, 16 bits at a
// time, from the stored word and its address (scr_mix, scr_pad below; the
// formulas are Andrea Bogazzi's, from his N-Gage core, and decode RH-29 4.10
// and 4.60 to the MD5 their bootstraps check: tools/nos_scramble.py). It is
// decoded here, once, so that the SDRAM holds what the CPU is to read and no
// read path has a decoder in it. The area is the one the image names: the
// 32-bit words at CS0 0x174 (first byte) and 0x178 (the byte after the last;
// 0xA000 and 0x2AD000 in RH-29), taken from the file as they pass. They
// count only as whole 4 KB pages, in order, inside the chip and after the
// page they are in; an erased header gives no area. [Assumed: nothing in the
// firmware reads those words, so the ASIC's boot ROM is taken to set the
// decoder up from them. Only address bits 1-21 enter the formulas.]
// [A chip would AND a programmed word into the stored one, where nor_flash
// ANDs it into the word read, and an erased word there would not read FFFF;
// nothing in the firmware programs or erases this area.]
module flash_loader (
	input  logic        clk,
	input  logic        reset,

	input  logic        ioctl_download,
	input  logic [15:0] ioctl_index,
	input  logic        ioctl_wr,
	input  logic [26:0] ioctl_addr,
	input  logic [15:0] ioctl_dout,
	output logic        ioctl_wait,
	input  logic        preserve_c,
	output logic        size_error = 1'b0,

	// one word of the module at a time (rtl/mem/flash_store.sv)
	output logic        mem_req = 1'b0,
	output logic [25:2] mem_addr,
	output logic [31:0] mem_wdata,
	output logic  [3:0] mem_be,
	input  logic        mem_ack,

	output logic  [1:0] loaded,
	output logic        profile_match,
	output logic        nem4
);
	localparam logic [26:0] CHIP_BYTES = 27'h080_0000;
	wire is_cs0 = ioctl_index[5:0] == 6'd3;
	wire is_cs1 = ioctl_index[5:0] == 6'd4;
	wire in_range = ioctl_addr < (CHIP_BYTES << 1);
	wire protected_word = is_cs1 && preserve_c &&
	                      ioctl_addr >= (CHIP_BYTES >> 1) && ioctl_addr < CHIP_BYTES;

	logic dl_q, too_large, took_shared;
	logic [1:0] chip;
	logic [26:0] last_addr;
	logic second_pair;

	wire one_chip = last_addr == CHIP_BYTES - 27'd2;
	wire two_chips = last_addr == (CHIP_BYTES << 1) - 27'd2;
	assign profile_match = nem4 == second_pair;

	// ------------------------------------------------------------------
	// The scrambler: plain = scr_mix(c) ^ scr_pad(byte address), where bit
	// i of scr_mix is c[i] ^ c[j(i)] (bit 11 has no partner).
	// One line a plaintext bit, as the rows of tools/nos_scramble.py's TABLE
	// and model/hw/ngage_scramble.h (the loader bench compares them).
	// ------------------------------------------------------------------
	function automatic logic [15:0] scr_mix(input logic [15:0] c);
		return c ^ {c[3], c[10], c[2], c[14], 1'b0, c[0], c[13], c[6],
		            c[5], c[11], c[15], c[1], c[8], c[6], c[9], c[8]};
	endfunction
	function automatic logic [15:0] scr_pad(input logic [21:0] a);
		logic [15:0] p;
		p[0]  =        (^(a & 22'h020102)) ^ (a[4]  & a[10]) ^ (a[8]  & a[17]);
		p[1]  =                              (a[3]  & a[13]) ^ (a[9]  & a[17]);
		p[2]  =        (^(a & 22'h102628)) ^ (a[9]  & a[10]) ^ (a[5]  & a[13]);
		p[3]  = 1'b1 ^ (^(a & 22'h040008)) ^ (a[11] & a[12]) ^ (a[5]  & a[14]);
		p[4]  =        (^(a & 22'h004C84)) ^ (a[7]  & a[11]) ^ (a[10] & a[14]);
		p[5]  = 1'b1 ^ (^(a & 22'h240188)) ^ (a[3]  & a[8])  ^ (a[7]  & a[18]);
		p[6]  = 1'b1 ^ (^(a & 22'h041042)) ^ (a[6]  & a[12]) ^ (a[4]  & a[15]);
		p[7]  = 1'b1 ^ (^(a & 22'h010802)) ^ (a[2]  & a[5])  ^ (a[11] & a[16]);
		p[8]  = 1'b1 ^ (^(a & 22'h202204)) ^ (a[9]  & a[13]) ^ (a[7]  & a[16]);
		p[9]  =        (^(a & 22'h088012)) ^ (a[4]  & a[15]) ^ (a[8]  & a[16]);
		p[10] =        (^(a & 22'h002280)) ^ (a[5]  & a[11]) ^ (a[7]  & a[13]);
		p[11] = 1'b1 ^ (^(a & 22'h084980));
		p[12] = 1'b1 ^ (^(a & 22'h008122)) ^ (a[3]  & a[6])  ^ (a[8]  & a[15]);
		p[13] = 1'b1 ^ (^(a & 22'h001004)) ^ (a[6]  & a[11]);
		p[14] =        (^(a & 22'h000006)) ^ (a[4]  & a[15]) ^ (a[6]  & a[16]);
		p[15] =        (^(a & 22'h100444)) ^ (a[6]  & a[10]) ^ (a[12] & a[17]);
		return p;
	endfunction

	logic [31:0] hdr_first, hdr_end;
	logic        scr_on;
	logic [11:0] scr_lo;                    // first 4 KB page
	logic [12:0] scr_hi;                    // the page after the last

	// ------------------------------------------------------------------
	// A halfword from hps_io: taken, decoded over two clocks, written.
	// ioctl_wait holds the next one off meanwhile.
	// ------------------------------------------------------------------
	logic        got = 1'b0, decoded = 1'b0;
	logic        w_cs0, w_scr;
	logic [23:1] w_addr;
	logic [15:0] w_data, w_pad;

	assign ioctl_wait = got || decoded || mem_req;

	always_ff @(posedge clk) begin
		scr_on <= hdr_first[11:0] == 12'd0 && hdr_end[11:0] == 12'd0 && hdr_first < hdr_end &&
		          hdr_first != 32'd0 && hdr_end <= {5'd0, CHIP_BYTES << 1};
		scr_lo <= hdr_first[23:12];
		scr_hi <= hdr_end[24:12];

		got     <= 1'b0;
		decoded <= got;
		if (got) begin
			w_scr <= w_cs0 && scr_on && w_addr[23:12] >= scr_lo && {1'b0, w_addr[23:12]} < scr_hi;
			w_pad <= scr_pad({w_addr[21:1], 1'b0});
			if (w_cs0) begin
				case ({w_addr, 1'b0})
					24'h174: hdr_first[15:0]  <= w_data;
					24'h176: hdr_first[31:16] <= w_data;
					24'h178: hdr_end[15:0]    <= w_data;
					24'h17A: hdr_end[31:16]   <= w_data;
					default: ;
				endcase
			end
		end
		if (decoded) begin
			mem_req   <= 1'b1;
			// CS0 at 0x2000000; F4's first 8 MB at 0x3000000, its second at 0x2800000
			mem_addr  <= {1'b1, !w_cs0 && !w_addr[23], w_addr[23:2]};
			mem_wdata <= {2{w_scr ? scr_mix(w_data) ^ w_pad : w_data}};
			mem_be    <= w_addr[1] ? 4'b1100 : 4'b0011;
		end
		if (mem_ack) mem_req <= 1'b0;

		dl_q <= ioctl_download;
		size_error <= 1'b0;

		if (ioctl_download && !dl_q) begin
			chip <= {is_cs1, is_cs0};
			loaded <= loaded & ~{is_cs1, is_cs0};
			last_addr <= '1;
			too_large <= 1'b0;
			took_shared <= 1'b0;
			if (is_cs0) begin
				hdr_first <= '1;
				hdr_end   <= '1;
			end
		end
		if (ioctl_download && ioctl_wr) begin
			last_addr <= ioctl_addr;
			if (!in_range) too_large <= 1'b1;
			if (in_range && !protected_word) begin
				got    <= 1'b1;
				w_cs0  <= is_cs0;
				w_addr <= ioctl_addr[23:1];
				w_data <= ioctl_dout;
				if (ioctl_addr[23]) took_shared <= 1'b1;
			end
		end
		if (!ioctl_download && dl_q) begin
			if (!too_large && (one_chip || two_chips)) begin
				loaded <= loaded | chip;
				if (chip[0]) begin
					nem4 <= one_chip;
					size_error <= loaded[1] && one_chip != second_pair;
				end else begin
					second_pair <= two_chips;
					size_error <= loaded[0] && nem4 != two_chips;
				end
			end else size_error <= 1'b1;
			// the other file's data in the shared 8 MB is gone
			if (took_shared && chip[0] && second_pair) loaded[1] <= 1'b0;
			if (took_shared && chip[1] && !nem4)       loaded[0] <= 1'b0;
		end

		if (reset) begin
			got <= 1'b0;
			decoded <= 1'b0;
			mem_req <= 1'b0;
			loaded <= 2'b00;
			nem4 <= 1'b0;
			second_pair <= 1'b0;
			dl_q <= 1'b0;
		end
	end
endmodule
