// SPDX-License-Identifier: GPL-2.0-or-later
// Two independent reads of one sector bitmap. The erase engine can
// scan while the bus reads status from another sector. Duplicate the
// small memory for these reads and keep a single set of write inputs.
module nor_sector_ram #(
	parameter int AW = 5,
	parameter bit DEFAULT_BIT = 0
) (
	input logic clk,
	input logic wr,
	input logic [AW-1:0] wr_addr,
	input logic [15:0] wr_data,
	input logic [(1<<AW)-1:0] valid,
	input logic [AW-1:0] bus_addr, scan_addr,
	output logic [15:0] bus_data, scan_data
);
	// A row becomes visible on the write edge. Forward both the
	// active RAM write and the one just committed. The valid bits
	// outside the RAM take precedence, including on a reset.
	logic pending, committed;
	logic [AW-1:0] pending_addr, committed_addr;
	logic [15:0] pending_data, committed_data;
	always_ff @(posedge clk) begin
		pending <= wr;
		pending_addr <= wr_addr;
		pending_data <= wr_data;
		committed <= pending;
		committed_addr <= pending_addr;
		committed_data <= pending_data;
	end

	wire [1:0][15:0] result;
	genvar p;
	generate
		for (p = 0; p < 2; p = p + 1) begin : g_read
			wire [AW-1:0] addr = p == 0 ? bus_addr : scan_addr;
			wire [15:0] stored;
			altdpram #(.width(16), .widthad(AW), .numwords(1<<AW),
				.intended_device_family("Cyclone V"), .ram_block_type("MLAB"),
				.indata_reg("INCLOCK"), .wraddress_reg("INCLOCK"), .wrcontrol_reg("INCLOCK"),
				.rdaddress_reg("UNREGISTERED"), .rdcontrol_reg("UNREGISTERED"), .outdata_reg("UNREGISTERED"),
				.indata_aclr("OFF"), .wraddress_aclr("OFF"), .wrcontrol_aclr("OFF"),
				.rdaddress_aclr("OFF"), .rdcontrol_aclr("OFF"), .outdata_aclr("OFF"), .outdata_sclr("OFF"),
				.read_during_write_mode_mixed_ports("DONT_CARE")) rows (
				.inclock(clk), .inclocken(1'b1), .outclock(1'b0), .outclocken(1'b1),
				.aclr(1'b0), .sclr(1'b0), .wren(pending), .rden(1'b1), .byteena(1'b1),
				.wraddressstall(1'b0), .rdaddressstall(1'b0),
				.wraddress(pending_addr), .data(pending_data), .rdaddress(addr), .q(stored));
			assign result[p] = !valid[addr] ? {16{DEFAULT_BIT}} :
			                   pending && pending_addr == addr ? pending_data :
			                   committed && committed_addr == addr ? committed_data : stored;
		end
	endgenerate
	assign {scan_data, bus_data} = result;
endmodule
