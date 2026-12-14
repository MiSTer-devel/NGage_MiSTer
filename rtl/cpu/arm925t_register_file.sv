//
// (C)2016-2024 Revanth Kamaraj (krevanth) <revanth91kamaraj@gmail.com>
//
//
// This program is free software; you can redistribute it and/or
// modify it under the terms of the GNU General Public License
// as published by the Free Software Foundation; either version 3
// of the License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program; if not, write to the Free Software
// Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA
// 02110-1301, USA.
//
// Part of the N-Gage QD core's ARM925T (rtl/cpu). Derived from ZAP's
// zap_register_file.sv; the changes made for this core are marked "ARM925T:"
// and are listed in rtl/cpu/NOTICE and docs/CPU.md.
//
// ARM925T: D1 presents each candidate RAM row independently of stalls.
// Only the registered tag decides whether to use that row or keep
// the previous value. In either case, newer writes have priority.
// Each of the three write ports has one bank with four synchronous
// read replicas. The owner table picks the most recent bank. Bypass
// both the staged write and the one reaching RAM on the read edge
// to preserve the architectural write timing and C > B > A priority.
module arm925t_register_file
(
        // Clock and reset.
        input logic              i_clk,
        input logic              i_reset,

        // Write enable.
        input logic              i_wen,

        // Write address. Note that _c does not need write enable.
        input logic  [39:0]      i_wr_addr_c,   // 1-Hot address.

        input logic [5:0] i_wr_index_a, i_wr_index_b,

        // Write data.
        input logic  [31:0]      i_wr_data_a,
        input logic  [31:0]      i_wr_data_b,
        input logic  [31:0]      i_wr_data_c,

        // D1's candidate rows and D2's registered addresses.
        input logic [3:0][5:0] i_rd_row,
        input logic  [5:0]       i_rd_addr_a,
        input logic  [5:0]       i_rd_addr_b,
        input logic  [5:0]       i_rd_addr_c,
        input logic  [5:0]       i_rd_addr_d,

        // Read data for the registered addresses.
        output logic  [31:0]      o_rd_data_a,
        output logic  [31:0]      o_rd_data_b,
        output logic  [31:0]      o_rd_data_c,
        output logic  [31:0]      o_rd_data_d
);

if (1) begin : g_write_ff

// Each writer owns a bank. Four replicas per bank provide four reads.
// Reset invalidates only the owner table. RAM contents need no reset.
(* dont_retime, ramstyle="logic" *) logic [39:0][1:0] latest;

(* dont_retime *) logic [3:0][5:0] ram_index;
(* dont_retime *) logic [3:0][31:0] previous_value;
logic [3:0][31:0] read_value;
wire [3:0][5:0] read_index={i_rd_addr_d,i_rd_addr_c,i_rd_addr_b,i_rd_addr_a};
always_ff @(posedge i_clk)begin
        ram_index<=i_rd_row;
        if(i_reset)previous_value<=0;
        else previous_value<=read_value;
end
// synthesis translate_off
logic [3:0][5:0] prior_index;
always @(posedge i_clk) begin
        prior_index<=read_index;
        if(!i_reset)for(int n=0;n<4;n++)
                assert (read_index[n]==ram_index[n] || read_index[n]==prior_index[n])
                        else $fatal(1,"Unprobed register read on port %0d",n);
end
// synthesis translate_on
(* dont_retime *) logic [31:0] held_data_a, held_data_b, held_data_c;
// The read bypass compares the read address with each held write's binary
// index (a 6-bit compare beside the storage read) instead of selecting the
// held one-hot mask's bit with a 40-way mux. Port C arrives one-hot.
(* dont_retime *) logic [5:0] held_index_a, held_index_b, held_index_c;
(* dont_retime *) logic held_any_a, held_any_b, held_any_c;
// Which register each held write names, from its index and its flag. Until
// 2026-11-16 the one-hot masks were registers of their own, ports A and B
// gated by i_wen: eighty flip-flops behind the write enable, which hangs on
// the data cache's answer in the same clock and crossed the core to reach
// them (77 failing endpoints at seed 5, to -1.5 ns). The flag and the index
// say the same, and only the two flags are left behind i_wen.
logic [39:0] held_a, held_b, held_c;
always_comb for (int r = 0; r < 40; r++) begin
        held_a[r] = held_any_a && held_index_a == 6'(r);
        held_b[r] = held_any_b && held_index_b == 6'(r);
        held_c[r] = held_any_c && held_index_c == 6'(r);
end
// Read the owner and check for same-edge writes at the same time as
// the RAMs read the candidate row. Their OLD_DATA output and this owner
// are both from before the committing writes. A discarded read needs
// neither result, since previous_value already captured those writes.
// Start the owner lookup with just the low four row bits.
// The registered high bits choose one of the three groups while
// the synchronous RAMs present their data.
(* dont_retime *) logic [3:0][2:0][1:0] group_owner;
(* dont_retime *) logic [3:0][2:0] collision;
(* dont_retime *) logic [2:0][31:0] committed_data;
always_ff @(posedge i_clk)begin
        committed_data<={held_data_c,held_data_b,held_data_a};
        if(i_reset)begin
                group_owner<='1;
                collision<=0;
        end else for(int port=0;port<4;port++)begin
                group_owner[port][0]<=latest[{2'b00,i_rd_row[port][3:0]}];
                group_owner[port][1]<=latest[{2'b01,i_rd_row[port][3:0]}];
                group_owner[port][2]<=latest[{3'b100,i_rd_row[port][2:0]}];
                collision[port][0]<=held_any_a&&held_index_a==i_rd_row[port];
                collision[port][1]<=held_any_b&&held_index_b==i_rd_row[port];
                collision[port][2]<=held_any_c&&held_index_c==i_rd_row[port];
        end
end

function automatic [5:0] onehot_index (input logic [39:0] m);
        onehot_index = 6'd0;
        for (int r = 0; r < 40; r++) if (m[r]) onehot_index = onehot_index | 6'(r);
endfunction

always_ff @ ( posedge i_clk )
begin
        if ( i_reset )
        begin
                // Owner 3 denotes an unwritten register.
                latest <= '1;
                held_any_a <= 0; held_any_b <= 0; held_any_c <= 0;
                held_index_a <= 0; held_index_b <= 0; held_index_c <= 0;
                held_data_a <= 0; held_data_b <= 0; held_data_c <= 0;
        end
        else
        begin
                held_data_a <= i_wr_data_a; held_data_b <= i_wr_data_b; held_data_c <= i_wr_data_c;
                held_any_a <= i_wen && (i_wr_index_a < 40); held_any_b <= i_wen && (i_wr_index_b < 40); held_any_c <= |i_wr_addr_c;
                held_index_a <= i_wr_index_a; held_index_b <= i_wr_index_b;
                held_index_c <= onehot_index(i_wr_addr_c);
                for (int r = 0; r < 40; r++)
                        if (held_a[r] || held_b[r] || held_c[r]) begin
                                latest[r] <= held_c[r] ? 2'd2 : held_b[r] ? 2'd1 : 2'd0;
                        end
        end
end

for(genvar port=0;port<4;port++)begin : g_read
        wire [31:0] bank_a_q,bank_b_q,bank_c_q;
        arm925t_ram_bytes #(.BYTES(4),.DEPTH(64)) ram_a (
                .i_clk(i_clk),.i_clken(1'b1),.i_wr_en({4{held_any_a}}),
                .i_wr_addr(held_index_a),.i_wr_data(held_data_a),
                .i_rd_addr(i_rd_row[port]),.o_rd_data(bank_a_q));
        arm925t_ram_bytes #(.BYTES(4),.DEPTH(64)) ram_b (
                .i_clk(i_clk),.i_clken(1'b1),.i_wr_en({4{held_any_b}}),
                .i_wr_addr(held_index_b),.i_wr_data(held_data_b),
                .i_rd_addr(i_rd_row[port]),.o_rd_data(bank_b_q));
        arm925t_ram_bytes #(.BYTES(4),.DEPTH(64)) ram_c (
                .i_clk(i_clk),.i_clken(1'b1),.i_wr_en({4{held_any_c}}),
                .i_wr_addr(held_index_c),.i_wr_data(held_data_c),
                .i_rd_addr(i_rd_row[port]),.o_rd_data(bank_c_q));
        logic [1:0] read_bank;
        always_comb begin
                casez(ram_index[port][5:3])
                        3'b00?:read_bank=group_owner[port][0];
                        3'b01?:read_bank=group_owner[port][1];
                        3'b100:read_bank=group_owner[port][2];
                        default:read_bank=2'b11;
                endcase
                case(read_bank)
                        0:read_value[port]=bank_a_q;
                        1:read_value[port]=bank_b_q;
                        2:read_value[port]=bank_c_q;
                        default:read_value[port]=0;
                endcase
                for(int writer=0;writer<3;writer++)
                        if(collision[port][writer])read_value[port]=committed_data[writer];
                if(read_index[port]!=ram_index[port])read_value[port]=previous_value[port];
                if(held_any_a&&held_index_a==read_index[port])read_value[port]=held_data_a;
                if(held_any_b&&held_index_b==read_index[port])read_value[port]=held_data_b;
                if(held_any_c&&held_index_c==read_index[port])read_value[port]=held_data_c;
        end
end
assign {o_rd_data_d,o_rd_data_c,o_rd_data_b,o_rd_data_a}=read_value;

end

endmodule

// ----------------------------------------------------------------------------
// EOF
// ----------------------------------------------------------------------------
