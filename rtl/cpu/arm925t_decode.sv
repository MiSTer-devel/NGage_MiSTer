// SPDX-License-Identifier: GPL-3.0-or-later
// The pipeline's D1/D2 stages, including the registers at the S entrance. ARMv4T class and
// physical register mapping follow arm925t_functions.svh
// (ZAP copyright 2016-2024 Revanth Kamaraj). No execution or forwarding here.
// The names below label parts of these stages; comments here and in the
// project's log (docs/PROGRESS-LOG.md) use them.
// THUMB_HALF: the fetch queue already moved a Thumb pc[1] halfword down
// (arm925t_fetch); every other use of i_word is ARM-only.
// SHIFT_PRE: S's shifter controls (type, immediate amount, the rotate amount
// negated for LSL, the register flag) are worked out here from D2's record
// and registered beside issued, so S's rotator starts at flops.
// PAYLOAD_FREE: the D1 queue's and D2's wide payload enables leave out
// the kill (W's flush, D2's own redirect). A free queue slot is written
// whenever one exists, and D2's record loads whenever it would load
// without the kill; the valid bits, the counts and the redirect state
// still see the kill, so a killed load is never valid, and D2's record
// is kept whenever it stays valid.
// REDIRECT_PAYLOAD (from codex/arm9v2-c4): D2's direct-branch redirect
// payload loads on every edge, selected by whether D2's record redirects;
// the transfer grant and branch decision are registered separately.
// WT_TAGS: the same-edge write-through compares D2's tags with W's binary
// write tags (registers) and ANDs W's late write enable at the end,
// instead of selecting the one-hot write masks' bits after completion.
// PREFIX_FREE: prefix_target loads while D2 holds a BL prefix, not on S's
// acceptance (step): it is read only once D2 no longer holds it.
// PAYLOAD_NORESET: D2's record and the S-entry payload (issued, values and
// the registers loaded with them) are not cleared by reset; reset loads
// them on their usual enables instead, so each enable is the load
// condition alone rather than load-or-reset. Their valid bits still reset,
// and nothing reads a payload while its valid bit is clear.
// D2_BANKS: the inactive bank captures the packet, target and offsets
// on every edge. A load flips the owner. The dependency tags and masks
// stay in one bank. Block stepping uses a separate set of registers.
module arm925t_decode  (
    input logic i_clk, i_reset, i_flush,
    input logic i_serial_continue,
    input logic [3:0] i_block_flags,
    input logic i_block_flags_stable,
    input logic i_valid,
    output logic o_ready,
    input logic [31:0] i_pc, i_word,
    input logic i_thumb, i_fault,
    input logic [4:0] i_mode,
    input logic i_predicted, i_pred_hit,
    input logic [31:0] i_pred_target,
    input logic [1:0] i_pred_state, i_pred_kind,
    input logic [2:0] i_ras_pointer,
    input logic [3:0] i_ras_count,
    // These are registered W/scoreboard producers, not live cache responses.
    input logic i_wen,
    input logic [6:0] i_wr_tag_c,   // {valid, fill destination}
    input logic [6:0] i_locked, // valid and the background load tag
    // At most four pending destination lanes (S and A). Compare directly;
    // do not decode a destination mask and index it back by each source.
    input logic [3:0][5:0] i_early_tag,
    input logic [3:0] i_early_valid,
    input logic [31:0] i_wr_data_a, i_wr_data_b, i_wr_data_c,
    input logic [5:0] i_wr_tag_a, i_wr_tag_b,   // WT_TAGS: W's write tags (16: none)
    input logic i_wr_pair,                     // WT_TAGS: port B writes
    input logic [3:0][31:0] i_rf_value,
    output logic [3:0][5:0] o_rf_tag, o_rf_row,
    input logic [5:0][5:0] i_load_tag,
    input logic [5:0] i_load_valid,i_load_speculate,
    input logic i_w_load_hit,
    output logic [3:0] o_pending,
    input logic [5:0] i_return_next_tag,
    output logic [3:0] o_return_match,
    // Producer 0's tag; producer 1's matches come from the forwarding-tag
    // candidates.
    input logic i_a_finish,
    output logic o_load_wait,o_writer_check,o_writer_m,
    // Tags/eligibility of the producers that will exist after this edge.
    input logic [1:0][1:0][5:0] i_forward_tag, i_advance_tag,
    input logic i_forward_advance,
    input logic [1:0] i_forward_new,
    input logic i_advance_live,
    input logic [1:0][1:0] i_forward_write,
    input logic [1:0] i_forward_load,   // M load on {advance, stay}
    (* dont_retime *) output logic [3:0][4:0] o_forward_grant,
    (* dont_retime *) output logic [3:0][1:0][1:0] o_forward_match,
    output logic [3:0] o_early,
    // The S-entry instruction writes a register it also reads (ldr r2,[r2],
    // add r2,r2,#4). D2's WAW check lets it pass an older pending load of
    // that register; such a writer must not take an unaccepted W short hit.
    output logic o_self_dep,
    input logic i_ready,
    input logic i_ready_payload,   // i_ready without the terms that also flush decode
    output logic o_valid,
    output logic [31:0] o_pc, o_instruction, o_pc_base, o_next_pc,
    output logic [15:0] o_raw,
    output logic [4:0] o_mode,
    output logic o_thumb, o_fault, o_force_align, o_reg_shift,
    output logic [3:0][1:0] o_tag_class,   // {tag is the PSR, tag is the PC} per source, beside issued
    output logic [18:0] o_shift_pre,   // SHIFT_PRE: {type, amount, rotate amount, register};
                                       // [18:16] operand 1 immediate / PC / PSR (OP1_PRE)
    output logic [3:0] o_kind, o_condition,
    output logic [3:0][5:0] o_tag,
    output logic [3:0] o_used,
    output logic [3:0][31:0] o_value,
    output logic [1:0][5:0] o_dest,
    output logic [1:0] o_writes,
    output logic o_first, o_last,
    output logic [4:0] o_reg_count,
    output logic signed [7:0] o_offset, o_writeback_offset,
    output logic [3:0] o_transfer_reg,
    output logic [31:0] o_branch_target,
    output logic o_direct, o_match_taken, o_match_fallthrough,
    output logic o_predicted, o_pred_hit,
    output logic [31:0] o_pred_target,
    output logic [1:0] o_pred_state, o_pred_kind,
    output logic [2:0] o_ras_pointer,
    output logic [3:0] o_ras_count,
    output logic o_hazard,
    // All redirect fields are registers at the D2/S edge. Older i_flush wins.
    output logic [2:0] o_held,   // WALK_GATE (arm925t_core): instructions in decode's queue, D2 and its output
    output logic o_redirect, o_redirect_thumb,
    output logic [31:0] o_redirect_target, o_redirect_link,
    output logic [2:0] o_redirect_pointer,
    output logic [3:0] o_redirect_count,
    output logic [1:0] o_redirect_action
);
    localparam logic [3:0] K_DP=0, K_MRS=1, K_MSR=2, K_BRANCH=3,
        K_BX=4, K_MEM=5, K_BLOCK=6, K_CP=7, K_UND=8, K_SWI=9,
        K_BL_PREFIX=10, K_BL_SUFFIX=11, K_SWP=12, K_MUL=13, K_MULL=14;
    typedef struct packed {
        logic [31:0] pc, ins, pc_base, next_pc, pred_target;
        logic [15:0] raw, list, rest;
        logic [4:0] mode, nregs;
        logic [3:0] first;
        logic thumb, fault, und, align_pc, half_branch, paired;
        logic predicted, pred_hit;
        logic [1:0] pred_state, pred_kind;
        logic [2:0] ras_pointer;
        logic [3:0] ras_count;
    } packet_t;
    typedef struct packed {
        packet_t p;
        logic [3:0] kind, condition;
        logic [3:0][5:0] tag;
        logic [3:0] used,early;
        logic [1:0][5:0] dest;
        logic [1:0] writes;
        logic [31:0] target;
        logic direct, reg_shift, first, last;
        logic [4:0] left;
        logic [15:0] remaining;
        logic [3:0] transfer_reg;
        logic signed [7:0] offset, wb_offset;
    } decoded_t;
    typedef struct packed {
        logic thumb;
        logic [31:0] target, link;
        logic [2:0] pointer;
        logic [3:0] count;
        logic [1:0] action;
    } redirect_t;
    // Each candidate gets its own register. A wrong target comparison
    // now drives only validity. The existing age bit selects the packet
    // after the edge, including its link and return stack checkpoint.
    (* dont_retime *) logic redirect_grant,redirect_request,redirect_in_d2;
    wire redirect_valid=redirect_request&&redirect_grant;
    (* dont_retime *) redirect_t admit_redirect,issue_redirect;
    redirect_t redirect_ff;
    assign redirect_ff=redirect_in_d2?admit_redirect:issue_redirect;
    (* dont_retime, ramstyle = "logic" *) packet_t d1[0:1];
    (* dont_retime *) logic tail;
    (* dont_retime *) logic [1:0] head_select;
    (* dont_retime *) logic [1:0] count;
    (* dont_retime *) logic d2_valid, out_valid;
    (* dont_retime *) decoded_t d2_q, issued;
    decoded_t d2;
    // One committed source tag per port. Both the scoreboard and
    // register file use this register, including during held reads.
    (* dont_retime, maxfan = 32 *) logic [3:0][5:0] read_tag;
    assign o_rf_tag=read_tag;
    typedef struct packed {
        packet_t p;
        logic [31:0] target;
        logic [3:0] condition;
        logic reg_shift;
        logic signed [7:0] offset, wb_offset;
    } fields_t;
    (* dont_retime *) fields_t d2_bank [0:1];
    (* dont_retime, maxfan = 32 *) logic d2_owner;
    fields_t fields;
    decoded_t decoded;
    assign fields=d2_bank[d2_owner];
    always_ff @(posedge i_clk) begin
        d2_bank[!d2_owner]<={decoded.p,decoded.target,decoded.condition,
            decoded.reg_shift,decoded.offset,decoded.wb_offset};
    end
    // The count and offset start in the packet. Keep the residual
    // register list in D2 from the first beat, with the bank mode
    // alongside it. The fourth read does not depend on d2_owner.
    logic [4:0] block_mode;
    logic [4:0] block_left;
    logic [3:0] block_reg;
    logic signed [7:0] block_offset;
    always_comb begin
        d2=d2_q;
        d2.tag=read_tag;
        d2.p=fields.p;
        d2.target=fields.target;
        d2.condition=fields.condition;
        d2.reg_shift=fields.reg_shift;
        d2.wb_offset=fields.wb_offset;
        d2.offset=d2_q.first ? fields.offset : block_offset;
        d2.left=d2_q.first ? fields.p.nregs : block_left;
        d2.transfer_reg=d2_q.first ? fields.p.first : block_reg;
    end
    (* dont_retime *) logic [3:0][31:0] values;
    (* dont_retime *) logic [3:0][3:0] write_through_match;
    (* dont_retime *) logic [2:0][31:0] write_through_data;
    (* dont_retime *) logic matches_taken, matches_fallthrough;
    (* dont_retime *) logic previous_prefix, prefix_valid;
    (* dont_retime *) logic [31:0] previous_next_pc, prefix_target;
    packet_t incoming, front;
    logic [34:0] expanded;
    logic thumb_und, thumb_align;
    logic [15:0] reg_list, next_remaining;
    logic [3:0] next_register;
    logic [31:0] suffix_base;
    logic [4:0] transfer_mode;
    logic [3:0][31:0] raw_values;
    logic pop, accept, step, kill_younger, taken_match, fallthrough_match;
    logic [3:0] early_used;
    logic load_hazard;
    (* dont_retime *) logic fenced;
    logic unused;
    assign unused = &{1'b0, expanded[33:32], issued.left, issued.remaining, i_rf_value};

    // Three small truth tables and a carry-save reduction avoid four serial
    // carry-propagating population-count additions after the queue mux.
    function automatic [2:0] count6(input logic [5:0] v);
        case (v)
            6'd0:count6=3'd0;
            6'd1:count6=3'd1;
            6'd2:count6=3'd1;
            6'd3:count6=3'd2;
            6'd4:count6=3'd1;
            6'd5:count6=3'd2;
            6'd6:count6=3'd2;
            6'd7:count6=3'd3;
            6'd8:count6=3'd1;
            6'd9:count6=3'd2;
            6'd10:count6=3'd2;
            6'd11:count6=3'd3;
            6'd12:count6=3'd2;
            6'd13:count6=3'd3;
            6'd14:count6=3'd3;
            6'd15:count6=3'd4;
            6'd16:count6=3'd1;
            6'd17:count6=3'd2;
            6'd18:count6=3'd2;
            6'd19:count6=3'd3;
            6'd20:count6=3'd2;
            6'd21:count6=3'd3;
            6'd22:count6=3'd3;
            6'd23:count6=3'd4;
            6'd24:count6=3'd2;
            6'd25:count6=3'd3;
            6'd26:count6=3'd3;
            6'd27:count6=3'd4;
            6'd28:count6=3'd3;
            6'd29:count6=3'd4;
            6'd30:count6=3'd4;
            6'd31:count6=3'd5;
            6'd32:count6=3'd1;
            6'd33:count6=3'd2;
            6'd34:count6=3'd2;
            6'd35:count6=3'd3;
            6'd36:count6=3'd2;
            6'd37:count6=3'd3;
            6'd38:count6=3'd3;
            6'd39:count6=3'd4;
            6'd40:count6=3'd2;
            6'd41:count6=3'd3;
            6'd42:count6=3'd3;
            6'd43:count6=3'd4;
            6'd44:count6=3'd3;
            6'd45:count6=3'd4;
            6'd46:count6=3'd4;
            6'd47:count6=3'd5;
            6'd48:count6=3'd2;
            6'd49:count6=3'd3;
            6'd50:count6=3'd3;
            6'd51:count6=3'd4;
            6'd52:count6=3'd3;
            6'd53:count6=3'd4;
            6'd54:count6=3'd4;
            6'd55:count6=3'd5;
            6'd56:count6=3'd3;
            6'd57:count6=3'd4;
            6'd58:count6=3'd4;
            6'd59:count6=3'd5;
            6'd60:count6=3'd4;
            6'd61:count6=3'd5;
            6'd62:count6=3'd5;
            6'd63:count6=3'd6;
        endcase
    endfunction
    function automatic [4:0] popcount16(input logic [15:0] v);
        logic [2:0] a,b,c,ones,twos;
        a=count6(v[5:0]);b=count6(v[11:6]);c=count6({2'b0,v[15:12]});
        ones=a^b^c;twos=(a&b)|(a&c)|(b&c);
        return {2'b0,ones}+{1'b0,twos,1'b0};
    endfunction
    function automatic [15:0] clear_first(input logic [15:0] v);
        logic [15:0] result;
        for (int n=0;n<16;n++) result[n]=v[n] && |(v & (16'hffff >> (16-n)));
        return result;
    endfunction
    // Bit 15 is implied when the lower fifteen are zero. Empty lists are
    // classified as undefined before this index can name a transfer.
    function automatic [3:0] first16(input logic [14:0] v);
        logic [3:0] r; logic [6:0] b; logic [2:0] q;
        r[3]=!(|v[7:0]); b=r[3]?v[14:8]:v[6:0];
        r[2]=!(|b[3:0]); q=r[2]?b[6:4]:b[2:0];
        r[1]=!(|q[1:0]);
        r[0]=!(r[1]?q[2]:q[0]); return r;
    endfunction
    function automatic [5:0] bank(input logic [4:0] r, mode);
        logic [5:0] result;
        result={1'b0,r};
        if (r==27) begin
            case (mode)
                5'h11:result=35; 5'h12:result=36; 5'h13:result=37;
                5'h1b:result=38; 5'h17:result=39; default:result=17;
            endcase
        end else if (r>=8 && r<=14 && mode==5'h11) result={1'b0,r}+6'd10;
        else if (r==13 || r==14) begin
            case (mode)
                5'h12:result={1'b0,r}+6'd12; 5'h13:result={1'b0,r}+6'd14;
                5'h1b:result={1'b0,r}+6'd16; 5'h17:result={1'b0,r}+6'd18;
                default:;
            endcase
        end
        return result;
    endfunction
    // ARM encodings are disjoint. Combine the class bits directly,
    // using UND as the default so reserved words need no priority mux.
    // The exception cases for empty lists, signed stores and user
    // CP15 accesses qualify the individual terms before encoding.
    function automatic [3:0] arm_kind(input logic [31:0] ins, input logic user_mode);
        logic [3:0] bits;
        bits=({4{ins[27:24]==4'hf}} & (K_SWI^K_UND)) |
            ({4{ins[27:25]==3'b101}} & (K_BRANCH^K_UND)) |
            ({4{ins[27:25]==3'b100&&(|ins[15:0])}} & (K_BLOCK^K_UND)) |
            ({4{ins[27:26]==2'b01&&!(ins[25]&&ins[4])}} & (K_MEM^K_UND)) |
            ({4{(ins&32'h0fc000f0)==32'h00000090}} & (K_MUL^K_UND)) |
            ({4{(ins&32'h0f8000f0)==32'h00800090}} & (K_MULL^K_UND)) |
            ({4{(ins&32'h0fb00ff0)==32'h01000090}} & (K_SWP^K_UND)) |
            ({4{(ins&32'h0ffffff0)==32'h012fff10}} & (K_BX^K_UND)) |
            ({4{(ins&32'h0fbf0fff)==32'h010f0000}} & (K_MRS^K_UND)) |
            ({4{(ins&32'h0fb0fff0)==32'h0120f000||(ins&32'h0fb0f000)==32'h0320f000}} & (K_MSR^K_UND)) |
            ({4{ins[27:24]==4'he&&ins[4]&&ins[11:8]==4'hf&&!user_mode}} & (K_CP^K_UND)) |
            ({4{ins[27:25]==0&&ins[7]&&ins[4]&&ins[6:5]!=0&&(ins[20]||!ins[6])}} & (K_MEM^K_UND)) |
            ({4{ins[27:26]==0&&!(ins[7]&&ins[4]&&!ins[25])&&(ins[20]||ins[24:23]!=2'b10)}} & (K_DP^K_UND));
        return K_UND^(bits&{4{ins[31:28]!=4'hf}});
    endfunction

    // Reference for the direct ARM and Thumb classifier checks.
    // synthesis translate_off
    function automatic [3:0] classify(input logic [31:0] ins,
        input logic [4:0] raw_class, input logic thumb, und, user_mode, empty_list);
        logic [3:0] k;
        k=K_UND;
        if (ins[27:24]==4'hf) k=K_SWI;
        else if (ins[27:25]==3'b101) k=K_BRANCH;
        else if (ins[27:25]==3'b100) k=K_BLOCK;
        else if (ins[27:26]==2'b01 && !(ins[25]&&ins[4])) k=K_MEM;
        else if ((ins&32'h0fc000f0)==32'h00000090) k=K_MUL;
        else if ((ins&32'h0f8000f0)==32'h00800090) k=K_MULL;
        else if ((ins&32'h0fb00ff0)==32'h01000090) k=K_SWP;
        else if ((ins&32'h0ffffff0)==32'h012fff10) k=K_BX;
        else if ((ins&32'h0fbf0fff)==32'h010f0000) k=K_MRS;
        else if ((ins&32'h0fb0fff0)==32'h0120f000 || (ins&32'h0fb0f000)==32'h0320f000) k=K_MSR;
        else if (ins[27:24]==4'he && ins[4] && ins[11:8]==4'hf) k=user_mode?K_UND:K_CP;
        else if (ins[27:25]==0 && ins[7] && ins[4] && ins[6:5]!=0) k=K_MEM;
        else if (ins[27:26]==0 && !(ins[7]&&ins[4]&&!ins[25]) && !(!ins[20]&&ins[24:23]==2'b10)) k=K_DP;
        if (thumb && raw_class==5'b11110) k=K_BL_PREFIX;
        if (thumb && raw_class==5'b11111) k=K_BL_SUFFIX;
        if (und || (!thumb&&ins[31:28]==4'hf) ||
            (k==K_MEM&&ins[27:26]==0&&!ins[20]&&ins[6]) ||
            (thumb&&raw_class==5'b11101) || (k==K_BLOCK&&empty_list)) k=K_UND;
        return k;
    endfunction
    // synthesis translate_on

    // A suffix is kept as its own architectural record. Paired target
    // optimization uses the dedicated prefix register, not Thumb expansion.
    arm925t_mode_decoder u_thumb (
        .i_instruction(i_word),.i_instruction_valid(1'b1),.i_offset(11'd0),
        .i_prev_prefix(1'b0),.i_irq(1'b0),.i_fiq(1'b0),.i_cpsr_ff_t(i_thumb),
        .o_instruction(expanded),.o_und(thumb_und),.o_force32_align(thumb_align),
        .o_instruction_valid(),.o_irq(),.o_fiq()
    );
    // A byte-aligned logical MOV can forward Rm as late as the ALU
    // without a second barrel shifter or a path to the flags.
    /* verilator lint_off UNUSEDSIGNAL */
    function automatic logic byte_move(input logic [31:0] ins);
        return ins[27:20]==8'h1a && ins[11:10]!=0 && ins[9:6]==0 && !ins[4] &&
            ins[15:12]!=4'd15 && ins[3:0]!=4'd15;
    endfunction
    /* verilator lint_on UNUSEDSIGNAL */
    always_comb begin
        // List extraction is parallel to Thumb expansion, not downstream of it.
        reg_list=i_word[15:0];
        if (i_thumb) begin
            reg_list={8'd0,i_word[7:0]};
            if ((i_word[15:0]&16'hf600)==16'hb400 && i_word[8]) begin
                if (i_word[11]) reg_list[15]=1; else reg_list[14]=1;
            end
        end
        incoming=packet_t'(0);
        incoming.pc=i_pc; incoming.ins=expanded[31:0]; incoming.raw=i_word[15:0];
        incoming.pc_base=i_pc+(i_thumb?32'd4:32'd8);
        incoming.next_pc=i_pc+(i_thumb?32'd2:32'd4);
        incoming.mode=i_mode;incoming.thumb=i_thumb;incoming.fault=i_fault;
        incoming.und=thumb_und;incoming.align_pc=thumb_align;incoming.half_branch=expanded[34];
        incoming.list=reg_list;incoming.rest=clear_first(reg_list);
        incoming.nregs=popcount16(reg_list);incoming.first=first16(reg_list[14:0]);
        incoming.paired=previous_prefix && i_thumb && i_pc==previous_next_pc;
        incoming.predicted=i_predicted;incoming.pred_hit=i_pred_hit;incoming.pred_target=i_pred_target;
        incoming.pred_state=i_pred_state;incoming.pred_kind=i_pred_kind;
        incoming.ras_pointer=i_ras_pointer;incoming.ras_count=i_ras_count;
    end
    // Classify the raw Thumb halfword beside u_thumb. Waiting for the
    // expanded instruction here puts both decoders on the path into D1.
    function automatic [3:0] thumb_kind(input logic [15:0] op);
        logic [3:0] k;
        k=K_UND;
        case (op[15:12])
            4'h0,4'h1,4'h2,4'h3,4'ha: k=K_DP;
            4'h4: begin
                if (op[11]) k=K_MEM;                     // PC-relative load
                else if (op[11:6]==6'b001101) k=K_MUL;
                else if (op[11:8]==4'h7 && op[2:0]==0)
                    k=op[7] ? K_UND : K_BX;              // no BLX on ARMv4T
                else k=K_DP;
            end
            4'h5,4'h6,4'h7,4'h8,4'h9: k=K_MEM;
            4'hb: begin
                if (op[11:8]==0) k=K_DP;                 // adjust SP
                else if (op[10:9]==2'b10 && op[8:0]!=0) k=K_BLOCK;
            end
            4'hc: if (op[7:0]!=0) k=K_BLOCK;
            4'hd: begin
                if (op[11:8]==4'hf) k=K_SWI;
                else if (op[11:8]!=4'he) k=K_BRANCH;
            end
            4'he: if (!op[11]) k=K_BRANCH;
            4'hf: k=op[11] ? K_BL_SUFFIX : K_BL_PREFIX;
        endcase
        return k;
    endfunction

    // ARM already arrives in its final encoding. Capture the selected
    // class with the same slot and enable as the packet, including stalls.
    wire [3:0] incoming_kind = i_thumb ? thumb_kind(i_word[15:0]) :
        arm_kind(i_word,i_mode==5'h10);
    (* dont_retime *) logic [3:0] d1_kind[0:1];
    assign front=(d1[0]&{$bits(packet_t){head_select[0]}})|
                 (d1[1]&{$bits(packet_t){head_select[1]}});
    // Complete sums in parallel; instruction classification only selects a
    // finished target and never selects the operands of its carry chain.
    (* keep *) wire [31:0] arm_target=front.pc_base+{{6{front.ins[23]}},front.ins[23:0],2'b0};
    (* keep *) wire [31:0] thumb_target=front.pc_base+{{7{front.ins[23]}},front.ins[23:0],1'b0};
    (* keep *) wire [31:0] prefix_sum=front.pc_base+{{9{front.raw[10]}},front.raw[10:0],12'd0};
    (* keep *) wire [31:0] suffix_sum=suffix_base+{20'd0,front.raw[10:0],1'b0};
    // A failed conditional LDM or STM has no transfers. Keep its first
    // issue for the usual condition, fault and interrupt checks. Suppress
    // the remaining beats only when the flags cannot change before A:
    // no flag refresh or serial fence and each older slot is empty or
    // another block transfer. Retry at the next beat if the producing
    // instruction is still in flight. Leave PC and PSR forms alone.
    function automatic logic block_fails(input logic [3:0] cond, input logic [3:0] f);
        logic base;
        case(cond[3:1])
            0:base=f[2];
            1:base=f[1];
            2:base=f[3];
            3:base=f[0];
            4:base=f[1]&&!f[2];
            5:base=f[3]==f[0];
            6:base=!f[2]&&f[3]==f[0];
            default:base=1;
        endcase
        block_fails=cond[3:1]!=7&&base==cond[0];
    endfunction
    wire stable_flags=i_block_flags_stable&&!fenced&&(!out_valid||issued.kind==K_BLOCK);
    wire end_front=stable_flags&&(!d2_valid||d2.kind==K_BLOCK)&&!front.ins[22]&&!front.ins[15]&&
        block_fails(front.ins[31:28],i_block_flags);
    wire end_next=stable_flags&&!d2.p.ins[22]&&!d2.p.ins[15]&&
        block_fails(d2.p.ins[31:28],i_block_flags);

    always_comb begin
        decoded=decoded_t'(0);decoded.p=front;
        decoded.kind=(d1_kind[0]&{4{head_select[0]}})|(d1_kind[1]&{4{head_select[1]}});
        decoded.condition=front.ins[31:28];
        if (decoded.kind==K_BL_PREFIX || decoded.kind==K_BL_SUFFIX ||
            (front.thumb&&decoded.kind==K_UND) || (!front.thumb&&front.ins[31:28]==4'hf)) decoded.condition=4'he;
        decoded.reg_shift=decoded.kind==K_DP&&!front.ins[25]&&front.ins[4];
        decoded.tag[0]=bank({1'b0,front.ins[19:16]},front.mode);
        decoded.tag[1]=bank({1'b0,front.ins[3:0]},front.mode);
        decoded.tag[2]=bank(5'd27,front.mode);
        decoded.tag[3]=bank({1'b0,front.ins[15:12]},front.mode);
        decoded.dest[0]=decoded.tag[3];decoded.dest[1]=decoded.tag[0];
        decoded.first=1;decoded.last=1;
        decoded.left=front.nregs;decoded.remaining=front.rest;decoded.transfer_reg=front.first;
        decoded.wb_offset=front.ins[23] ? $signed({1'b0,front.nregs,2'b0}) : -$signed({1'b0,front.nregs,2'b0});
        decoded.offset=front.ins[23] ? (front.ins[24]?8'sd4:8'sd0) : decoded.wb_offset+(front.ins[24]?8'sd0:8'sd4);
        transfer_mode=front.ins[22]&&!(front.ins[20]&&front.list[15])?5'h10:front.mode;
        case (decoded.kind)
            K_DP: begin
                decoded.used[0]=front.ins[24:21]!=4'd13&&front.ins[24:21]!=4'd15;
                decoded.used[1]=!front.ins[25];decoded.used[2]=decoded.reg_shift;
                if (decoded.reg_shift) decoded.tag[2]=bank({1'b0,front.ins[11:8]},front.mode);
                if (front.ins[20]&&front.ins[15:12]==15) begin decoded.tag[3]=bank(5'd27,front.mode);decoded.used[3]=1;end
            end
            K_MRS:begin decoded.used[2]=1;if(!front.ins[22])decoded.tag[2]=6'd17;end
            K_MSR:begin decoded.used[1]=!front.ins[25];decoded.used[2]=front.ins[22];end
            K_BX:decoded.used[1]=1;
            K_MEM:begin
                decoded.used[0]=1;
                decoded.used[1]=front.ins[27:26]==1?front.ins[25]:!front.ins[22];
                // Lane 3 already names Rd. For a load, carry it as an
                // ordering dependency on an older load of the same Rd.
                // The data itself only feeds stores. S/A can wait for a
                // trusted hit or the older fill, as for a read of Rd.
                decoded.used[3]=1;
            end
            K_BLOCK:begin
                decoded.tag[3]=bank({1'b0,front.first},transfer_mode);
                decoded.dest[0]=decoded.tag[3];decoded.used[0]=1;decoded.used[3]=!front.ins[20];
                decoded.last=front.nregs==1||end_front;
                decoded.used[2]=front.ins[20]&&front.ins[22]&&decoded.last&&front.first==15;
            end
            K_CP:decoded.used[3]=!front.ins[20];
            K_SWP:decoded.used=4'b0011;
            K_MUL,K_MULL:begin
                decoded.tag[2]=bank({1'b0,front.ins[11:8]},front.mode);
                decoded.used=4'b0110;
                if(front.ins[21])decoded.used=decoded.kind==K_MUL?4'b1110:4'b1111;
                if(decoded.kind==K_MUL)decoded.dest[0]=decoded.tag[0];
            end
            K_BRANCH,K_BL_PREFIX:decoded.dest[0]=bank(5'd14,front.mode);
            K_BL_SUFFIX:begin decoded.tag[0]=bank(5'd14,front.mode);decoded.used[0]=!front.paired;decoded.dest[0]=decoded.tag[0];end
            default:;
        endcase
        // Architectural destinations, not merely populated decode lanes.
        // Loads write lane 0 at memory completion; their base update is lane
        // 1. These masks stay with D2 and its held S-entry record.
        case(decoded.kind)
            K_DP:decoded.writes[0]=front.ins[24:23]!=2'b10;
            K_MRS,K_MUL,K_BL_PREFIX,K_BL_SUFFIX:decoded.writes[0]=1;
            K_MULL:decoded.writes=3;
            K_BRANCH:decoded.writes[0]=front.ins[24];
            K_MEM:decoded.writes={front.ins[21]||!front.ins[24],front.ins[20]};
            K_BLOCK:decoded.writes={decoded.last&&front.ins[21]&&
                !(front.ins[20]&&front.list[front.ins[19:16]]),front.ins[20]};
            K_SWP:decoded.writes[0]=1;
            K_CP:decoded.writes[0]=front.ins[20]&&front.ins[15:12]!=15;
            K_MSR:if(front.ins[22]&&front.mode!=5'h10&&front.mode!=5'h1f)begin
                decoded.dest[0]=decoded.tag[2];decoded.writes[0]=1;
            end
            default:;
        endcase
        // Capture the inputs of the address adder before A. A plain
        // register address and a post-indexed access use Rn directly,
        // so both can accept a late base. Write-back still uses the ALU.
        case(decoded.kind)
            K_DP:begin
                decoded.early[1]=decoded.used[1]&&front.ins[11:4]!=0&&!byte_move(front.ins);
                decoded.early[2]=decoded.reg_shift;
            end
            K_MEM:begin
                decoded.early[1]=decoded.used[1];
                decoded.early[0]=front.ins[24] && (decoded.used[1] ||
                    (front.ins[26] ? front.ins[11:0]!=0 : {front.ins[11:8],front.ins[3:0]}!=0));
            end
            K_BLOCK,K_SWP:decoded.early[0]=1;
            K_MUL,K_MULL:decoded.early=4'b0110;
            default:;
        endcase
        decoded.target=front.half_branch?thumb_target:arm_target;
        // Target selection has its own shallow class bits. It must not wait
        // for the complete ISA classifier (multiply, CP15, undefined, etc.).
        if (front.thumb&&front.raw[15:11]==5'b11110)decoded.target=prefix_sum;
        decoded.direct=front.ins[31:25]==7'b1110101&&!front.und;
        suffix_base=prefix_target;
        if (d2_valid && d2.kind==K_BL_PREFIX) suffix_base=d2.target;
        if (front.thumb&&front.raw[15:11]==5'b11111) begin
            decoded.target=suffix_sum;
            decoded.direct=!front.und&&front.paired && (prefix_valid || (d2_valid&&d2.kind==K_BL_PREFIX));
        end
        // A fetch fault is one exception record, independent of the invalid
        // instruction bits. It cannot wait for operands or expand a block.
        if(front.fault)begin decoded.direct=0;decoded.used=0;decoded.early=0;decoded.writes=0;decoded.last=1;end
    end
    assign o_early=issued.early;
    (* dont_retime *) logic self_dep;
    logic d2_self_dep;
    always_comb begin
        d2_self_dep=0;
        for(int dst=0;dst<2;dst++)for(int src=0;src<4;src++)
            d2_self_dep|=d2.writes[dst]&&d2.used[src]&&d2.tag[src]==d2.dest[dst];
    end
    assign o_self_dep=self_dep;
    // Normal-load repair is compared before its data register, alongside
    // D2/S admission. Refresh against the held owner when S cannot advance.
    always_ff @(posedge i_clk) begin
        if(i_reset||i_flush)o_return_match<=0;
        else for(int src=0;src<4;src++)
            o_return_match[src]<=i_return_next_tag==
                ((!out_valid||i_ready)?d2.tag[src]:issued.tag[src]);
    end
    // Both identities are compared in parallel with completion. Keep the
    // comparison nodes so synthesis cannot move the transition mux ahead
    // of a six-bit equality again.
    (* keep *) logic [1:0][3:0][1:0][1:0] d2_candidate_match, held_candidate_match;
    always_comb for(int src=0;src<4;src++)for(int prod=0;prod<2;prod++)for(int lane=0;lane<2;lane++)begin
        d2_candidate_match[0][src][prod][lane]=d2.tag[src]==i_forward_tag[prod][lane];
        d2_candidate_match[1][src][prod][lane]=d2.tag[src]==i_advance_tag[prod][lane];
        held_candidate_match[0][src][prod][lane]=issued.tag[src]==i_forward_tag[prod][lane];
        held_candidate_match[1][src][prod][lane]=issued.tag[src]==i_advance_tag[prod][lane];
    end
    // The bypass pair holds or advances. A failed condition shifts
    // M to W without introducing a new producer.
    // A missing M load still owns its match but cannot supply data.
    // W may supply a load value, with S interlocked until a hit.
    function automatic logic [4:0] grant(input logic [1:0][1:0] hits,input logic m_load);
        if(hits[0][1])grant=5'b00001;
        else if(hits[0][0]&&!m_load)grant=5'b00010;
        else if(hits[1][1])grant=5'b00100;
        else if(hits[1][0])grant=5'b01000;
        else grant=5'b10000;
    endfunction
    localparam integer KEEP_BOTH=0, ADVANCE=1, BUBBLE=2;
    logic [1:0][2:0][3:0][1:0][1:0] matches_next;
    (* keep *) logic [1:0][2:0][3:0][4:0] grant_next;
    wire [1:0] transition=!i_forward_advance ? KEEP_BOTH[1:0] : i_advance_live ? ADVANCE[1:0] : BUBBLE[1:0];
    always_comb for(int h=0;h<2;h++)for(int src=0;src<4;src++)begin
        logic [3:0] used;
        used={4{h==0?d2.used[src]:issued.used[src]}};
        matches_next[h][KEEP_BOTH][src]=used&i_forward_write&
            (h==0?d2_candidate_match[0][src]:held_candidate_match[0][src]);
        matches_next[h][ADVANCE][src]=used&{i_forward_write[0],i_forward_new}&
            (h==0?d2_candidate_match[1][src]:held_candidate_match[1][src]);
        matches_next[h][BUBBLE][src]=matches_next[h][ADVANCE][src]&4'b1100;
        for(int k=0;k<3;k++)
            grant_next[h][k][src]=grant(matches_next[h][k][src],i_forward_load[k==ADVANCE]);
    end
    always_ff @(posedge i_clk)begin
        if(i_reset||i_flush)begin
            o_forward_match<=0;
            for(int src=0;src<4;src++)o_forward_grant[src]<=5'b10000;
        end else if(out_valid&&!i_ready)begin
            o_forward_match<=matches_next[1][transition];
            o_forward_grant<=grant_next[1][transition];
        end else begin
            o_forward_match<=matches_next[0][transition];
            o_forward_grant<=grant_next[0][transition];
        end
    end
    // Compare both possible S owners against the current producers
    // before deciding whether S transfers. A new A owner is the old S,
    // otherwise A may be staying. An early operand must also check the
    // two possible M owners. Reuse their forwarding comparisons.
    logic [1:0] d2_m_wait, held_m_wait;
    logic d2_s_wait, d2_a_wait, held_a_wait;
    always_comb begin
        d2_s_wait=0;d2_a_wait=0;held_a_wait=0;
        d2_m_wait=0;held_m_wait=0;
        for(int src=0;src<4;src++)begin
            d2_s_wait|=d2.used[src]&&d2.tag[src]==i_load_tag[0];
            d2_a_wait|=d2.used[src]&&d2.tag[src]==i_load_tag[1];
            held_a_wait|=issued.used[src]&&issued.tag[src]==i_load_tag[1];
            for(int k=0;k<2;k++)begin
                d2_m_wait[k]|=d2.used[src]&&d2.early[src]&&d2_candidate_match[k][src][0][0];
                held_m_wait[k]|=issued.used[src]&&issued.early[src]&&held_candidate_match[k][src][0][0];
            end
        end
    end
    wire a_stays=i_load_valid[1]&&!i_a_finish;
    wire d2_wait=(out_valid ? i_load_valid[0]&&d2_s_wait : a_stays&&d2_a_wait) ||
        (i_forward_advance ? d2_m_wait[1]&&i_forward_load[1]&&i_advance_live : d2_m_wait[0]&&i_forward_load[0]);
    wire held_wait=(a_stays&&held_a_wait) ||
        (i_forward_advance ? held_m_wait[1]&&i_forward_load[1]&&i_advance_live : held_m_wait[0]&&i_forward_load[0]);
    // Take the early operand lock into S. The previous S either
    // becomes A or is annulled. While S is held, A can only finish
    // or stay in place. M and W have their own forwarding grants.
    logic early_lock;
    assign early_used=d2.early;
    // A producer that can finish in this cycle will forward from M.
    // Compare both stages in parallel, before A resolves its stalls.
    (* keep *) logic [1:0] early_match;
    always_comb begin
        early_match=0;
        for(int src=0;src<4;src++)for(int pending=0;pending<4;pending++)
            early_match[pending/2]|=early_used[src]&&i_early_valid[pending]&&
                d2.tag[src]==i_early_tag[pending];
    end
    wire early_hazard=early_match[0]||(early_match[1]&&!i_a_finish);
    wire keep_early=early_lock&&!i_a_finish&&(|i_early_valid[3:2]);
    // synthesis translate_off
    always @(posedge i_clk) if(!i_reset&&!i_flush&&out_valid&&!o_load_wait)
        for(int n=0;n<4;n++)for(int w=2;w<4;w++)
            if(issued.early[n]&&i_early_valid[w])
                assert (issued.tag[n]!=i_early_tag[w])
                    else $fatal(1,"Unresolved A writer on early operand");
    // synthesis translate_on
    // An independent writer must not retire before an older load
    // to the same register. Keep a reservation for each destination.
    // A writer can follow one advancing load. If that load will be
    // in W with S, check the hit on the S/A edge. If the load will
    // be in M with S, wait for its W hit in A instead. Two distinct
    // reserved loads still interlock the writer in S.
    // A stopped backend cannot accept S. Recheck both reservations
    // while held, including transfers to the background fill.
    logic [1:0] writer_wait, new_wait, still_waiting, block_new, block_held;
    assign o_writer_check=(|writer_wait)&&!o_writer_m;
    logic [5:1][1:0] reserve_writer;
    function automatic logic is_locked(input logic [5:0] tag);
        return i_locked[6] && i_locked[5:0]==tag;
    endfunction
    always_comb for(int dst=0;dst<2;dst++)begin
        logic [5:1] live, request;
        for(int k=1;k<6;k++)begin
            live[k]=i_load_valid[k]&&issued.dest[dst]==i_load_tag[k]&&(k!=4||!i_w_load_hit);
            request[k]=reserve_writer[k][dst]&&(k!=4||!i_w_load_hit);
        end
        still_waiting[dst]=writer_wait[dst]&&((|live)||is_locked(issued.dest[dst]));
        new_wait[dst]=|request;
        block_held[dst]=writer_wait[dst]&&(is_locked(issued.dest[dst])||
            (|live[5:4])||(|live[2:1])||(live[3]&&!i_forward_advance));
        block_new[dst]=(|request[5:4])||request[2]||
            (request[1]&&!(i_forward_advance&&i_advance_live))||
            (request[3]&&(!i_forward_advance||(|reserve_writer[1])));
    end
    always_ff @(posedge i_clk)begin
        if(i_reset||i_flush)begin
            o_load_wait<=0;early_lock<=0;
            writer_wait<=0;o_writer_m<=0;
        end else if(out_valid&&!i_ready)begin
            o_load_wait<=held_wait||(|block_held)||keep_early;
            early_lock<=keep_early;
            writer_wait<=still_waiting;
            // Recheck the live pair after a hold. M has either stepped
            // into W or block_held keeps this reservation in S.
            o_writer_m<=0;
        end else begin
            o_load_wait<=d2_wait||(|block_new)||early_hazard;
            early_lock<=early_hazard;
            writer_wait<=new_wait;
            o_writer_m<=|reserve_writer[1];
        end
    end
    // synthesis translate_off
    always @(posedge i_clk) if(!i_reset&&!i_flush&&out_valid&&i_ready)
        for(int dst=0;dst<2;dst++)if(writer_wait[dst])
            assert ((o_writer_m ? (i_load_valid[3]&&issued.dest[dst]==i_load_tag[3]) :
                                  (i_load_valid[4]&&issued.dest[dst]==i_load_tag[4]))&&
                    !is_locked(issued.dest[dst]))
                else $fatal(1,"Writer reservation did not follow the older load");
    // synthesis translate_on
    assign next_remaining=clear_first(d2.remaining);
    // Use the bit removed by clear_first to select a physical register
    // directly. The architectural register number travels separately.
    wire [15:0] next_onehot=d2.remaining^next_remaining;
    logic [5:0] next_bank;
    always_comb begin
        next_bank='0;
        for(int n=0;n<16;n++)
            next_bank|={6{next_onehot[n]}}&bank({1'b0,n[3:0]},block_mode);
    end
    assign next_register=first16(d2.remaining[14:0]);
    assign taken_match=d2.p.pred_target=={d2.target[31:1],d2.p.thumb};
    assign fallthrough_match=d2.p.pred_target=={d2.p.next_pc[31:1],d2.p.thumb};
    assign kill_younger=i_flush||redirect_valid;
    assign o_ready=count<2&&!kill_younger;
    assign accept=i_valid&&o_ready;
    // All instructions pass through D1. Even when the queue is empty,
    // the live fetch word cannot select D2 payloads or register addresses.
    // PAYLOAD_FREE: the same terms without kill_younger (or step's i_flush).
    wire allow_issue=!redirect_valid||redirect_in_d2;
    wire d2_replace=!d2_valid||(d2.last&&allow_issue&&(!out_valid||i_ready_payload));
    wire head_ready=count!=0;
    (* keep *) wire offer_head=head_ready&&d2_replace;
    wire d2_load=offer_head&&!o_hazard;
    wire payload_en=!out_valid||i_ready_payload;
    wire d1_load=count<2;
    always_ff @(posedge i_clk)begin
        admit_redirect<={decoded.p.thumb,decoded.target,{decoded.p.next_pc[31:1],decoded.p.thumb},
            decoded.p.ras_pointer,decoded.p.ras_count,
            decoded.kind==K_BL_SUFFIX||decoded.p.ins[24]?2'd1:2'd0};
        issue_redirect<={d2.p.thumb,d2.target,{d2.p.next_pc[31:1],d2.p.thumb},
            d2.p.ras_pointer,d2.p.ras_count,
            d2.kind==K_BL_SUFFIX||d2.p.ins[24]?2'd1:2'd0};
    end
    // An unpredicted direct branch redirects on entry. If an older
    // correction wins that edge, it kills this slot before issue.
    // Only a predicted branch can need a correction on leaving D2.
    // Check the targets without the load hazard or S grant. If a
    // misprediction and a new direct branch coincide, the correction
    // owns the target. A blocked D2 suppresses both requests, even
    // while a candidate is waiting at the head of D1.
    wire correction=d2_valid&&allow_issue&&d2.direct&&d2.p.predicted&&!taken_match;
    wire admission=head_ready&&!redirect_valid&&(!d2_valid||d2.last)&&
        decoded.direct&&!decoded.p.predicted;
    always_ff @(posedge i_clk)begin
        redirect_request<=correction||admission;
        redirect_in_d2<=admission&&!correction;
        redirect_grant<=!i_reset&&!i_flush&&!o_hazard&&(!d2_valid||payload_en);
    end
    // synthesis translate_off
    wire late_redirect=step&&d2.direct&&d2.p.predicted&&!taken_match;
    logic check_valid,check_admit;
    always_ff @(posedge i_clk)begin
        check_valid<=!i_reset&&(late_redirect||(pop&&decoded.direct&&!decoded.p.predicted));
        check_admit<=pop&&decoded.direct&&!decoded.p.predicted&&!late_redirect;
        if(!i_reset)begin
            assert(redirect_valid==check_valid)
                else $fatal(1,"Redirect lost its transfer grant");
            if(redirect_valid)assert(redirect_in_d2==check_admit)
                else $fatal(1,"Redirect selected a younger target");
        end
    end
    logic sent_at_admit;
    always_ff @(posedge i_clk)begin
        if(pop)sent_at_admit<=decoded.direct&&!decoded.p.predicted&&!late_redirect;
        if(!i_reset&&step&&d2.direct)
            assert (sent_at_admit==!d2.p.predicted)
                else $fatal(1,"Direct branch admission lost its redirect");
    end
    // synthesis translate_on
    // Consumers of speculative scalar loads already carry their
    // interlock into S. The A and M checks there include operands
    // needed before rotation. Block writes behind S here, since
    // the independent writer reservations start with A. Keep the
    // full D2 interlock for partial blocks, PC loads and swaps.
    logic [5:0] producer_hazard;
    always_comb begin
        logic [3:0] reads;
        logic [1:0] writes;
        reserve_writer=0;
        for(int pending=0;pending<6;pending++)begin
            for(int src=0;src<4;src++)
                reads[src]=d2.used[src] && d2.tag[src]==i_load_tag[pending];
            for(int dst=0;dst<2;dst++)
                writes[dst]=d2.writes[dst] && d2.dest[dst]==i_load_tag[pending];
            if(pending!=0)reserve_writer[pending]=writes&{2{i_load_valid[pending]&&
                i_load_speculate[pending]&&!(|reads)}};
            producer_hazard[pending]=i_load_valid[pending]&&
                (((|reads)&&!i_load_speculate[pending])||
                 ((|writes)&&(pending==0||!i_load_speculate[pending])));
        end
        load_hazard=(|producer_hazard) ||
            (d2.writes[0] && is_locked(d2.dest[0])) ||
            (d2.writes[1] && is_locked(d2.dest[1]));
    end
    assign o_hazard=d2_valid&&(load_hazard||fenced||(d2.used[0]&&is_locked(d2.tag[0])) ||
        (d2.used[1]&&is_locked(d2.tag[1])) || (d2.used[2]&&is_locked(d2.tag[2])) || (d2.used[3]&&is_locked(d2.tag[3])));
    assign step=d2_valid&&(!out_valid||i_ready)&&!o_hazard&&!i_flush&&(!redirect_valid||redirect_in_d2);
    assign pop=count!=0&&(!d2_valid||(step&&d2.last))&&!kill_younger;
    // Every MCR issues under a fence and redirects at retirement, even
    // on a failed condition. Keep the fourth address at its source tag
    // until then. A younger D2 packet cannot read it or leave the stage.
    logic mcr_hold;
    wire keep_mcr=d2_valid&&!i_flush&&d2.kind==K_CP&&!d2.p.ins[20];
    wire issue_mcr=step&&d2.kind==K_CP&&!d2.p.ins[20];
    always_ff @(posedge i_clk)
        if(i_reset||i_flush)mcr_hold<=0;
        else if(issue_mcr)mcr_hold<=1;
    // synthesis translate_off
    always @(posedge i_clk) if (mcr_hold&&!i_reset&&!i_flush)
        assert (fenced&&!step) else $fatal(1,"MCR lost its decode fence");
    // synthesis translate_on
    // synthesis translate_off
    always @(posedge i_clk) if(!i_reset&&!i_flush&&out_valid&&i_ready)
        for(int src=0;src<4;src++)if(issued.used[src])begin
            assert (!i_load_valid[1]||issued.tag[src]!=i_load_tag[1])
                else $fatal(1,"Issued before the producer left A");
            if(issued.early[src])
                assert (!i_forward_load[0]||issued.tag[src]!=i_forward_tag[0][0])
                    else $fatal(1,"Early operand issued before the producer left M");
        end
    // synthesis translate_on
    // Launch a RAM read before the cache reply can stall D2.
    // The committed tag either names this row or stays where it
    // was. Block transfers only advance the fourth port.
    always_comb begin
        o_rf_row=decoded.tag;
        if(d2_valid&&!d2.last)o_rf_row[3]=next_bank;
    end
    // Only the fourth source changes between transfers of a block.
    // Prepare that choice alongside the issued MCR fence. A hazard
    // suppresses the read enable for either kind of update.
    wire offer_next=d2_valid&&!d2.last&&allow_issue&&(!out_valid||i_ready)&&!i_flush&&!i_reset;
    (* keep *) wire offer_port3=offer_next||(offer_head&&(i_reset||(!mcr_hold&&!keep_mcr)));
    wire update3=offer_port3&&!o_hazard;
    always_ff @(posedge i_clk)begin
        if(d2_load)read_tag[2:0]<=o_rf_row[2:0];
        if(update3)read_tag[3]<=o_rf_row[3];
    end
    // synthesis translate_off
    always @(posedge i_clk) if(!i_reset)begin
        if(d2_valid&&!d2.last)begin
            assert (|d2.remaining && next_bank==bank({1'b0,next_register},
                    d2.p.ins[22]&&!(d2.p.ins[20]&&d2.p.list[15])?5'h10:d2.p.mode))
                else $fatal(1,"Block read selected the wrong register bank");
        end
        assert (update3==((d2_load&&!mcr_hold&&!issue_mcr)||(step&&!d2.last)))
            else $fatal(1,"Unexpected fourth register read");
    end
    // synthesis translate_on
    // The register file is the core's (arm925t_writeback); decode reads it
    // through o_rf_tag/i_rf_value.
    assign raw_values=i_rf_value;
    // S's shifter controls for record r, exactly as arm925t_execute forms
    // them from the issued record (its ref_* terms).
    // Both functions read a few fields of the whole record.
    /* verilator lint_off UNUSEDSIGNAL */
    function automatic logic [15:0] shift_controls(input decoded_t r);
        logic [1:0] t; logic [7:0] n; logic g;
        t=r.p.ins[6:5]; n={3'd0,r.p.ins[11:7]}; g=r.reg_shift;
        if((r.kind==K_DP||r.kind==K_MSR)&&r.p.ins[25])begin t=3; n={3'd0,r.p.ins[11:8],1'b0}; g=1; end
        if(r.kind==K_DP&&byte_move(r.p.ins))begin t=0; n=0; g=1; end
        if(r.kind==K_MEM&&r.p.ins[27:26]==0)begin t=0; n=0; g=1; end
        if(r.kind!=K_DP&&r.kind!=K_MSR&&r.kind!=K_MEM)begin t=0; n=0; g=1; end
        return {t,n,(t==0?5'(-n[4:0]):n[4:0]),g};
    endfunction
    // OP1_PRE: S's operand-1 class (an immediate, the PC, the PSR), from D2.
    function automatic logic [2:0] op1_class(input decoded_t r);
        return {(r.kind==K_DP||r.kind==K_MSR)&&r.p.ins[25],r.tag[1]==15,r.tag[1]==17};
    endfunction
    /* verilator lint_on UNUSEDSIGNAL */
    (* dont_retime *) logic [18:0] shift_pre_ff;
    (* dont_retime *) logic [3:0][1:0] tag_class_ff;
    assign o_tag_class=tag_class_ff;
    assign o_shift_pre={shift_pre_ff[18:16],shift_pre_ff[15:0]};
    // The cache ACK can arrive late in W. Prepare the selections
    // for a pair, port A alone (including a pending base update),
    // and neither. The background return on C wins in all three.
    (* keep *) logic [3:0][3:0] wt_both, wt_single, wt_none;
    logic [3:0][3:0] wt_select;
    always_comb for(int n=0;n<4;n++)begin
        logic a,b,c;
        a=i_wr_tag_a!=16&&i_wr_tag_a<40&&i_wr_tag_a==d2.tag[n];
        b=i_wr_tag_b!=16&&i_wr_tag_b<40&&i_wr_tag_b==d2.tag[n];
        c=i_wr_tag_c[6]&&i_wr_tag_c[5:0]<40&&i_wr_tag_c[5:0]==d2.tag[n];
        wt_none[n]=c ? 4'b0100 : 4'b1000;
        wt_single[n]=!c&&a ? 4'b0001 : wt_none[n];
        wt_both[n]=!c&&b ? 4'b0010 : wt_single[n];
        wt_select[n]=!i_wen ? wt_none[n] : i_wr_pair ? wt_both[n] : wt_single[n];
    end
    always_comb for(int n=0;n<4;n++)begin
        o_value[n]=(values[n]&{32{write_through_match[n][3]}}) |
            (write_through_data[0]&{32{write_through_match[n][0]}}) |
            (write_through_data[1]&{32{write_through_match[n][1]}}) |
            (write_through_data[2]&{32{write_through_match[n][2]}});
    end
    // synthesis translate_off
    always @(posedge i_clk) if(!i_reset&&out_valid)for(int n=0;n<4;n++)
        assert ($onehot(write_through_match[n])) else $fatal(1,"Invalid register source");
    // synthesis translate_on
    // The S-entry payload loaded on payload_en (PAYLOAD_NORESET: in reset too).
`define S_ENTRY_PAYLOAD \
                issued<=d2;values<=raw_values;self_dep<=d2_self_dep; \
                for(int n=0;n<4;n++)tag_class_ff[n]<={d2.tag[n]==17,d2.tag[n]==15}; \
                shift_pre_ff<={op1_class(d2),shift_controls(d2)}; \
                write_through_data<={i_wr_data_c,i_wr_data_b,i_wr_data_a}; \
                write_through_match<=wt_select; \
                matches_taken<=taken_match;matches_fallthrough<=fallthrough_match;
    always_ff @(posedge i_clk) begin
        if(i_reset) begin
            fenced<=0;count<=0;head_select<=2'b01;tail<=0;d2_valid<=0;out_valid<=0;
            d2_owner<=0;
            previous_prefix<=0;prefix_valid<=0;previous_next_pc<=0;prefix_target<=0;
            o_pending<=0;
            if(d2_load)d2_q<=decoded;
            if(payload_en)begin
                `S_ENTRY_PAYLOAD
            end
        end else begin
            if(i_ready)out_valid<=0;
            if(d2_valid&&d2.kind==K_BL_PREFIX)prefix_target<=d2.target;
            if(i_serial_continue)fenced<=0;
            if(d1_load)begin
                d1[tail]<=incoming;
                d1_kind[tail]<=incoming_kind;
            end
            if(accept)begin
                tail<=!tail;
                previous_prefix<=i_thumb&&!i_fault&&i_word[15:11]==5'b11110;
                previous_next_pc<=incoming.next_pc;
            end
            if(pop)head_select<={head_select[0],head_select[1]};
            case({accept,pop})2'b10:count<=count+1'b1;2'b01:count<=count-1'b1;default:;endcase
            // Capacity alone clocks the payload. A source hazard changes
            // only validity and the owner; it never drives this wide enable.
            if(payload_en)begin
                `S_ENTRY_PAYLOAD
                // W may accept a miss and install its lock on this same
                // edge. Carry that owner to S instead of observing old locks.
                for(int src=0;src<4;src++)o_pending[src]<=d2.used[src]&&
                    i_load_valid[4]&&!i_w_load_hit&&d2.tag[src]==i_load_tag[4];
            end
            if(step)begin
                if(((d2.kind==K_CP&&(!d2.p.ins[20]||d2.p.ins[19:16]==7||d2.p.ins[15:12]==15))||
                    (d2.kind==K_MSR&&(d2.p.ins[22]||d2.p.ins[16]))||d2.kind==K_SWP||
                    d2.kind==K_SWI||d2.kind==K_UND||d2.p.fault||
                    (d2.kind==K_DP&&d2.p.ins[20]&&d2.dest[0]==15)||
                    (d2.kind==K_BLOCK&&d2.p.ins[22]&&d2.p.ins[20]&&d2.p.list[15]&&d2.last)))fenced<=1;
                out_valid<=1;
                if(d2.kind==K_BL_PREFIX)prefix_valid<=!d2.p.fault;
                else prefix_valid<=0;
                if(d2.last)d2_valid<=0;
                else begin
                    d2_q.first<=0;block_left<=d2.left-1'b1;d2_q.last<=d2.left==2||end_next;
                    d2_q.writes[1]<=d2.left==2&&d2.p.ins[21]&&
                        !(d2.p.ins[20]&&d2.p.list[d2.p.ins[19:16]]);
                    d2_q.remaining<=next_remaining;block_reg<=next_register;block_offset<=d2.offset+8'sd4;
                    d2_q.dest[0]<=next_bank;
                    d2_q.early[0]<=0;d2_q.used[0]<=0;d2_q.used[2]<=d2.p.ins[20]&&d2.p.ins[22]&&d2.left==2&&next_register==15;
                end
            end
            if(d2_load)begin
                d2_q<=decoded;
                block_mode<=transfer_mode;
                d2_owner<=!d2_owner;
            end
            if(pop)d2_valid<=1;
            if(kill_younger)begin
                count<=0;head_select<=2'b01;tail<=0;previous_prefix<=0;prefix_valid<=0;
                if(i_flush||!redirect_in_d2)d2_valid<=0;
            end
            if(i_flush)begin fenced<=0;out_valid<=0;end
        end
    end
    assign o_held={1'b0,count}+{2'd0,d2_valid}+{2'd0,out_valid};
    assign o_valid=out_valid;assign o_pc=issued.p.pc;assign o_instruction=issued.p.ins;
    assign o_mode=issued.p.mode;assign o_raw=issued.p.raw;
    assign o_pc_base=issued.p.pc_base;assign o_next_pc=issued.p.next_pc;
    assign o_thumb=issued.p.thumb;assign o_fault=issued.p.fault;assign o_force_align=issued.p.align_pc;
    assign o_kind=issued.kind;assign o_condition=issued.condition;assign o_reg_shift=issued.reg_shift;
    assign o_writes=issued.writes;
    assign o_tag=issued.tag;assign o_used=issued.used;assign o_dest=issued.dest;
    assign o_first=issued.first;assign o_last=issued.last;assign o_reg_count=issued.p.nregs;
    assign o_offset=issued.offset;assign o_writeback_offset=issued.wb_offset;assign o_transfer_reg=issued.transfer_reg;
    assign o_branch_target=issued.target;assign o_direct=issued.direct;
    assign o_match_taken=matches_taken;assign o_match_fallthrough=matches_fallthrough;
    assign o_predicted=issued.p.predicted;assign o_pred_hit=issued.p.pred_hit;assign o_pred_target=issued.p.pred_target;
    assign o_pred_state=issued.p.pred_state;assign o_pred_kind=issued.p.pred_kind;
    assign o_ras_pointer=issued.p.ras_pointer;assign o_ras_count=issued.p.ras_count;
    assign o_redirect=redirect_valid;
    assign o_redirect_thumb=redirect_ff.thumb;
    assign o_redirect_target=redirect_ff.target;
    assign o_redirect_link=redirect_ff.link;
    assign o_redirect_pointer=redirect_ff.pointer;
    assign o_redirect_count=redirect_ff.count;
    assign o_redirect_action=redirect_ff.action;
`undef S_ENTRY_PAYLOAD
endmodule
