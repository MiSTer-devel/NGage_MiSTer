// SPDX-License-Identifier: GPL-2.0-or-later
//
// The N-Gage QD's memory system behind the CPU's Wishbone master and the DMA
// controller's (rtl/upp/upp_dma.sv), which wb_arb2 takes in turns:
//   upp_bus      the UPP_WD2 map (flash, EMIF registers, SDRAM, on-chip RAM,
//                the peripheral register bus)
//   nor_flash    QD CS0 and CS1, or three 8 MiB NEM-4 dies
//   flash_store  the chips' own accesses to their arrays, and the MiSTer
//                side's: the images the OSD loads, the save files, the date
//   sdram        the MiSTer module's SDRAM: guest main RAM, private banks and
//                the flash images (64 MB; the map is below)
// The peripheral register bus leaves this module for the UPP peripheral
// models (rtl/upp/upp_periph.sv); the DMA master port comes back from them.
//
// Clocks and resets: one clock (clk_sys). sdram_init restarts the SDRAM's
// power-up (tie it to the power-on reset only: the guest's RAM and the flash
// images survive a core reset). reset holds the bus and the flash chips; hold
// it while sdram_ready is low and while an image loads. flash_rst_n is the
// chips' RP# pin.
//
// The module's byte addresses:
//   0x0000000  main RAM, 16 MB
//   0x1000000  on-chip RAM and the MDI rings
//   0x2000000  flash (rtl/mem/flash_store.sv has the parts)
module ngage_mem #(
	parameter int CLK_HZ                  = 104_000_000,
	parameter int HOSTS                   = 4,       // MiSTer-side users of the flash images
	// the flash chips' busy times (nor_flash's defaults)
	parameter int FLASH_PROGRAM_CLKS      = CLK_HZ / 100_000,      // 10 us
	parameter int FLASH_SECTOR_ERASE_CLKS = CLK_HZ / 10 * 7,       // 0.7 s
	parameter int FLASH_ERASE_WINDOW_CLKS = CLK_HZ / 20_000        // 50 us
) (
	input  logic         clk,
	input  logic         reset,
	input  logic         sdram_init,
	output logic         sdram_ready,
	input  logic         flash_rst_n,
	input  logic         nem4,
	input  logic         pmm_overlay,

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
	output logic         wb_no_late_error, // meaningful only with this master's ACK
	output logic [31:0]  wb_dat_o,
	output logic         dbg_dma_owner,

	// the DMA controller: Wishbone B3 classic single beats
	input  logic         dma_cyc,
	input  logic         dma_stb,
	input  logic         dma_we,
	input  logic [31:0]  dma_adr,
	input  logic [31:0]  dma_dat_i,
	input  logic [3:0]   dma_sel,
	output logic         dma_ack,
	output logic         dma_err,
	output logic [31:0]  dma_dat_o,

	// The MDI peer accesses only its SDRAM-backed ring payloads.
	input  logic         mdi_req,
	input  logic         mdi_we,
	input  logic [7:0]   mdi_word,
	input  logic [31:0]  mdi_wdata,
	input  logic [3:0]   mdi_be,
	output logic         mdi_ack,
	output logic         mdi_err,
	output logic [31:0]  mdi_rdata,

	output logic         p_sel,
	output logic         p_we,
	output logic [27:0]  p_addr,
	output logic [31:0]  p_wdata,
	output logic [3:0]   p_be,
	input  logic [31:0]  p_rdata,
	input  logic         p_wait,

`ifdef NGAGE_DEBUG
	output logic         unmapped,
`endif

	// The MiSTer side's accesses to the flash images (rtl/mem/flash_store.sv)
	input  logic [HOSTS-1:0]       host_req,
	input  logic [HOSTS-1:0]       host_we,
	input  logic [HOSTS-1:0][25:2] host_addr,
	input  logic [HOSTS-1:0][31:0] host_wdata,
	input  logic [HOSTS-1:0][3:0]  host_be,
	output logic [HOSTS-1:0]       host_ack,
	output logic [31:0]            host_rdata,

	// 512-byte blocks the guest has written
	output logic         save_mark,
	output logic [13:0]  save_mark_blk,
	output logic         pmm_mark,
	output logic [6:0]   pmm_mark_blk,
	output logic         c_blank,       // CS1's C: area starts erased (HLE 0x0C1F0104)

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
	input  logic [15:0]  sdram_dq_i
);

	// flash chips: bus side from upp_bus, array side to flash_store
	logic        fl0_req, fl0_we, fl0_ack, fl0_array, fl1_req, fl1_we, fl1_ack, fl1_array;
	logic        fl2_req, fl2_we, fl2_ack, fl2_array;
	logic [22:0] fl0_addr;
	logic [21:0] fl1_addr, fl2_addr;
	logic [15:0] fl0_wdata, fl0_rdata, fl1_wdata, fl1_rdata, fl2_wdata, fl2_rdata;
	logic [2:0]       m_req, m_we, m_ack;
	logic [22:0]      m0_addr;
	logic [21:0]      m1_addr, m2_addr;
	logic [2:0][15:0] m_wdata;
	logic [15:0]      m_rdata;

	// SDRAM controller port
	logic         sdr_req, sdr_we, sdr_line, sdr_pair, sdr_busy, sdr_rvalid, sdr_rsecond, sdr_rdrop;
	logic [25:2]  sdr_addr;
	logic [127:0] sdr_wdata;
	logic [15:0]  sdr_wbe;
	logic [1:0]   sdr_rword;
	logic [31:0]  sdr_rdata;
	// ... and its second port, flash_store's
	logic         st_req, st_we, st_ack;
	logic [25:2]  st_addr;
	logic [31:0]  st_wdata;
	logic [3:0]   st_be;

	// the masters onto the bus
	logic        b_cyc, b_stb, b_we, b_ack, b_err, b_idle;
	logic [31:0] b_adr, b_dat_w, b_dat_r;
	logic [3:0]  b_sel;
	logic [2:0]  b_cti;
	logic [1:0]  b_bte;

	logic        dev_cyc, dev_stb, dev_we, dev_ack, dev_err;
	logic [31:0] dev_adr, dev_wdata;
	logic [3:0]  dev_sel;

	// The device grant may change while the CPU owns the outer arbiter.
	// While a device owns the bus, wait for the same beat boundary as the CPU.
	wb_arb2 device_arb (
		.clk(clk), .reset(reset), .dbg_m1_owner(),
		.m0_cyc(dma_cyc), .m0_stb(dma_stb), .m0_we(dma_we),
		.m0_adr(dma_adr), .m0_dat(dma_dat_i), .m0_sel(dma_sel),
		.m0_cti(3'b111), .m0_bte(2'b00), .m0_ack(dma_ack), .m0_err(dma_err),
		.m1_cyc(mdi_req), .m1_stb(mdi_req), .m1_we(mdi_we),
		.m1_adr({22'h030400, mdi_word, 2'b00}), .m1_dat(mdi_wdata), .m1_sel(mdi_be), // 0x0C100000
		.m1_ack(mdi_ack), .m1_err(mdi_err),
		.s_cyc(dev_cyc), .s_stb(dev_stb), .s_we(dev_we),
		.s_adr(dev_adr), .s_dat(dev_wdata), .s_sel(dev_sel), .s_cti(), .s_bte(),
		.s_ack(dev_ack), .s_err(dev_err), .s_idle(!dbg_dma_owner || b_idle)
	);

	// Device requests are single beats held through ACK or ERR. Request
	// the CPU bus immediately, capturing the selected DMA or MDI payload
	// while we wait for the grant. If already granted, take one clock
	// to capture it. Never replay the just-answered beat on the next edge.
	logic        dev_ready = 1'b0;
	logic        dev_we_q;
	logic [31:0] dev_adr_q, dev_wdata_q;
	logic [3:0]  dev_sel_q;

	always_ff @(posedge clk) begin
		dev_ready   <= !reset && dev_cyc && dev_stb && !dev_ack && !dev_err;
		dev_we_q    <= dev_we;
		dev_adr_q   <= dev_adr;
		dev_wdata_q <= dev_wdata;
		dev_sel_q   <= dev_sel;
	end

	// synthesis translate_off
	always @(posedge clk) if (!reset && dev_ready) begin
		if (dbg_dma_owner)
			assert (dev_cyc && dev_stb) else $fatal(1, "Granted device withdrew its request");
	end
	always @(posedge clk) if (!reset && dev_ready && dev_cyc && dev_stb) begin
		assert ({dev_we_q, dev_adr_q, dev_sel_q} == {dev_we, dev_adr, dev_sel})
			else $fatal(1, "device request changed before response");
		if (dev_we) assert (dev_wdata_q == dev_wdata)
			else $fatal(1, "device write data changed before response");
	end
	// synthesis translate_on

	wb_arb2 arb (
		.dbg_m1_owner(dbg_dma_owner),
		.clk(clk),
		.reset(reset),
		.m0_cyc(wb_cyc), .m0_stb(wb_stb), .m0_we(wb_we), .m0_adr(wb_adr), .m0_dat(wb_dat_i),
		.m0_sel(wb_sel), .m0_cti(wb_cti), .m0_bte(wb_bte), .m0_ack(wb_ack), .m0_err(wb_err),
		.m1_cyc(dev_cyc), .m1_stb(dev_ready), .m1_we(dev_we_q),
		.m1_adr(dev_adr_q), .m1_dat(dev_wdata_q), .m1_sel(dev_sel_q), .m1_ack(dev_ack), .m1_err(dev_err),
		.s_cyc(b_cyc), .s_stb(b_stb), .s_we(b_we), .s_adr(b_adr), .s_dat(b_dat_w), .s_sel(b_sel),
		.s_cti(b_cti), .s_bte(b_bte), .s_ack(b_ack), .s_err(b_err), .s_idle(b_idle)
	);

	assign wb_dat_o  = b_dat_r;
	assign dma_dat_o = b_dat_r;
	assign mdi_rdata = b_dat_r;

	// The outer arbiter needs the live request for its next grant.
	// Each device presents one beat and holds it until ACK or ERR.
	// Start that beat from the same register as its address and data.
	// A CPU burst keeps CYC independent of STB between beats.
	wire bus_cycle = dbg_dma_owner ? dev_ready : wb_cyc;
	// synthesis translate_off
	always @(posedge clk) if (!reset) begin
		assert ((bus_cycle && b_stb) == (b_cyc && b_stb && (!dbg_dma_owner || dev_stb)))
			else $fatal(1, "Device beat changed at arbitration");
		if (dbg_dma_owner && !b_idle)
			assert (bus_cycle == b_cyc || b_ack || b_err)
				else $fatal(1, "Device cycle changed while busy");
	end
	// synthesis translate_on

	// One shared slot boundary for UPP and the three x16 NOR interfaces.
	// Keep it running across reset so two enables are always three clocks apart.
	// The count is 0, 1, 2. Its high bit drives the enable directly.
	(* preserve, dont_retime, maxfan = 32 *) logic [1:0] flash_phase = 2'd0;
	wire flash_ce = flash_phase[1];
	always_ff @(posedge clk)
		flash_phase <= flash_ce ? 2'd0 : flash_phase + 2'd1;

	upp_bus bus (
		.flash_ce(flash_ce),
		.clk(clk),
		.nem4(nem4),
		.pmm_overlay(pmm_overlay),
		.reset(reset),
		.wb_cyc(bus_cycle), .wb_stb(b_stb), .wb_we(b_we), .wb_adr(b_adr), .wb_dat_i(b_dat_w),
		.wb_sel(b_sel), .wb_cti(b_cti), .wb_bte(b_bte), .wb_ack(b_ack), .wb_err(b_err), .wb_dat_o(b_dat_r),
		.wb_no_late_error(wb_no_late_error),
        .decode_cpu_adr(wb_adr), .decode_dma_adr(dev_adr_q),
        .decode_dma_owner(dbg_dma_owner),
		.fl0_req(fl0_req), .fl0_we(fl0_we), .fl0_addr(fl0_addr), .fl0_wdata(fl0_wdata), .fl0_rdata(fl0_rdata), .fl0_ack(fl0_ack),
		.fl0_array(fl0_array),
		.fl1_req(fl1_req), .fl1_we(fl1_we), .fl1_addr(fl1_addr), .fl1_wdata(fl1_wdata), .fl1_rdata(fl1_rdata), .fl1_ack(fl1_ack),
		.fl1_array(fl1_array),
		.fl2_req(fl2_req), .fl2_we(fl2_we), .fl2_addr(fl2_addr), .fl2_wdata(fl2_wdata), .fl2_rdata(fl2_rdata), .fl2_ack(fl2_ack),
		.fl2_array(fl2_array),
		.sdr_req(sdr_req), .sdr_we(sdr_we), .sdr_line(sdr_line), .sdr_pair(sdr_pair), .sdr_addr(sdr_addr), .sdr_wdata(sdr_wdata),
		.sdr_wbe(sdr_wbe), .sdr_busy(sdr_busy), .sdr_ready(sdram_ready), .sdr_rvalid(sdr_rvalid), .sdr_rword(sdr_rword), .sdr_rsecond(sdr_rsecond), .sdr_rdrop(sdr_rdrop),
		.sdr_rdata(sdr_rdata),
		.p_sel(p_sel), .p_we(p_we), .p_addr(p_addr), .p_wdata(p_wdata), .p_be(p_be), .p_rdata(p_rdata), .p_wait(p_wait),
`ifdef NGAGE_DEBUG
		.unmapped(unmapped),
`endif
		.idle(b_idle)
	);

	nor_flash #(.AW(23), .DEVICE_ID(16'h22F8), .CLK_HZ(CLK_HZ),
		.PROGRAM_CLKS(FLASH_PROGRAM_CLKS), .SECTOR_ERASE_CLKS(FLASH_SECTOR_ERASE_CLKS),
		.ERASE_WINDOW_CLKS(FLASH_ERASE_WINDOW_CLKS)) flash_cs0 (
		.c_blank(1'b0),
		.nem4(nem4),
		.clk(clk),
		.reset(reset),
		.flash_ce(flash_ce),
		.rst_n(flash_rst_n),
		.bus_req(fl0_req),
		.bus_we(fl0_we),
		.bus_addr({nem4 || fl0_addr[22], fl0_addr[21:0]}),
		.bus_wdata(fl0_wdata),
		.bus_rdata(fl0_rdata),
		.bus_ack(fl0_ack),
		.bus_array(fl0_array),
		.mem_req(m_req[0]),
		.mem_we(m_we[0]),
		.mem_addr(m0_addr),
		.mem_wdata(m_wdata[0]),
		.mem_rdata(m_rdata),
		.mem_ack(m_ack[0]),
		.busy()
	);

	nor_flash #(.AW(22), .DEVICE_ID(16'h22FA), .NEM4_C_DRIVE(1'b1), .CLK_HZ(CLK_HZ),
		.PROGRAM_CLKS(FLASH_PROGRAM_CLKS), .SECTOR_ERASE_CLKS(FLASH_SECTOR_ERASE_CLKS),
		.ERASE_WINDOW_CLKS(FLASH_ERASE_WINDOW_CLKS)) flash_cs1 (
		.c_blank(c_blank),
		.nem4(nem4),
		.clk(clk),
		.reset(reset),
		.flash_ce(flash_ce),
		.rst_n(flash_rst_n),
		.bus_req(fl1_req),
		.bus_we(fl1_we),
		.bus_addr(fl1_addr),
		.bus_wdata(fl1_wdata),
		.bus_rdata(fl1_rdata),
		.bus_ack(fl1_ack),
		.bus_array(fl1_array),
		.mem_req(m_req[1]),
		.mem_we(m_we[1]),
		.mem_addr(m1_addr),
		.mem_wdata(m_wdata[1]),
		.mem_rdata(m_rdata),
		.mem_ack(m_ack[1]),
		.busy()
	);
	nor_flash #(.AW(22), .DEVICE_ID(16'h22FA), .CLK_HZ(CLK_HZ),
		.PROGRAM_CLKS(FLASH_PROGRAM_CLKS), .SECTOR_ERASE_CLKS(FLASH_SECTOR_ERASE_CLKS),
		.ERASE_WINDOW_CLKS(FLASH_ERASE_WINDOW_CLKS)) flash_cs2 (
		.c_blank(1'b0),
		.nem4(nem4),
		.clk(clk),
		.reset(reset || !nem4),
		.flash_ce(flash_ce),
		.rst_n(flash_rst_n),
		.bus_req(fl2_req),
		.bus_we(fl2_we),
		.bus_addr(fl2_addr),
		.bus_wdata(fl2_wdata),
		.bus_rdata(fl2_rdata),
		.bus_ack(fl2_ack),
		.bus_array(fl2_array),
		.mem_req(m_req[2]),
		.mem_we(m_we[2]),
		.mem_addr(m2_addr),
		.mem_wdata(m_wdata[2]),
		.mem_rdata(m_rdata),
		.mem_ack(m_ack[2]),
		.busy()
	);

	flash_store #(.HOSTS(HOSTS)) flash_store (
		.clk(clk),
		.reset(reset),
		.nem4(nem4),
		.pmm_overlay(pmm_overlay),
		.chip_req(m_req), .chip_we(m_we), .cs0_addr(m0_addr), .cs1_addr(m1_addr), .cs2_addr(m2_addr),
		.chip_wdata(m_wdata), .chip_rdata(m_rdata), .chip_ack(m_ack),
		.host_req(host_req), .host_we(host_we), .host_addr(host_addr), .host_wdata(host_wdata), .host_be(host_be),
		.host_rdata(host_rdata), .host_ack(host_ack),
		.mark(save_mark), .mark_blk(save_mark_blk), .pmm_mark(pmm_mark), .pmm_mark_blk(pmm_mark_blk),
		.c_blank(c_blank),
		.sdr_req(st_req), .sdr_we(st_we), .sdr_addr(st_addr), .sdr_wdata(st_wdata), .sdr_be(st_be),
		.sdr_ack(st_ack), .sdr_rdata(sdr_rdata)
	);

	sdram #(.CLK_HZ(CLK_HZ)) sdram (
		.clk(clk),
		.init(sdram_init),
		.ready(sdram_ready),
		.req(sdr_req),
		.busy(sdr_busy),
		.we(sdr_we),
		.line(sdr_line),
		.pair(sdr_pair),
		.addr(sdr_addr),
		.wdata(sdr_wdata),
		.wbe(sdr_wbe),
		.rvalid(sdr_rvalid),
		.rword(sdr_rword),
		.rsecond(sdr_rsecond),
		.rdrop(sdr_rdrop),
		.rdata(sdr_rdata),
		.b_req(st_req),
		.b_we(st_we),
		.b_addr(st_addr),
		.b_wdata(st_wdata),
		.b_be(st_be),
		.b_ack(st_ack),
		.sdram_cke(sdram_cke),
		.sdram_cs_n(sdram_cs_n),
		.sdram_ras_n(sdram_ras_n),
		.sdram_cas_n(sdram_cas_n),
		.sdram_we_n(sdram_we_n),
		.sdram_ba(sdram_ba),
		.sdram_a(sdram_a),
		.sdram_dqml(sdram_dqml),
		.sdram_dqmh(sdram_dqmh),
		.sdram_dq_o(sdram_dq_o),
		.sdram_dq_oe(sdram_dq_oe),
		.sdram_dq_i(sdram_dq_i)
	);

endmodule
