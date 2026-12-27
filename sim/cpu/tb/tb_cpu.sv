// SPDX-License-Identifier: GPL-3.0-or-later
//
// Top of the CPU bench (sim/cpu) for Verilator: the arm925t wrapper with its
// bus and interrupts on ports, which main.cpp drives, plus probes into the
// writeback stage. The probes show the instruction (or micro-op) that
// commits at the next rising edge, and the register file and CPSR as they
// are; main.cpp turns them into a retirement trace.
module tb_cpu (
    input  logic          clk,
	input  logic          reset,
	input  logic          irq,
	input  logic          fiq,

	output logic          bus_req,
	output logic          bus_we,
	output logic [31:0]   bus_addr,
	output logic [3:0]    bus_be,
	output logic [31:0]   bus_wdata,
	output logic          bus_burst,
	output logic [1:0]    bus_bte,
	input  logic [31:0]   bus_rdata,
	input  logic          bus_ack,
	input  logic          bus_err,
	input  logic          bus_no_late_error,

	// writeback stage, this cycle
	output logic          p_valid,     // executes (condition passed)
	output logic          p_cfail,     // condition failed
	output logic          p_last,      // last micro-op of the instruction
	output logic [1:0]    p_dabt,      // [0] data abort taken, [1] replay
	output logic          p_fiq,
	output logic          p_irq,
	output logic          p_iabt,
	output logic          p_swi,
	output logic          p_und,
	output logic          p_copro,     // CP15 writes a core register
	output logic [31:0]   p_pc8,       // instruction address + 8 (ARM) / + 4 (Thumb)
	// state
	output logic [31:0]   p_cpsr,
	output logic [1279:0] p_regs,      // 40 physical registers, 32 bits each
	output logic [63:0]   p_lock,      // registers waiting for a background load
	output logic [7:0]    p_stall,     // same overlapping level counters as hardware
	output logic          p_ic_fill_active,
	output logic          p_ic_fill_terminal,
	output logic          p_ic_fill_first_window,
	output logic [31:0]   p_ic_fill_addr,
	output logic [7:0]    p_icache,    // fetch, fill, arbitration and TLB taps
	output logic [3:0]    p_dcache,    // registered D-cache events exported by arm925t
	// data side, for the bus log: request to the D-cache, its virtual
	// address, alignment fault
	output logic          p_dreq,
	output logic [31:0]   p_dva,
	output logic          p_dalign,
	// address + 8 (+ 4 in Thumb) of the instruction making the data access
	output logic [31:0]   p_dpc8,
	// TLB walks: [0] a D-side walk starts, [1] of another section than the
	// check that asked for it, [2] an I-side walk starts, [3] of another
	// section; the walked and the missed (checked) addresses; for the pipeline the
	// memory pipeline's state and W's request when a D-side walk starts
	output logic [3:0]    p_tlbwalk,
	output logic [31:0]   p_dwalk_va, p_dwalk_miss_va, p_iwalk_va, p_iwalk_miss_va,
	output logic [4:0]    p_dwalk_ctx,
	// CP15 state: translation table base, domain access, MMU enable
	output logic [31:0]   p_ttb,
	output logic [31:0]   p_dacr,
	output logic          p_mmu,
	// CP15 waits for an interrupt (WFI)
	output logic          p_wfi,
	// D-cache state machine, for main.cpp --dcdbg
	output logic [15:0]   p_dc_state,
	output logic [5:0]    p_dc_events, // accept/store/dirty/fill beat/writeback beat/EOB
	output logic [31:0]   p_dc_addr,
	output logic [31:0]   p_dc_din,
	output logic [31:0]   p_dc_dat,
	output logic [15:0]   p_dc_flags,
	// Critical-word-first interface checks (no synthesized hardware).
	output logic [63:0]   p_dc_reg_wr,
	output logic [31:0]   p_dc_reg_data,
	output logic [31:0]   p_dc_fill_addr,
	output logic         p_dc_fill_take,
	// Blocking ARM9 loads capture cache completion before architectural W.
    output logic         p_blocking_load,
    output logic         p_arm9,
    output logic         p_arm9_predictor,
    output logic         p_load_capture,
    output logic [63:0]  p_load_commit,
    output logic [31:0]  p_load_value,
    // pre-decoder's prediction and the ALU's check, for main.cpp --pddbg
	output logic [31:0]   p_pd_pc,
	output logic [31:0]   p_pd_ins,
	output logic [31:0]   p_pd_ppc,
	output logic [31:0]   p_pd_wpc,
	output logic [31:0]   p_pd_pred,
	output logic [15:0]   p_pd_flags,
	output logic [31:0]   p_alu_ppc,
	output logic [7:0]    p_alu_flags,
	// --pddbg: the pre-decoder's output micro-op and the ALU's result
	output logic [39:0]   p_uop_ins,
	output logic [3:0]    p_uop_flags,
	output logic [31:0]   p_alu_res,
	output logic [7:0]    p_alu_dst,
	output logic [63:0]   p_sh_dbg,
	// Multiply occupancy and the selected younger instruction (bench only).
	output logic [2:0]    p_recovery, // 1 miss, 2 held/retry, 3 late hit
    output logic [5:0]    p_recovery_slots, // valid younger queue/uop slots
	output logic [3:0]    p_mult_state
);

	localparam int CACHE_LINE = 16;

	arm925t dut (
		.clk       (clk),
		.reset     (reset),
		.irq       (irq),
		.fiq       (fiq),
		.bus_req   (bus_req),
		.bus_we    (bus_we),
		.bus_addr  (bus_addr),
		.bus_be    (bus_be),
		.bus_wdata (bus_wdata),
		.bus_burst (bus_burst),
		.bus_bte   (bus_bte),
		.bus_rdata (bus_rdata),
		.bus_ack   (bus_ack),
		.bus_err   (bus_err),
		.bus_no_late_error(bus_no_late_error),
		.dbg_icache (p_icache),
		.dbg_dcache (p_dcache)
	);

	// Exercise the registered D-cache response with real tag hits.
	// Suppress only the shortcut. The cache, normal ACK and data
	// still run unchanged, including background returns.
	// In Verilator 5.032, initialization can clear a time-zero force.
	// Apply it once reset ends and check the values seen by the core.
	bit late_dcache;
	initial late_dcache = $test$plusargs("late-dcache");
	always @(negedge reset) if (late_dcache) begin
		force dut.u_top.dc_ack_fast = 1'b0;
		force dut.u_top.dc_err_fast = 1'b0;
	end
	always @(posedge clk) if (!reset && late_dcache)
		assert (!dut.u_top.u_core.i_data_ack_fast && !dut.u_top.u_core.i_data_err_fast)
			else $fatal(1, "late-dcache failed to suppress the fast response");

	assign p_lock  = dut.u_top.dc_lock_any ? 64'd1 << dut.u_top.dc_lock_tag : 64'd0;
	assign p_stall = dut.u_top.o_dbg_stall;
	assign p_dreq  = dut.u_top.cpu_dc_stb;
	assign p_dva   = dut.u_top.cpu_daddr_va;
	assign p_dalign = dut.u_top.cpu_align_fault;
	assign p_ttb   = dut.u_top.cpu_baddr;
	// A walker fetches the descriptor of the address its cache presents
	// (arm925t_tlb_fsm i_address, captured while IDLE); the miss that started
	// it was decided on the check address registered with o_walk.
	`define TLBD dut.u_top.u_data_cache.u_tlb
	`define TLBI dut.u_top.u_code_cache.u_tlb
	// The D-TLB reads through a hold. Every enabled check must
	// have launched its own index on the preceding edge, including
	// the first stall, refill replay and a pending late response.
	logic [31:0] d_lookup_va;
	always @(posedge clk) begin
		d_lookup_va <= `TLBD.i_address_nxt;
		if (!reset && (`TLBD.i_rd_check || `TLBD.i_wr_check))
			assert (d_lookup_va == `TLBD.i_address_check)
				else $fatal(1,"D-TLB check and RAM lookup disagree");
	end
	logic [31:0] dwalk_miss_va = 0, iwalk_miss_va = 0;
	always @(posedge clk) begin
		if (`TLBD.u_tlb_check.i_clkena) dwalk_miss_va <= `TLBD.u_tlb_check.i_va;
		if (`TLBI.u_tlb_check.i_clkena) iwalk_miss_va <= `TLBI.u_tlb_check.i_va;
	end
	assign p_tlbwalk = {`TLBI.u_tlb_fsm.walk && `TLBI.u_tlb_fsm.i_address[31:20] != iwalk_miss_va[31:20],
	                    `TLBI.u_tlb_fsm.walk,
	                    `TLBD.u_tlb_fsm.walk && `TLBD.u_tlb_fsm.i_address[31:20] != dwalk_miss_va[31:20],
	                    `TLBD.u_tlb_fsm.walk};
	assign p_dwalk_va = `TLBD.u_tlb_fsm.i_address;
	assign p_dwalk_miss_va = dwalk_miss_va;
	assign p_iwalk_va = `TLBI.u_tlb_fsm.i_address;
	assign p_iwalk_miss_va = iwalk_miss_va;
	`undef TLBD
	`undef TLBI
	assign p_dacr  = dut.u_top.cpu_dac_reg;
	assign p_mmu   = dut.u_top.cpu_mmu_en;
    assign p_arm9 = 1'b1;
    assign p_blocking_load = 1'b0; // The pipeline uses the shared nonblocking background write port.
    assign p_arm9_predictor = 1'b1;
	wire cp_drain_done;
	if (1) begin : g_core_probes
    assign cp_drain_done = dut.u_top.u_core.u_cp15.o_cp_done &&
        (dut.u_top.u_core.u_cp15.i_cp_word[27:0] & 28'hfff0fff) == 28'he070f9a;
	`define A9 dut.u_top.u_core
        // Count accepted beats independently of decode's list walker.
        // A transfer that retires a shorter list must fail its predicate.
        logic [4:0] block_issued;
        logic cut_in_a;
        always @(posedge clk) begin
            if (reset || `A9.wb_flush || `A9.a_redirect) begin
                block_issued <= 0;
                cut_in_a <= 0;
            end else begin
                if (cut_in_a && `A9.a_a_valid)
                    assert (!`A9.a_condition_pass) else $fatal(1, "Passing block transfer shortened");
                if (`A9.d_valid && `A9.a_execute_ready) begin
                    cut_in_a <= `A9.d_kind == 6 && `A9.d_last && !`A9.d_thumb &&
                        !`A9.d_fault && $countones(`A9.d_instruction[15:0]) >
                        (`A9.d_first ? 1 : 1 + int'(block_issued));
                    block_issued <= `A9.d_first ? 5'd1 : block_issued + 1'b1;
                end
            end
        end
    assign p_dwalk_ctx = {`A9.request, 4'(`A9.memory_state)};

    // Snapshot before retirement changes the backend owners. These counters
    // describe discarded valid uop/queue slots, not unique ISA instructions.
    always @(posedge clk) begin
        p_recovery <= 0; p_recovery_slots <= 0;
        if (!reset && `A9.wb_complete && `A9.scalar_replay && !`A9.wb_exception) begin
            p_recovery <= `A9.i_data_short_hit ? 3'd3 : `A9.w_waited ? 3'd2 : 3'd1;
            p_recovery_slots <= 6'(`A9.u_front_decode.u_fetch.count) +
                6'(`A9.u_front_decode.u_decode.count) +
                6'(`A9.u_front_decode.u_decode.d2_valid) + 6'(`A9.d_valid) +
                6'(`A9.a_a_valid) + 6'(`A9.m[$bits(`A9.m)-1]) + 6'(`A9.skid[$bits(`A9.skid)-1]);
        end
    end
    assign p_load_capture = `A9.load_capture;
    assign p_load_commit = `A9.load_commit;
    assign p_load_value = `A9.load_value;
	assign p_valid = `A9.o_dbg_wb_valid;
	assign p_cfail = `A9.o_dbg_wb_dvalid;
	assign p_last = `A9.o_dbg_wb_uop_last;
	assign p_dabt = `A9.o_dbg_wb_dabt;
	assign p_fiq = `A9.o_dbg_wb_fiq;
	assign p_irq = `A9.o_dbg_wb_irq;
	assign p_iabt = `A9.o_dbg_wb_pabt;
	assign p_swi = `A9.o_dbg_wb_swi;
	assign p_und = `A9.o_dbg_wb_und;
	assign p_copro = `A9.copro_reg_en;
	assign p_pc8 = `A9.o_dbg_wb_pc;
	assign p_cpsr = `A9.o_dbg_wb_cpsr;
    // The register file's architectural contents, from its banks and the
    // writes it holds for a clock.
    `define RF `A9.u_writeback.u_register_file.g_write_ff
    wire [79:0] rf_owner_flat = `RF.latest;
    for(genvar r=0;r<40;r++)begin:g_rf_probe
        wire [31:0] stored = rf_owner_flat[r*2+:2] == 2'd3 ? 32'd0 :
            rf_owner_flat[r*2+:2]==0 ? `RF.g_read[0].ram_a.u_ram.mem[r] :
            rf_owner_flat[r*2+:2]==1 ? `RF.g_read[0].ram_b.u_ram.mem[r] :
                                    `RF.g_read[0].ram_c.u_ram.mem[r];
        assign p_regs[r*32+:32] = `RF.held_c[r] ? `RF.held_data_c :
            `RF.held_b[r] ? `RF.held_data_b : `RF.held_a[r] ? `RF.held_data_a : stored;
    end
    `undef RF
	assign p_dpc8 = `A9.data_pc8;
	assign p_wfi = `A9.o_dbg_wfi;
	assign p_pd_pc = `A9.pc;
	assign p_pd_ins = `A9.ins;
	assign p_pd_ppc = 0;
	assign p_pd_wpc = 0;
	assign p_pd_pred = 0;
	assign p_pd_flags = 0;
	assign p_alu_ppc = 0;
	assign p_alu_flags = 0;
	assign p_uop_ins = {8'd0, `A9.ins};
	assign p_uop_flags = 0;
	assign p_alu_res = `A9.ex_result;
	assign p_alu_dst = 0;
	assign p_sh_dbg = 0;
	assign p_mult_state = 0;
    // Compare the look-ahead matches with the producers actually occupying
    // their registers now, including all hold/retry/reload transitions.
    wire [23:0] producer_tags=`A9.mw_tag;
    wire [3:0] producer_writes=`A9.mw_write;
    wire [23:0] source_tags=`A9.d_tag;
    wire [15:0] source_matches=`A9.d_forward_match;
    always @(posedge clk) if(!reset&&`A9.d_valid)
        for(int src=0;src<4;src++)for(int prod=0;prod<2;prod++)for(int lane=0;lane<2;lane++)
            assert (source_matches[src*4+prod*2+lane] ==
                (`A9.d_used[src]&&producer_writes[prod*2+lane]&&
                source_tags[src*6+:6]==producer_tags[prod*12+lane*6+:6]))
                else $fatal(1,"ARM9 forwarding match lost its producer/consumer owner");
    // W must recognize the returned destination through a held
    // request, a reload and either half of SWP.
    // A first qualified hit must forward precisely the word being retired.
    always @(posedge clk) if(!reset)begin
        assert (`A9.w_return == (|(`A9.i_dc_reg_idx & (64'd1 << `A9.o_dc_reg_idx_bin))))
            else $fatal(1,"ARM9 W lock selector lost its destination owner");
        if(`A9.wb_complete&&`A9.request&&!`A9.o_data_wb_we&&
           `A9.i_data_short_hit&&!`A9.w_waited&&!`A9.wb_exception)
            assert (`A9.i_data_short_data == `A9.load_data)
                else $fatal(1,"ARM9 speculative load word differs from retired response");
        if(`A9.wb_flush)begin
            assert (!`A9.wb_complete&&!`A9.request)
                else $fatal(1,"ARM9 younger work escaped retirement recovery");
        end
    end
    if(1)begin : check_w_ras_repair
        logic checked;
        logic [2:0] expected_pointer;
        logic [3:0] expected_count;
        always @(posedge clk)begin
            if(!reset&&checked)begin
                assert (`A9.u_front_decode.u_fetch.u_predict.o_pointer==expected_pointer&&
                        `A9.u_front_decode.u_fetch.u_predict.o_count==expected_count)
                    else $fatal(1,"W recovery did not restore its own RAS checkpoint/action");
            end
            checked<=!reset&&`A9.wb_flush;
            expected_pointer<=`A9.wb_repair_pointer;
            expected_count<=`A9.wb_repair_count;
            case(`A9.wb_repair_action)
                1:begin
                    expected_pointer<=`A9.wb_repair_pointer+1'b1;
                    expected_count<=`A9.wb_repair_count==8?4'd8:`A9.wb_repair_count+1'b1;
                end
                2:if(`A9.wb_repair_count!=0)begin
                    expected_pointer<=`A9.wb_repair_pointer-1'b1;
                    expected_count<=`A9.wb_repair_count-1'b1;
                end
                3:begin expected_pointer<=0;expected_count<=0;end
                default:;
            endcase
        end
    end
	`undef A9
	end
	// These assertions also run against the baseline netlist: they observe
	// acknowledged accesses and the real RAM address/permission pipeline.
	`define DC dut.u_top.u_data_cache.u_cache_fsm
	`define DT dut.u_top.u_data_cache.u_cache_tag_ram
	`define TC dut.u_top.u_data_cache.u_tlb.u_tlb_check
	localparam int DLINE_W = $clog2(CACHE_LINE);
	localparam int DSET_W = 10; // 1024 sets per way
	// The lock decision runs in parallel with the victim and store decisions.
	// Check the actual clean/fill dispatch independently of that logic.
	assert property (@(posedge clk) disable iff (reset)
		`DC.lock_set_nxt == (`DC.o_idle && `DC.i_rd &&
			(`DC.state_nxt[`DC.CLEAN_SINGLE] || `DC.state_nxt[`DC.FETCH_SINGLE])))
		else $fatal(1, "Load lock disagrees with D-cache miss dispatch");
	logic [DSET_W-1:0] dc_read_set, dc_response_set;
	logic dc_victim_valid;
	logic dc_installed;
	logic [31:DLINE_W] dc_victim_line;
	always_ff @(posedge clk) begin
        // Compare with the full walker/fault decision even on idle bubbles.
        if (!reset && `DC.o_idle)
            assert (`DC.i_idle_store_ok == (!`DC.i_fault && !`DC.i_busy && `DC.i_cacheable))
                else $fatal(1, "D-TLB store permission differs from full check");
        if (!reset)
            assert (`DC.live_write == (`DC.i_wr && !`DC.i_align_fault && `DC.i_cache_en &&
                ((`DC.o_idle && !`DC.i_fault && !`DC.i_busy && `DC.i_cacheable &&
                  (!`DC.i_wt || `DC.post_stream) && !`DC.i_post_full) ||
                 (`DC.hum_slot_ff && `DC.i_hit_ok && `DC.i_cache_hit_early))))
                else $fatal(1, "D-cache live write differs from original enable");
		if (reset || `DC.o_idle) dc_installed <= 1'b0;
		else if (`DC.state_ff[7]) dc_installed <= 1'b1;
		if (!`DT.i_hold) begin
            dc_read_set <= `DT.rd_set;
            // The registered compare/format response follows the RAM
            // edge. Check the set belonging to that response.
            dc_response_set <= dc_read_set;
        end

		if (`DC.o_idle) begin
			dc_victim_valid <= `DC.i_cache_tag_valid;
			dc_victim_line <= {`DC.i_cache_tag[31-DLINE_W-DSET_W:0],
			                   `DC.i_address[DLINE_W +: DSET_W]};
		end
		// Only a presented access consumes the registered match (the HUM ACK,
		// live write and accepted-hit LRU update all need i_rd or i_wr). With
		// no request, the early compare follows the next check address and
		// may differ (seen in arm9_swi_lock_rtl's long deferred write-backs).
		if (!reset && `DC.hum_slot_ff && (`DC.i_rd || `DC.i_wr))
			assert (`DC.i_cache_hit_early == `DC.i_cache_hit)
				else $fatal(1, "Registered HUM tag match differs from live lookup");
		if (!reset && `DC.state_ff[7])
			assert (!`DC.o_ack) else $fatal(1, "Hit collided with fill installation");
		if (!reset && (`DC.state_ff[3] || `DC.state_ff[4] || `DC.state_ff[10]) &&
		    (`DC.i_rd || `DC.i_wr) && `DC.o_ack) begin
			assert (dc_response_set == `DC.i_address[DLINE_W +: DSET_W])
				else $fatal(1, "Hit under miss used an unaligned cache lookup");
			assert (dc_installed || `DC.i_address[31:DLINE_W] != `DC.address[31:DLINE_W])
				else $fatal(1, "Hit under miss accessed the filling line");
			assert (!dc_victim_valid || `DC.i_address[31:DLINE_W] != dc_victim_line)
				else $fatal(1, "Hit under miss accessed the reserved victim");
			assert (`DC.i_cache_hit && !`TC.o_walk && !`TC.o_fsr[3:0] &&
			        `TC.o_cacheable && !`DC.i_align_fault && !`DC.o_err && !`DC.o_err2 &&
			        !(`DC.i_wr && `TC.o_wt))
				else $fatal(1, "Hit under miss bypassed translation or a fault");
			assert (`DC.o_address == `DC.i_address)
				else $fatal(1, "Hit under miss wrote the background address");
		end
	end
	// Independent eviction scoreboard: capture the victim at acceptance,
	// check every drained word, and check fill-before-drain except for a
	// same-physical-line synonym. No DUT eligibility bit qualifies checks.
	logic dc_dirty_pending, dc_defer_expected;
	logic [31:DLINE_W] dc_saved_pa;
	logic [CACHE_LINE*8-1:0] dc_saved_line;
	integer dc_wb_beat;
	always_ff @(posedge clk) begin
		if (reset) begin
			dc_dirty_pending <= 1'b0;
			dc_defer_expected <= 1'b0;
			dc_wb_beat <= 0;
		end else begin
			if (p_dc_events[0]) begin
				assert (!dc_dirty_pending)
					else $fatal(1, "Second miss overwrote the pending victim");
				dc_dirty_pending <= p_dc_events[2];
				dc_saved_pa <= `DC.i_cache_tag[$bits(`DC.i_cache_tag)-1 -: 32-DLINE_W];
				dc_saved_line <= `DC.i_cache_line;
				dc_wb_beat <= 0;
				dc_defer_expected <= `DC.i_phy_addr[31:DLINE_W] !=
					`DC.i_cache_tag[$bits(`DC.i_cache_tag)-1 -: 32-DLINE_W];
			end
			if (`DC.state_ff[3] && `DC.take) begin
				assert (dc_dirty_pending && dc_installed == dc_defer_expected)
					else $fatal(1, "Dirty eviction used the wrong fill/writeback order");
				assert (`DC.o_wb_adr_ff == {dc_saved_pa, {DLINE_W{1'b0}}} + 32'(dc_wb_beat*4) &&
				        `DC.o_wb_dat_ff == dc_saved_line[dc_wb_beat*32 +: 32] && `DC.o_wb_sel_ff == 4'hf)
					else $fatal(1, "Deferred write-back lost the saved victim address or bytes");
				dc_wb_beat <= dc_wb_beat + 1;
				if (p_dc_events[5]) begin
					assert (dc_wb_beat == CACHE_LINE/4-1)
						else $fatal(1, "Incomplete victim write-back");
					dc_dirty_pending <= 1'b0;
				end
			end
			if (`DC.o_cache_inv_done || `DC.o_cache_clean_done || `DC.o_line_done)
				assert (!dc_dirty_pending)
					else $fatal(1, "Maintenance completed before the saved victim drained");
		end
	end
	always_ff @(posedge clk)
		if (!reset && cp_drain_done)
			assert (!dc_dirty_pending)
				else $fatal(1, "CP15 drain completed before the victim write-back");
    // Removing the live enqueue guard is legal only when a first push
    // cannot coincide with a request from any of the other managers.
    always_ff @(posedge clk) if (!reset) begin
        if (`DC.o_post_push && !dut.u_top.u_data_cache.post_busy)
            assert (dut.u_top.u_data_cache.wb_cyc[2:0] == 3'b000)
                else $fatal(1, "First posted store raced another bus request");
        if (`DC.o_idle) assert (!`DC.o_wb_stb_nxt)
            else $fatal(1, "Data request launched before address capture");
        assert (dut.u_top.u_data_cache.wb_stb == dut.u_top.u_data_cache.wb_cyc)
            else $fatal(1, "D-cache manager separated cycle and strobe");
        if (`DC.state_ff[2]) // UNCACHEABLE_PREPARE holds the accepted request.
            assert (`DC.o_wb_stb_nxt && `DC.o_wb_adr_nxt == `DC.i_phy_addr &&
                    `DC.o_wb_wen_nxt == `DC.i_wr && `DC.o_wb_sel_nxt == `DC.i_ben &&
                    (!`DC.i_wr || `DC.o_wb_dat_nxt == `DC.i_din))
                else $fatal(1, "Staged data beat disagrees with the held request");
    end

    // The allocation scoreboard observes only misses that still allocate.
    // Predict policy from request attributes, not the DUT enqueue decision.
    wire bench_store_miss = `DC.o_idle && `DC.i_wr && !`DC.i_align_fault &&
        !`DC.i_fault && !`DC.i_busy && `DC.i_cache_en && `DC.i_cacheable &&
        !`DC.i_wt && !`DC.i_cache_hit;
    wire bench_post_policy = `DC.i_writebuffer_en && `DC.i_wr &&
        !(`DC.i_cache_tag_valid && `DC.i_cache_tag_dirty &&
          `DC.i_phy_addr[31:DLINE_W] == `DC.i_cache_tag[$bits(`DC.i_cache_tag)-1 -: 32-DLINE_W]);
	assign p_dc_events = {
		`DC.o_wb_cti_ff == 3'b111,
		`DC.state_ff[3] && `DC.take,
		`DC.state_ff[4] && `DC.take,
		`DC.i_cache_tag_valid && `DC.i_cache_tag_dirty,
		`DC.wr,
		`DC.o_idle && (`DC.i_rd || `DC.i_wr) && !`DC.i_align_fault &&
		!`DC.i_fault && !`DC.i_busy && `DC.i_cache_en && `DC.i_cacheable &&
		!(`DC.i_wr && `DC.i_wt) && !`DC.i_cache_hit &&
        !bench_post_policy && !(`DC.i_wr && `DC.i_post_full)
	};
	// A cacheable store miss already completes at acceptance on master.
	always_ff @(posedge clk)
		if (!reset && bench_store_miss) begin
            if (`DC.i_post_full)
                assert (!`DC.o_ack && `DC.o_hold && !`DC.o_post_push && !`DC.live_write)
                    else $fatal(1, "Full posted queue changed a stalled store");
            else
                assert (`DC.o_ack && !`DC.o_hold && !`DC.o_err && !`DC.o_err2)
                    else $fatal(1, "Write-back store miss did not complete at acceptance");
        end
    always_ff @(posedge clk) if (!reset && cp_drain_done)
        assert (!dut.u_top.u_data_cache.post_busy)
            else $fatal(1, "CP15 drain completed before posted stores");
    wire bench_post_stream = `DC.i_writebuffer_en &&
        ((`DC.i_cache_en && `DC.i_cacheable && `DC.i_wt) ||
         ((!`DC.i_cache_en || !`DC.i_cacheable) && `DC.i_bufferable && !`DC.i_swp));
    wire bench_post_access = `DC.o_idle && `DC.i_wr && !`DC.i_align_fault &&
        !`DC.i_fault && !`DC.i_busy && bench_post_stream;
    always_ff @(posedge clk) if (!reset && bench_post_access) begin
        assert (`DC.o_post_push == !`DC.i_post_full && `DC.o_ack == !`DC.i_post_full &&
                `DC.o_hold == `DC.i_post_full && !`DC.o_err && !`DC.o_err2)
            else $fatal(1, "WT/NCB posted acceptance or full backpressure");
        assert (!`DC.o_wb_stb_nxt)
            else $fatal(1, "Posted WT/NCB store also launched synchronous write");
        if (`DC.i_post_full)
            assert (!`DC.live_write) else $fatal(1, "Full WT queue changed cache");
        else if (`DC.i_cache_en && `DC.i_cacheable && `DC.i_wt && `DC.i_cache_hit)
            assert (`DC.live_write && `DC.o_cache_tag_dirty == `DC.i_cache_tag_dirty)
                else $fatal(1, "Posted WT hit lost update or changed dirty state");
    end

	`undef DC
	`undef DT
	`undef TC

	assign p_dc_state = 16'(dut.u_top.u_data_cache.u_cache_fsm.state_ff);
	assign p_dc_addr  = dut.u_top.u_data_cache.u_cache_fsm.i_address;
	assign p_dc_din   = dut.u_top.u_data_cache.u_cache_fsm.i_din;
	assign p_dc_dat   = dut.u_top.u_data_cache.u_cache_fsm.o_dat;
	assign p_dc_reg_wr = dut.u_top.dc_wreg_idx;
	assign p_dc_reg_data = dut.u_top.dc_reg_data;
	assign p_dc_fill_addr = dut.u_top.u_data_cache.u_cache_fsm.phy_addr;
	assign p_dc_fill_take = p_dc_state[4] &&
		dut.u_top.u_data_cache.u_cache_fsm.take;
	assign p_dc_flags = {
		dut.u_top.u_data_cache.u_cache_fsm.i_ben,         // 15:12
		dut.u_top.u_data_cache.u_cache_fsm.o_cache_tag_wr_en, // 11
		|dut.u_top.u_data_cache.u_cache_fsm.o_cache_line_ben, // 10
		dut.u_top.u_data_cache.u_cache_fsm.i_cache_tag_valid, // 9
		dut.u_top.u_data_cache.u_cache_fsm.i_cacheable,   // 8
		dut.u_top.u_data_cache.u_cache_fsm.i_wt,          // 7
		dut.u_top.u_data_cache.u_cache_fsm.i_cache_tag_dirty, // 6
		dut.u_top.u_data_cache.u_cache_fsm.o_hold,        // 5
		dut.u_top.u_data_cache.u_cache_fsm.o_err2,        // 4
		dut.u_top.u_data_cache.u_cache_fsm.o_err,         // 3
		dut.u_top.u_data_cache.u_cache_fsm.o_ack,         // 2
		dut.u_top.u_data_cache.u_cache_fsm.i_wr,          // 1
		dut.u_top.u_data_cache.u_cache_fsm.i_rd           // 0
	};

	// End-to-end demand CWF checks independent of the FSM's word selectors.
	// Count accepted beats; derive the expected order from the original miss.
	`define IC dut.u_top.u_code_cache.u_cache_fsm
	assign p_ic_fill_active = `IC.state_ff == 4;
	assign p_ic_fill_terminal = p_ic_fill_active && `IC.take && `IC.o_wb_cti_ff == 3'b111;
	assign p_ic_fill_first_window = p_ic_fill_active && `IC.adr_ctr_ff == 1 && !`IC.take;
	assign p_ic_fill_addr = `IC.address;
	if (CACHE_LINE == 16) begin : g_icwf_check
		logic [31:0] expected_addr;
		logic [1:0] beat;
		logic [3:0] seen;
		logic [127:0] returned;
		logic pending, first_ready;
		wire [31:2] fill_lookup = `IC.i_stall ? `IC.i_address[31:2] : `IC.i_address_check[31:2];
		logic [31:0] first_data;
		always @(posedge clk) begin
			if (reset) begin
				pending <= 1'b0;
				first_ready <= 1'b0;
				seen <= '0;
				beat <= '0;
			end else begin
				first_ready <= 1'b0;
				if (`IC.state_ff == 4 && `IC.take) begin
					assert (pending && `IC.o_wb_adr_ff == expected_addr)
						else $fatal(1, "I fill did not start at / wrap from critical word");
					assert (bus_req && !bus_we && bus_addr == expected_addr && bus_bte == 1)
						else $fatal(1, "I fill wrap/address lost through merger");
					assert (bus_burst == (beat != 3))
						else $fatal(1, "I fill EOB follows word index instead of beat count");
					assert (!seen[expected_addr[3:2]]) else $fatal(1, "I fill repeated a word");
					seen[expected_addr[3:2]] <= 1'b1;
					returned[32*expected_addr[3:2] +: 32] <= `IC.i_wb_dat;
					expected_addr <= {expected_addr[31:4], expected_addr[3:2] + 2'd1, 2'b00};
					beat <= beat + 2'd1;
					if (beat == 0 && fill_lookup == `IC.address[31:2]) begin
						first_ready <= 1'b1;
						first_data <= `IC.i_wb_dat;
					end
				end
				if (first_ready) begin
					assert (`IC.fill_ready_ff && `IC.response_dat_ff == first_data)
						else $fatal(1, "Critical I word did not reach registered early-restart bypass");
				end
				if (`IC.state_ff == 8 && pending) begin
					assert (seen == 4'b1111 && `IC.fill_valid_ff == 4'b1111)
						else $fatal(1, "Incomplete I fill at completion");
					for (int w = 0; w < 4; w++)
						assert (`IC.buf_ff[w] == returned[32*w +: 32])
							else $fatal(1, "I fill installed rotated words");
					pending <= 1'b0;
				end
				// Complete the old fill before opening its successor. A
				// stalled installation may consume pending on an earlier edge.
				if (`IC.state_ff == 8 && `IC.state_nxt == 4) begin
					assert (`IC.o_err2 && `IC.o_cache_tag_wr_en && !`IC.i_stall &&
					        !`IC.i_cache_hit && `IC.i_rd && `IC.i_fill_ok && `IC.i_cacheable && `IC.i_cache_en &&
					        !`IC.i_fault && !`IC.i_busy &&
					        !`IC.fill_fault_ff && `IC.i_address[31:4] != `IC.address[31:4])
						else $fatal(1, "I fill began without an independent miss");
				end
				if ((`IC.state_ff == 0 || `IC.state_ff == 8) && `IC.state_nxt == 4) begin
					assert (!pending || `IC.state_ff == 8) else $fatal(1, "Overlapping I demand fills");
					expected_addr <= {`IC.i_phy_addr[31:2], 2'b00};
					beat <= '0;
					seen <= '0;
					pending <= 1'b1;
				end
			end
		end
	end
	`undef IC

endmodule
