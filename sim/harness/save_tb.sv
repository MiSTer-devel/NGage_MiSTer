// SPDX-License-Identifier: GPL-2.0-or-later
// Bench top for sim/harness/save_main.cpp: the memory system (ngage_mem) with
// flash_save as its one MiSTer-side user, wired as in NGage.sv (the memory
// system is held in reset while a mounted image loads). The C++ side plays
// the CPU's Wishbone master, the SDRAM chip and hps_io's SD slot for the
// save file.
module save_tb #(
	parameter bit PMM = 0
) (
	input  logic         clk,
	input  logic         nem4,
	input  logic         por,          // power-on reset (flash_save)
	input  logic         reset,        // core reset
	input  logic         sdram_init,
	output logic         sdram_ready,

	input  logic         wb_cyc,
	input  logic         wb_stb,
	input  logic         wb_we,
	input  logic [31:0]  wb_adr,
	input  logic [31:0]  wb_dat_i,
	input  logic [3:0]   wb_sel,
	input  logic [2:0]   wb_cti,
	input  logic [1:0]   wb_bte,
	output logic         wb_ack,
	output logic         wb_err,
	output logic [31:0]  wb_dat_o,

	output logic         sdram_cke,
	output logic         sdram_cs_n,
	output logic         sdram_ras_n,
	output logic         sdram_cas_n,
	output logic         sdram_we_n,
	output logic [1:0]   sdram_ba,
	output logic [12:0]  sdram_a,
	output logic         sdram_dqml,
	output logic         sdram_dqmh,
	output logic [15:0]  sdram_dq_o,
	output logic [15:0]  sdram_dq_oe,
	input  logic [15:0]  sdram_dq_i,

	input  logic         img_mounted,
	input  logic         img_readonly,
	input  logic [63:0]  img_size,
	output logic [31:0]  sd_lba,
	output logic [5:0]   sd_blk_cnt,
	output logic         sd_rd,
	output logic         sd_wr,
	input  logic         sd_ack,
	input  logic [12:0]  sd_buff_addr,
	input  logic [15:0]  sd_buff_dout,
	output logic [15:0]  sd_buff_din,
	input  logic         sd_buff_wr,

	input  logic         detach,
	input  logic         save_now,
	output logic         loading,
	output logic         saving_on,
	output logic         unsaved,
	output logic         present,
	output logic         active,
	output logic [1:0]   note,

	// what the bench watches
	output logic         mark,
	output logic [13:0]  mark_blk,
	output logic         rd_ack,       // a word read for the write-back
	output logic [25:2]  rd_addr,
	output logic         chip_write    // a chip's write is on its way to the SDRAM
);

	localparam int BLOCK_BITS = PMM ? 7 : 13;
	logic        mem_req, mem_we, mem_ack;
	logic [25:2] mem_addr;
	logic [31:0] mem_wdata, mem_rdata;
	logic        c_mark, pmm_mark;
	logic [13:0] c_mark_blk;
	logic [6:0]  pmm_mark_blk;
	assign rd_ack = mem_ack && !mem_we;
	assign rd_addr = mem_addr;
	assign chip_write = mem.st_req && mem.st_we && !mem.flash_store.own_host;
	assign mark = PMM ? pmm_mark : c_mark;
	assign mark_blk = PMM ? {7'd0, pmm_mark_blk} : c_mark_blk;

	logic        unused_ack;
	ngage_mem #(
		.HOSTS(2), .FLASH_PROGRAM_CLKS(40), .FLASH_SECTOR_ERASE_CLKS(3000), .FLASH_ERASE_WINDOW_CLKS(200)
	) mem (
		.clk(clk),
		.reset(reset || loading || !sdram_ready),
		.sdram_init(sdram_init),
		.sdram_ready(sdram_ready),
		.flash_rst_n(1'b1),
		.nem4(nem4), .pmm_overlay(PMM && present),
		.wb_cyc(wb_cyc), .wb_stb(wb_stb), .wb_we(wb_we), .wb_adr(wb_adr), .wb_dat_i(wb_dat_i),
		.wb_sel(wb_sel), .wb_cti(wb_cti), .wb_bte(wb_bte), .wb_ack(wb_ack), .wb_err(wb_err), .wb_dat_o(wb_dat_o),
		.wb_no_late_error(),
		.dma_cyc(1'b0), .dma_stb(1'b0), .dma_we(1'b0), .dma_adr(32'd0), .dma_dat_i(32'd0), .dma_sel(4'd0),
		.dma_ack(), .dma_err(), .dma_dat_o(),
		.mdi_req(1'b0), .mdi_we(1'b0), .mdi_word(8'd0), .mdi_wdata(32'd0), .mdi_be(4'd0),
		.mdi_ack(), .mdi_err(), .mdi_rdata(),
		.p_sel(), .p_we(), .p_addr(), .p_wdata(), .p_be(), .p_rdata(32'd0), .p_wait(1'b0),
		.unmapped(),
		.host_req({1'b0, mem_req}), .host_we({1'b0, mem_we}), .host_addr({24'd0, mem_addr}),
		.host_wdata({32'd0, mem_wdata}), .host_be(8'h0F), .host_ack({unused_ack, mem_ack}), .host_rdata(mem_rdata),
		.save_mark(c_mark), .save_mark_blk(c_mark_blk), .pmm_mark(pmm_mark), .pmm_mark_blk(pmm_mark_blk),
		.c_blank(),
		.sdram_cke(sdram_cke), .sdram_cs_n(sdram_cs_n), .sdram_ras_n(sdram_ras_n), .sdram_cas_n(sdram_cas_n),
		.sdram_we_n(sdram_we_n), .sdram_ba(sdram_ba), .sdram_a(sdram_a), .sdram_dqml(sdram_dqml),
		.sdram_dqmh(sdram_dqmh), .sdram_dq_o(sdram_dq_o), .sdram_dq_oe(sdram_dq_oe), .sdram_dq_i(sdram_dq_i)
	);

	flash_save #(.BLOCK_BITS(BLOCK_BITS),
	             .BASE_ADDR(PMM ? 26'h3FF_0000 : 26'h340_0000), .LEGACY_FULL_IMAGE(!PMM)) save (
		.clk(clk),
		.reset(por),
		.img_mounted(img_mounted), .img_readonly(img_readonly), .img_size(img_size),
		.sd_lba(sd_lba), .sd_blk_cnt(sd_blk_cnt), .sd_rd(sd_rd), .sd_wr(sd_wr), .sd_ack(sd_ack),
		.sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_din(sd_buff_din), .sd_buff_wr(sd_buff_wr),
		.mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_wdata(mem_wdata),
		.mem_ack(mem_ack), .mem_rdata(mem_rdata),
		.mark(mark && (PMM || mark_blk[13])), .mark_blk(mark_blk[BLOCK_BITS-1:0]),
		.detach(detach), .save_now(save_now),
		.loading(loading), .saving_on(saving_on), .unsaved(unsaved), .present(present), .active(active), .note(note)
	);

endmodule
