// SPDX-License-Identifier: GPL-3.0-or-later
// One 32-bit ROR network, with parallel masks/fill/carry for all ARM shifts.
// o_preserve lets A use its ordered flags instead of sending A flags through S.
// o_rrx lets A insert its latest C into bit 31 after the S/A boundary.
// PRE_ROT: i_rot is the rotate amount, already negated for LSL by the
// stage before (SHIFT_PRE); no adder precedes the rotation.
module arm925t_rotate  (
    input logic [31:0] i_value,
    input logic [7:0] i_amount,
    input logic [1:0] i_type,
    input logic [4:0] i_rot,
    input logic i_register, i_carry,
    output logic [31:0] o_value,
    output logic o_carry, o_preserve, o_rrx
);
    wire [31:0] stage[0:4];
    assign stage[0]=i_value;
    genvar sa_rot_stage, sa_rot_bit;
    generate
    for(sa_rot_stage=0;sa_rot_stage<4;sa_rot_stage++)begin:g_rotate
        for(sa_rot_bit=0;sa_rot_bit<32;sa_rot_bit++)begin:g_bit
            assign stage[sa_rot_stage+1][sa_rot_bit]=i_rot[sa_rot_stage]?stage[sa_rot_stage][(sa_rot_bit+(1<<sa_rot_stage))%32]:stage[sa_rot_stage][sa_rot_bit];
        end
    end
    endgenerate
    wire [31:0] left_mask=32'hffffffff<<i_amount[4:0];
    wire [31:0] right_mask=32'hffffffff>>i_amount[4:0];
    // Prepare the output mask in parallel with the barrel shifter.
    // Immediate LSR/ASR #0 encode #32. A zero register shift keeps
    // the value and flags. RRX takes C through the late flag path.
    wire zero = i_amount == 0;
    wire full = (zero && !i_register) || (|i_amount[7:5]);
    logic [31:0] mask;
    always_comb begin
        case (i_type)
            0: mask = (|i_amount[7:5]) ? '0 : left_mask;
            1,2: mask = full ? '0 : right_mask;
            default: mask = o_rrx ? '0 : '1;
        endcase
    end
    assign o_rrx = i_type == 3 && zero && !i_register;
    assign o_preserve = zero && (i_register || i_type == 0);
    // Fold the final half-word swap into the two masks. Each bit
    // selects its straight or swapped input with the fill in parallel.
    wire [31:0] straight = mask & {32{!i_rot[4]}};
    wire [31:0] swap = mask & {32{i_rot[4]}};
    wire [31:0] fill = ({32{i_type == 2 && i_value[31]}} & ~mask) |
                       ({32{o_rrx}} & {i_carry,i_value[31:1]});
    assign o_value = (stage[4] & straight) |
                     ({stage[4][15:0],stage[4][31:16]} & swap) | fill;

    // The shifted-out bit is the low end for LSL and the high
    // end for LSR/ASR/ROR. Decode boundary shifts separately.
    wire take_rot = !o_preserve && !o_rrx && (!full || i_type==3);
    wire take_low = take_rot && i_type==0;
    wire take_high = take_rot && i_type!=0;
    wire take_zero = o_rrx || (i_type==0 && i_amount==32);
    wire take_sign = !o_preserve && i_type!=3 && full &&
                     (i_type==2 || zero || (i_type==1 && i_amount==32));
    assign o_carry = (o_preserve && i_carry) ||
                     (take_zero && i_value[0]) || (take_sign && i_value[31]) ||
                     (take_low && !i_rot[4] && stage[4][0]) ||
                     (take_low && i_rot[4] && stage[4][16]) ||
                     (take_high && !i_rot[4] && stage[4][31]) ||
                     (take_high && i_rot[4] && stage[4][15]);
endmodule
