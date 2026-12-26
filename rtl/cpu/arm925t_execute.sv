// SPDX-License-Identifier: GPL-3.0-or-later
// S/A component. Inputs are the registered S-entry from D2. The output is
// A's combinational record; the consumer captures it in the A/M register.
// i_ready is REGISTERED downstream capacity, never a cache ACK/hit/err2.
// D2 interlocks early operands; a registered S wait preserves their
// separation through backend holds. Late A operands select registered M/W.
// The names below label parts of this stage; comments here and in the
// project's log (docs/PROGRESS-LOG.md) use them.
// FREE_SELECT: S's forward grant and A's late bypass select data as if W's
// load hit and M's load word existed. A source whose producer is a load
// without an accepted hit waits (s_wait/a_wait, unchanged), so the word it
// selected is never consumed: S holds it as pending, A as a.pending, until
// the producer's hit, a newer producer or the return replaces it. The hit
// and the trust then reach only the waits, not the 32-bit selects.
// FAST_Z: the ALU's carry-free zero (arm925t_alu).
// Registered load operands. When W supplies a shift input that
// really needs rotation, S waits for its operand register. Only a
// plain late Rm can accept the load word on the W edge.
// A parallel immediate shift can use a primary ALU result directly.
// WRITES_PRE: S's planned writes are decode's registered destination mask
// (i_writes, issued.writes) without the lanes a load or an SPSR write
// fills later, by the kind alone, instead of being decoded again from the
// instruction (a block's base bit select among them).
// TAG_PRE: whether each source is the PC or the PSR comes registered from
// decode (i_tag_class) instead of from compares of i_tag.
// HELD_FREE: S's held operands load on every valid S clock (they are read
// only while holding, which acceptance clears), and the prepared shift
// amount/offset on every valid clock until prepared, so neither wide
// enable waits for readiness; a return repairs a held operand under its
// saved pending bit (what the wait is when no live producer matches).
// MUL_FAST_Z: a flag-setting multiply's Z from the final adder's two inputs
// without the carry ((x ^ y) == (x | y) << 1 is x + y == 0, as arm925t_alu's
// FAST_Z), instead of a zero test of the 64-bit sum.
// The A match bits travel with the M and W records. A held instruction
// can only acquire a new producer when a saved memory record is reloaded.
// Only that record needs fresh tag comparisons against the held sources.
// BTB_FREE: the predictor's training fields (o_btb_pc, _thumb, _taken, _hit,
// _target, _state, _kind) load on every clock with a record in A, from that
// record, and only o_btb_update waits for A's finish. The clock a record
// finishes they load what they always did, and the predictor reads them
// under o_btb_update alone, so the late finish is out of their enables.
module arm925t_execute #(
    // Standalone benches can replace both ports independently of
    // pipeline motion. In the CPU each M producer advances to W.
    parameter bit DIRECT_PORTS = 0
) (
    input logic i_clk,i_reset,i_flush,i_admit,i_load_wait,
    input logic i_writer_check,i_writer_m,i_lock_any,
    input logic i_flags_refresh,
    output logic o_serial_continue,
    input logic [3:0] i_pending,
    input logic [1:0] i_load_owner,
    input logic i_load_hit,
    // i_load_trust: the cache accepts W's short hit now (not a departing
    // line, not the fill-end clock). i_self_dep: the S record writes a
    // register it reads; only such a writer needs the accepted hit.
    input logic i_load_trust,i_self_dep,
    input logic i_fill_valid, // Registered background port C.
    input logic [5:0] i_fill_tag,
    input logic i_return_ready,
    input logic [5:0] i_return_next_tag,
    input logic [3:0] i_return_s_match,
    input logic [1:0][31:0] i_return_data,
    input logic [31:0] i_cpsr,
    input logic i_valid,
    output logic o_ready,
    output logic o_ready_payload,   // o_ready without the flush and A's redirect (decode's payload enables)
    input logic [31:0] i_pc,i_instruction,i_pc_base,i_next_pc,
    input logic i_thumb,i_fault,i_force_align,i_reg_shift,i_first,i_last,
    input logic [18:0] i_shift_pre,   // SHIFT_PRE: {type, amount, rotate amount, register};
                                      // [18:16] operand 1 immediate / PC / PSR (OP1_PRE)
    input logic [3:0] i_kind,i_condition,
    input logic [1:0] i_writes,   // WRITES_PRE: decode's issued.writes
    input logic [3:0][1:0] i_tag_class,   // TAG_PRE: {i_tag==17, i_tag==15} per source
    input logic [3:0][5:0] i_tag,
    input logic [3:0] i_used,i_early,
    input logic [3:0][1:0][1:0] i_forward_match,
    input logic [3:0][4:0] i_forward_grant,
    input logic [1:0][1:0][5:0] i_next_tag,
    input logic i_next_advance,
    input logic [1:0] i_adv_write,
    input logic i_advance_live,
    input logic [1:0][5:0] i_advance_a_tag,
    input logic [1:0][1:0] i_next_write,
    input logic [1:0][1:0] i_next_write_hold,   // LATE_HOLD_STATIC: i_next_write if A stays
    input logic [3:0][31:0] i_value,
    input logic [1:0][5:0] i_dest,
    input logic signed [7:0] i_offset,i_writeback_offset,
    input logic [31:0] i_branch_target,i_pred_target,
    input logic i_direct,i_predicted,i_match_taken,i_match_fallthrough,i_pred_hit,
    input logic [1:0] i_pred_state,
    input logic [2:0] i_ras_pointer,
    input logic [3:0] i_ras_count,
    input logic [1:0][1:0][31:0] i_mw_value,
    input logic [31:0] i_w_result, i_w_word,
    input logic [1:0][1:0][5:0] i_mw_tag,
    input logic [1:0][1:0] i_mw_valid,
    input logic i_ready,
    output logic o_valid,
    output logic [31:0] o_pc,o_instruction,o_cpsr,o_cpsr_next,
    output logic [3:0] o_kind,
    output logic o_thumb,o_fault,o_first,o_last,o_condition_pass,
    output logic [1:0][5:0] o_dest,
    output logic [1:0][31:0] o_result,
    (* dont_retime *) output logic [1:0] o_write,
    output logic o_write_flags,o_pc_write,o_memory,o_store,
    output logic [31:0] o_address,o_store_data,
    output logic [3:0] o_flags,
    // maxfan: A's redirect reaches A's record, S and fetch across the core
    // (7.9 ns of routing on o_redirect -> a, seed 3 of 3f97f0b).
    (* maxfan = 32 *) output logic o_redirect,
    output logic o_redirect_thumb,
    output logic [31:0] o_redirect_target,o_redirect_link,
    output logic [2:0] o_redirect_pointer,
    output logic [3:0] o_redirect_count,
    output logic [1:0] o_redirect_action,
    // Registered pending A slot, for the eventual D2 load/multiply scoreboard.
    output logic o_btb_update,o_btb_taken,o_btb_hit,
    output logic [31:0] o_btb_target,o_btb_pc,
    output logic o_btb_thumb,
    output logic [2:0] o_record_pointer,
    output logic [3:0] o_record_count,
    output logic o_record_pred_hit,o_record_thumb,
    output logic [1:0] o_record_pred_state,
    output logic [1:0] o_btb_state,o_btb_kind,
    output logic o_a_valid,o_a_can_finish,
    output logic [1:0] o_s_write,
    output logic [1:0][5:0] o_a_dest,
    output logic [1:0] o_a_write,
    output logic o_shift_wait,o_multiply_wait,
    output logic o_a_load,
    output logic [31:0] o_psr_source,o_saved_psr,o_original_base,o_next_pc,o_prediction_target,
    output logic [5:0] o_spsr_tag,
    output logic o_predicted
);
    localparam logic [3:0] DP=0,MRS=1,MSR=2,BR=3,BX=4,MEM=5,BLOCK=6,
        CP=7,UND=8,SWI=9,PREFIX=10,SUFFIX=11,SWP=12,MUL=13,MULL=14;
    typedef struct packed {
        logic [31:0] pc,ins,next_pc,target,pred_target;
        logic [27:0] cpsr_low;
        logic [3:0] kind,condition;
        logic short_skip;
        logic thumb,fault,first,last,direct,predicted,match_taken,match_fallthrough,pred_hit;
        logic [1:0] pred_state;
        logic [2:0] ras_pointer;
        logic [3:0] ras_count;
        logic [1:0][5:0] dest;
        logic [5:0] spsr_tag;
        logic [1:0] writes;
        logic [31:0] left,right,store_data,special;
        logic [3:0] op;
        logic set_flags,shift_carry,carry_preserve,rrx,cpsr_read;
        logic [3:0] track_m, track_w, track_pending;
        logic [3:0][5:0] tag;
        logic [3:0] late_used,pending;
        logic [3:0][1:0][1:0] match;
        logic self_dep;
        logic byte_move;
        logic signed [7:0] wb_offset;
        logic [3:0][6:0] take;             // FREE_SELECT: one-hot late selects (take_of)
    } a_t;
    (* dont_retime *) a_t a;
    (* dont_retime *) logic a_valid,prepared,holding;
    (* dont_retime *) logic [3:0] flags;
    // I/F follows executed same-mode MSRs, independently of retirement.
    // Real bank/mode changes remain fenced until the W recovery.
    (* dont_retime *) logic [1:0] interrupt_mask;
    logic [1:0] next_interrupt_mask;
    logic msr_same_mode;
    assign msr_same_mode=!condition_pass||a.cpsr_low[4:0]==5'h10||right_a[4:0]==a.cpsr_low[4:0];
    assign next_interrupt_mask=finish&&a.kind==MSR&&!a.ins[22]&&a.ins[16]&&
        condition_pass&&!a.fault&&a.cpsr_low[4:0]!=5'h10&&msr_same_mode?right_a[7:6]:interrupt_mask;
    (* dont_retime *) logic [3:0][31:0] held;
    (* dont_retime *) logic [7:0] held_amount;
    (* dont_retime *) logic [4:0] held_rot;      // SHIFT_PRE: held_amount's rotate amount
    (* dont_retime *) logic [31:0] block_base;
    // DSP_PRODUCT: the partial products have no reset (they are read only
    // after product_phase writes them), so Quartus keeps them in the DSP
    // blocks' output registers, which take only an asynchronous clear.
    // No dont_retime here: it protects the registers from exactly that move.
    (* dont_retime *) logic [63:0] product_saved;
    logic [3:0][31:0] forwarded,operand;
    (* dont_retime *) logic [3:0] s_pending;
    logic [3:0] s_wait,a_wait;
    (* dont_retime *) logic [3:0] return_a_match;
    logic [3:0][1:0] s_return_match,a_return_match;
    // A writer of a register it reads passes D2 behind an older pending
    // load of that register only because it waits for that load's data.
    // It must not take a short-hit word the cache has not accepted: that
    // load can still miss, and its background return would then overwrite
    // this younger writer. Other readers may take the word (the departing
    // line's current data); the return rewrites the same value.
    wire s_load_hit=i_load_hit&&(!i_self_dep||i_load_trust);
    logic follow_load;
    wire a_load_hit=i_load_hit&&(!(a.self_dep||follow_load)||i_load_trust);
    // The return data and these bounded matches take the same edge. A's
    // owner is the accepted S record or its existing held record. Producer
    // age/pending checks remain at consumption, just as for background C.
    always_ff @(posedge i_clk) begin
        if(i_reset||i_flush||o_redirect)return_a_match<=0;
        else for(int src=0;src<4;src++)
            return_a_match[src]<=i_return_next_tag==
                (a_space?i_tag[src]:a.tag[src]);
    end
    always_comb for(int src=0;src<4;src++) begin
        s_return_match[src]={i_fill_valid&&i_tag[src]==i_fill_tag,i_return_ready&&i_return_s_match[src]};
        a_return_match[src]={i_fill_valid&&a.tag[src]==i_fill_tag,i_return_ready&&return_a_match[src]};
    end

    // Identify the winning producer before the short response arrives.
    // M shadows W, and either masks a saved wait, even on an ALU write.
    logic [3:0] s_block,a_block,s_w,a_w;
    always_comb for(int src=0;src<4;src++)begin
        s_block[src]=(|i_forward_match[src][0]) ?
            i_forward_match[src][0][0]&&i_load_owner[0] :
            !(|i_forward_match[src][1])&&(holding?s_pending[src]:i_pending[src]);
        a_block[src]=(a.track_m[src]&&i_load_owner[0])||
            (a.track_pending[src]&&a.pending[src]);
        s_w[src]=!(|i_forward_match[src][0])&&i_forward_match[src][1][0]&&i_load_owner[1];
        a_w[src]=a.track_w[src]&&i_load_owner[1];
    end
    assign s_wait=s_block|(s_w&{4{!s_load_hit}});
    assign a_wait=a_block|(a_w&{4{!a_load_hit}});
    // A return can only repair a saved wait, never an operand with
    // a live bypass. Decide this from the registered owner so neither
    // the TLB permission nor the cache hit selects a 32-bit word.
    wire [3:0] pending_s=holding?s_pending:i_pending;
    logic [3:0] repair_s,repair_a;
    always_comb for(int src=0;src<4;src++)begin
        repair_s[src]=pending_s[src]&&!(|i_forward_match[src]);
        repair_a[src]=a.pending[src]&&a.track_pending[src];
    end
    // synthesis translate_off
    always @(posedge i_clk) if(!i_reset)for(int src=0;src<4;src++)begin
        if(i_valid)assert (repair_s[src]==(s_wait[src]&&!(|i_forward_match[src])))
            else $fatal(1,"S repair has a live writer");
        if(a_valid)assert (repair_a[src]==(a_wait[src]&&a.track_pending[src]))
            else $fatal(1,"A repair has a live writer");
    end
    // synthesis translate_on
    logic [31:0] shifted;
    logic [7:0] shift_amount;
    logic [1:0] shift_type;
    logic [4:0] shift_rot;
    logic shift_register,shift_carry,carry_preserve,rrx;
    logic [31:0] left_a,right_a,store_a,special_a,alu_result;
    // The only nonzero immediate register shifts admitted to A with
    // Rm late are the byte moves selected in decode.
    wire [31:0] byte_shifted = a.ins[5] ?
        (right_a >> {a.ins[11:10],3'b000}) : (right_a << {a.ins[11:10],3'b000});
    logic [3:0] alu_flags,next_flags;
    logic condition_pass,finish,accept,product_phase,mac_phase,will_write_flags;
    logic [1:0] planned_writes;
    logic [63:0] product,mac_result,mult_result;
    logic [31:0] actual_target;
    logic actual_thumb,wrong_prediction;
    wire unused=&{1'b0,i_cpsr[27:0],i_used[2],i_mw_tag,i_mw_valid,i_next_tag,i_next_write,i_next_write_hold,CP,UND,SWI,actual_target[0]};
    arm925t_forward u_forward(.i_value(holding?held:i_value),.i_grant(i_forward_grant),
        .i_producer_value(i_mw_value),.o_value(forwarded));
    logic [3:0] tag_pc,tag_psr;
    always_comb for(int s=0;s<4;s++)begin
        tag_pc[s]=i_tag_class[s][0];
        tag_psr[s]=i_tag_class[s][1];
    end
    always_comb begin
        operand=forwarded;
        for(int s=0;s<4;s++)begin
            if(tag_pc[s])begin
                operand[s]=i_pc_base;
                if((i_reg_shift&&s<2)||(s==3&&!i_thumb))operand[s]=i_pc_base+32'd4;
                if(s==0&&i_force_align)operand[s]={i_pc_base[31:2],2'b0};
            end
            if(tag_psr[s])operand[s]={flags,i_cpsr[27:8],interrupt_mask,i_cpsr[5:0]};
        end
        // SHIFT_PRE: the shifter's controls come from decode's registers; a
        // prepared register shift takes the amount held on its prepare clock.
        shift_type=i_shift_pre[15:14];shift_register=i_shift_pre[0];
        shift_amount=prepared&&i_reg_shift?held_amount:i_shift_pre[13:6];
        shift_rot=prepared&&i_reg_shift?held_rot:i_shift_pre[5:1];
    end
    // For an immediate shift of a primary ALU result, rotate from
    // the M/W result registers beside the normal shifter. Select the
    // shifted word and carry together. A forwarded load or second
    // result still goes through the held operand, as do PC and PSR.
    wire op1_imm=i_shift_pre[18];
    wire straight=!op1_imm&&!i_reg_shift&&i_shift_pre[15:6]==0;
    wire live_rm=!i_forward_grant[1][4]||(|i_shift_pre[17:16]);
    wire primary_rm=(i_forward_grant[1][1]&&!i_load_owner[0])||
                    (i_forward_grant[1][3]&&!i_load_owner[1]);
    wire direct_rm=primary_rm&&!(|i_shift_pre[18:16])&&!i_reg_shift;
    wire prepare_rm=i_reg_shift||(!straight&&!op1_imm&&i_used[1]&&live_rm&&!direct_rm);
    wire [31:0] rotate_input=op1_imm?{24'd0,i_instruction[7:0]}:
        holding?held[1]:i_value[1];
    logic [31:0] rotated, rotated_alu;
    logic value_carry, alu_carry, alu_preserve, alu_rrx;
    arm925t_rotate u_rotate(.i_value(rotate_input),.i_amount(shift_amount),.i_type(shift_type),.i_rot(shift_rot),
        .i_register(shift_register),.i_carry(1'b0),.o_value(rotated),
        .o_carry(value_carry),.o_preserve(carry_preserve),.o_rrx(rrx));
    arm925t_rotate u_rotate_alu(
        .i_value(i_forward_grant[1][1]?i_mw_value[0][0]:i_w_result),
        .i_amount(i_shift_pre[13:6]),.i_type(i_shift_pre[15:14]),.i_rot(i_shift_pre[5:1]),
        .i_register(1'b0),.i_carry(1'b0),.o_value(rotated_alu),
        .o_carry(alu_carry),.o_preserve(alu_preserve),.o_rrx(alu_rrx));
    assign shifted=straight?operand[1]:direct_rm?rotated_alu:rotated;
    assign shift_carry=direct_rm?alu_carry:value_carry;
    // synthesis translate_off
    logic [31:0] check_shift;
    logic check_carry,check_preserve,check_rrx;
    arm925t_rotate check_rotate(.i_value(op1_imm?{24'd0,i_instruction[7:0]}:operand[1]),
        .i_amount(shift_amount),.i_type(shift_type),.i_rot(shift_rot),
        .i_register(shift_register),.i_carry(1'b0),.o_value(check_shift),
        .o_carry(check_carry),.o_preserve(check_preserve),.o_rrx(check_rrx));
    always @(posedge i_clk) if(!i_reset&&accept&&(i_used[1]||op1_imm))begin
        assert ({shifted,shift_carry,carry_preserve,rrx}==
                {check_shift,check_carry,check_preserve,check_rrx})
            else $fatal(1,"Prepared shift differs from forwarding Rm");
        if(direct_rm)
            assert ({alu_preserve,alu_rrx}=={carry_preserve,rrx})
                else $fatal(1,"Inconsistent ALU rotation mode");
        if(i_forward_grant[1][3]&&i_load_owner[1])
            assert (straight) else $fatal(1,"Forwarded W word needed a rotation");
    end
    // synthesis translate_on
    // Late data bypass: tag comparisons were captured at S/A, and are
    // refreshed each held edge. Only registered M/W words enter A.
    // Keep the W hit word separate from the ALU result right into
    // the one-hot mux. When the producer pair advances, today's M
    // identifies tomorrow's W owner. A hold keeps today's W owner.
    function automatic logic [6:0] take_of(input logic [1:0][1:0] late,
                                           input logic block,load);
        take_of=0;
        if(block)take_of[5]=1;
        else if(late[0][1])take_of[3]=1;   // M lane 1, the newest
        else if(late[0][0])take_of[2]=1;   // M lane 0
        else if(late[1][1])take_of[1]=1;   // W lane 1
        else if(late[1][0]&&load)take_of[6]=1;
        else if(late[1][0])take_of[0]=1;   // W lane 0
        else take_of[4]=1;                 // the record's own operand
    endfunction
    logic [3:0][31:0] late_own,late_value;
    always_comb begin
        late_own={a.store_data,a.special,a.right,a.left};
        for(int src=0;src<4;src++)
            late_value[src]=({32{a.take[src][4]}}&late_own[src])|({32{a.take[src][0]}}&i_w_result)|
                ({32{a.take[src][6]}}&i_w_word)|
                ({32{a.take[src][1]}}&i_mw_value[1][1])|({32{a.take[src][2]}}&i_mw_value[0][0])|
                ({32{a.take[src][3]}}&i_mw_value[0][1])|({32{a.take[src][5]}}&block_base);
    end
    always_comb begin
        left_a=late_value[0];right_a=late_value[1];special_a=late_value[2];store_a=late_value[3];
        if(a.rrx)right_a[31]=flags[1];
    end
    // Keep the first base of a block in its own register through
    // every following transfer. S also decides whether to add, subtract
    // or pass Rn straight through. A post-indexed operation adds zero
    // here while its write-back goes through the normal ALU.
    (* dont_retime *) logic [31:0] address_base;
    (* dont_retime *) logic indexed,subtract,late_base;
    wire [31:0] offset = {a.rrx ? flags[1] : a.right[31],a.right[30:0]};
    wire [31:0] delta = {32{indexed}} & (offset ^ {32{subtract}});
    wire [31:0] indexed_address = address_base + delta + {31'b0,subtract};
    wire [31:0] cache_address = late_base ? left_a : indexed_address;
    logic [31:0] address_sum;
    arm925t_alu u_alu(.o_sum(address_sum),.i_a(left_a),.i_b(right_a),.i_op(a.op),.i_flags(flags),
        .i_shift_carry(a.carry_preserve?flags[1]:a.shift_carry),.o_result(alu_result),.o_flags(alu_flags));
    // The DSP samples the registered S/A operands. Add one sign bit
    // for each input so the same multiplier handles signed long and
    // unsigned products. The high two bits are unused.
    /* verilator lint_off UNUSEDSIGNAL */
    (* multstyle="dsp" *) logic signed [65:0] full_product;
    /* verilator lint_on UNUSEDSIGNAL */
    always_ff @(posedge i_clk) if(product_phase)
        full_product <= $signed({a.kind==MULL&&a.ins[22]&&a.right[31],a.right}) *
                        $signed({a.kind==MULL&&a.ins[22]&&a.special[31],a.special});
    assign product=full_product[63:0];
    assign mac_result=product_saved+(a.kind==MULL?{left_a,store_a}:{32'd0,store_a});
    assign mult_result=a.ins[21]?mac_result:product;
    // MUL_FAST_Z: x + y == 0 without the carry chain.
    function automatic logic zero_sum32(input logic [31:0] x,y);
        zero_sum32=(x^y)=={x[30:0]|y[30:0],1'b0};
    endfunction
    function automatic logic zero_sum64(input logic [63:0] x,y);
        zero_sum64=(x^y)=={x[62:0]|y[62:0],1'b0};
    endfunction
    // Compute the plain product's Z alongside the DSP. The lowest
    // set bit of x*y is at the sum of the two lowest set bit positions.
    // y | -y sets that bit and every higher one (all clear for zero).
    // Mirrored, it marks the x bits whose product fits in the low word.
    function automatic logic low_product_zero(input logic [31:0] x,y);
        logic [31:0] mask,overlap;
        mask=y | -y;
        for(int k=0;k<32;k++)overlap[k]=x[k]&&mask[31-k];
        return !(|overlap);
    endfunction
    logic product_z32,product_z64;
    always_ff @(posedge i_clk) if(product_phase)begin
        product_z32<=low_product_zero(a.right,a.special);
        product_z64<=a.right==0||a.special==0;
    end
    wire mul_z32=a.ins[21]?zero_sum32(product_saved[31:0],store_a):product_z32;
    wire mul_z64=a.ins[21]?zero_sum64(product_saved,{left_a,store_a}):product_z64;
    // Capture both DSP phases at S/A. A two-cycle multiply has a
    // product slot followed by execution. Accumulation uses the extra
    // saved product slot. Neither phase depends on the backend grant.
    (* dont_retime *) logic start_product,save_product;
    assign product_phase=a_valid&&start_product;
    assign mac_phase=a_valid&&save_product;
    assign o_shift_wait=i_valid&&prepare_rm&&!prepared;
    assign o_multiply_wait=product_phase||mac_phase;
    // Bcc +0 skips one ARM or Thumb instruction. When the fetch stream
    // is sequential and that word is an ordinary ALU op entering A,
    // discard just that slot. Its successor is already the target.
    // Anything that could fence, redirect or fault takes normal recovery.
    wire can_skip = a.short_skip && !i_predicted && !i_fault &&
        i_kind==DP && i_dest[0]!=15;
    wire annul = a_valid && condition_pass && can_skip;
    // Accept controls validity. Only the current A owner can keep
    // the payload. A blocked S, a register shift or an empty decode
    // slot can leave a bubble but never need to preserve that data.
    // W is allowed to miss after a younger writer has reached S.
    // Quarantine that writer in A. A stalled backend stays closed
    // until W has retired or handed the register to the cache. Then
    // wait for the background return before releasing the writer.
    logic writer_blocked;
    always_ff @(posedge i_clk)begin
        if(i_reset||i_flush||o_redirect)begin
            writer_blocked<=0;follow_load<=0;
        end else if(a_space)begin
            writer_blocked<=i_writer_check&&!(i_load_hit&&i_load_trust);
            follow_load<=i_writer_m;
        end else if(i_ready)begin
            // The load was in M when this writer entered A. Its first
            // running W edge either proves the hit or transfers the
            // reservation to the background return, just as for S.
            follow_load<=0;
            if(follow_load)writer_blocked<=!(i_load_hit&&i_load_trust);
            else if(!i_lock_any)writer_blocked<=0;
        end
    end
    // A late source can consume W on a hit. The owner picks the
    // word independently of permission. If it misses, A retains
    // the pending source and accepts only the corresponding return.
    (* keep *) wire a_available=!(|a_block)&&!writer_blocked&&!start_product&&!save_product;
    wire a_needs_hit=(|a_w)||follow_load;
    wire a_ready=a_available&&(!a_needs_hit||a_load_hit);
    (* keep *) wire available_space=!a_valid||(a_available&&i_ready);
    // W's hit is the last signal to arrive here. Work out beforehand
    // what follows without it and what a hit would allow, so that it
    // passes one gate on its way to A's selects.
    wire hit_free=!a_valid||!a_needs_hit;
    wire hit_counts=!hit_free&&(!(a.self_dep||follow_load)||i_load_trust);
    (* keep *) wire a_space_free=available_space&&hit_free;
    (* keep *) wire a_space_hit=available_space&&hit_counts;
    (* keep, maxfan = 32 *) wire a_space=a_space_free||(a_space_hit&&i_load_hit);
    always_ff @(posedge i_clk)begin
        start_product<=a_space&&(i_kind==MUL||i_kind==MULL);
        save_product<=product_phase&&a.ins[21];
    end
    // Rn can always sample W at the S/A edge. A missed base
    // leaves a pending bit in A and gets repaired in both the ALU
    // and address registers. The shift and multiplier inputs have
    // no such repair in A. Check a trusted W hit before they leave S.
    wire [3:0] early_w=s_w&i_early;
    wire s_ready=!(|early_w[3:1])&&!(|(s_block&i_early));
    (* keep *) wire s_available=i_admit&&!i_load_wait&&s_ready&&available_space;
    (* keep *) wire prepare_free=s_available&&hit_free;
    (* keep *) wire prepare_hit=s_available&&hit_counts;
    wire can_prepare=prepare_free||(prepare_hit&&i_load_hit);
    assign o_ready_payload=can_prepare&&!o_shift_wait;
    assign o_ready=o_ready_payload&&!i_flush&&!o_redirect;
    assign accept=i_valid&&o_ready;
    assign o_valid=a_valid&&a_ready&&!i_flush&&!o_redirect;
    assign finish=o_valid&&i_ready;
    always_ff @(posedge i_clk) if(a_space)begin
        if(i_valid&&(i_kind==MEM||i_kind==SWP||(i_kind==BLOCK&&i_first)))
            address_base<=operand[0];
        late_base<=i_kind==MEM&&!i_early[0];
        indexed<=i_kind==BLOCK||(i_kind==MEM&&i_instruction[24]);
        subtract<=i_kind==MEM&&i_instruction[24]&&!i_instruction[23];
    end else if(repair_a[0])begin
        if(a_return_match[0][0])address_base<=i_return_data[0];
        if(a_return_match[0][1])address_base<=i_return_data[1];
    end
    assign o_a_valid=a_valid;
    // Decode uses this only for the next owner's dependencies.
    // o_valid, finish and o_ready still include both cancellations.
    assign o_a_can_finish=a_valid&&a_ready&&i_ready;
    wire [1:0] writes_lanes={i_kind==MULL||i_kind==MEM||i_kind==BLOCK,
        i_kind==DP||i_kind==MRS||i_kind==MUL||i_kind==MULL||i_kind==BR||i_kind==PREFIX||i_kind==SUFFIX};
    assign planned_writes=i_writes&writes_lanes;
    assign o_s_write=planned_writes&{2{i_valid}};
    assign o_a_dest=a.dest;
    assign o_a_write=a.writes;
    // Capture the load class with its operands. A miss interlock
    // needs only the class and validity, even while A cannot finish.
    (* dont_retime *) logic a_load;
    always_ff @(posedge i_clk)
        if(a_space)a_load<=!i_fault&&((i_kind==MEM||i_kind==BLOCK)?i_instruction[20]:i_kind==SWP||(i_kind==CP&&i_instruction[20]&&i_dest[0]!=15));
    assign o_a_load=a_valid&&a_load;
    // synthesis translate_off
    always @(posedge i_clk) if(!i_reset&&a_valid)
        assert(a_load==(!a.fault&&((a.kind==MEM||a.kind==BLOCK)?a.ins[20]:a.kind==SWP||(a.kind==CP&&a.ins[20]&&a.dest[0]!=15)))) else $fatal(1,"Incorrect load class in A");
    // synthesis translate_on
    assign o_flags=flags;
    always_comb begin
        case(a.condition)
            0:condition_pass=flags[2];1:condition_pass=!flags[2];
            2:condition_pass=flags[1];3:condition_pass=!flags[1];
            4:condition_pass=flags[3];5:condition_pass=!flags[3];
            6:condition_pass=flags[0];7:condition_pass=!flags[0];
            8:condition_pass=flags[1]&&!flags[2];9:condition_pass=!flags[1]||flags[2];
            10:condition_pass=flags[3]==flags[0];11:condition_pass=flags[3]!=flags[0];
            12:condition_pass=!flags[2]&&(flags[3]==flags[0]);
            13:condition_pass=flags[2]||(flags[3]!=flags[0]);
            14:condition_pass=1;default:condition_pass=0;
        endcase
        next_flags=flags;will_write_flags=0;
        if(condition_pass&&!a.fault)case(a.kind)
            DP:if(a.set_flags&&(!a.writes[0]||a.dest[0]!=15))begin next_flags=alu_flags;will_write_flags=1;end
            MUL:if(a.set_flags)begin next_flags={mult_result[31],mul_z32,flags[1:0]};will_write_flags=1;end
            MULL:if(a.set_flags)begin next_flags={mult_result[63],mul_z64,flags[1:0]};will_write_flags=1;end
            MSR:if(!a.ins[22]&&a.ins[19])begin next_flags=right_a[31:28];will_write_flags=1;end
            default:;
        endcase
        actual_target=a.next_pc;actual_thumb=a.thumb;
        if(a.kind==BR&&condition_pass)actual_target=a.target;
        wrong_prediction=a.last&&a.predicted&&!a.match_fallthrough;
        if(a.kind==BR)wrong_prediction=a.direct?1'b0:
            (a.predicted?(condition_pass?!a.match_taken:!a.match_fallthrough):condition_pass);
        if(a.kind==SUFFIX)wrong_prediction=0;
        if(a.kind==BX&&condition_pass)begin
            actual_thumb=right_a[0];
            actual_target={right_a[31:2],right_a[1]&right_a[0],1'b0};
            wrong_prediction=!a.predicted||a.pred_target!={right_a[31:2],right_a[1]&right_a[0],right_a[0]};
        end
        // ALU/load PC writes are validated by M/W; never put an ALU adder
        // through target equality and into the front-end clear network.
        if(condition_pass&&a.dest[0]==15&&
           (a.writes[0]||((a.kind==MEM||a.kind==BLOCK)&&a.ins[20])))
            wrong_prediction=0;
        if(a.fault)wrong_prediction=0;
    end
    always_comb begin
                o_pc=a.pc;o_instruction=a.ins;o_kind=a.kind;
                o_thumb=a.thumb;o_fault=a.fault;o_first=a.first;o_last=a.last;
                o_condition_pass=condition_pass&&!a.fault;o_dest=a.dest;
                o_psr_source=right_a;o_saved_psr=a.kind==DP?store_a:special_a;
                o_original_base=left_a;o_spsr_tag=a.spsr_tag;
                o_next_pc=a.next_pc;o_predicted=a.predicted;o_prediction_target=a.pred_target;
                o_cpsr={flags,a.cpsr_low};o_cpsr_next={next_flags,a.cpsr_low};
                o_write_flags=will_write_flags;
                o_write=a.writes&{2{condition_pass&&!a.fault}};
                o_result[0]=a.byte_move?byte_shifted:alu_result;o_result[1]=0;
                o_address=cache_address;
                o_store_data=store_a;
                o_memory=(a.kind==MEM||a.kind==BLOCK||a.kind==SWP)&&condition_pass&&!a.fault;
                o_store=(a.kind==SWP||((a.kind==MEM||a.kind==BLOCK)&&!a.ins[20]))&&condition_pass&&!a.fault;
                o_pc_write=((a.writes[0]&&a.dest[0]==15)||(a.kind==SUFFIX&&!a.direct))&&condition_pass&&!a.fault;
                for(int lane=0;lane<2;lane++)if(a.dest[lane]==15)o_write[lane]=0;
                case(a.kind)
                    MRS:o_result[0]=a.cpsr_read?{flags,special_a[27:0]}:special_a;
                    BR:o_result[0]={a.next_pc[31:1],a.thumb};
                    // The suffix adds a late LR and never writes lane 1.
                    SUFFIX:o_result={address_sum,a.next_pc[31:1],a.thumb};
                    PREFIX:o_result[0]=a.target;
                    MUL:o_result[0]=mult_result[31:0];
                    MULL:begin o_result[0]=mult_result[31:0];o_result[1]=mult_result[63:32];end
                    MEM:o_result[1]=address_sum;
                    BLOCK:o_result[1]=left_a+{{24{a.wb_offset[7]}},a.wb_offset};
                    SWP:o_store_data=right_a;
                    default:;
                endcase
                o_record_pointer=a.ras_pointer;o_record_count=a.ras_count;
                o_record_pred_hit=a.pred_hit;o_record_pred_state=a.pred_state;
                o_record_thumb=a.kind==BX?right_a[0]:a.thumb;
    end
    // When the bypass pair advances, only S can gain a new
    // producer from A. An instruction held in A just shifts M to W.
    logic [3:0][1:0][1:0] s_current,a_current;
    (* keep *) logic [3:0][1:0] s_from_a;
    always_comb for(int src=0;src<4;src++)for(int lane=0;lane<2;lane++)begin
        s_from_a[src][lane]=i_tag[src]==i_advance_a_tag[lane];
        for(int prod=0;prod<2;prod++)begin
            s_current[src][prod][lane]=DIRECT_PORTS ?
                i_next_write[prod][lane]&&i_tag[src]==i_next_tag[prod][lane] :
                i_forward_match[src][prod][lane];
            a_current[src][prod][lane]=DIRECT_PORTS ?
                i_next_write_hold[prod][lane]&&a.tag[src]==i_next_tag[prod][lane] :
                a.match[src][prod][lane];
        end
    end
    localparam integer STAY=0, MOVE=1, BUBBLE=2;
    logic [1:0][3:0][1:0][1:0] hold_match;
    logic [2:0][3:0][1:0][1:0] enter_match;
    // Save the stage that can block each operand. M shadows W even
    // on an ALU write. A saved wait only matters with no live match.
    function automatic logic [2:0] wait_mask(input logic [1:0][1:0] m);
        return {m[0][0],!(|m[0])&&m[1][0],!(|m)};
    endfunction
    (* keep *) logic [1:0][3:0][2:0] hold_track;
    (* keep *) logic [2:0][3:0][2:0] enter_track;
    (* keep *) logic [1:0][3:0][6:0] hold_pick;
    (* keep *) logic [2:0][3:0][6:0] enter_pick;
    wire [1:0] transition=!i_next_advance ? STAY[1:0] : i_advance_live ? MOVE[1:0] : BUBBLE[1:0];
    always_comb for(int src=0;src<4;src++)begin
        logic use_s;
        use_s=i_used[src]&&!i_early[src]&&!tag_pc[src]&&!tag_psr[src];
        hold_match[STAY][src]={4{a.late_used[src]}}&a_current[src];
        enter_match[STAY][src]={4{use_s}}&s_current[src];
        hold_match[MOVE][src]={hold_match[STAY][src][0],2'b0};
        enter_match[MOVE][src]={enter_match[STAY][src][0],s_from_a[src]&i_adv_write&{2{use_s}}};
        enter_match[BUBBLE][src]={enter_match[STAY][src][0],2'b0};
        for(int k=0;k<2;k++)begin
            hold_track[k][src]=wait_mask(hold_match[k][src]);
            hold_pick[k][src]=take_of(hold_match[k][src],src==0&&a.kind==BLOCK&&!a.first,
                k==STAY?i_load_owner[1]:i_load_owner[0]);
        end
        for(int k=0;k<3;k++)begin
            enter_track[k][src]=wait_mask(enter_match[k][src]);
            enter_pick[k][src]=take_of(enter_match[k][src],src==0&&i_kind==BLOCK&&!i_first,
                k==STAY?i_load_owner[1]:i_load_owner[0]);
        end
    end
    // synthesis translate_off
    always @(posedge i_clk) if(!DIRECT_PORTS&&!i_reset&&!i_flush&&!o_redirect) begin
        if(a_valid)for(int src=0;src<4;src++)begin
            assert ($onehot(a.take[src])) else $fatal(1,"A lost its bypass owner");
            if(a.take[src][6]||a.take[src][0])
                assert(a.take[src][6]==i_load_owner[1]&&late_value[src]==i_mw_value[1][0])
                    else $fatal(1,"Held W word and ALU result disagree");
        end
        for(int src=0;src<4;src++)for(int prod=0;prod<2;prod++)for(int lane=0;lane<2;lane++)begin
            if(a_valid)assert(a.match[src][prod][lane]==(a.late_used[src]&&
                i_mw_valid[prod][lane]&&a.tag[src]==i_mw_tag[prod][lane]))
                else $fatal(1,"A match moved without its producer");
            if(i_valid)assert(i_forward_match[src][prod][lane]==(i_used[src]&&
                i_mw_valid[prod][lane]&&i_tag[src]==i_mw_tag[prod][lane]))
                else $fatal(1,"S match moved without its producer");
        end
    end
    always @(posedge i_clk) if(!i_reset&&accept&&early_w[0]) begin
        assert ((s_wait[0]||(i_load_hit&&i_load_trust))&&operand[0]==i_mw_value[1][0])
            else $fatal(1,"W did not supply or reserve the early address base");
    end
    always @(posedge i_clk) if(!i_reset&&finish&&(a.kind==MUL||a.kind==MULL)) begin
        assert (product_z32==(product[31:0]==0)&&product_z64==(product==0))
            else $fatal(1,"Early zero flags disagree with the DSP product");
    end
    always @(posedge i_clk) if(!i_reset&&finish&&o_memory) begin
        if(late_base)
            assert (a.kind==MEM&&(!a.ins[24]||right_a==0))
                else $fatal(1,"An indexed transfer took the late base");
        else
            assert (address_base==left_a) else $fatal(1,"Lost the active address base");
        assert (o_address==((a.kind==SWP||(a.kind==MEM&&!a.ins[24])) ? left_a : address_sum))
            else $fatal(1,"Registered address operands disagree with ALU");
    end
    always @(posedge i_clk)
        if(!i_reset && a_valid && (a.kind==BLOCK || a.kind==MEM || a.kind==SUFFIX))
            assert(address_sum==alu_result) else $fatal(1,"address selected a logical operation");
    always_ff @(posedge i_clk)
        if(!i_reset && accept && annul)
            assert(finish && wrong_prediction && i_pc==a.next_pc &&
                   i_next_pc==a.target && i_thumb==a.thumb && i_first && i_last)
                else $fatal(1,"short branch did not skip a single sequential word");
    // synthesis translate_on
    // synthesis translate_off
    always @(posedge i_clk) if(!i_reset&&!i_flush&&!o_redirect) begin
        assert (a_space == (!a_valid || finish)) else $fatal(1,"Replaced a held A instruction");
        assert (!accept || a_space) else $fatal(1,"S advanced without A capacity");
    end
    // synthesis translate_on
    // PAYLOAD_FREE: a flush resets the control and valid state only (the
    // block below); the payload (A's record, the held operands, the
    // multiplier partials, the redirect/BTB fields) loads as it would
    // without the flush, and every reader of it is gated by a valid bit.
    always_ff @(posedge i_clk)begin
        if(i_reset)begin
            a_valid<=0;holding<=0;prepared<=0;s_pending<=0;
            o_redirect<=0;o_btb_pc<=0;o_btb_thumb<=0;
            o_btb_update<=0;o_btb_taken<=0;o_btb_hit<=0;o_btb_target<=0;o_btb_state<=0;o_btb_kind<=0;
            flags<=i_cpsr[31:28];interrupt_mask<=i_cpsr[7:6];o_serial_continue<=0;a<=a_t'(0);held<=0;held_amount<=0;held_rot<=0;block_base<=0;
            product_saved<=0;
            o_redirect_thumb<=0;o_redirect_target<=0;
            o_redirect_link<=0;o_redirect_pointer<=0;o_redirect_count<=0;o_redirect_action<=0;
        end else begin
            o_redirect<=0;o_btb_update<=0;o_serial_continue<=0;
            interrupt_mask<=next_interrupt_mask;
            if(i_flags_refresh)flags<=i_cpsr[31:28];
            if(i_valid)begin
                held<=operand;
                // A retired return is older than every live M/W match. It
                // may repair only an operand whose live producer has left.
                for(int src=0;src<4;src++)for(int port=0;port<2;port++)
                    if(repair_s[src]&&s_return_match[src][port])
                        held[src]<=i_return_data[port];
            end
            if(i_valid&&!accept)begin
                holding<=1;s_pending<=s_wait;
                for(int src=0;src<4;src++)for(int port=0;port<2;port++)
                    if(repair_s[src]&&s_return_match[src][port])s_pending[src]<=0;
            end
            if(i_valid&&can_prepare&&prepare_rm&&!prepared)
                prepared<=1;
            if(i_valid&&!prepared)begin
                if(i_reg_shift)begin held_amount<=operand[2][7:0];held_rot<=shift_type==0?5'(-operand[2][4:0]):operand[2][4:0];end
            end
            if(a_valid)begin
                a.left<=left_a;a.right<=right_a;
                a.special<=special_a;a.store_data<=store_a;
                a.pending<=a_wait;
                for(int src=0;src<4;src++)for(int port=0;port<2;port++)
                    if(repair_a[src]&&a_return_match[src][port])begin
                        case(src)
                            0:a.left<=i_return_data[port];1:a.right<=i_return_data[port];
                            2:a.special<=i_return_data[port];3:a.store_data<=i_return_data[port];
                        endcase
                        a.pending[src]<=0;
                    end
                for(int src=0;src<4;src++)begin
                    {a.track_m[src],a.track_w[src],a.track_pending[src]}<=hold_track[i_next_advance][src];
                    a.take[src]<=hold_pick[i_next_advance][src];
                    a.match[src]<=hold_match[i_next_advance][src];
                end
            end
            // BTB_FREE: what a finishing branch trains the predictor with.
            if(a_valid)begin
                o_btb_pc<=a.pc;o_btb_thumb<=a.thumb;
                o_btb_taken<=condition_pass;o_btb_hit<=a.pred_hit;o_btb_state<=a.pred_state;
                o_btb_target<=a.kind==BX?{right_a[31:2],right_a[1]&right_a[0],right_a[0]}:{a.target[31:1],a.thumb};
                o_btb_kind<=a.kind==SUFFIX||(a.kind==BR&&a.ins[24])?2'd1:
                    a.kind==BX&&a.ins[3:0]==14?2'd2:2'd0;
            end
            if(mac_phase)product_saved<=product;
            if(finish)begin
                a_valid<=0;flags<=next_flags;
                o_serial_continue<=a.kind==MSR&&!a.ins[22]&&a.ins[16]&&msr_same_mode&&!a.fault;
                if(a.kind==BLOCK&&a.first)block_base<=left_a;
                o_btb_update<=(a.kind==BR||a.kind==BX||(a.kind==SUFFIX&&a.direct))&&!a.fault&&!(accept&&can_skip);
                o_redirect<=wrong_prediction&&!(accept&&annul);
                o_redirect_target<={actual_target[31:1],1'b0};o_redirect_thumb<=actual_thumb;
                o_redirect_link<={a.next_pc[31:1],a.thumb};
                o_redirect_pointer<=a.ras_pointer;o_redirect_count<=a.ras_count;
                o_redirect_action<=condition_pass&&a.kind==BR&&a.ins[24]?2'd1:
                    condition_pass&&a.kind==BX&&a.ins[3:0]==14?2'd2:2'd0;
            end
            if(accept)begin
                a_valid<=!annul;holding<=0;prepared<=0;s_pending<=0;
            end
            if(a_space)begin
                a.short_skip<=i_kind==BR&&!i_fault&&!i_direct&&!i_predicted&&i_instruction[24:0]==0;
                a.pc<=i_pc;a.ins<=i_instruction;a.next_pc<=i_next_pc;a.target<=i_branch_target;
                a.pred_target<=i_pred_target;a.cpsr_low<={i_cpsr[27:8],interrupt_mask,i_cpsr[5:0]};a.kind<=i_kind;a.condition<=i_condition;
                a.thumb<=i_thumb;a.fault<=i_fault;a.first<=i_first;a.last<=i_last;
                a.direct<=i_direct;a.predicted<=i_predicted;a.match_taken<=i_match_taken;
                a.match_fallthrough<=i_match_fallthrough;a.pred_hit<=i_pred_hit;a.pred_state<=i_pred_state;a.ras_pointer<=i_ras_pointer;a.ras_count<=i_ras_count;
                a.byte_move<=i_kind==DP&&!i_early[1]&&!i_instruction[25]&&i_instruction[11:10]!=0;
                a.spsr_tag<=i_tag[2];a.self_dep<=i_self_dep;a.dest<=i_dest;a.writes<=planned_writes;a.left<=operand[0];a.right<=shifted;
                a.store_data<=operand[3];a.special<=operand[2];a.cpsr_read<=tag_psr[2];
                a.op<=i_instruction[24:21];a.set_flags<=i_instruction[20]||(i_kind==DP&&i_instruction[24:23]==2'b10);
                a.shift_carry<=shift_carry;a.carry_preserve<=carry_preserve;a.rrx<=rrx;a.wb_offset<=i_writeback_offset;
                a.tag<=i_tag;
                for(int src=0;src<4;src++)begin
                    // Only a source with no live match can consume the
                    // saved wait. M and W test the current load owners
                    // directly. If the owner leaves before returning the
                    // word, the held-record update saves that wait.
                    a.pending[src]<=i_used[src]&&(src==0||!i_early[src])&&s_wait[src];
                    a.late_used[src]<=i_used[src]&&!i_early[src]&&!tag_pc[src]&&!tag_psr[src];
                    {a.track_m[src],a.track_w[src],a.track_pending[src]}<=enter_track[transition][src];
                    a.take[src]<=enter_pick[transition][src];
                    a.match[src]<=enter_match[transition][src];
                end
                if(i_kind==MEM)begin
                    a.op<=i_instruction[23]?4'd4:4'd2;a.rrx<=rrx;
                    if(i_instruction[27:26]==1&&!i_instruction[25])begin a.right<={20'd0,i_instruction[11:0]};a.rrx<=0;end
                    if(i_instruction[27:26]==0&&i_instruction[22])begin a.right<={24'd0,i_instruction[11:8],i_instruction[3:0]};a.rrx<=0;end
                end
                if(i_kind==BLOCK)begin
                    a.op<=4;a.left<=operand[0];a.right<={{24{i_offset[7]}},i_offset};a.rrx<=0;
                end
                if(i_kind==BX||i_kind==SWP)begin a.right<=operand[1];a.rrx<=0;end
                if(i_kind==SUFFIX)begin a.op<=4;a.right<={20'd0,i_instruction[10:0],1'b0};a.rrx<=0;end
                // Completion wins over class-specific raw operand captures
                // (BX/SWP Rm and the first block base) on this same edge.
                for(int src=0;src<4;src++)begin
                    for(int port=0;port<2;port++)
                        if(i_used[src]&&!i_early[src]&&repair_s[src]&&s_return_match[src][port])begin
                            case(src)
                                0:a.left<=i_return_data[port];1:a.right<=i_return_data[port];
                                2:a.special<=i_return_data[port];3:a.store_data<=i_return_data[port];
                            endcase
                            a.pending[src]<=0;
                        end
                end
            end
            if(o_redirect)begin a_valid<=0;holding<=0;prepared<=0;end
            if(i_flush)begin
                a_valid<=0;holding<=0;prepared<=0;s_pending<=0;
                o_redirect<=0;o_btb_update<=0;o_serial_continue<=0;
                flags<=i_cpsr[31:28];interrupt_mask<=i_cpsr[7:6];
            end
        end
    end
endmodule
