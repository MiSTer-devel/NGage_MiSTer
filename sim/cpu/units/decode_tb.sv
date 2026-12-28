// SPDX-License-Identifier: GPL-3.0-or-later
module decode_tb;
    logic i_clk, i_reset, i_flush;
    logic i_valid;
    logic o_ready;
    logic [31:0] i_pc, i_word;
    logic i_thumb, i_fault;
    logic [4:0] i_mode;
    logic i_predicted, i_pred_hit;
    logic [31:0] i_pred_target;
    logic [1:0] i_pred_state, i_pred_kind;
    logic [2:0] i_ras_pointer;
    logic [3:0] i_ras_count;
    logic i_wen;
    logic [39:0] i_wr_addr_a, i_wr_addr_b, i_wr_addr_c;
    logic [6:0] i_locked;
    logic [3:0][5:0] i_early_tag;
    logic [3:0] i_early_valid;
    logic i_a_finish=0;
    logic [31:0] i_wr_data_a, i_wr_data_b, i_wr_data_c;
    logic i_ready;
    wire i_ready_payload=i_ready;
    // W's write tags are the indices of the bench's one-hot write masks
    // (16: none).
    logic [5:0] i_wr_tag_a, i_wr_tag_b;
    logic i_wr_pair;
    logic [6:0] i_wr_tag_c;
    always_comb begin
        i_wr_tag_a=6'd16; i_wr_tag_b=6'd16; i_wr_tag_c=0;
        for(int r=0;r<40;r++)begin
            if(i_wr_addr_a[r])i_wr_tag_a=6'(r);
            if(i_wr_addr_b[r])i_wr_tag_b=6'(r);
            if(i_wr_addr_c[r])i_wr_tag_c={1'b1,6'(r)};
        end
        i_wr_pair=|i_wr_addr_b;
    end
    wire o_self_dep;
    wire [18:0] o_shift_pre;
    wire [3:0][1:0] o_tag_class;
    // The core's register file (arm925t_register_file) as this bench's model:
    // A and B written under i_wen, C always, C > B > A on the same edge,
    // each write visible from the next clock. Decode reads it through
    // o_rf_tag/i_rf_value, as in the core.
    logic [39:0][31:0] model_rf;
    always_ff @(posedge i_clk)
        if(i_reset)model_rf<='0;
        else for(int r=0;r<40;r++)begin
            if(i_wen&&i_wr_addr_a[r])model_rf[r]<=i_wr_data_a;
            if(i_wen&&i_wr_addr_b[r])model_rf[r]<=i_wr_data_b;
            if(i_wr_addr_c[r])model_rf[r]<=i_wr_data_c;
        end
    logic [3:0][5:0] o_rf_tag;
    logic [3:0][31:0] i_rf_value;
    always_comb for(int n=0;n<4;n++)i_rf_value[n]=(o_rf_tag[n]<6'd40) ? model_rf[o_rf_tag[n]] : 32'd0;
    logic o_valid;
    logic [31:0] o_pc, o_instruction, o_pc_base, o_next_pc;
    logic [15:0] o_raw;
    logic [4:0] o_mode;
    logic o_thumb, o_fault, o_force_align, o_reg_shift;
    logic [3:0] o_kind, o_condition;
    logic [3:0][5:0] o_tag;
    logic [3:0] o_used;
    logic [3:0][31:0] o_value;
    logic [1:0][5:0] o_dest;
    logic [1:0] o_writes;
    logic [3:0] o_early;
    logic o_first, o_last;
    logic [4:0] o_reg_count;
    logic signed [7:0] o_offset, o_writeback_offset;
    logic [3:0] o_transfer_reg;
    logic [31:0] o_branch_target;
    logic o_direct, o_match_taken, o_match_fallthrough;
    logic o_predicted, o_pred_hit;
    logic [31:0] o_pred_target;
    logic [1:0] o_pred_state, o_pred_kind;
    logic [2:0] o_ras_pointer;
    logic [3:0] o_ras_count;
    logic o_hazard;
    logic [5:0][5:0] i_load_tag='0;
    logic [5:0] i_load_valid=0,i_load_speculate=0;
    logic i_w_load_hit=0;
    wire o_load_wait,o_writer_check,o_writer_m;
    logic pair_moves=0;
    logic o_redirect, o_redirect_thumb;
    logic [31:0] o_redirect_target, o_redirect_link;
    logic [2:0] o_redirect_pointer;
    logic [3:0] o_redirect_count;
    logic [1:0] o_redirect_action;
    arm925t_decode dut (.o_rf_row(),.o_held(),.i_block_flags(4'b0),.i_block_flags_stable(1'b0),.i_serial_continue(1'b1),.i_return_next_tag(6'd0),.o_return_match(),.i_forward_tag('0),.i_advance_tag('0),.i_forward_advance(pair_moves),.i_advance_live(1'b1),.i_forward_new('0),.i_forward_load('0),.o_forward_grant(),.i_forward_write('0),.o_forward_match(),.o_pending(),.*);
    wire unused = &{1'b0,o_self_dep,o_shift_pre,o_tag_class,o_ready,o_valid,o_pc,o_instruction,o_pc_base,o_next_pc,o_raw,o_mode,o_thumb,o_fault,o_force_align,o_reg_shift,o_kind,o_condition,o_tag,o_used,o_value,o_dest,o_first,o_last,o_reg_count,o_offset,o_writeback_offset,o_transfer_reg,o_branch_target,o_direct,o_match_taken,o_match_fallthrough,o_predicted,o_pred_hit,o_pred_target,o_pred_state,o_pred_kind,o_ras_pointer,o_ras_count,o_hazard,o_redirect,o_redirect_thumb,o_redirect_target,o_redirect_link,o_redirect_pointer,o_redirect_count,o_redirect_action};
    int checks=0,cycles=0,redirects=0;
    logic [31:0] last_target=0;
    logic last_thumb=0;
    logic [1:0] last_action=0;
    // Events may precede their S record. Observe every registered pulse rather
    // than requiring a pulse at a particular receive() call.

    task automatic tick;
        #1;i_clk=1;#1;i_clk=0;#1;cycles++;
        if(o_redirect&&!i_reset)begin
            redirects++;last_target=o_redirect_target;
            last_thumb=o_redirect_thumb;last_action=o_redirect_action;
        end
    endtask
    task automatic check(input bit ok,input string message);
        checks++;assert(ok)else $fatal(1,"%s cycle=%0d pc=%h ins=%h kind=%0d",message,cycles,o_pc,o_instruction,o_kind);
    endtask
    function automatic logic [31:0] rf(input int r);return 32'hc0de0000|32'(r);endfunction
    function automatic int ref_bank(input int r,input int mode);
        if(mode==17&&r>=8&&r<=14)return r+10;
        if(r==13||r==14)case(mode)18:return r+12;19:return r+14;27:return r+16;23:return r+18;default:;endcase
        return r;
    endfunction
    task automatic seed_rf;
        i_wen=1;
        for(int r=0;r<40;r++)begin i_wr_addr_a=40'd1<<r;i_wr_data_a=rf(r);tick();end
        i_wen=0;i_wr_addr_a=0;
    endtask
    task automatic send(input logic [31:0] ins,input logic [31:0] pc=32'h1000,input bit thumb=0);
        int limit;limit=0;
        while(!o_ready&&limit<30)begin tick();limit++;end
        check(o_ready,"D1 capacity");i_valid=1;i_pc=pc;i_thumb=thumb;
        // With THUMB_HALF the core's fetch stores a Thumb instruction at pc[1]
        // in the low halfword (arm925t_fetch), so the bench sends it so.
        i_word=thumb&&pc[1]?{16'd0,ins[31:16]}:ins;tick();i_valid=0;
    endtask
    task automatic receive;
        int limit;limit=0;
        while(!o_valid&&limit<30)begin tick();limit++;end
        check(o_valid,"D2/S output progress");
    endtask
    task automatic single(input logic [31:0] ins,input logic [3:0] kind);
        int before_redirects;
        before_redirects=redirects;
        send(ins);receive();check(o_kind==kind&&o_instruction==ins,"ARM class and raw instruction");
        check(o_pc==32'h1000&&o_pc_base==32'h1008&&o_next_pc==32'h1004,"registered PC metadata");
        check(o_first&&o_last&&!o_thumb&&o_fault==i_fault,"ordinary single record");
        check(redirects==before_redirects+int'(o_direct&&(!i_predicted||!o_match_taken)),
              "exactly one redirect for a direct miss, none for a hit or nonbranch");
    endtask
    task automatic block_test(input logic [15:0] list,input bit p,u,l,s,input int mode,input int base=4);
        int n,seen,expected_offset,last_cycle,bank_mode,accepted;
        logic [31:0] ins;
        n=0;for(int r=0;r<16;r++)if(list[r])n++;
        ins=32'he8000000|(32'(p)<<24)|(32'(u)<<23)|(32'(s)<<22)|32'h00200000|(32'(l)<<20)|(32'(base)<<16)|{16'd0,list};
        i_mode=5'(mode);send(ins);accepted=cycles;receive();seen=0;last_cycle=cycles;
        check(cycles==accepted+2,"D1 acceptance to first S entry is two edges");
        expected_offset=u?(p?4:0):(-4*n+(p?0:4));
        bank_mode=s&&!(l&&list[15])?16:mode;
        for(int r=0;r<16;r++)if(list[r])begin
            check(o_valid&&o_kind==6&&o_instruction==ins,"streamed block record");
            check(o_transfer_reg==4'(r)&&o_reg_count==5'(n),"block list order/count");
            check(int'($signed(o_offset))==expected_offset+4*seen,"eight-bit block offset");
            check(int'($signed(o_writeback_offset))==(u?4*n:-4*n),"block writeback offset");
            check(o_first==(seen==0)&&o_last==(seen==n-1),"block boundaries");
            check(o_tag[0]==6'(ref_bank(base,mode))&&o_dest[1]==6'(ref_bank(base,mode)),"base bank preserved");
            check(o_tag[3]==6'(ref_bank(r,bank_mode))&&o_dest[0]==o_tag[3],"transfer bank/index");
            check(o_value[3]==rf(ref_bank(r,bank_mode)),"raw RF value for current transfer");
            check(o_used[0]==(seen==0)&&o_used[3]==!l,"block source usage");
            check(o_writes=={(seen==n-1)&&!(l&&list[base]),l},"block architectural writer lanes");
            check(o_used[2]==(l&&s&&r==15),"only final LDM PC with S reads SPSR");
            if(seen!=0)check(cycles==last_cycle+1,"one block register per clock");
            last_cycle=cycles;seen++;tick();
        end
        check(!o_valid,"block drains without extra register record");
        check(last_cycle==accepted+n+1,"block has no fixed setup or drain between transfers");
    endtask
    initial begin
        i_clk=0;i_reset=0;i_flush=0;i_valid=0;i_pc=0;i_word=0;i_thumb=0;i_fault=0;i_mode=0;i_predicted=0;i_pred_hit=0;i_pred_target=0;i_pred_state=0;i_pred_kind=0;i_ras_pointer=0;i_ras_count=0;i_wen=0;i_wr_addr_a=0;i_wr_addr_b=0;i_wr_addr_c=0;i_locked=0;i_early_valid=0;i_early_tag=0;i_wr_data_a=0;i_wr_data_b=0;i_wr_data_c=0;i_ready=0;
        // Compare both raw classifiers to the original expansion followed
        // by classify(). Include empty register lists and both BL halves.
        for(int mode=0;mode<2;mode++)begin
            i_mode=mode==0 ? 5'h10 : 5'h13;
            for(int op=0;op<65536;op++)begin
                i_thumb=1;
                i_word={16'ha55a,op[15:0]};
                #1;
                assert(dut.incoming_kind==dut.classify(dut.expanded[31:0],i_word[15:11],
                    i_thumb,dut.thumb_und,i_mode==5'h10,dut.reg_list==0))
                    else $fatal(1,"Thumb class word=%h expanded=%h got=%d",i_word,dut.expanded,dut.incoming_kind);
                i_thumb=0;
                i_word={op[15:0],op[0] ? 16'h0000 : 16'hf090};
                #1;
                assert(dut.incoming_kind==dut.classify(dut.expanded[31:0],i_word[15:11],
                    i_thumb,dut.thumb_und,i_mode==5'h10,dut.reg_list==0))
                    else $fatal(1,"ARM class word=%h",i_word);
            end
        end
        i_word=0;
        i_reset=1;i_ready=1;i_mode=5'h13;tick();i_reset=0;seed_rf();
        single(32'he0812003,0);check(o_used==3&&o_tag[0]==1&&o_tag[1]==3&&o_dest[0]==2,"ADD indices");
        check(o_early==0,"unshifted ALU operands are late");
        check(o_writes==1,"ALU has one writer, not the unused Rn lane");
        check(o_value[0]==rf(1)&&o_value[1]==rf(3),"raw operands at S boundary");tick();
        single(32'he5912000,5);check(o_early==0,"plain LDR can use a late address");tick();
        single(32'he4812004,5);check(o_early==0&&o_writes==2,"post-index STR updates Rn separately");tick();
        single(32'he6812003,5);check(o_early==0,"post-index STR takes both address operands late");tick();
        single(32'he1d120b0,5);check(o_early==0,"plain LDRH uses the late base");tick();
        single(32'he1d121b0,5);check(o_early==0,"split immediate accepts a late base");tick();
        single(32'he19120b3,5);check(o_early==0,"LDRH uses an unshifted register offset");tick();
        single(32'he5912004,5);check(o_early==0,"immediate load accepts a late Rn");tick();
        single(32'he7812003,5);check(o_early==0&&o_used[3],"unshifted store takes Rm, Rn and Rd late");tick();
        single(32'he7912063,5);check(o_early==2,"RRX consumes the offset in S");tick();
        single(32'he7812103,5);check(o_early==2,"scaled store consumes only Rm in S");tick();
        single(32'he6112023,5);check(o_early==2,"post-index LSR #32 still uses S");tick();
        single(32'he1a02413,0);check(o_early==6,"shift value and amount are early");check(o_reg_shift&&o_used==6&&o_tag[2]==4,"register shift index");tick();
        single(32'he1a02403,0);check(o_early==0&&o_used==2,"MOV LSL by 8 takes Rm late");tick();
        single(32'he1a02c23,0);check(o_early==0&&o_used==2,"MOV LSR by 24 takes Rm late");tick();
        single(32'he1b02403,0);check(o_early==2,"MOVS keeps shift carry in S");tick();
        single(32'he1a02443,0);check(o_early==2,"MOV ASR stays in S");tick();
        single(32'he1a02483,0);check(o_early==2,"MOV LSL by 9 stays in S");tick();
        single(32'he10f2000,1);check(o_tag[2]==17&&o_used==4,"MRS CPSR");tick();
        single(32'he14f3000,1);check(o_tag[2]==37,"MRS banked SPSR");tick();
        single(32'he591200c,5);check(o_writes==1,"load without writeback writes only Rd");
        check(o_used==9&&o_tag[0]==1&&o_tag[3]==2&&o_dest[0]==2&&o_self_dep,"LDR orders on Rd");tick();
        single(32'he581200c,5);check(o_writes==0,"store without writeback has no writers");check(o_used==9&&o_tag[3]==2,"store data index");tick();
        single(32'he1d120b2,5);check(o_used==9&&o_tag[0]==1&&o_tag[3]==2&&o_self_dep,"LDRH orders on Rd");tick();
        single(32'he1012093,12);check(o_used==3&&o_dest[0]==2,"SWP indices");tick();
        single(32'he0020391,13);check(o_tag[1]==1&&o_tag[2]==3&&o_dest[0]==2,"multiply indices");tick();
        single(32'he0832190,14);check(o_dest[0]==2&&o_dest[1]==3,"long multiply destinations");tick();
        single(32'he12fff1e,4);check(o_tag[1]==28&&!o_redirect,"BX reads SVC LR and remains late");tick();
        i_mode=5'h10;single(32'hee070f10,8);tick();i_mode=5'h13;
        single(32'hf1a00000,8);check(o_condition==14,"ARMv4 NV undefined is unconditional");tick();
        single(32'he8900000,8);tick();
        single(32'he1500001,0);check(o_writes==0,"CMP has no writers");tick();
        single(32'he4912004,5);check(o_writes==3,"postindex load writes Rd and Rn");tick();
        single(32'he4a12004,5);check(o_writes==2,"postindex store writes only Rn");tick();
        single(32'hee113f10,7);check(o_writes==1,"MRC writes its GPR");tick();
        single(32'hee11ff10,7);check(o_writes==0,"MRC to PC writes only flags");tick();
        // Same-edge writes use the register file's C > B > A priority.
        send(32'he0812003);tick();i_wen=1;i_wr_addr_a=2;i_wr_addr_b=2;i_wr_addr_c=2;
        i_wr_data_a=32'haaaa;i_wr_data_b=32'hbbbb;i_wr_data_c=32'hcccc;tick();
        check(o_valid&&o_value[0]==32'hcccc,"RF same-edge write-through priority");
        i_wen=0;i_wr_addr_a=0;i_wr_addr_b=0;i_wr_addr_c=0;tick();seed_rf();
        // A locked source stalls D2, not a forwarding network or the output.
        i_locked={1'b1,6'd1};send(32'he0812003);repeat(4)tick();
        check(o_hazard&&!o_valid,"D2 load-use scoreboard stall");i_locked=0;tick();
        check(o_valid&&o_value[0]==rf(1),"registered lock release admits D2");tick();
        i_locked={1'b1,6'd0};single(32'he1a02003,0);check(!o_hazard,"unused Rn does not stall MOV");i_locked=0;tick();
        // MOV r2,r3 writes W's load destination without reading it.
        // Issue on a hit. On a miss the writer must stay in S, even
        // while ownership transfers from W to the background lock.
        i_load_tag[4]=2;i_load_valid[4]=1;i_load_speculate[4]=1;
        i_w_load_hit=1;
        single(32'he1a02003,0);
        check(!o_load_wait,"a W hit allows the independent writer to pass");tick();
        i_w_load_hit=0;
        single(32'he1a02003,0);
        check(o_load_wait,"W miss holds independent writer");i_ready=0;
        repeat(3)begin tick();check(o_valid&&o_load_wait,"old load still in W");end
        i_locked={1'b1,6'd2};i_load_valid[4]=0;
        repeat(4)begin tick();check(o_valid&&o_load_wait,"same register locked by fill");end
        i_locked=0;tick();
        check(o_valid&&!o_load_wait,"release held writer after return");
        i_ready=1;tick();
        i_load_valid[4]=1;
        single(32'he1a02003,0);
        check(o_load_wait,"second miss reserves writer");
        i_ready=0;i_flush=1;tick();i_ready=1;i_flush=0;
        check(!o_load_wait&&!o_valid,"flush cancels held writer");
        i_load_valid[4]=0;i_load_speculate[4]=0;i_load_tag[4]=0;
        // The same register can move through a skid slot and M
        // before reaching W. Neither transition releases the writer.
        i_load_tag[1]=2;i_load_valid[1]=1;i_load_speculate[1]=1;
        single(32'he1a02003,0);
        check(o_load_wait,"younger MOV waits for A load");i_ready=0;
        i_load_tag[5]=2;i_load_valid=6'b100000;i_load_speculate=i_load_valid;
        repeat(3)begin tick();check(o_valid&&o_load_wait,"load held in skid");end
        i_load_tag[3]=2;i_load_valid=6'b001000;i_load_speculate=i_load_valid;
        tick();check(o_valid&&o_load_wait,"older load in M");
        i_load_tag[4]=2;i_load_valid=6'b010000;i_load_speculate=i_load_valid;
        i_w_load_hit=1;tick();
        check(o_valid&&!o_load_wait,"release on W hit");
        // With a running pair, an M reservation reaches W with S.
        // A stopped pair must still interlock the very same writer.
        i_load_valid=0;i_load_speculate=0;i_w_load_hit=0;i_ready=1;tick();
        i_load_tag[3]=2;i_load_valid=6'b001000;i_load_speculate=i_load_valid;
        pair_moves=1;single(32'he1a02003,0);
        check(o_valid&&!o_load_wait&&o_writer_check,"carry M reservation to W");
        i_load_tag[4]=2;i_load_valid=6'b010000;i_load_speculate=i_load_valid;
        i_ready=0;pair_moves=0;tick();
        check(o_load_wait&&o_writer_check,"retain writer on stopped W");
        i_w_load_hit=1;tick();
        check(!o_load_wait&&!o_writer_check,"release after trusted W");
        i_ready=1;i_load_valid=0;i_load_speculate=0;i_load_tag=0;i_w_load_hit=0;tick();
        // The older A load advances, leaving the new writer in
        // S alongside M. If S is held, recheck against W instead.
        pair_moves=1;i_a_finish=1;
        i_load_tag[1]=2;i_load_valid=6'b000010;i_load_speculate=i_load_valid;
        single(32'he1a02003,0);
        check(o_valid&&!o_load_wait&&o_writer_m&&!o_writer_check,"advance with A reservation");
        i_ready=0;i_load_tag[3]=2;i_load_valid=6'b001000;i_load_speculate=i_load_valid;
        tick();check(!o_load_wait&&!o_writer_m&&o_writer_check,"held writer meets W");
        i_load_tag[4]=2;i_load_valid=6'b010000;i_load_speculate=i_load_valid;
        tick();check(o_load_wait,"reservation stays after W miss");
        i_load_valid=0;i_load_speculate=0;i_load_tag=0;tick();
        i_ready=1;pair_moves=0;i_a_finish=0;tick();
        // Shifted operands can leave D2 while waiting for an ALU writer.
        // S must keep the lock while the producer is held in A.
        i_early_valid=1;i_early_tag[0]=1;single(32'he1a02001,0);
        check(!o_load_wait,"unshifted Rm permits late A pickup");tick();
        single(32'he1a02081,0);check(o_load_wait,"shifted Rm takes the S lock");
        i_ready=0;i_early_valid=4;i_early_tag[2]=1;
        repeat(4)begin tick();check(o_load_wait&&o_valid,"waiting for shifted Rm");end
        i_a_finish=1;tick();check(o_valid&&!o_load_wait,"Rm forwards from M");
        i_a_finish=0;i_early_valid=0;i_ready=1;tick();
        i_early_valid=1;i_early_tag[0]=4;single(32'he1a02413,0);
        check(o_load_wait&&o_reg_shift,"register shift amount waits in S");
        i_ready=0;i_early_valid=0;i_early_tag=0;tick();
        check(o_valid&&!o_load_wait,"annulled writer releases the shift");i_ready=1;tick();
        // Direct targets and both equality results are registered with S data.
        single(32'hea000002,3);check(o_direct&&last_target==32'h1010,"unpredicted direct branch");
        check(last_action==0&&!o_match_taken,"B repairs without RAS push");tick();
        single(32'heafffffc,3);check(last_target==32'hff8,"negative branch offset");tick();
        i_predicted=1;i_pred_hit=1;i_pred_target=32'h1010;
        single(32'heb000002,3);check(o_direct&&!o_redirect&&o_match_taken&&!o_match_fallthrough,"correct BL prediction");tick();
        i_pred_target=32'h1004;i_ras_pointer=3;i_ras_count=4;
        single(32'heb000002,3);check(o_redirect&&o_redirect_action==1&&o_redirect_link==32'h1004,"wrong BL prediction repair");
        check(o_match_fallthrough&&o_redirect_pointer==3&&o_redirect_count==4,"comparison and checkpoint alignment");tick();
        i_predicted=0;i_pred_hit=0;i_pred_target=0;
        single(32'h0a000002,3);check(!o_direct&&!o_redirect&&o_condition==0,"conditional branch waits for A flags");tick();
        i_fault=1;single(32'hea000002,3);check(!o_redirect,"fault suppresses speculative direct redirect");i_fault=0;tick();
        i_fault=1;i_locked={1'b1,6'd4};single(32'he8b4ffff,6);
        check(o_fault&&o_last&&o_used==0&&!o_hazard,"faulted block is one operand-free exception record");
        i_fault=0;i_locked=0;tick();check(!o_valid,"faulted block does not expand");
        // Thumb word lanes, raw expansion and paired/unpaired BL halves.
        send(32'h2001ffff,32'h1002,1);receive();check(o_instruction==32'he3b00001&&o_raw==16'h2001,"Thumb upper halfword expansion");tick();
        send(32'h0000e7fe,32'h2000,1);receive();check(last_target==32'h2000&&last_thumb,"Thumb direct branch target");tick();
        send(32'h0000f001,32'h2000,1);send(32'hf8020000,32'h2002,1);receive();
        check(o_kind==10&&o_branch_target==32'h3004,"Thumb prefix target register");tick();
        check(o_valid&&o_kind==11&&o_direct&&o_redirect_target==32'h3008&&o_redirect_link==32'h2005,"paired suffix bypasses registered prefix sum");tick();
        send(32'hf8020000,32'h4002,1);receive();check(o_kind==11&&!o_direct&&o_used[0]&&o_tag[0]==28,"standalone suffix reads SVC LR later");tick();
        send(32'h0000d0fd,32'h6000,1);receive();
        check(o_kind==3&&o_condition==0&&!o_direct&&o_branch_target==32'h5ffe,"Thumb conditional negative target remains late");tick();
        i_predicted=1;i_pred_target=32'h6000;
        send(32'h0000e7fe,32'h6000,1);receive();
        check(o_redirect&&!o_match_taken&&o_redirect_thumb,"same address with wrong predicted state must repair");tick();
        i_predicted=0;i_pred_target=0;
        send(32'h0000f7ff,32'h7000,1);send(32'hffff0000,32'h7002,1);receive();
        check(o_kind==10&&o_branch_target==32'h6004,"negative Thumb prefix displacement");tick();
        check(o_valid&&o_kind==11&&o_direct&&o_redirect_target==32'h7002,"maximum paired Thumb suffix displacement");tick();
        send(32'h0000de01,32'h4000,1);receive();check(o_kind==8&&o_condition==14,"Thumb reserved condition undefined");tick();
        // Thumb list extraction runs beside expansion: implicit LR/PC and
        // PUSH/POP stack offsets must match the expanded ARM transfer.
        send(32'h0000b503,32'h5000,1);receive();
        check(o_kind==6&&o_reg_count==3&&o_transfer_reg==0&&o_offset==-8'sd12&&o_tag[0]==27,"Thumb PUSH count/base/first");tick();
        check(o_valid&&o_transfer_reg==1&&o_offset==-8'sd8,"Thumb PUSH next");tick();
        check(o_valid&&o_transfer_reg==14&&o_tag[3]==28&&o_last&&o_offset==-8'sd4,"Thumb PUSH implicit banked LR");tick();
        send(32'hbd030000,32'h5002,1);receive();
        check(o_kind==6&&o_reg_count==3&&o_transfer_reg==0&&o_offset==0,"Thumb POP count/first");tick();
        check(o_valid&&o_transfer_reg==1&&o_offset==4,"Thumb POP next");tick();
        check(o_valid&&o_transfer_reg==15&&o_last&&o_offset==8&&!o_direct&&!o_redirect,"Thumb POP PC remains a late return");tick();
        // The early redirect cannot consume its branch while S is occupied.
        i_ready=0;single(32'he1a00000,0);
        begin
            int events;events=redirects;
            send(32'hea000000,32'h9000);
            check(!o_redirect,"direct fetch first enters D1");tick();
            check(o_redirect&&o_redirect_target==32'h9008,"direct branch redirects at D2 entrance");
            repeat(5)tick();
            check(o_valid&&o_pc==32'h1000&&redirects==events+1,"early branch owner retained behind held S");
            i_ready=1;tick();
            check(o_valid&&o_pc==32'h9000&&o_direct,"early branch reaches S exactly once after hold");
            tick();check(!o_valid&&redirects==events+1,"no duplicate redirect or branch record");
        end
        // An older wrong-target prediction beats a younger unpredicted branch
        // accepted at the same edge. The younger record must be killed.
        begin
            int events;events=redirects;
            i_predicted=1;i_pred_target=32'hdead0000;
            send(32'hea000000,32'ha000);
            i_predicted=0;i_pred_target=0;
            send(32'hea000000,32'hb000);
            check(!o_redirect,"direct fetch first enters D1");tick();
            check(o_redirect&&o_redirect_target==32'ha008&&o_pc==32'ha000,
                  "older late redirect wins simultaneous younger early redirect");
            tick();repeat(3)tick();
            check(!o_valid&&redirects==events+1,"wrong-path early branch killed");
        end
        // An older exception flush supersedes an early direct redirect and
        // its held owner, without admitting any target record.
        i_ready=0;single(32'he1a00000,0);send(32'hea000000,32'hc000);
        check(!o_redirect,"direct fetch first enters D1");tick();
        check(o_redirect&&o_redirect_target==32'hc008,"D2 owns redirect before flush");
        i_flush=1;tick();i_flush=0;i_ready=1;repeat(3)tick();
        check(!o_valid&&!o_redirect,"older flush cancels held early redirect owner");
        // The direct branch PC sum must wrap at 32 bits, with
        // signed offsets and either Thumb word lane. Reference ordinary +.
        begin
            logic [31:0] state,pc,ins,expected;
            logic [15:0] half_ins;
            int events;
            state=32'h8f13627d;
            for(int n=0;n<4096;n++)begin
                state=state^(state<<13);state=state^(state>>17);state=state^(state<<5);
                pc=(n<4 ? 32'hfffffff0+32'(n*4) : state)&32'hfffffffc;
                ins=32'hea000000|{8'd0,state[23:0]};
                expected=pc+32'd8+{{6{ins[23]}},ins[23:0],2'b0};
                events=redirects;send(ins,pc);receive();
                check(o_branch_target==expected&&last_target==expected&&redirects==events+1,
                      "ARM branch signed sum and wrap");tick();
                half_ins={5'b11100,state[10:0]};pc=pc|{30'd0,state[11],1'b0};
                expected=pc+32'd4+{{20{half_ins[10]}},half_ins[10:0],1'b0};
                events=redirects;send(pc[1]?{half_ins,16'h46c0}:{16'h46c0,half_ins},pc,1);receive();
                check(o_branch_target==expected&&last_target==expected&&last_thumb&&redirects==events+1,
                      "Thumb branch signed sum, lane and wrap");tick();
            end
        end
        // Full-mask/sparse lists across addressing modes and bank selections.
        for(int mode_n=0;mode_n<7;mode_n++)begin
            int mode;case(mode_n)0:mode=16;1:mode=17;2:mode=18;3:mode=19;4:mode=23;5:mode=27;default:mode=31;endcase
            for(int a=0;a<4;a++)begin
                block_test(16'hffff,1'(a&1),1'((a>>1)&1),0,0,mode,13);
                block_test(16'h8103,1'(a&1),1'((a>>1)&1),1,1,mode,13);
                block_test(16'h4103,1'(a&1),1'((a>>1)&1),0,1,mode,13);
            end
        end
        // Every nonempty mask: count/first/next scan; rotate IA/IB/DA/DB.
        for(int mask=1;mask<65536;mask++)block_test(16'(mask),1'(mask&1),1'((mask>>1)&1),1'((mask>>2)&1),0,19);
        // Every pending lane can block a shifted source. An invalid or
        // different destination must not block it; a held S payload must
        // remain intact while the pending hazard changes behind it.
        for(int lane=0;lane<4;lane++)begin
            i_early_tag=0;i_early_tag[lane]=3;i_early_valid=0;
            single(32'he1a02083,0);check(!o_load_wait&&!o_hazard,"invalid pending lane permits shifted Rm");tick();
            i_early_valid=4'(1<<lane);i_early_tag[lane]=4;
            single(32'he1a02083,0);check(!o_load_wait&&!o_hazard,"different pending tag permits shifted Rm");tick();
            i_early_tag[lane]=3;single(32'he1a02083,0);
            check(o_load_wait,"each pending lane acquires a lock");i_ready=0;
            i_early_valid=4'(4<<(lane%2));i_early_tag[2+lane%2]=3;
            repeat(3)begin tick();check(o_load_wait&&o_valid,"each pending lane holds shifted Rm");end
            i_a_finish=1;tick();
            check(o_valid&&!o_load_wait&&o_instruction==32'he1a02083,"pending lane releases once");
            i_a_finish=0;i_early_valid=0;i_ready=1;tick();
        end
        i_early_tag=0;
        // Registered output and two D1 slots absorb a downstream hold.
        i_mode=5'h13;i_ready=0;
        for(int n=0;n<4;n++)send(32'he1a00000,32'h8000+32'(n*4));
        repeat(4)tick();check(!o_ready&&o_valid&&o_pc==32'h8000,"bounded decode capacity");
        begin
            logic [31:0] ins;
            logic [3:0][31:0] values;
            logic [3:0][5:0] tags;
            ins=o_instruction;values=o_value;tags=o_tag;
            repeat(5)begin
                i_early_valid=4'b1111;i_early_tag={6'd3,6'd2,6'd1,6'd0};
                tick();check(o_valid&&o_pc==32'h8000&&o_instruction==ins&&o_value==values&&o_tag==tags,
                             "S payload stable while held and pending tags change");
            end
            i_early_valid=0;i_early_tag=0;
        end
        i_ready=1;
        for(int n=0;n<4;n++)begin receive();check(o_pc==32'h8000+32'(n*4),"decode hold preserves order");tick();end
        i_ready=0;send(32'hea000000,32'h9000);repeat(2)tick();i_flush=1;tick();i_flush=0;#1;
        check(!o_valid&&!o_redirect&&o_ready,"older flush cancels records and local redirect");
        $display("PASS decode: %0d checks, %0d cycles",checks,cycles);$finish;
    end
endmodule
