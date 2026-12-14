// SPDX-License-Identifier: GPL-3.0-or-later
// Fetch-cycle branch predictor. Independently implemented for this project.
// The synchronous entry read and source PC are captured on the SAME edge;
// the resulting decision chooses the following fetch without another stage.
// Register each candidate for the next return separately. The late
// fetch decision sets only the push/pop flags and small counters.
// A folded PC selects one entry per fetch. The stored tag covers
// the full PC above the index, and a generation invalidates the bank.
// STACK_STAGED: a write of the return stack is decided late in its clock (a
// repair's action, or the fetch accepted and predicted taken), and the
// stack's 256 flip-flops sat behind that decision. Both possible writes are
// registered whole in every clock, the decision leaves a flag for each, and
// the stack takes the write a clock later. Repair reads include the new entry
// even on the edge when the write reaches the stack.
module arm925t_predict #(
    parameter integer ENTRIES = 4096,
    localparam integer INDEX_W = $clog2(ENTRIES),
    localparam integer TAG_W = 31 - INDEX_W
) (
    input logic i_clk, i_reset, i_clear,
    input logic i_lookup,
    input logic [31:0] i_pc,
    // The fetch stage supplies the selected PC and its candidates.
    input logic [31:0] i_pc_redirect, i_pc_sequential,
    input logic i_sel_redirect, i_sel_predicted,
    input logic i_thumb,
    input logic i_accept,
    input logic i_update,
    input logic [31:0] i_update_pc, i_update_target,
    input logic i_update_thumb, i_update_taken, i_update_hit,
    input logic [1:0] i_update_state, i_update_kind,
    input logic i_repair,
    input logic [2:0] i_repair_pointer,
    input logic [3:0] i_repair_count,
    input logic [1:0] i_repair_action, // 0 restore, 1 call, 2 return, 3 clear
    input logic [31:0] i_repair_link,
    output logic o_hit, o_taken, o_probe_taken,
    output logic [31:0] o_target,
    output logic [1:0] o_state, o_kind,
    output logic [2:0] o_pointer,
    output logic [3:0] o_count
);
    localparam logic [1:0] CALL = 1, RETURN = 2;
    typedef struct packed {
        logic [7:0] stamp;
        logic [TAG_W-1:0] tag;
        logic thumb;
        logic [31:0] target; // bit 0 is target instruction state
        logic [1:0] state, kind;
    } entry_t;
    entry_t write_entry, read_entry;
    // The table starts with stamp zero everywhere. Advance once per
    // reset or clear. Before reusing a stamp, clear one entry per clock.
    // During that sweep fetch can still run, with every lookup a miss.
    logic [7:0] stamp;
    logic resetting;
    logic [INDEX_W-1:0] cursor;
    initial begin
        stamp = 1;
        resetting = 0;
        cursor = 0;
    end
    wire sweeping = stamp == 0;
    always @(posedge i_clk) begin
        resetting <= i_reset;
        if (sweeping) begin
            cursor <= cursor + 1'b1;
            if (&cursor) stamp <= 1;
        end else if (i_reset ? !resetting : i_clear) stamp <= stamp + 1'b1;
    end
    (* dont_retime *) logic read_thumb;
    (* dont_retime *) logic [31:0] read_pc;
    (* dont_retime *) logic [2:0] pointer;
    (* dont_retime *) logic [3:0] count;
    logic [31:0] stack [0:7];
    (* dont_retime *) logic [31:0] held_top, popped_top;
    (* dont_retime *) logic popped;
    logic [31:0] ras_top;
    // Read both possible repair slots. The redirect can choose a
    // return late without driving either stack read. A pending
    // push to the selected slot still supplies the newest link.
    (* dont_retime *) logic holding, restoring, returning, bypassing;
    (* dont_retime *) logic [31:0] restored_top, returned_top, pending_top;
    // STACK_STAGED: the write decided in the clock before, a repair's or an accepted call's.
    (* dont_retime *) logic push_r_v, push_a_v;
    (* dont_retime *) logic [2:0] push_ptr_r, push_ptr_a;
    (* dont_retime *) logic [31:0] push_link_r, push_link_a;
    wire [31:0] call_link = (read_pc + (read_thumb ? 32'd2 : 32'd4)) | {31'd0,read_thumb};
    logic [1:0] update_state;
    // Fold the next address bits into the index to separate branches
    // spaced by powers of two. The tag still covers every folded bit.
    // A miss already predicts fallthrough. Train that case only after
    // the branch takes, preserving other targets in the same slot.
    wire write_enable = i_update && !i_reset && !i_clear && (i_update_hit || i_update_taken);
    // Stagger adjacent regions. A plain XOR makes branches 64 KiB
    // minus one 16-byte line apart contend for the same slot. Rotate
    // and offset region pairs before folding them into the PC.
    // The low PC is still recoverable from the slot and full tag.
    function automatic logic [INDEX_W-1:0] index_of (
        input logic [INDEX_W-1:0] lo, hi
    );
        logic [INDEX_W-1:0] fold;
        fold = hi;
        fold[3:0] = {hi[1], hi[3:2] - {1'b0, hi[1]}, hi[0]};
        index_of = lo ^ fold;
    endfunction
    wire [INDEX_W-1:0] rd_index = index_of(i_pc[INDEX_W:1], i_pc[2*INDEX_W:INDEX_W+1]);
    wire [INDEX_W-1:0] wr_index = index_of(i_update_pc[INDEX_W:1], i_update_pc[2*INDEX_W:INDEX_W+1]);
    wire unused = &{1'b0,read_entry.stamp,read_entry.tag,read_entry.thumb,
                    i_pc[0],i_update_pc[0],i_pc_redirect,i_pc_sequential,i_sel_redirect,i_sel_predicted};

    always_comb begin
        update_state = i_update_hit ? i_update_state : 2'b01;
        if (i_update_taken) begin
            if (update_state != 2'b11) update_state = update_state + 1'b1;
        end else if (update_state != 2'b00) update_state = update_state - 1'b1;
        write_entry = {stamp, i_update_pc[31:INDEX_W+1], i_update_thumb,
                       i_update_target, update_state, i_update_kind};
    end
    arm925t_ram_nopipe #(.WIDTH($bits(entry_t)), .DEPTH(ENTRIES)) u_entries (
        .i_clk(i_clk), .i_wr_en(sweeping || write_enable), .i_rd_en(i_lookup),
        .i_wr_data(sweeping ? {$bits(entry_t){1'b0}} : write_entry), .i_wr_addr(sweeping ? cursor : wr_index), .i_rd_addr(rd_index),
        .o_rd_data(read_entry)
    );
    logic read_valid;
    always_ff @(posedge i_clk) begin
        if (i_lookup) begin
            read_pc <= i_pc;
            read_thumb <= i_thumb;
        end
        if (i_reset || i_clear) read_valid <= 0;
        else if (i_lookup) read_valid <= !sweeping;
    end
    // Read before training. A collision may cost a prediction but
    // the tag, direction, kind and target always come from one entry.
    assign o_hit = read_valid && read_entry.stamp == stamp &&
        read_entry.tag == read_pc[31:INDEX_W+1] && read_entry.thumb == read_thumb;
    assign o_taken = o_hit && read_entry.state[1];
    // A short tag can steer a RAM read. Only the complete tag
    // above can publish a prediction or change the return stack.
    assign o_probe_taken = read_valid && read_entry.state[1] &&
        read_entry.stamp[1:0] == stamp[1:0] &&
        read_entry.tag[3:0] == read_pc[INDEX_W+1 +: 4];
    // synthesis translate_off
    always @(posedge i_clk) if (!i_reset)
        assert (!o_taken || o_probe_taken) else $fatal(1,"Missing branch RAM probe");
    // synthesis translate_on
    assign o_target = read_entry.kind == RETURN && count != 0 ?
                      ras_top : read_entry.target;

    // Keep stack reads out of the following PC selection.
    wire push_call = !i_reset && !i_repair && !i_clear && i_accept &&
                     o_taken && read_entry.kind == CALL;
    wire pop_return = !i_reset && !i_repair && !i_clear && i_accept &&
                      o_taken && read_entry.kind == RETURN && count != 0;
    // Compute the speculative pop independently of a repair. In the
    // speculative case a pending push wrote pointer - 1, so it cannot
    // affect the word two entries down. A repair can name any slot.
    wire [7:0] at_repair = 8'b1 << i_repair_pointer;
    wire [7:0] at_current = 8'b1 << pointer;
    wire repair_pop = i_repair_action == RETURN && i_repair_count != 0;
    wire [7:0] pop_slot = {at_current[1:0], at_current[7:2]};
    wire [7:0] restore_slot = {at_repair[0], at_repair[7:1]};
    wire [7:0] return_slot = {at_repair[1:0], at_repair[7:2]};
    wire [7:0] written = push_r_v ? 8'b1 << push_ptr_r :
                         push_a_v ? 8'b1 << push_ptr_a : 8'b0;
    wire [31:0] new_link = push_r_v ? push_link_r : push_link_a;
    wire restore = !i_reset && i_repair && i_repair_action != CALL;
    wire restore_hit = |(restore_slot & written);
    wire return_hit = |(return_slot & written);
    logic [31:0] pop_top, repair_top, return_top;
    always_comb begin
        pop_top = 0;
        repair_top = 0;
        return_top = 0;
        ras_top = (held_top & {32{holding}}) |
                  (popped_top & {32{popped}}) |
                  (restored_top & {32{restoring}}) |
                  (returned_top & {32{returning}}) |
                  (pending_top & {32{bypassing}}) |
                  (push_link_r & {32{push_r_v}}) |
                  (push_link_a & {32{push_a_v}});
        for (int k = 0; k < 8; k++) begin
            pop_top |= stack[k] & {32{pop_slot[k]}};
            repair_top |= stack[k] & {32{restore_slot[k]}};
            return_top |= stack[k] & {32{return_slot[k]}};
        end
    end
    // synthesis translate_off
    always @(posedge i_clk) if (!i_reset)
        assert (!(|(pop_slot & written)))
            else $fatal(1, "Pending return-stack write at the pop target");
    always @(posedge i_clk) if (!i_reset)
        assert ($onehot({restoring, returning, bypassing, holding, popped, push_r_v, push_a_v}))
            else $fatal(1, "Invalid return-stack source");
    // synthesis translate_on
    always_ff @(posedge i_clk) begin
        for (int k = 0; k < 8; k++)
            if (written[k]) stack[k] <= new_link;
        push_ptr_r  <= i_repair_pointer;
        push_link_r <= i_repair_link;
        push_ptr_a  <= pointer;
        push_link_a <= call_link;
        push_r_v <= !i_reset && i_repair && i_repair_action == CALL;
        push_a_v <= push_call;
    end
    assign o_state = o_hit ? read_entry.state : 2'b01;
    assign o_kind = read_entry.kind;
    assign o_pointer = pointer;
    assign o_count = count;

    // Repair has priority over speculative prediction. Depth/pointer are
    // restored, not contents: corruption of speculative history can only
    // cause another checked prediction miss, never an architectural write.
    always_ff @(posedge i_clk) begin
        restoring <= restore && !repair_pop && !restore_hit;
        returning <= restore && repair_pop && !return_hit;
        bypassing <= restore && (repair_pop ? return_hit : restore_hit);
        restored_top <= repair_top;
        returned_top <= return_top;
        pending_top <= new_link;
        holding <= i_reset || (!i_repair && !push_call && !pop_return);
        held_top <= ras_top;
        popped_top <= pop_top;
        popped <= pop_return;
        if (i_reset) begin
            pointer <= 0;
            count <= 0;
        end else if (i_repair) begin
            pointer <= i_repair_pointer;
            count <= i_repair_count;
            case (i_repair_action)
                CALL: begin
                    pointer <= i_repair_pointer + 1'b1;
                    count <= i_repair_count == 8 ? 4'd8 : i_repair_count + 1'b1;
                end
                RETURN: if (i_repair_count != 0) begin
                    pointer <= i_repair_pointer - 1'b1;
                    count <= i_repair_count - 1'b1;
                end
                2'd3: begin pointer <= 0; count <= 0; end
                default: ;
            endcase
        end else if (i_clear) begin
            pointer <= 0; count <= 0;
        end else if (i_accept && o_taken) begin
            case (read_entry.kind)
                CALL: begin
                    pointer <= pointer + 1'b1;
                    if (count != 8) count <= count + 1'b1;
                end
                RETURN: if (count != 0) begin
                    pointer <= pointer - 1'b1;
                    count <= count - 1'b1;
                end
                default: ;
            endcase
        end
    end
endmodule
