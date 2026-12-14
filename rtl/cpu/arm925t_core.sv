// SPDX-License-Identifier: GPL-3.0-or-later
// The ARM925T's integer pipeline and its integration. Banked retirement and
// CP15 reuse ZAP by Revanth Kamaraj (rtl/cpu/NOTICE). See docs/CPU.md (The
// pipeline) for the stages.
// The names below label parts of this file; comments here and in the
// project's log (docs/PROGRESS-LOG.md) use them. The stages have their own
// (arm925t_fetch, arm925t_predict, arm925t_decode, arm925t_execute).
// REG_DONE: an initial access in RUN may complete W with the cache's
// fast ACK. Once blocked, capture the response before resuming the pair.
// A retry or fault also uses this path. The request is withdrawn while
// the saved response is consumed.
// REQ_FF: the cache request takes the fill boundary into account at
// its register. W's flush is registered separately on the same edge.
// RETURN_READY_FF: the return owner's lock comes from the cache's
// registered destination match (arm925t_dcache_fsm o_lock_return).
// TRUST_FF: the trust (the cache FSM's i_data_short_trust) and W's hit
// candidate are registers of their own.
// LOAD_CLASS: M, W and the skid record carry their load-ownership and
// speculation classes as record bits (ld, sp), set where a record is formed
// or changed, instead of decoding them from kind, last and dest every clock.
// W_CLASS: W's static completion terms (exception, coprocessor, SWP, block
// writeback) are registers loaded from M's record when W takes it.
// REDIRECT_EQ: W's redirect compares each load-word source with the
// predicted target in parallel and selects the result.
module arm925t_core #(
        // Reset vector. Safe to not override.
        parameter logic [31:0] RESET_VECTOR     = 32'd0,

        // Initial CPSR. Safe to not override.
        parameter logic [31:0] CPSR_INIT        = {24'd0, 1'd1,1'd1,1'd0,5'b10011},

        // Number of branch predictor entries.
        parameter logic [31:0] BP_ENTRIES       = 32'd512,

        // Depth of FIFO.
        parameter logic [31:0] FIFO_DEPTH       = 32'd16,

        // RAS depth.
        parameter logic [31:0] RAS_DEPTH        = 32'd4,

        // CPSR mode.
        parameter logic [31:0] CPSR_MODE        = 32'd4,

        // ARM925T options (see arm925t_top).
        parameter logic [31:0] CP15_ID          = 32'h54029252
)
(

// ------------------------------------------------
// Trace port
// ------------------------------------------------

// ------------------------------------------------
// Clock and reset. Reset is synchronous.
// ------------------------------------------------

input logic                              i_clk,
input logic                              i_reset,

// -------------------------------------------------
// Wishbone memory access for data.
// -------------------------------------------------

output logic                             o_data_wb_we,
output logic                             o_data_wb_cyc,
output logic                             o_data_wb_stb,
output logic[31:0]                       o_data_wb_adr,
input logic                              i_data_wb_ack,
input logic                              i_data_wb_err,
input logic  [31:0]                      i_data_wb_dat,
input logic [31:0] i_data_short_data,
input logic i_data_short_hit,
input logic i_data_ack_fast,      // arm925t_dcache_fsm o_ack_fast (REG_DONE)
input logic i_data_err_fast,      // arm925t_dcache_fsm o_err_fast: UNC_DONE's bus error
input logic i_data_short_trust,   // i_data_short_live && !fill_end_raw, registered in the cache FSM
output logic [31:0]                      o_data_wb_dat,
output logic  [3:0]                      o_data_wb_sel,

// Next state stuff for Wishbone data.
output logic [31:0]                      o_data_wb_adr_nxt,

// Check.
output logic [31:0]                      o_data_wb_adr_check,
output logic                             o_data_wb_we_check,
output logic                             o_data_wb_re_check,

// Data-side swap and effective access privilege.
output logic                             o_data_wb_swp,
output logic                             o_mem_user,

// ARM925T: the access on o_data_wb_* breaks the alignment rule (control bit
// A) and its full virtual address, for the FAR.
output logic                             o_data_wb_align_fault,
output logic [31:0]                      o_data_wb_va,
// ARM925T: how a load on o_data_wb_* turns the word into the register
// value (address bits 1:0, signed byte, unsigned byte, signed halfword,
// unsigned halfword), for loads the D-cache completes in the background.
output logic [5:0]                       o_data_wb_ldfmt,
output logic [5:0]                       o_data_wb_ldfmt_check,

// ARM925T: single-line D-cache operation (arm925t_cp15).
output logic                             o_dcache_line_req,
output logic [1:0]                       o_dcache_line_op,
output logic                             o_dcache_line_va,
output logic [31:0]                      o_dcache_line_addr,
output logic                             o_dcache_line_way,   // ARM925T
input  logic                             i_dcache_line_done,
input  logic                             i_dcache_writeback_busy,

// --------------------------------------------------
// Interrupts. Active high.
// --------------------------------------------------

input logic                              i_fiq,                  // FIQ signal.
input logic                              i_irq,                  // IRQ signal.

// ---------------------------------------------------
// Wishbone instruction access ports.
// ---------------------------------------------------

output logic     [31:0]                  o_instr_wb_adr, // Code address.
output logic                             o_instr_wb_cyc, // Qualified fetch request.
output logic                             o_instr_wb_stb, // Qualified fetch request.
output logic                             o_instr_wb_we,  // Always 0.
input logic [31:0]                       i_instr_wb_dat, // A 32-bit ZAP instruction.
input logic [31:0]                       i_instr_data_early,
input logic                              i_instr_hit,
input logic                              i_instr_wb_ack, // Instruction available.
input logic                              i_instr_wb_err, // Instruction abort fault.
output logic [3:0]                       o_instr_wb_sel, // wishbone byte select.

// Instruction wishbone nxt ports.
output logic     [31:0]                  o_instr_wb_adr_nxt,

// Check address.
output logic    [31:0]                   o_instr_wb_adr_check,

// Determines user or supervisory mode. Cache must use this for VM.
output logic      [CPSR_MODE:0]           o_cpsr,

// -----------------------------------------------------
// For MMU/cache connectivity.
// -----------------------------------------------------

output logic                             o_code_stall,
output logic                             o_data_stall,
input logic                              i_data_fill_busy,
input logic                              i_data_fill_busy_nxt,   // REQ_FF
// The D-cache kept the waiting request's lookups through the end of the
// fill: in the clock the fill has ended (i_data_fill_kept; its next value
// for the request register) the response is that request's and current.
input logic                              i_data_fill_keep_nxt,
input logic                              i_data_fill_kept,
input logic      [31:0]                  i_fsr,
input logic      [31:0]                  i_far,
output logic      [31:0]                 o_dac,o_dac_d,
output logic      [31:0]                 o_baddr,
output logic                             o_mmu_en,
output logic                             o_mmu_en_d,   // the same, for the data side (arm925t_cp15)
output logic      [1:0]                  o_sr,
output logic      [7:0]                  o_pid,
output logic                             o_dcache_inv,
output logic                             o_icache_inv,
output logic                             o_dcache_clean,
output logic                             o_icache_clean,
output logic                             o_dtlb_inv,
output logic                             o_itlb_inv,
output logic                             o_writebuffer_en,
output logic                             o_dcache_en,
output logic                             o_icache_en,
input   logic                            i_dcache_inv_done,
input   logic                            i_icache_inv_done,
input   logic                            i_dcache_clean_done,
input   logic                            i_icache_clean_done,
input   logic                            i_icache_err2,
input logic i_icache_fill_pending, i_icache_fill_done, i_icache_fill_fault,
input   logic                            i_dcache_err2,

// -----------------------------------------------------
// Background load.
// -----------------------------------------------------

input   logic [63:0]                     i_dc_reg_idx, // Register to load to.
input   logic [31:0]                     i_dc_reg_dat, // Register data.
input   logic [5:0]                      i_dc_lock_tag, // Background load destination.
input   logic                            i_dc_lock_any, i_dc_lock_owner,
input   logic                            i_dc_lock_return,       // RETURN_READY_FF
input   logic                            i_dc_returning,         // critical beat returned
output logic [5:0] o_dc_lock_owner_hold, o_dc_lock_owner_advance,
output logic o_dc_lock_owner_move,
output  logic [5:0]                      o_dc_reg_idx_bin, // Binary index.

// -----------------------------------------------------
// ARM925T: debug trace taps, the writeback stage's inputs
// (rtl/mister/dbg_trace.sv watches them as sim/harness/coreboot_main.cpp does).
// -----------------------------------------------------

output  logic                            o_dbg_wb_valid,
output  logic                            o_dbg_wfi,       // ARM925T: in wait for interrupt
output  logic                            o_dbg_wb_dvalid,
output  logic                            o_dbg_wb_uop_last,
output  logic [1:0]                      o_dbg_wb_dabt,
output  logic                            o_dbg_wb_pabt,
output  logic                            o_dbg_wb_und,
output  logic                            o_dbg_wb_swi,
output  logic                            o_dbg_wb_irq,
output  logic                            o_dbg_wb_fiq,
output  logic [31:0]                     o_dbg_wb_pc,
output  logic [31:0]                     o_dbg_wb_cpsr,
output  logic [31:0]                     o_dbg_wb_cpsr_nxt,
// ARM925T: where the clocks go (rtl/mister/dbg_counters.sv): the data
// side's bus wait, the fetch's, no instruction out of the fetch FIFO, the
// issue, shifter and decode stalls, the ALU's flush (a branch the predictor
// got wrong) and the writeback's (an exception, a CP15 fence).
output  logic [7:0]                      o_dbg_stall,
output logic [1:0] o_dbg_fetch,
output logic o_instr_walk_ok     // WALK_GATE: the I-TLB may walk for the fetch

);

    logic d_ready;
    logic d_valid;
    logic [31:0] d_pc;
    logic [31:0] d_instruction;
    logic [31:0] d_pc_base;
    logic [31:0] d_next_pc;
    logic [15:0] d_raw;
    logic [4:0] d_mode;
    logic d_thumb;
    logic d_fault;
    logic d_force_align;
    logic d_reg_shift;
    logic [18:0] d_shift_pre;
    logic [3:0] d_kind;
    logic [3:0] d_condition;
    logic [3:0][5:0] d_tag;
    logic [3:0] d_used,d_early;
    logic d_self_dep;
    logic [3:0][1:0][1:0] d_forward_match;
    logic [3:0][4:0] d_forward_grant;
    logic [31:0] a_btb_pc;
    logic a_btb_thumb,a_record_pred_hit,a_record_thumb;
    logic [2:0] a_record_pointer;
    logic [3:0] a_record_count;
    logic [1:0] a_record_pred_state;
    logic [3:0][31:0] d_value;
    logic [1:0][5:0] d_dest;
    logic d_first;
    logic d_last;
    logic [4:0] d_reg_count;
    logic signed [7:0] d_offset;
    logic signed [7:0] d_writeback_offset;
    logic [3:0] d_transfer_reg;
    logic [31:0] d_branch_target;
    logic d_direct;
    logic d_match_taken;
    logic d_match_fallthrough;
    logic d_predicted;
    logic d_pred_hit;
    logic [31:0] d_pred_target;
    logic [1:0] d_pred_state;
    logic [1:0] d_pred_kind;
    logic [2:0] d_ras_pointer;
    logic [3:0] d_ras_count;
    logic d_hazard;
    logic a_execute_ready,a_execute_ready_payload;
    logic [1:0] d_writes;   // WRITES_PRE
    logic [3:0][1:0] d_tag_class;   // TAG_PRE
    logic a_valid;
    logic [31:0] a_pc;
    logic [31:0] a_instruction;
    logic [31:0] a_cpsr;
    logic [31:0] a_cpsr_next;
    logic [3:0] a_kind;
    logic a_thumb;
    logic a_fault;
    logic a_first;
    logic a_last;
    logic a_condition_pass;
    logic [1:0][5:0] a_dest;
    logic [1:0][31:0] a_result;
    logic [1:0] a_write;
    logic a_write_flags;
    logic a_pc_write;
    logic a_memory;
    logic a_store;
    logic [31:0] a_data_address;
    logic [31:0] a_store_data;
    logic [3:0] a_flags;
    logic a_redirect;
    logic a_redirect_thumb;
    logic [31:0] a_redirect_target;
    logic [31:0] a_redirect_link;
    logic [2:0] a_redirect_pointer;
    logic [3:0] a_redirect_count;
    logic [1:0] a_redirect_action;
    logic a_btb_update;
    logic a_btb_taken;
    logic a_btb_hit;
    logic [31:0] a_btb_target;
    logic [1:0] a_btb_state;
    logic [1:0] a_btb_kind;
    logic a_a_valid;
    logic a_a_can_finish;
    logic [1:0] a_s_write;
    logic [1:0][5:0] a_a_dest;
    logic [1:0] a_a_write;
    logic a_shift_wait;
    logic a_multiply_wait;
    logic a_a_load,a_predicted;
    logic [31:0] a_psr_source,a_saved_psr,a_original_base,a_next_pc,a_prediction_target;
    logic [5:0] a_spsr_tag;
    localparam logic [3:0] DP=0,MRS=1,MSR=2,BR=3,BX=4,MEM=5,BLOCK=6,
        CP=7,UND=8,SWI=9,PREFIX=10,SUFFIX=11,SWP=12,MUL=13,MULL=14;
    typedef struct packed {
        logic valid,pass,thumb,fault,first,last,memory,store,pc_write,predicted;
        logic irq,fiq,align_fault,user_access,load_writer;
        logic [31:0] pc,ins,flags,address,fcse_address,store_data,original_base;
        logic [3:0] nzcv;
        logic [31:0] psr_source,saved_psr,next_pc,pred_target,resolved_target;
        logic resolved_thumb;
        logic [5:0] spsr_tag;
        logic [1:0][5:0] dest;
        logic [1:0][31:0] result;
        logic [1:0] writes;
        logic [5:0] format;
        logic [3:0] sel;
        logic [2:0] ras_pointer;
        logic [3:0] ras_count;
        logic [3:0] kind;
        logic pred_hit;
        logic [1:0] pred_state;
        logic ld,sp;   // LOAD_CLASS: ld_of and sp_of of the record's own fields
    } record_t;
    // LOAD_CLASS: a record owns a load result (ld) / is a speculative load
    // (sp), the terms load_valid and load_speculate use.
    /* verilator lint_off UNUSEDSIGNAL */
    function automatic logic ld_of(input record_t r);
        ld_of=(r.memory&&!r.store)||r.load_writer;
    endfunction
    function automatic logic sp_of(input record_t r);
        sp_of=(r.kind==MEM||(r.kind==BLOCK&&r.last))&&r.dest[0]!=15;
    endfunction
    /* verilator lint_on UNUSEDSIGNAL */
    // W_CLASS: W's static completion terms.
    typedef struct packed {logic exc,cp,swp,blkwb,mem_immediate,serial,normal;} w_cls_t;
    /* verilator lint_off UNUSEDSIGNAL */
    function automatic w_cls_t w_cls_of(input record_t r);
        // A replay and the write half of SWP keep the same serial
        // classification. Decode it once, as M becomes the W owner.
        w_cls_of.serial=(r.kind==CP&&(!r.ins[20]||r.ins[19:16]==7))||
            (r.kind==MSR&&(r.ins[22]||(r.pass&&r.ins[16]&&r.flags[4:0]!=5'h10&&r.psr_source[4:0]!=r.flags[4:0])))||
            r.kind==SWP||r.kind==SWI||r.kind==UND||r.fault||
            (r.kind==DP&&r.ins[20]&&r.dest[0]==15)||
            (r.kind==BLOCK&&r.ins[22]&&r.ins[20]&&r.ins[15]&&r.last);
        w_cls_of.exc=r.fault||r.irq||r.fiq||(r.pass&&(r.kind==SWI||r.kind==UND));
        w_cls_of.cp=r.pass&&r.kind==CP;
        w_cls_of.normal=!w_cls_of.exc&&!w_cls_of.cp;
        w_cls_of.swp=r.kind==SWP;
        w_cls_of.blkwb=r.kind==BLOCK&&r.ins[21];
        // Decode PC-load retirement before W's completion fanout. These
        // predicates belong to the same owner as the other W classes.
        w_cls_of.mem_immediate=r.store||(r.kind!=SWP&&r.dest[0]!=15);
    endfunction
    /* verilator lint_on UNUSEDSIGNAL */
    (* dont_retime *) w_cls_t w_cls;
    w_cls_t w_cls_next;
    wire w_cp=w_cls.cp;
    wire w_swp=w_cls.swp;
    wire w_blkwb=w_cls.blkwb;
    wire w_mem_immediate=w_cls.mem_immediate;
    typedef enum logic [3:0] {RUN,HOLD,RELOAD0,RELOAD1,RETRY0,RETRY1,
        LOAD_RETURN,SWAP0,SWAP1,RESTORE,ABORT} memory_state_t;
    (* dont_retime *) record_t w;
    record_t m,skid;
    // A has a reserved slot whenever the back end is running. Shift the
    // two payload registers on that clock irrespective of W's response.
    // On a stall the older copy remains M and the new one is the skid
    // record. Once W takes M, the newer copy is already in place.
    // Only ownership and write enables depend on the response.
    (* dont_retime *) record_t newer,older;
    (* dont_retime, maxfan = 32 *) logic saved_m;
    typedef struct packed {logic valid,load_writer;logic [1:0] writes;} owner_t;
    owner_t m_owner,skid_owner;
    logic m_from_a,skid_from_a;
    always_comb begin
        m=saved_m?older:newer;
        skid=newer;
        {m.valid,m.load_writer,m.writes}=m_owner;
        {skid.valid,skid.load_writer,skid.writes}=skid_owner;
        if(m_from_a)m.nzcv=a_flags;
        if(skid_from_a)skid.nzcv=a_flags;
    end
    record_t input_record;
    /* verilator lint_off UNUSEDSIGNAL */
    /* verilator lint_on UNUSEDSIGNAL */
    record_t m_next,w_next,skid_next;
    memory_state_t memory_state_next;
    typedef struct packed {
        logic [31:0] address;
        logic user_access;
        logic [5:0] format;
        logic rd,wr;
    } check_t;
    (* dont_retime *) check_t check_ff;
    (* dont_retime, maxfan = 32 *) logic request_live;   // REQ_FF
    (* dont_retime *) logic late_done,late_err,late_err2;  // REG_DONE
    (* dont_retime *) logic [31:0] late_dat;
    logic resp_err,resp_err2;
    logic [31:0] resp_dat;

    (* dont_retime *) memory_state_t memory_state;
    (* dont_retime *) logic [31:0] saved_load;
    (* dont_retime *) logic w_waited;
    // TRUST_FF: w.memory&&!w_waited in a register of its own, loaded from
    // the next state of both; it starts W's short-hit terms without
    // w.memory's fanout. Equal to that term on every clock.
    (* dont_retime *) logic w_hit_candidate;
    wire w_locked=i_dc_lock_owner;
    // The query owner follows the exact W capture schedule. The cache
    // checks the owner against the next lock, including a simultaneous clear
    // and new miss installation. The current lock can differ from the next one.
    assign o_dc_lock_owner_hold=w.dest[0];
    assign o_dc_lock_owner_advance=m.dest[0];
    assign o_dc_lock_owner_move=(memory_state==RUN&&done)||memory_state==RELOAD1||quick_reload;
    wire w_return=i_dc_returning&&w.dest[0]==i_dc_lock_tag;
    wire scalar_replay=1'b0; // Retain consumers; scalar completion never flushes independent work.
    (* dont_retime *) logic [31:0] return_data;
    logic return_next_valid,return_ready;
    (* dont_retime *) logic return_valid;
    logic [3:0] d_return_match;
    logic [1:0][31:0] operand_return_data;
    // Normal completion is qualified against the lock installed on its
    // accepting edge. A miss ACK installs a lock, not a usable data word.
    assign return_next_valid=wb_complete&&w.memory&&w.load_writer&&!wb_exception;
    // The accepting edge can install a miss lock. Test the registered
    // return owner after that edge; never qualify it with the old lock.
    // Compare tags unconditionally in decode and execute. Capture
    // retirement once beside the return data, then qualify all eight
    // matches with that bit and the lock for the same owner.
    assign return_ready=return_valid&&!i_dc_lock_return;
    assign operand_return_data={i_dc_reg_dat,return_data};
    always_ff @(posedge i_clk) begin
        return_valid<=!i_reset&&return_next_valid;
        return_data<=load_data;
    end
    (* dont_retime *) logic swap_write,cp_seen,cp_finished;
    (* dont_retime *) logic [3:0] cp_flags;
    (* dont_retime, maxfan = 32 *) logic wb_flush;
    (* dont_retime *) logic wb_thumb;
    (* dont_retime, maxfan = 32 *) logic predictor_clear;
    (* dont_retime *) logic [31:0] wb_target,wb_repair_link;
    (* dont_retime *) logic [2:0] wb_repair_pointer;
    (* dont_retime *) logic [3:0] wb_repair_count;
    (* dont_retime *) logic [1:0] wb_repair_action;
    (* dont_retime *) logic w_train,w_train_thumb,w_train_hit;
    (* dont_retime *) logic [31:0] w_train_pc,w_train_target;
    (* dont_retime *) logic [1:0] w_train_state,w_train_kind;
    logic train,train_thumb,train_taken,train_hit;
    logic [31:0] train_pc,train_target;
    logic [1:0] train_state,train_kind;
    logic [31:0] f_address_nxt,f_address_check,f_address;
    logic [31:0] cpsr,cpsr_next,wb_flags,wb_data0,wb_data1,return_target,psr_mask;
    logic [5:0] wb_tag0,wb_tag1;
    logic wb_valid,wb_cfail,wb_pair,wb_last,wb_complete,wb_redirect;
    logic wb_dabt,wb_pabt,wb_irq,wb_fiq,wb_swi,wb_und,wb_exception;
    logic w_exception,w_serial,request,request_done,retry,defer_load,done;
    /* verilator lint_off UNUSEDSIGNAL */
    /* verilator lint_on UNUSEDSIGNAL */
    // ARMv4 indirect call: MOV LR, PC followed by LDR PC, [...].
    // The MOV contributes PC+8, the address after the load. Remember
    // it across stalls so the load's BTB entry pushes the same address
    // that a direct call would. This hint never chooses a retired PC.
    logic link_written;
    wire load_call = link_written && w.kind==MEM && w.memory && !w.store &&
                     w.dest[0]==15 && !w.thumb;
    always_ff @(posedge i_clk) begin
        if (i_reset || wb_flush) link_written <= 0;
        else if (wb_complete) link_written <= !w.thumb && w.pass && w.ins[27:0]==28'h1a0e00f;
    end
    logic backend_ready,wb_restore,return_event,return_thumb,return_kind;
    logic fill_was_busy;
    // A fill's end leaves W's response from before the installation, and W
    // looks it up again (RETRY0), unless the cache kept the lookups of the
    // request that waited (i_data_fill_kept): that request is presented in
    // the same clock.
    // The short-hit trust keeps the plain end of the fill (fill_end_raw).
    wire fill_end_raw=fill_was_busy&&!i_data_fill_busy;
    wire fill_ended=fill_end_raw&&!i_data_fill_kept;
    always_ff @(posedge i_clk) fill_was_busy<=!i_reset&&i_data_fill_busy;
    logic [3:0][5:0] rf_tag,rf_row,early_tag;
    logic [3:0][31:0] rf_value;
    logic [3:0] early_valid;
    logic [5:0][5:0] load_tag;
    logic [5:0] load_valid,load_speculate;
    logic d_load_wait,d_writer_check,d_writer_m;
    logic [3:0] d_pending;
    logic [1:0][1:0][31:0] mw_value;
    logic [1:0][1:0][5:0] mw_tag;
    logic [1:0][1:0] mw_write;
    logic [31:0] copro_reg_wr_data,copro_reg_rd_data;
    logic [5:0] copro_reg_wr_index,copro_reg_rd_index;
    logic copro_done,copro_reg_en,align_en,hivecs,l4_enable;
    logic cp_request;
    logic a_serial_continue;
    (* dont_retime *) logic w_serial_continue;
    wire cp_read=w.kind==CP&&w.ins[20]&&w.ins[19:16]!=7;
    logic [31:0] load_data;
    wire [31:0] vector_base=hivecs?32'hffff0000:32'd0;
    function automatic [31:0] fcse(input logic [31:0] address);
        return address[31:25]==0?{o_pid[6:0],address[24:0]}:address;
    endfunction
    assign cpsr=o_dbg_wb_cpsr;
    // A redirect already cancels acceptance and invalidates S and A.
    // Keep it out of the capacity signal that clocks their payloads.
    assign backend_ready=memory_state==RUN;
    // No cache response belongs to either reserved younger record here.
    // Resume them directly; the two RAM-lookup reload clocks serve memory
    // records only. This decision updates registered capacity, never issue.
    // A registered PC return, like a completed hold, can skip the
    // RAM restart when neither of the two saved records uses memory.
    wire resume_pair=memory_state==HOLD||memory_state==LOAD_RETURN;
    logic quick_reload;
    assign early_tag={a_a_dest,d_dest};
    assign early_valid={a_a_write&{2{a_a_valid}},a_s_write}&
        {early_tag[3]!=15,early_tag[2]!=15,early_tag[1]!=15,early_tag[0]!=15};
    // Pipeline load ownership and the cache's registered background lock are
    // separate. No cache ACK or producer readiness is searched in forwarding.
    // D2 needs M's load owner while the payload pair may be
    // stopped. Keep just that owner at the same edge as m_owner.
    // A stopped W puts the incoming record in the skid slot and
    // leaves this tag alone until that slot moves to M.
    (* dont_retime *) logic [5:0] m_load_tag;
    (* dont_retime *) logic m_load,m_spec;
    always_ff @(posedge i_clk)begin
        if(memory_state==RUN&&done)
            {m_load,m_spec,m_load_tag}<={input_record.ld,input_record.sp,input_record.dest[0]};
        else if(memory_state==RELOAD1||quick_reload)
            {m_load,m_spec,m_load_tag}<={newer.ld,newer.sp,newer.dest[0]};
    end
    // synthesis translate_off
    always @(posedge i_clk) if(!i_reset&&m.valid)
        assert ({m_load,m_spec,m_load_tag}=={m.ld,m.sp,m.dest[0]})
            else $fatal(1,"D2 lost the M load owner");
    // synthesis translate_on
    assign load_tag={skid.dest[0],w.dest[0],m_load_tag,a_dest[0],a_a_dest[0],d_dest[0]};
    // The speculative class and result masks follow the A owner.
    // Move the tag comparisons and register exclusions out of the
    // issue logic. On a flush or annul A's valid bit clears.
    wire d_spec=(d_kind==MEM||(d_kind==BLOCK&&d_last))&&d_dest[0]!=15;
    (* dont_retime *) logic a_spec;
    always_ff @(posedge i_clk)
        if(d_valid&&a_execute_ready)a_spec<=d_spec;
    assign load_valid={skid.valid&&skid.ld,
        w.valid&&w.ld,m.valid&&m_load,
        1'b0,a_a_load,
        d_valid&&!d_fault&&((d_kind==MEM||d_kind==BLOCK)?d_instruction[20]:d_kind==SWP||(d_kind==CP&&d_instruction[20]&&d_dest[0]!=15))};
    // Scalar consumers may enter S/A before the result is known; their
    // registered operand locks retain them until a hit or completion.
    // Only the final non-PC block word may use the scalar schedule. Earlier
    // words retain partial-LDM protection; an abort restores Rn and kills
    // younger records before any can retire. SWP/PC retain their interlock.
    assign load_speculate={skid.sp,w.sp,
        m_spec,1'b0,a_spec,d_spec};
    // The two youngest producers are the two payload registers.
    // On every RUN edge, A enters newer and the old M enters older.
    // If W cannot retire they are the skid and M records until reload.
    // Execution is stopped then. Keep the bypass pair stationary until
    // RUN, when those same registers own M and W again. A delayed W
    // load can repair a pending operand via return_data or the fill port.
    logic [1:0] pair_load;
    always_ff @(posedge i_clk)begin
        if(i_reset||wb_flush)begin
            pair_load<=0;
            mw_write<=0;
        end else if(backend_ready)begin
            pair_load<={pair_load[0],input_record.load_writer};
            mw_write[1]<=mw_write[0];
            mw_write[0]<=input_record.writes|{1'b0,input_record.load_writer};
        end
    end
    assign mw_tag={older.dest,newer.dest};
    assign mw_value[0]=newer.result;
    assign mw_value[1]={older.result[1],pair_load[1]?i_data_short_data:older.result[0]};
    // Check fast and registered replies in parallel. The late reply
    // takes priority, including a retry. Use the request register here
    // and apply cancellation only at retirement. The actual D-cache
    // strobes are still suppressed on a flush.
    wire immediate_ack=memory_state==RUN&&i_data_ack_fast;
    wire ack_early=request_live&&immediate_ack;
    // The only fast error is the registered uncached completion.
    // UNC_DONE acknowledges unconditionally, even if the cacheable
    // hit logic is still settling. The request and cancellation
    // checks remain in force and a saved reply still wins.
    wire abort_early=request_live&&memory_state==RUN&&i_data_err_fast;
    // synthesis translate_off
    always @(posedge i_clk)if(!i_reset)begin
        assert (!i_data_err_fast||i_data_ack_fast)
            else $fatal(1,"Unacknowledged fast data abort");
        assert (resp_err==((late_done&&late_err)||
                (request&&immediate_ack&&i_data_err_fast)))
            else $fatal(1,"Data abort detached from its request");
    end
    // synthesis translate_on
    wire w_run=memory_state==RUN||memory_state==HOLD;
    wire w_resume=memory_state==LOAD_RETURN&&!w_locked&&!w_swp;
    wire w_no_bus=memory_state==ABORT||
        (w_exception&&!i_dc_lock_any)||(!w_exception&&w_cp&&cp_finished)||
        (w_cls.normal&&((w_run&&!w.memory)||w_resume));
    wire w_bus=w_cls.normal&&w_run&&w.memory;
    // For a live request precompute both outcomes of the cache's
    // fast ACK. A saved response always wins, including a retry.
    // A faulting block with write-back restores its base first.
    (* keep *) wire w_on_ack=!(i_data_err_fast&&w_blkwb)&&
        (w_no_bus||(w_bus&&(i_data_err_fast||w_mem_immediate)));
    (* keep *) wire w_on_late=!(late_err&&w_blkwb)&&
        (w_no_bus||(w_bus&&!late_err2&&(late_err||w_mem_immediate)));
    wire w_ready=late_done ? w_on_late : ack_early ? w_on_ack : w_no_bus;
    // On a flush both consumer stages are killed and all forwarding
    // enables are cleared below. Their index selection can be speculative.
    wire done_forward=!w.valid||w_ready;
    // A held grant can retire only on registered status. The decision
    // to move the pair or to discard W alone never sees a live cache hit.
    wire held_ready=late_done?w_on_late:w_no_bus;
    wire held_done=!w.valid||held_ready;
    wire quick_forward=resume_pair&&held_done&&
        !(m.valid&&m.memory)&&!(skid.valid&&skid.memory);
    assign quick_reload=quick_forward&&(!w.valid||!wb_flush);
    // synthesis translate_off
    logic reference_complete;
    always_comb begin
        reference_complete=0;
        if(w.valid&&!wb_flush)begin
            if(memory_state==ABORT)reference_complete=1;
            else if(w_exception)reference_complete=!i_dc_lock_any;
            else if(w_cp)reference_complete=cp_finished;
            else if(memory_state==LOAD_RETURN)reference_complete=!w_locked&&!w_swp;
            else if(memory_state==RUN||memory_state==HOLD)
                reference_complete=!w.memory||(request_done&&!retry&&(resp_err||w_mem_immediate));
        end
        // Restore Rn on an aborting block before the exception writes ABT LR.
        if(request_done&&resp_err&&w_blkwb)reference_complete=0;
    end
    always @(posedge i_clk) if(!i_reset) begin
        assert (wb_dabt==(wb_complete&&(memory_state==ABORT||resp_err)))
            else $fatal(1,"W data abort without retiring its response");
        assert (wb_valid==((wb_complete&&w.pass&&!wb_exception)||wb_restore))
            else $fatal(1,"W write and retirement disagree");
        assert (wb_complete==reference_complete)
            else $fatal(1,"W changed its completion cycle");
        assert (wb_flush||done_forward==done)
            else $fatal(1,"Forwarding out of step with retirement");
    end
    // synthesis translate_on
    logic [1:0][1:0][5:0] advance_tag;
    (* keep, maxfan = 32 *) wire forward_advance=(memory_state==RUN&&done_forward)||memory_state==RELOAD1||quick_forward;
    // A new A owner determines the next destination, even if a
    // blocked W will postpone its arrival in M.
    (* dont_retime *) logic [1:0][5:0] offer_dest;
    always_ff @(posedge i_clk) if(backend_ready)
        offer_dest<=!a_a_valid||a_a_can_finish?d_dest:a_dest;
    assign advance_tag={newer.dest,offer_dest};
    (* dont_retime *) logic a_normal_lane,a_no_update;
    always_ff @(posedge i_clk) if(d_valid&&a_execute_ready)begin
        a_normal_lane<=d_kind!=SWP&&d_dest[0]!=15;
        a_no_update<=d_kind==MEM&&d_dest[0]==d_dest[1];
    end
    wire a_reads_memory=a_a_load&&a_normal_lane;
    wire a_updates_base=a_a_write[1]&&a_dest[1]!=15&&!(a_no_update&&a_reads_memory);
    wire a_writes_result=a_a_write[0]&&a_dest[0]!=15;
    // synthesis translate_off
    always @(posedge i_clk) if(!i_reset&&a_a_valid)
        assert(a_spec==((a_kind==MEM||(a_kind==BLOCK&&a_last))&&a_dest[0]!=15))
            else $fatal(1,"Incorrect speculative load class in A");
    // synthesis translate_on
    // A cleared instruction can never consume the new bypass grants.
    // Decide those grants without waiting for either redirect. The
    // actual M valid bit below still requires a_valid.
    wire advance_offer=a_a_can_finish&&a_condition_pass;
    wire [1:0] possible_write={a_updates_base,a_writes_result||a_reads_memory};
    wire drop_w=held_done&&((resume_pair&&!quick_forward)||memory_state==ABORT);
    // synthesis translate_off
    // Check the pair against physical ownership whenever execution
    // can consume it, including the first cycle following a reload.
    always @(posedge i_clk) if (!i_reset&&!wb_flush&&backend_ready)begin
        assert (mw_write=={w.writes|{1'b0,w.load_writer},m.writes|{1'b0,m.load_writer}})
            else $fatal(1,"Mismatched bypass writers");
        assert (pair_load=={w.load_writer,m.load_writer})
            else $fatal(1,"Mismatched bypass loads");
        if(m.valid)assert(newer.dest==m.dest&&newer.result==m.result)
            else $fatal(1,"Mismatched M bypass");
        if(w.valid)assert(older.dest==w.dest&&older.result==w.result)
            else $fatal(1,"Mismatched W bypass");
        if(!a_redirect)begin
            assert (advance_offer==(a_valid&&a_condition_pass))
                else $fatal(1,"Forwarded a canceled A record");
            if(advance_offer&&(|possible_write))
                assert(offer_dest==input_record.dest)
                    else $fatal(1,"Incorrect forwarding destination");
            assert ((possible_write&{2{advance_offer}})==
                    (input_record.writes|{1'b0,input_record.load_writer}))
                else $fatal(1,"Incorrect forwarding lanes");
            assert ((advance_offer&&a_reads_memory)==input_record.load_writer)
                else $fatal(1,"Incorrect forwarded load");
        end
    end
    // synthesis translate_on
    assign train=w_train||a_btb_update;
    assign train_pc=w_train?w_train_pc:a_btb_pc;
    assign train_target=w_train?w_train_target:a_btb_target;
    assign train_thumb=w_train?w_train_thumb:a_btb_thumb;
    assign train_taken=w_train||a_btb_taken;
    assign train_hit=w_train?w_train_hit:a_btb_hit;
    assign train_state=w_train?w_train_state:a_btb_state;
    assign train_kind=w_train?w_train_kind:a_btb_kind;

    // Format beside M's registered address, never after S forwarding/ALU.
    always_comb begin
        input_record='0;
        input_record.valid=a_valid&&backend_ready;
        input_record.pc=a_pc;input_record.ins=a_instruction;input_record.kind=a_kind;
        input_record.pass=a_condition_pass;input_record.thumb=a_thumb;input_record.fault=a_fault;
        input_record.first=a_first;input_record.last=a_last;input_record.pc_write=a_pc_write;
        input_record.flags=a_cpsr;input_record.nzcv=0;
        input_record.dest=a_dest;input_record.result=a_result;
        input_record.writes=a_write&{2{input_record.valid}};
        input_record.load_writer=(a_memory&&!a_store||(a_kind==CP&&a_instruction[20]&&a_condition_pass))&&a_dest[0]!=15&&input_record.valid;
        // Scalar Rd == Rn writeback: the load (RF port B) wins over the
        // address update (port A). Expose only that architectural writer to
        // M/W forwarding, including a permission-qualified short hit.
        if(a_kind==MEM&&input_record.load_writer&&a_dest[0]==a_dest[1])input_record.writes[1]=0;
        input_record.memory=a_memory;input_record.store=a_store&&a_kind!=SWP;
        input_record.address=a_data_address;
        input_record.fcse_address=fcse(a_data_address);input_record.store_data=a_store_data;
        input_record.original_base=a_original_base;input_record.psr_source=a_psr_source;
        input_record.saved_psr=a_saved_psr;input_record.spsr_tag=a_spsr_tag;
        input_record.next_pc=a_next_pc;input_record.predicted=a_predicted;
        input_record.pred_target=a_prediction_target;
        input_record.resolved_target=a_redirect_target;input_record.resolved_thumb=a_record_thumb;
        input_record.ras_pointer=a_record_pointer;input_record.ras_count=a_record_count;
        input_record.pred_hit=a_record_pred_hit;input_record.pred_state=a_record_pred_state;
        input_record.irq=a_first&&i_irq&&!a_cpsr[7];
        input_record.fiq=a_first&&i_fiq&&!a_cpsr[6];
        input_record.sel=15;input_record.format={a_data_address[1:0],4'b0};
        input_record.align_fault=align_en&&|a_data_address[1:0];
        // The D-TLB needs one privilege bit per access. Compute it
        // before the M/retry selection, including LDRT and STRT in
        // privileged modes. A replay keeps the original privilege.
        input_record.user_access=a_cpsr[4:0]==5'h10||
            (a_kind==MEM&&!a_instruction[24]&&a_instruction[21]);
        if((a_kind==MEM&&a_instruction[27:26]==1&&a_instruction[22])||
           (a_kind==SWP&&a_instruction[22]))begin
            input_record.sel=4'b1<<a_data_address[1:0];
            input_record.store_data={4{a_store_data[7:0]}};
            input_record.format[2]=1;input_record.align_fault=0;
        end else if(a_kind==MEM&&a_instruction[27:26]==0)case(a_instruction[6:5])
            1:begin input_record.sel=a_data_address[1]?4'b1100:4'b0011;
                input_record.store_data={2{a_store_data[15:0]}};
                input_record.format[0]=1;input_record.align_fault=align_en&&a_data_address[0];end
            2:begin input_record.sel=4'b1<<a_data_address[1:0];
                input_record.format[3]=1;input_record.align_fault=0;end
            3:begin input_record.sel=a_data_address[1]?4'b1100:4'b0011;
                input_record.format[1]=1;input_record.align_fault=align_en&&a_data_address[0];end
            default:;
        endcase
        if(a_kind==BLOCK)input_record.format=0;
        input_record.ld=ld_of(input_record);input_record.sp=sp_of(input_record);
    end
    wire retry_access=retry||(fill_ended&&!late_done&&w.valid&&w.memory&&
        (memory_state==RUN||memory_state==HOLD));
    always_comb begin
        m_next=m;w_next=w;skid_next=skid;memory_state_next=memory_state;w_cls_next=w_cls;
            case(memory_state)
                RUN:if(done)begin m_next=input_record;w_next=m;w_cls_next=w_cls_of(m);end
                    else begin skid_next=input_record;memory_state_next=HOLD;end
                HOLD:if(done)begin
                    if(quick_reload)begin w_next=m;w_cls_next=w_cls_of(m);m_next=skid;skid_next.valid=0;skid_next.writes=0;skid_next.load_writer=0;memory_state_next=RUN;end
                    else begin w_next.valid=0;w_next.writes=0;w_next.load_writer=0;memory_state_next=RELOAD0;end
                end
                RELOAD0:memory_state_next=RELOAD1;
                RELOAD1:begin w_next=m;w_cls_next=w_cls_of(m);m_next=skid;skid_next.valid=0;skid_next.writes=0;memory_state_next=RUN;end
                RETRY0:memory_state_next=RETRY1;
                RETRY1:memory_state_next=HOLD;
                LOAD_RETURN:if(!w_locked)begin
                    if(w.kind==SWP)begin w_next.store=1;w_next.ld=w_next.load_writer;w_cls_next.mem_immediate=1;memory_state_next=SWAP0;end
                    else if(quick_reload)begin w_next=m;w_cls_next=w_cls_of(m);m_next=skid;skid_next.valid=0;skid_next.writes=0;skid_next.load_writer=0;memory_state_next=RUN;end
                    else if(done)begin w_next.valid=0;w_next.writes=0;w_next.load_writer=0;memory_state_next=RELOAD0;end
                end
                SWAP0:memory_state_next=SWAP1;
                SWAP1:memory_state_next=HOLD;
                RESTORE:memory_state_next=ABORT;
                ABORT:if(done)begin w_next.valid=0;w_next.writes=0;w_next.load_writer=0;memory_state_next=RELOAD0;end
                default:memory_state_next=RUN;
            endcase
            // A request arriving immediately after installation has a response
            // captured before the new tag/data existed. Re-read that owner
            // before exposing it to IDLE; otherwise a false miss can evict
            // the freshly installed dirty store line.
            if(retry_access)memory_state_next=RETRY0;
            if(defer_load)begin memory_state_next=LOAD_RETURN;end
            if(resp_err&&w_blkwb)memory_state_next=RESTORE;
            if(wb_flush)begin
                m_next.valid=0;w_next.valid=0;skid_next.valid=0;
                m_next.writes=0;w_next.writes=0;skid_next.writes=0;
                m_next.load_writer=0;w_next.load_writer=0;skid_next.load_writer=0;memory_state_next=RUN;

            end
    end
    // Launch the translation payload with the speculative RAM index.
    // W's completion only decides whether the check is live. A fast
    // pair reload cannot need a lookup, since neither record accesses
    // memory. A retry issues W's address again before the check.
    /* verilator lint_off UNUSEDSIGNAL */
    record_t lookup_record;
    /* verilator lint_on UNUSEDSIGNAL */
    always_comb case(memory_state)
        RELOAD0:lookup_record=m;
        RELOAD1:lookup_record=skid;
        HOLD,RETRY0,RETRY1,SWAP0,SWAP1:lookup_record=w;
        default:lookup_record=input_record;
    endcase
    // Decide the operation alongside the row read. RUN can use A
    // only on completion. A stalled HOLD rechecks W. Completing a
    // held access either starts RELOAD0 or advances two non-memory
    // instructions, so neither case needs a check on that edge.
    logic issue_check;
    always_comb case(memory_state)
        RUN:issue_check=done;
        HOLD:issue_check=!done;
        RELOAD0,RELOAD1,RETRY0,RETRY1,SWAP0,SWAP1:issue_check=1;
        default:issue_check=0;
    endcase
    wire check_live=issue_check&&lookup_record.valid&&lookup_record.memory&&
        !retry_access&&!defer_load&&!(resp_err&&w_blkwb)&&!wb_flush;
    // synthesis translate_off
    // Compare with the complete owner after all state transitions.
    record_t next_check_record;
    logic next_check_enable;
    always_comb begin
        next_check_record=(memory_state_next==HOLD||memory_state_next==RETRY1||memory_state_next==SWAP1)?w_next:m_next;
        // RUN has already sent A's index to the synchronous RAMs.
        // On a stall the next check record is W instead. Its original
        // response is still live or has been saved. Checking W again
        // against A's row can start a spurious data translation walk.
        next_check_enable=memory_state_next==RUN||
            (memory_state_next==HOLD&&memory_state!=RUN)||
            memory_state_next==RELOAD1||memory_state_next==RETRY1||memory_state_next==SWAP1;
    end
    always @(posedge i_clk) if(!i_reset)begin
        assert (check_live==(next_check_enable&&next_check_record.valid&&next_check_record.memory))
            else $fatal(1,"Wrong translation check enable");
        if(check_live)assert (lookup_record.store==next_check_record.store)
            else $fatal(1,"Wrong translation direction");
    end
    always @(posedge i_clk) if(!i_reset&&next_check_enable&&
                                 next_check_record.valid&&next_check_record.memory)
        assert ({lookup_record.fcse_address[31:2],lookup_record.flags[4:0],
                 lookup_record.format,lookup_record.user_access}==
                {next_check_record.fcse_address[31:2],next_check_record.flags[4:0],
                 next_check_record.format,next_check_record.user_access})
            else $fatal(1,"Translation does not match the launched address");
    always @(posedge i_clk) if(!i_reset&&next_check_enable&&
                                 next_check_record.valid&&next_check_record.memory)
        assert (lookup_record.user_access==
                (next_check_record.flags[4:0]==5'h10 ||
                 (next_check_record.kind==MEM && !next_check_record.ins[24] && next_check_record.ins[21])))
            else $fatal(1,"Data access lost its privilege");
    // synthesis translate_on
    always_ff @(posedge i_clk) begin
        if(i_reset)begin check_ff<='0;request_live<=0;end
        else begin
            check_ff.address<={lookup_record.fcse_address[31:2],2'b0};
            check_ff.user_access<=lookup_record.user_access;
            check_ff.format<=lookup_record.format;
            check_ff.rd<=check_live&&!lookup_record.store;
            check_ff.wr<=check_live&&lookup_record.store;
            request_live<=(w_next.valid&&w_next.memory&&
                !w_cls_next.exc&&
                (memory_state_next==RUN||memory_state_next==HOLD))&&
                !(i_data_fill_busy&&!i_data_fill_busy_nxt&&!i_data_fill_keep_nxt);
        end
    end
    // Separate the RAM address steering from the recovery state
    // decode. The next RAM owner is known as we enter each state.
    // RELOAD0 reads the slot holding M. RELOAD1 takes the newer
    // slot for the skid. W keeps the port for retries and swaps.
    (* preserve, dont_retime *) logic [3:0] ram_owner;
    always_ff @(posedge i_clk) begin
        if(i_reset)ram_owner<=4'b0001;
        else case(memory_state_next)
            RELOAD0:ram_owner<=saved_m?4'b1000:4'b0100;
            RELOAD1:ram_owner<=4'b0100;
            HOLD,RETRY0,RETRY1,SWAP0,SWAP1:ram_owner<=4'b0010;
            default:ram_owner<=4'b0001;
        endcase
    end
    wire [31:2] lookup_address=({30{ram_owner[0]}}&a_data_address[31:2])|
                               ({30{ram_owner[1]}}&w.address[31:2])|
                               ({30{ram_owner[2]}}&newer.address[31:2])|
                               ({30{ram_owner[3]}}&older.address[31:2]);
    // synthesis translate_off
    always @(posedge i_clk) if(!i_reset)begin
        assert ($onehot(ram_owner)&&lookup_address==lookup_record.address[31:2])
            else $fatal(1,"RAM index does not match the translation owner");
    end
    // synthesis translate_on
    assign o_data_wb_adr_nxt={lookup_address[31:25]==0?o_pid[6:0]:lookup_address[31:25],lookup_address[24:2],2'b0};
    assign o_data_wb_adr_check=check_ff.address;
    assign o_data_wb_adr={w.fcse_address[31:2],2'b0};
    assign o_data_wb_re_check=check_ff.rd&&!wb_flush;
    assign o_data_wb_we_check=check_ff.wr&&!wb_flush;
    assign o_data_wb_ldfmt_check=check_ff.format;
    assign o_mem_user=check_ff.user_access;
    assign o_data_wb_swp=w_swp;
    assign o_data_wb_cyc=request;assign o_data_wb_stb=request;assign o_data_wb_we=w.store;
    assign o_data_wb_dat=w.store_data;assign o_data_wb_sel=w.sel;
    assign o_data_wb_va=w.address;assign o_data_wb_ldfmt=w.format;
    assign o_data_wb_align_fault=w.align_fault;
    assign o_dc_reg_idx_bin=w.dest[0];
    assign o_data_stall=0;
    assign o_instr_wb_adr_nxt=fcse(f_address_nxt);
    assign o_instr_wb_adr_check=fcse(f_address_check);
    // Register the FCSE prefix on F1 -> F2 alongside the fetch PC.
    // CP15 publishes the PID on the same edge. A held lookup keeps its
    // PC but still sees a new PID, exactly as a live FCSE lookup would.
    logic [6:0] next_pid;
    wire [6:0] fetch_region=o_code_stall ? f_address[31:25] : f_address_check[31:25];
    (* dont_retime *) logic [6:0] fetch_prefix;
    always_ff @(posedge i_clk)
        if(i_reset)fetch_prefix<=0;
        else fetch_prefix<=fetch_region==0 ? next_pid : fetch_region;
    assign o_instr_wb_adr={fetch_prefix,f_address[24:0]};
    assign o_instr_wb_cyc=o_instr_wb_stb;
    // synthesis translate_off
    always @(posedge i_clk) if(!i_reset)
        assert (o_instr_wb_adr==fcse(f_address)) else $fatal(1,"F2 lost its FCSE prefix");
    // synthesis translate_on
    assign o_instr_wb_we=0;assign o_instr_wb_sel=15;assign o_cpsr=cpsr[CPSR_MODE:0];

    assign w_serial=w_cls.serial;
    assign w_exception=w_cls.exc;
    // synthesis translate_off
    // CP15 supplies its read address during READ_DLY. The address that
    // decode retained must be identical, including banked registers.
    always @(posedge i_clk) if (!i_reset && cp_request && !w.ins[20] && copro_reg_en)
        assert (!d_valid && rf_tag[3]==copro_reg_rd_index)
            else $fatal(1,"MCR lost its register read");
    // synthesis translate_on
    assign cp_request=w.valid&&w_cp&&!w_exception&&(cp_read||(!i_dc_lock_any&&!i_data_fill_busy))&&!wb_flush;
    // REQ_FF: the request and its cancellation arrive on the same edge.
    // REG_DONE: a non-fast acknowledge waits in late_done for one clock;
    // the request is withdrawn from the cache in that clock.
    // wb_flush is the registered redirect for this request. Keep
    // the return-target comparison off the request register's input.
    assign request=request_live&&!late_done&&!wb_flush;
    // synthesis translate_off
    logic reference_live;
    always_ff @(posedge i_clk) begin
        if(i_reset) reference_live<=0;
        else begin
            reference_live<=(w_next.valid&&w_next.memory&&
                !(w_next.fault||w_next.irq||w_next.fiq||(w_next.pass&&(w_next.kind==SWI||w_next.kind==UND)))&&
                (memory_state_next==RUN||memory_state_next==HOLD))&&!wb_redirect&&
                !(i_data_fill_busy&&!i_data_fill_busy_nxt&&!i_data_fill_keep_nxt);
            assert (request==(reference_live&&!late_done))
                else $fatal(1,"D-cache request changed on redirect or fill");
            assert (wb_exception==(wb_dabt||wb_fiq||wb_irq||wb_pabt||wb_swi||wb_und))
                else $fatal(1,"W exception class changed");
        end
    end
    // synthesis translate_on
    wire ack_now=request&&immediate_ack;
    assign request_done=ack_now||late_done;
    assign resp_err=late_done?late_err:abort_early&&!wb_flush;
    assign resp_err2=late_done&&late_err2;
    assign resp_dat=late_done?late_dat:i_data_wb_dat;
    assign retry=resp_err2;
    always_ff @(posedge i_clk)begin
        late_done<=!i_reset&&request&&(i_data_wb_ack||i_data_wb_err)&&!immediate_ack;
        late_err<=i_data_wb_err;late_err2<=i_dcache_err2;late_dat<=i_data_wb_dat;
    end
    // WALK_GATE. The I-TLB's tables are walked only for a fetch that is
    // the next instruction to execute: nothing in the fetch queue, in
    // decode, in A, M, the skid record or W (a redirect comes in the clock
    // its instruction is still in A or W, and takes the fetch away). The
    // TLB registers this and asks it of two clocks running, with no fetch
    // answered since (arm925t_tlb). The ARM9 fetches two instructions
    // behind the one it executes, in a straight line; this pipeline
    // fetches a dozen ahead and through predicted branches and returns,
    // and a prediction that is out of date sends a fetch to an address
    // the program does not go to. If the I-TLB had no entry for it the
    // tables were walked and an entry installed for whatever the address
    // mapped to at that moment. EKA1 moves a process's data chunks in and
    // out of one range of addresses at every change of process and
    // invalidates the D-TLB alone, because no program fetches from
    // another's data: such an entry stayed. SPMark04's FillRate runs code
    // it has written into its heap, and a predicted return into that code
    // while another process was in, with the page's entry out of the
    // I-TLB, had it fetch the other process's memory when it came back
    // (KERN-EXEC 3 on the board on 2026-12-05, in a build whose TLBs held
    // 64 entries a side; with these larger TLBs the page's own entry is
    // nearly always still there and no walk is made, but the fault is the
    // same). A wrong-path fetch that needs a walk now waits like any fetch
    // whose walk is not finished, and the redirect takes it away.
    //
    // Instructions that stand in the queue or in decode with nothing in
    // A, M or W for 255 clocks are waiting for the fetch itself (the first
    // half of a Thumb BL whose second half is on the next page): the walk
    // is made then.
    logic [3:0] f_ahead;             // instructions between the fetch and execute
    logic [7:0] walk_wait;
    wire back_empty=!a_a_valid&&!m.valid&&!skid.valid&&!w.valid;
    assign o_instr_walk_ok=back_empty&&(f_ahead==4'd0||walk_wait==8'hFF);
    always_ff @(posedge i_clk)
        if(i_reset||!back_empty||f_ahead==4'd0)walk_wait<=0;
        else if(walk_wait!=8'hFF)walk_wait<=walk_wait+1'b1;
    // An LDR/LDM into the PC uses LOAD_RETURN for both hits and
    // misses. Retire the registered target after the fill releases
    // the destination. No permission or way selection feeds a PC
    // comparison or chooses whether W can advance on the first hit.
    assign defer_load=request_done&&!retry&&!resp_err&&!w.store&&(w.dest[0]==15||w.kind==SWP);
    // Resolve the source for the second RF port while the cache picks
    // its way. A saved load covers both the deferred PC and SWP cases.
    // A registered reply takes priority over a live one.
    wire saved_word=memory_state==LOAD_RETURN||swap_write;
    wire pick_reply=late_done&&!saved_word;
    wire pick_cache=!late_done&&!saved_word;
    assign load_data=({32{saved_word}}&saved_load) |
                     ({32{pick_reply}}&late_dat) |
                     ({32{pick_cache}}&i_data_wb_dat);
    assign wb_data1=({32{!w.memory}}&w.result[1]) |
                    ({32{w.memory&&saved_word}}&saved_load) |
                    ({32{w.memory&&pick_reply}}&late_dat) |
                    ({32{w.memory&&pick_cache}}&i_data_wb_dat);
    // synthesis translate_off
    always @(posedge i_clk) if(!i_reset&&w.valid)begin
        assert(load_data==(saved_word?saved_load:resp_dat))
            else $fatal(1,"Inconsistent load data");
        assert(wb_data1==(w.memory?load_data:w.result[1]))
            else $fatal(1,"Inconsistent RF port B data");
    end
    // synthesis translate_on
    // synthesis translate_off
    always @(posedge i_clk)
        if(!i_reset&&wb_complete&&w.memory&&!w.store&&w.dest[0]==15&&!wb_exception)
            assert (memory_state==LOAD_RETURN&&!w_locked)
                else $fatal(1,"Retired a PC load before its target was captured");
    // synthesis translate_on
    // Raw write-port class follows the W owner, independently of its
    // eventual completion. A data abort is the only late class override.
    // Architectural write enable, CPSR/exception control and trace remain
    // qualified by completion in the original writeback control tree.
    (* dont_retime *) logic [5:1] rf_static_class;
    logic [5:0] rf_class;
    // Classify M before it advances. Interrupt and exception identity
    // remain unchanged through every cycle W holds the same instruction.
    /* verilator lint_off UNUSEDSIGNAL */
    function automatic logic [5:1] exception_class(input record_t r);
        return {5{r.valid}} & {r.pass&&r.kind==UND,r.pass&&r.kind==SWI,
                               r.fault,r.irq,r.fiq};
    endfunction
    /* verilator lint_on UNUSEDSIGNAL */
    always_ff @(posedge i_clk) begin
        if(i_reset||wb_flush)rf_static_class<=0;
        else if(forward_advance)rf_static_class<=exception_class(m);
        else if(drop_w)rf_static_class<=0;
    end
    // synthesis translate_off
    always @(posedge i_clk) if(!i_reset)
        assert (rf_static_class==exception_class(w))
            else $fatal(1,"Writeback exception class does not match W");
    // synthesis translate_on
    assign rf_class=memory_state==RESTORE?6'd0:{rf_static_class,(memory_state==ABORT)||resp_err};
    assign wb_restore=memory_state==RESTORE;
    // Qualify the selected response alongside W readiness. wb_complete
    // already vetoes a redirect, so neither the register write nor its
    // bypass needs a path from wb_flush through resp_err and wb_exception.
    wire wb_abort_pending=memory_state==ABORT||(late_done?late_err:abort_early);
    wire wb_fault_pending=w_exception||wb_abort_pending;
    // REDIRECT_EQ: the return target's upper 30 bits against the prediction,
    // one compare per registered source, then select the matching bit.
    logic [2:0] target_hi_eq;
    logic target_mismatch;
    logic target_raw_bit1;
    always_comb begin
        target_hi_eq[0]=w.pred_target[31:2]==saved_load[31:2];
        target_hi_eq[1]=w.pred_target[31:2]==w.result[1][31:2];
        target_hi_eq[2]=w.pred_target[31:2]==w.result[0][31:2];
    end
    wire [1:0] target_source=w.memory ? 2'd0 : w.kind==SUFFIX ? 2'd1 : 2'd2;
    always_comb begin
        wb_complete=w.valid&&!wb_flush&&w_ready;
        done=!w.valid||wb_complete;
        wb_dabt=wb_complete&&wb_abort_pending;
        wb_fiq=wb_complete&&!wb_dabt&&w.fiq;
        wb_irq=wb_complete&&!wb_dabt&&!wb_fiq&&w.irq;
        wb_pabt=wb_complete&&!wb_dabt&&!wb_fiq&&!wb_irq&&w.fault;
        wb_swi=wb_complete&&!wb_dabt&&!wb_fiq&&!wb_irq&&!wb_pabt&&w.pass&&w.kind==SWI;
        wb_und=wb_complete&&!wb_dabt&&!wb_fiq&&!wb_irq&&!wb_pabt&&w.pass&&w.kind==UND;
        wb_exception=wb_complete&&wb_fault_pending;
        wb_valid=(wb_complete&&w.pass&&!wb_fault_pending)||wb_restore;
        wb_cfail=wb_complete&&!w.pass&&!wb_fault_pending;
        wb_last=w.last&&!wb_restore;
        wb_flags={w.nzcv,w.flags[27:0]};wb_tag0=w.writes[0]?w.dest[0]:6'd16;
        wb_data0=w.result[0];wb_tag1=w.dest[1];wb_pair=w.writes[1];
        psr_mask={{8{w.ins[19]}},{8{w.ins[18]}},{8{w.ins[17]}},{8{w.ins[16]}}}&32'hf00000ff;
        if(!w.ins[22])begin psr_mask[5]=0;if(w.flags[4:0]==5'h10)psr_mask[27:0]=0;end
        if(w.memory)begin
            wb_tag0=w.writes[1]?w.dest[1]:6'd16;wb_data0=w.result[1];
            wb_pair=!w.store||w.kind==SWP;wb_tag1=w.dest[0];
            if(w.kind==BLOCK&&w.ins[22]&&w.ins[20]&&w.dest[0]==15)wb_flags=w.saved_psr&32'hf00000ff;
        end
        if(w.kind==BX&&w.pass)wb_flags[5]=w.resolved_thumb;
        if(w.kind==DP&&w.pc_write&&w.ins[20])wb_flags=w.saved_psr&32'hf00000ff;
        if(w.kind==MSR)begin
            if(w.ins[22]&&w.flags[4:0]!=5'h10&&w.flags[4:0]!=5'h1f)begin
                wb_tag0=w.spsr_tag;wb_data0=(w.saved_psr&~psr_mask)|(w.psr_source&psr_mask);
            end else if(!w.ins[22])wb_flags=(w.flags&~psr_mask)|(w.psr_source&psr_mask);
        end
        if(w.kind==CP&&w.pass)wb_flags[31:28]=cp_flags;
        if(|rf_class)begin wb_data0=w.pc+32'd4;wb_pair=0;end
        if(wb_exception)wb_flags=w.flags;
        if(wb_restore)begin wb_tag0=w.dest[1];wb_data0=w.original_base;wb_pair=0;wb_flags=w.flags;end
        return_event=w.pass&&(w.pc_write||(w.memory&&!w.store&&w.dest[0]==15));
        return_target=w.memory?saved_load:w.kind==SUFFIX?w.result[1]:w.result[0];
        target_raw_bit1=return_target[1];
        return_thumb=wb_flags[5];
        if(w.memory&&w.dest[0]==15&&!l4_enable)return_thumb=return_target[0];
        return_target=return_thumb?{return_target[31:1],1'b0}:{return_target[31:2],2'b0};
        target_mismatch=!target_hi_eq[target_source]||
            w.pred_target[1]!=(return_thumb&&target_raw_bit1)||w.pred_target[0]!=return_thumb;
        return_kind=(w.kind==BLOCK&&w.dest[0]==15)||((w.ins&32'h0fffffff)==32'h01a0f00e);
        wb_redirect=wb_complete&&(wb_exception||w_serial||scalar_replay||
            (return_event&&(!w.predicted||target_mismatch||
             (w.kind==DP&&w.ins[20])||(w.kind==BLOCK&&w.ins[22])))||
            (w.pass&&w.kind==SWP));
    end

    always_ff @(posedge i_clk)begin
        if(i_reset)begin
            m_owner<=0;skid_owner<=0;saved_m<=0;w<='0;m_from_a<=0;skid_from_a<=0;memory_state<=RUN;saved_load<=0;swap_write<=0;w_cls<=0;
            w_waited<=0;w_hit_candidate<=0;
            wb_flush<=0;wb_target<=RESET_VECTOR;wb_thumb<=0;predictor_clear<=0;
            wb_repair_pointer<=0;wb_repair_count<=0;wb_repair_action<=0;wb_repair_link<=0;
            cp_seen<=0;cp_finished<=0;cp_flags<=0;w_serial_continue<=0;
            w_train<=0;w_train_pc<=0;w_train_target<=0;w_train_thumb<=0;w_train_hit<=0;w_train_state<=0;w_train_kind<=0;
        end else begin
            w_serial_continue<=wb_complete&&cp_read&&w.dest[0]==15&&!wb_exception;
            wb_flush<=wb_redirect;predictor_clear<=wb_redirect&&w.pass&&(w.kind==CP||w.kind==MSR);
            // W's pre-instruction checkpoint owns this recovery. Restore it
            // and apply only the retiring instruction's actual action once.
            // An exception cancels that instruction; it has no RAS action.
            wb_repair_pointer<=w.ras_pointer;wb_repair_count<=w.ras_count;
            wb_repair_link<={w.next_pc[31:1],w.thumb};
            wb_repair_action<=wb_exception||!w.pass?2'd0:
                (w.kind==BR&&w.ins[24])||w.kind==SUFFIX||load_call?2'd1:
                return_event&&return_kind?2'd2:2'd0;
            wb_thumb<=wb_exception?1'b0:cpsr_next[5];
            wb_target<=wb_dabt?vector_base+16:wb_fiq?vector_base+28:wb_irq?vector_base+24:
                wb_pabt?vector_base+12:wb_swi?vector_base+8:wb_und?vector_base+4:
                return_event?return_target:w.next_pc;
            // Without a recorded call, a return target from the last
            // caller can send speculative fetches back into a stale path.
            w_train<=wb_complete&&return_event&&!wb_exception&&(!return_kind||w.ras_count!=0);
            w_train_pc<=w.pc;w_train_target<={return_target[31:1],return_thumb};
            w_train_thumb<=w.thumb;w_train_hit<=w.pred_hit;w_train_state<=w.pred_state;
            w_train_kind<=load_call?2'd1:return_kind?2'd2:2'd0;
            if(cp_request&&!cp_seen)begin cp_seen<=1;cp_flags<=w.flags[31:28];end
            if(cp_request&&copro_reg_en&&copro_reg_wr_index==15)cp_flags<=copro_reg_wr_data[31:28];
            if(cp_request&&copro_done)cp_finished<=1;
            if(wb_complete)begin cp_seen<=0;cp_finished<=0;swap_write<=0;end
            if(w_return)saved_load<=i_dc_reg_dat;
            if(w.valid&&!done)w_waited<=1;
            if((memory_state==RUN&&done)||memory_state==RELOAD1||quick_reload)begin
                w_waited<=0;
            end
            m_from_a<=memory_state==RUN&&done;
            skid_from_a<=memory_state==RUN&&!done;
            m_owner<={m_next.valid,m_next.load_writer,m_next.writes};
            skid_owner<={skid_next.valid,skid_next.load_writer,skid_next.writes};
            if(wb_flush||memory_state==RELOAD1||quick_reload)saved_m<=0;
            else if(memory_state==RUN)saved_m<=!done;
            w<=w_next;memory_state<=memory_state_next;w_cls<=w_cls_next;
            if(memory_state==LOAD_RETURN&&!w_locked&&w.kind==SWP)swap_write<=1;
            if(defer_load)saved_load<=resp_dat;
            if(wb_flush)begin w_waited<=0;swap_write<=0;cp_seen<=0;cp_finished<=0;end
            // w_waited's next value, from the three assignments above.
            w_hit_candidate<=w_next.memory&&(wb_flush||(memory_state==RUN&&done)||memory_state==RELOAD1||quick_reload||
                !((w.valid&&!done)||w_waited));

        end
    end
    // NZCV is available on the following edge. On consecutive RUN
    // clocks store it in the older slot, otherwise in the held slot.
    always_ff @(posedge i_clk)begin
        if(memory_state==RUN)begin
            older<=newer;
            older.nzcv<=m.nzcv;
            newer<=input_record;
        end else if(skid_from_a||m_from_a)newer.nzcv<=a_flags;
    end
    // synthesis translate_off
    // Compare both live records with the direct next-state equations,
    // including the first clock following a stall or a pair reload.
    record_t expected_m,expected_skid;
    always @(posedge i_clk)begin
        if(!i_reset)begin
            assert (!m.valid||m==expected_m) else $fatal(1,"Lost memory record");
            assert (!skid.valid||skid==expected_skid) else $fatal(1,"Lost skid record");
            assert (!saved_m||memory_state!=RUN) else $fatal(1,"RUN with saved M");
        end
        expected_m<=m_next;
        expected_skid<=skid_next;
        if(memory_state==RUN)begin
            if(done)expected_m.nzcv<=a_cpsr_next[31:28];
            else expected_skid.nzcv<=a_cpsr_next[31:28];
        end
    end
    logic [31:0] expected_cpsr;
    always @(posedge i_clk) begin
        if(!i_reset)begin
            if(m_from_a&&m.valid)
                assert ({m.nzcv,m.flags[27:0]}==expected_cpsr) else $fatal(1,"M lost A flags");
            if(skid_from_a&&skid.valid)
                assert ({skid.nzcv,skid.flags[27:0]}==expected_cpsr) else $fatal(1,"Skid lost A flags");
        end
        expected_cpsr<=a_cpsr_next;
    end
    // synthesis translate_on
    assign o_dbg_wb_valid=wb_valid;assign o_dbg_wb_dvalid=wb_cfail;
    assign o_dbg_wb_uop_last=wb_last;assign o_dbg_wb_dabt={1'b0,wb_dabt};
    assign o_dbg_wb_pabt=wb_pabt;assign o_dbg_wb_fiq=wb_fiq;assign o_dbg_wb_irq=wb_irq;
    assign o_dbg_wb_swi=wb_swi;assign o_dbg_wb_und=wb_und;
    assign o_dbg_wb_pc=w.pc+(w.thumb?32'd4:32'd8);assign o_dbg_wb_cpsr_nxt=cpsr_next;
    assign o_dbg_stall={wb_flush,a_redirect,w.valid&&w.kind==CP,a_multiply_wait||a_shift_wait,
        d_hazard||!a_execute_ready,!d_valid,o_code_stall,memory_state!=RUN};
    wire [31:0] data_pc8=w.pc+(w.thumb?32'd4:32'd8);
    wire [31:0] pc=d_pc,ins=d_instruction,ex_result=a_result[0];
    wire load_capture=|i_dc_reg_idx;
    wire [63:0] load_commit=0;
    wire [31:0] load_value=load_data;
    wire unused=&{1'b0,1'b1,BP_ENTRIES,FIFO_DEPTH,RAS_DEPTH,CP,UND,SWI,MRS,BR,PREFIX,MUL,MULL,
        i_instr_data_early,i_instr_hit,cp_seen,d_ready,d_raw,d_mode,d_reg_count,d_transfer_reg,d_pred_kind,
        a_cpsr_next,a_flags,a_write_flags,a_store,a_btb_kind,a_predicted,a_psr_source,a_saved_psr,a_spsr_tag,
        d_early,data_pc8,pc,ins,ex_result,load_capture,load_commit,load_value};

    // A first-clock W short hit is trusted as a load that completes now.
    // A short hit on a fill's departing victim is not accepted
    // (i_data_short_live low); after installation the load misses and
    // only then locks its register. The fill-end clock's response predates
    // installation and W re-reads it (RETRY0), typically for the first
    // load after a W flush. Neither may be trusted where completion order
    // matters:
    // - S's writer reservation: an independent younger writer passed before the
    //   lock existed, hit and retired first; the older load's background
    //   return then overwrote it (the EKA1 kernel's ip, 0x50321574).
    // - S/A, for a younger writer that READS the destination (ldr r2,[r2]):
    //   D2 passes it on the premise that it waits for the older load's
    //   data. Taking the departing line's word early let it retire before
    //   the background return, which overwrote it (the handle lookup's r2
    //   at 0x503CBDC6, the user data abort at 25 s). Require a trusted hit
    //   for every short bypass while M and W are using the pair.
    // A matching tag can still wait for the bus response. D2 takes
    // its operand from write-through only when W actually writes.
    // Until then keep the reader pending for the registered return.
    wire w_load_hit=w_hit_candidate&&i_data_short_hit&&i_data_short_trust&&ack_early;
    // synthesis translate_off
    always @(posedge i_clk) if(!i_reset&&!wb_flush&&w_load_hit&&
            w.valid&&w.load_writer&&w_mem_immediate)
        assert (wb_valid&&wb_pair&&wb_tag1==w.dest[0]&&wb_data1==i_data_short_data)
            else $fatal(1,"Short load bypass without a matching write");
    // synthesis translate_on
    // An older base update leaving the bypass pair may still be
    // waiting for its bus access. Supply its value to a new S reader
    // now. Only retirement may write the register file. Any abort
    // flushes the younger reader before it can retire.
    wire retiring_base=w.valid&&w.memory&&w.writes[1];
    arm925t_front_decode #(.RESET_VECTOR(RESET_VECTOR)) u_front_decode (
        .i_w_load_hit(w_load_hit),.o_self_dep(d_self_dep),.o_pending(d_pending),.o_writes(d_writes),.o_early(d_early),.i_forward_tag(mw_tag),.i_advance_tag(advance_tag),.i_forward_advance(backend_ready),
        .i_forward_load({a_reads_memory,pair_load[0]}),.i_advance_live(advance_offer),
        .i_forward_new(possible_write),
        .o_forward_grant(d_forward_grant),.i_forward_write(mw_write),.o_forward_match(d_forward_match),.i_clk(i_clk),
        .i_return_next_tag(w.dest[0]),.o_return_match(d_return_match),
        .i_reset(i_reset),
        .i_flush(wb_flush||a_redirect),
        .i_serial_continue(a_serial_continue||w_serial_continue),
        .i_block_flags(a_flags),
        .i_block_flags_stable(!w_serial_continue&&(!a_a_valid||a_kind==BLOCK)),
        .i_mode(cpsr[4:0]),
        .i_wen(wb_valid||retiring_base),
        .i_wr_tag_a(wb_tag0),.i_wr_tag_b(wb_tag1),.i_wr_pair(wb_pair&&wb_valid),
        .i_wr_tag_c({i_dc_returning,i_dc_lock_tag}),
        .i_locked({i_dc_lock_any,i_dc_lock_tag}),
        .i_rf_value(rf_value),.o_rf_tag(rf_tag),.o_rf_row(rf_row),.i_load_tag(load_tag),.i_load_valid(load_valid),.i_load_speculate(load_speculate),.i_a_finish(a_a_can_finish),.o_load_wait(d_load_wait),.o_writer_check(d_writer_check),.o_writer_m(d_writer_m),
        .i_early_tag(early_tag),
        .i_early_valid(early_valid),
        .i_wr_data_a(wb_data0),
        .i_wr_data_b(wb_data1),
        .i_wr_data_c(i_dc_reg_dat),
        .i_ready(a_execute_ready),
        .i_ready_payload(a_execute_ready_payload),
        .i_backend_target(wb_flush?wb_target:a_redirect_target),
        .i_backend_link(wb_flush?wb_repair_link:a_redirect_link),
        .i_backend_thumb(wb_flush?wb_thumb:a_redirect_thumb),
        .i_backend_pointer(wb_flush?wb_repair_pointer:a_redirect_pointer),
        .i_backend_count(wb_flush?wb_repair_count:a_redirect_count),
        .i_backend_action(wb_flush?wb_repair_action:a_redirect_action),
        .i_predictor_clear(predictor_clear),
        .i_update(train),
        .i_update_pc(train_pc),
        .i_update_target(train_target),
        .i_update_thumb(train_thumb),
        .i_update_taken(train_taken),
        .i_update_hit(train_hit),
        .i_update_state(train_state),
        .i_update_kind(train_kind),
        .i_data(i_instr_wb_dat),
        .i_ack(i_instr_wb_ack),
        .i_error(i_instr_wb_err),
        .i_retry(i_icache_err2),
        .i_fill_pending(i_icache_fill_pending),
        .i_fill_done(i_icache_fill_done),
        .i_fill_fault(i_icache_fill_fault),
        .o_ready(d_ready),
        .o_valid(d_valid),
        .o_pc(d_pc),
        .o_instruction(d_instruction),
        .o_pc_base(d_pc_base),
        .o_next_pc(d_next_pc),
        .o_raw(d_raw),
        .o_mode(d_mode),
        .o_thumb(d_thumb),
        .o_fault(d_fault),
        .o_force_align(d_force_align),
        .o_reg_shift(d_reg_shift),
        .o_shift_pre(d_shift_pre),.o_tag_class(d_tag_class),
        .o_kind(d_kind),
        .o_condition(d_condition),
        .o_tag(d_tag),
        .o_used(d_used),
        .o_value(d_value),
        .o_dest(d_dest),
        .o_first(d_first),
        .o_last(d_last),
        .o_reg_count(d_reg_count),
        .o_offset(d_offset),
        .o_writeback_offset(d_writeback_offset),
        .o_transfer_reg(d_transfer_reg),
        .o_branch_target(d_branch_target),
        .o_direct(d_direct),
        .o_match_taken(d_match_taken),
        .o_match_fallthrough(d_match_fallthrough),
        .o_predicted(d_predicted),
        .o_pred_hit(d_pred_hit),
        .o_pred_target(d_pred_target),
        .o_pred_state(d_pred_state),
        .o_pred_kind(d_pred_kind),
        .o_ras_pointer(d_ras_pointer),
        .o_ras_count(d_ras_count),
        .o_hazard(d_hazard),
        // D2's redirect is applied inside front_decode (fetch); not used here.
        .o_redirect(),.o_redirect_thumb(),.o_redirect_target(),.o_redirect_link(),
        .o_redirect_pointer(),.o_redirect_count(),.o_redirect_action(),
        .o_address_nxt(f_address_nxt),
        .o_address_check(f_address_check),
        .o_address(f_address),
        .o_request(o_instr_wb_stb),
        .o_stall(o_code_stall),.o_dbg_fetch(o_dbg_fetch),.o_ahead(f_ahead)
    );
    arm925t_execute u_execute (
        .i_pending(d_pending),.i_admit(backend_ready),.i_load_wait(d_load_wait),
        .i_writer_check(d_writer_check),.i_writer_m(d_writer_m),.i_lock_any(i_dc_lock_any),
        .i_load_owner(pair_load),
        .i_load_hit(backend_ready&&w_load_hit),.i_load_trust(i_data_short_trust),.i_self_dep(d_self_dep),
        .i_fill_valid(i_dc_returning),.i_fill_tag(i_dc_lock_tag),.i_return_data(operand_return_data),
        .i_return_next_tag(w.dest[0]),
        .i_return_ready(return_ready),.i_return_s_match(d_return_match),.i_forward_grant(d_forward_grant),.i_forward_match(d_forward_match),.i_next_tag(mw_tag),.i_next_advance(backend_ready),
        .i_advance_a_tag(input_record.dest),
        .i_next_write(mw_write),.i_next_write_hold(mw_write),
        .i_adv_write(possible_write),.i_advance_live(advance_offer),.i_early(d_early),
        .o_btb_pc(a_btb_pc),.o_btb_thumb(a_btb_thumb),
        .o_record_pointer(a_record_pointer),.o_record_count(a_record_count),
        .o_record_pred_hit(a_record_pred_hit),.o_record_pred_state(a_record_pred_state),.o_record_thumb(a_record_thumb),
        .o_a_load(a_a_load),.o_psr_source(a_psr_source),.o_saved_psr(a_saved_psr),.o_original_base(a_original_base),.o_next_pc(a_next_pc),.o_prediction_target(a_prediction_target),.o_spsr_tag(a_spsr_tag),.o_predicted(a_predicted),
        .i_clk(i_clk),
        .i_reset(i_reset),
        .i_flush(wb_flush),
        .i_flags_refresh(w_serial_continue),.o_serial_continue(a_serial_continue),
        .i_cpsr({cpsr[31:6],d_thumb,cpsr[4:0]}),
        .i_valid(d_valid),
        .i_pc(d_pc),
        .i_instruction(d_instruction),
        .i_pc_base(d_pc_base),
        .i_next_pc(d_next_pc),
        .i_thumb(d_thumb),
        .i_fault(d_fault),
        .i_force_align(d_force_align),
        .i_reg_shift(d_reg_shift),
        .i_shift_pre(d_shift_pre),.i_tag_class(d_tag_class),
        .i_first(d_first),
        .i_last(d_last),
        .i_kind(d_kind),.i_writes(d_writes),
        .i_condition(d_condition),
        .i_tag(d_tag),
        .i_used(d_used),
        .i_value(d_value),
        .i_dest(d_dest),
        .i_offset(d_offset),
        .i_writeback_offset(d_writeback_offset),
        .i_branch_target(d_branch_target),
        .i_pred_target(d_pred_target),
        .i_direct(d_direct),
        .i_predicted(d_predicted),
        .i_match_taken(d_match_taken),
        .i_match_fallthrough(d_match_fallthrough),
        .i_pred_hit(d_pred_hit),
        .i_pred_state(d_pred_state),
        .i_ras_pointer(d_ras_pointer),
        .i_ras_count(d_ras_count),
        .i_mw_value(mw_value),
        .i_w_result(older.result[0]),.i_w_word(i_data_short_data),

        .i_mw_tag(mw_tag),
        .i_mw_valid(mw_write),
        .i_ready(backend_ready),
        .o_ready(a_execute_ready),.o_ready_payload(a_execute_ready_payload),
        .o_valid(a_valid),
        .o_pc(a_pc),
        .o_instruction(a_instruction),
        .o_cpsr(a_cpsr),
        .o_cpsr_next(a_cpsr_next),
        .o_kind(a_kind),
        .o_thumb(a_thumb),
        .o_fault(a_fault),
        .o_first(a_first),
        .o_last(a_last),
        .o_condition_pass(a_condition_pass),
        .o_dest(a_dest),
        .o_result(a_result),
        .o_write(a_write),
        .o_write_flags(a_write_flags),
        .o_pc_write(a_pc_write),
        .o_memory(a_memory),
        .o_store(a_store),
        .o_address(a_data_address),
        .o_store_data(a_store_data),
        .o_flags(a_flags),
        .o_redirect(a_redirect),
        .o_redirect_thumb(a_redirect_thumb),
        .o_redirect_target(a_redirect_target),
        .o_redirect_link(a_redirect_link),
        .o_redirect_pointer(a_redirect_pointer),
        .o_redirect_count(a_redirect_count),
        .o_redirect_action(a_redirect_action),
        .o_btb_update(a_btb_update),
        .o_btb_taken(a_btb_taken),
        .o_btb_hit(a_btb_hit),
        .o_btb_target(a_btb_target),
        .o_btb_state(a_btb_state),
        .o_btb_kind(a_btb_kind),
        .o_a_valid(a_a_valid),
        .o_a_can_finish(a_a_can_finish),
        .o_s_write(a_s_write),
        .o_a_dest(a_a_dest),
        .o_a_write(a_a_write),
        .o_shift_wait(a_shift_wait),
        .o_multiply_wait(a_multiply_wait)
    );

    arm925t_writeback #(.PHY_REGS(40),.FLAG_WDT(32),.CPSR_INIT(CPSR_INIT)) u_writeback (
        .i_rf_class(rf_class),.i_clk(i_clk),.i_reset(i_reset),.i_valid(wb_valid),
        .i_l4_enable(l4_enable),
        .i_rd_row(rf_row),
        .i_rd_index_0(rf_tag[0]),.i_rd_index_1(rf_tag[1]),
        .i_rd_index_2(rf_tag[2]),.i_rd_index_3(rf_tag[3]),
        .i_mem_load_ff(wb_pair),.i_wr_index(wb_tag0),.i_wr_data(wb_data0),
        .i_flags(wb_flags),.i_wr_index_1(wb_tag1),.i_wr_data_1(wb_data1),
        .i_wr_index_2(i_dc_reg_idx[39:0]),.i_wr_data_2(i_dc_reg_dat),
        .i_irq(wb_irq),.i_fiq(wb_fiq),.i_instr_abt(wb_pabt),
        .i_data_abt({1'b0,wb_dabt}),.i_swi(wb_swi),.i_und(wb_und),
        .i_pc_plus_8_buf_ff(o_dbg_wb_pc),.i_copro_reg_en(copro_reg_en),
        .i_copro_reg_wr_index(copro_reg_wr_index),
        .i_copro_reg_wr_data(copro_reg_wr_data),.o_copro_reg_rd_data_ff(copro_reg_rd_data),
        .o_rd_data_0(rf_value[0]),.o_rd_data_1(rf_value[1]),
        .o_rd_data_2(rf_value[2]),.o_rd_data_3(rf_value[3]),
        .o_cpsr_nxt(cpsr_next),.o_dbg_cpsr_ff(o_dbg_wb_cpsr)
    );

arm925t_cp15 #(
.PHY_REGS(40),
.CP15_ID(CP15_ID)
) u_cp15 (
        .i_clk                  (i_clk),
        .i_reset                (i_reset),
        .i_cp_word              (w.ins),
        .i_cp_dav               (cp_request && !cp_seen),
        .o_cp_done              (copro_done),
        .i_cpsr                 (cpsr),
        .o_reg_en               (copro_reg_en),
        .o_reg_wr_data          (copro_reg_wr_data),
        .i_reg_rd_data          (copro_reg_rd_data),
        .o_reg_wr_index         (copro_reg_wr_index),
        .o_reg_rd_index         (copro_reg_rd_index),

        .i_fsr                  (i_fsr),
        .i_far                  (i_far),
        .o_dac                  (o_dac),
        .o_dac_d                (o_dac_d),
        .o_baddr                (o_baddr),
        .o_mmu_en               (o_mmu_en),
        .o_mmu_en_d             (o_mmu_en_d),
        .o_wfi                  (o_dbg_wfi),
        .o_sr                   (o_sr),
        .o_pid                  (o_pid),
        .o_next_pid             (next_pid),
        .o_l4_enable            (l4_enable),
        .o_dcache_inv           (o_dcache_inv),
        .o_icache_inv           (o_icache_inv),
        .o_dcache_clean         (o_dcache_clean),
        .o_icache_clean         (o_icache_clean),
        .o_dtlb_inv             (o_dtlb_inv),
        .o_itlb_inv             (o_itlb_inv),
        .o_writebuffer_en       (o_writebuffer_en),
        .o_dcache_en            (o_dcache_en),
        .o_icache_en            (o_icache_en),
        .i_dcache_inv_done      (i_dcache_inv_done),
        .i_icache_inv_done      (i_icache_inv_done),
        .i_dcache_clean_done    (i_dcache_clean_done),
        .i_icache_clean_done    (i_icache_clean_done),
        .i_irq                  (i_irq),
        .i_fiq                  (i_fiq),
        .o_hivecs               (hivecs),
        .o_align_en             (align_en),
        .o_dcache_line_req      (o_dcache_line_req),
        .o_dcache_line_op       (o_dcache_line_op),
        .o_dcache_line_va       (o_dcache_line_va),
        .o_dcache_line_addr     (o_dcache_line_addr),
        .o_dcache_line_way      (o_dcache_line_way),
        .i_dcache_line_done     (i_dcache_line_done),
        .i_dcache_writeback_busy (i_dcache_writeback_busy)
);

endmodule
