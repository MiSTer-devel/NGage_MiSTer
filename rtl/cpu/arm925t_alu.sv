// SPDX-License-Identifier: GPL-3.0-or-later
// ARM data processing operation numbers are instruction bits [24:21].
// Flags are NZCV. This leaf produces candidate flags; its caller controls
// architectural writes, including condition failure and SPSR restoration.
// FAST_Z: Z without the adder or the result mux. a+b+cin is zero (mod 2^32)
// exactly when every bit's carry-in equals a^b at that bit, and the carry
// out of a zero-sum bit is a|b: (a^b) == {a[30:0]|b[30:0], cin}. Each bit
// is one function of a, b and their lower neighbours, then one AND tree.
// Logical N and Z come from the logical result itself, never the adder.
module arm925t_alu  (
    input  logic [31:0] i_a,
    input  logic [31:0] i_b,
    input  logic [3:0]  i_op,
    input  logic [3:0]  i_flags,
    input  logic        i_shift_carry,
    output logic [31:0] o_result, o_sum,
    output logic [3:0]  o_flags
);
    logic inv_a, inv_b, cin, arithmetic;
    logic [31:0] a, b;
    logic [32:0] sum;
    wire unused = &{1'b0, i_flags[3:2]};
    assign inv_a = i_op == 4'h3 || i_op == 4'h7; // RSB/RSC
    assign inv_b = i_op == 4'h2 || i_op == 4'h6 || i_op == 4'ha;
    assign cin = (i_op == 4'h5 || i_op == 4'h6 || i_op == 4'h7) ?
                 i_flags[1] : (inv_a || inv_b);
    assign a = i_a ^ {32{inv_a}};
    assign b = i_b ^ {32{inv_b}};
    assign sum = {1'b0, a} + {1'b0, b} + {32'd0, cin};
    // Each logical bit is a four-entry truth table addressed by {A,B}.
    // Decode the operation once, independently of the forwarded operands.
    logic [3:0] truth;
    logic [31:0] logic_result;
    always_comb begin
        arithmetic = 0;
        case (i_op)
            4'h0, 4'h8: truth = 4'b1000; // AND, TST
            4'h1, 4'h9: truth = 4'b0110; // EOR, TEQ
            4'hc: truth = 4'b1110; // ORR
            4'hd: truth = 4'b1010; // MOV
            4'he: truth = 4'b0100; // BIC
            4'hf: truth = 4'b0101; // MVN
            default: begin truth = 0; arithmetic = 1; end
        endcase
    end
    genvar n;
    generate
    for(n=0;n<32;n++)begin : g_bit
        assign logic_result[n]=truth[{i_a[n],i_b[n]}];
    end
    endgenerate
    wire arith_zero = (a ^ b) == {a[30:0] | b[30:0], cin};
    assign o_sum = sum[31:0];
    assign o_result = arithmetic ? o_sum : logic_result;
    always_comb begin
        o_flags = {logic_result[31], logic_result == 0, i_shift_carry, i_flags[0]};
        if (arithmetic) begin
            // Arithmetic NZ does not need to wait for the logical/result mux.
            o_flags[3:2] = {sum[31], arith_zero};
            o_flags[1] = sum[32];
            o_flags[0] = (a[31] == b[31]) && (a[31] != sum[31]);
        end
    end
endmodule
