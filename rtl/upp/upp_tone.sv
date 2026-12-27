// SPDX-License-Identifier: GPL-2.0-or-later
// DSP F3/29 tone pair. The two oscillators advance at the audio output
// rate, independently of the E8 sample clock and SDRAM reads.
module upp_tone #(
    parameter integer OUT_HZ = 48_000
) (
    input  logic               clk,
    input  logic               reset,
    input  logic               tick,
    input  logic               set_gain,
    input  logic               set_pair,
    input  logic               set_level,
    input  logic [31:0]        data,
    output logic signed [15:0] sample
);
    // Quarter-Hz to turns per sample. Keep eight extra fractional bits
    // in the coefficient before rounding to a 24-bit phase increment.
    localparam integer SCALE = ((1 << 30) + OUT_HZ / 2) / OUT_HZ;
    function automatic logic [23:0] pitch(input logic [15:0] freq);
        pitch = 24'((freq * SCALE + 128) >> 8);
    endfunction

    // First quadrant, round(32767 * sin(i * pi / 256)), excluding the peak.
    localparam logic [14:0] SINE [0:127] = '{
            15'd0,   15'd402,   15'd804,  15'd1206,  15'd1608,  15'd2009,  15'd2410,  15'd2811,
         15'd3212,  15'd3612,  15'd4011,  15'd4410,  15'd4808,  15'd5205,  15'd5602,  15'd5998,
         15'd6393,  15'd6786,  15'd7179,  15'd7571,  15'd7962,  15'd8351,  15'd8739,  15'd9126,
         15'd9512,  15'd9896, 15'd10278, 15'd10659, 15'd11039, 15'd11417, 15'd11793, 15'd12167,
        15'd12539, 15'd12910, 15'd13279, 15'd13645, 15'd14010, 15'd14372, 15'd14732, 15'd15090,
        15'd15446, 15'd15800, 15'd16151, 15'd16499, 15'd16846, 15'd17189, 15'd17530, 15'd17869,
        15'd18204, 15'd18537, 15'd18868, 15'd19195, 15'd19519, 15'd19841, 15'd20159, 15'd20475,
        15'd20787, 15'd21096, 15'd21403, 15'd21705, 15'd22005, 15'd22301, 15'd22594, 15'd22884,
        15'd23170, 15'd23452, 15'd23731, 15'd24007, 15'd24279, 15'd24547, 15'd24811, 15'd25072,
        15'd25329, 15'd25582, 15'd25832, 15'd26077, 15'd26319, 15'd26556, 15'd26790, 15'd27019,
        15'd27245, 15'd27466, 15'd27683, 15'd27896, 15'd28105, 15'd28310, 15'd28510, 15'd28706,
        15'd28898, 15'd29085, 15'd29268, 15'd29447, 15'd29621, 15'd29791, 15'd29956, 15'd30117,
        15'd30273, 15'd30424, 15'd30571, 15'd30714, 15'd30852, 15'd30985, 15'd31113, 15'd31237,
        15'd31356, 15'd31470, 15'd31580, 15'd31685, 15'd31785, 15'd31880, 15'd31971, 15'd32057,
        15'd32137, 15'd32213, 15'd32285, 15'd32351, 15'd32412, 15'd32469, 15'd32521, 15'd32567,
        15'd32609, 15'd32646, 15'd32678, 15'd32705, 15'd32728, 15'd32745, 15'd32757, 15'd32765
    };
    // {half, peak, index} of an angle: the table's index runs back down in the
    // second quadrant, and the peak itself is not in the table.
    function automatic logic [8:0] fold(input logic [8:0] angle);
        fold = {angle[8], angle[7:0] == 8'h80, angle[7] ? -angle[6:0] : angle[6:0]};
    endfunction

    // A command acts a clock after its write. The strobes come late, from the
    // decoder's checks of a PCM buffer, and the pitches sit in the multipliers.
    logic gain_we, pair_we, level_we;
    logic [31:0] cmd;
    always_ff @(posedge clk) begin
        gain_we  <= set_gain && !reset;
        pair_we  <= set_pair && !reset;
        level_we <= set_level && !reset;
        cmd      <= data;
    end

    logic [14:0] pending_gain, gain;
    logic [15:0] freq_a, freq_b;
    logic [23:0] phase_a, phase_b;

    // The pitch product and the sine lookup take clocks of their own. Phases
    // change only at a tick and ticks are some 2,000 clocks apart, so both
    // have settled long before the next one uses them.
    logic [23:0] step_a, step_b;
    logic [8:0]  fold_a, fold_b;
    logic        half_a, half_b;
    logic [14:0] size_a, size_b;
    always_ff @(posedge clk) begin
        step_a <= pitch(freq_a);
        step_b <= pitch(freq_b);
        fold_a <= fold(phase_a[23:15]);
        fold_b <= fold(phase_b[23:15]);
        half_a <= fold_a[8];
        half_b <= fold_b[8];
        size_a <= fold_a[7] ? 15'h7fff : SINE[fold_a[6:0]];
        size_b <= fold_b[7] ? 15'h7fff : SINE[fold_b[6:0]];
    end

    always_ff @(posedge clk) begin
        if (gain_we) pending_gain <= cmd[15] ? 15'h7fff : cmd[14:0];
        if (pair_we) begin
            gain   <= pending_gain;
            freq_a <= cmd[31:16];
            freq_b <= cmd[15:0];
        end
        // Each level is relative to the original Q15 command, so repeated
        // writes never compound and a new tone starts at its own gain.
        if (level_we) gain <= pending_gain >> cmd[1:0];
        // Start a new press at zero phase. Retuning a running oscillator
        // preserves its phase. An unused oscillator contributes exactly zero.
        if (gain == 0 || freq_a == 0) phase_a <= 0;
        else if (tick) phase_a <= phase_a + step_a;
        if (gain == 0 || freq_b == 0) phase_b <= 0;
        else if (tick) phase_b <= phase_b + step_b;
        if (reset) begin
            pending_gain <= 0;
            gain    <= 0;
            freq_a  <= 0;
            freq_b  <= 0;
            phase_a <= 0;
            phase_b <= 0;
        end
    end

    // Match the three interpolation stages in upp_pcm. Capture command
    // state with the sample so a write cannot change it halfway through.
    logic signed [15:0] a, b, wave;
    logic pair;
    logic signed [15:0] gain1, gain2;
    wire signed [16:0] sum = a + b;
    wire signed [31:0] product = wave * gain2;
    always_ff @(posedge clk) begin
        if (tick) begin
            a     <= freq_a == 0 ? 16'sd0 : half_a ? -$signed({1'b0, size_a}) : $signed({1'b0, size_a});
            b     <= freq_b == 0 ? 16'sd0 : half_b ? -$signed({1'b0, size_b}) : $signed({1'b0, size_b});
            pair  <= freq_a != 0 && freq_b != 0;
            gain1 <= $signed({1'b0, gain});
        end
        wave   <= pair ? sum[16:1] : sum[15:0];
        gain2  <= gain1;
        sample <= 16'(product >>> 15);
    end
endmodule
