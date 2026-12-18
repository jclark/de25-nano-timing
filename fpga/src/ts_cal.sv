// One system-clock timed burst. Use the same decoded transitions as
// normal capture, before edge selection and division.
module ts_cal #(parameter int NCH = 1, BINS = 4,
                localparam int BIN_W = BINS > 1 ? $clog2(BINS) : 1) (
    input logic clk_s, clk_f, rst_s_n, clk_busy, locked, start,
    input logic [4:0] cal_wch,
    input logic [NCH-1:0] idle, hit, falling,
    input logic [BIN_W-1:0] bin [NCH],
    output logic [NCH-1:0] cal_mux_s, cal_mask,
    output logic cal_run_s, cal_busy, cal_done,
    output logic [4:0] cal_ch,
    output logic [18:0] cal_count [BINS]
);
    initial begin
        cal_mux_s = '0; cal_mask = '0; cal_ch = '0;
        cal_run_s = 0; cal_busy = 0; cal_done = 0;
    end
    // Tap the same samples and edge detector as the timestamp path. Pipeline
    // channel selection and decoding so that neither limits the counter clock.
    // The one-hot selection settles well before the gate opens. The gate's
    // falling edge freezes the counts until the next burst.
    logic [NCH-1:0] cal_sel_m1 = '0, cal_sel_f = '0;
    logic cal_gate_s = 1'b0, cal_gate_m1 = 1'b0, cal_gate_f = 1'b0, cal_ack_f = 1'b0;
    logic [NCH-1:0] cal_hit [BINS];
    logic [BINS-1:0] cal_inc;
    logic [18:0] cal_count_f [BINS];
    always_ff @(posedge clk_f) begin
        cal_sel_m1 <= cal_mux_s;
        cal_sel_f <= cal_sel_m1;
        cal_gate_m1 <= cal_gate_s;
        cal_gate_f <= cal_gate_m1;
        cal_ack_f <= cal_gate_f;
        for (int k = 0; k < BINS; k++) begin
            for (int i = 0; i < NCH; i++)
                cal_hit[k][i] <= cal_sel_f[i] && hit[i] && !falling[i]
                                  && bin[i] == BIN_W'(k);
            cal_inc[k] <= |cal_hit[k];
            if (cal_gate_f && !cal_ack_f)
                cal_count_f[k] <= 19'(cal_inc[k]);
            else if (cal_gate_f && cal_inc[k])
                cal_count_f[k] <= cal_count_f[k] + 1'b1;
        end
    end

    // Burst timing uses the system clock, so even a stopped counter clock
    // cannot leave the ring running. Allow 16 clocks for the mux and sampler
    // pipeline at each end. Check that the gate reached the fast side and
    // came back down before publishing the held counts.
    localparam int CAL_OPEN = 16, CAL_CLOSE = CAL_OPEN + 65536;
    localparam int CAL_RESTORE = CAL_CLOSE + 8, CAL_FINISH = CAL_RESTORE + 16;
    logic cal_ack_m1 = 1'b0, cal_ack_s = 1'b0;
    logic [16:0] cal_time = '0;
    wire [NCH-1:0] cal_wmask = NCH'(1) << cal_wch;
    always_ff @(posedge clk_s) begin
        cal_ack_m1 <= cal_ack_f;
        cal_ack_s <= cal_ack_m1;
        if (cal_busy) begin
            cal_time <= cal_time + 1'b1;
            if (cal_time == 17'(CAL_OPEN)) cal_gate_s <= 1'b1;
            if (cal_time == 17'(CAL_CLOSE)) cal_gate_s <= 1'b0;
            if (cal_time == 17'(CAL_RESTORE)) begin
                cal_run_s <= 1'b0;
                cal_mux_s <= '0;
            end
            if (cal_time == 17'(CAL_FINISH)) begin
                cal_busy <= 1'b0;
                cal_mask <= '0;
                cal_done <= !cal_ack_s;
                for (int k = 0; k < BINS; k++) cal_count[k] <= cal_count_f[k];
            end
            // START is visible immediately, even after an aborted burst.
            // Allow the previous acknowledgement to drain during settling.
            // If it is still high, fail before opening a new counting gate.
            if (clk_busy || !locked || (cal_time == 17'(CAL_OPEN) && cal_ack_s) ||
                (cal_time == 17'(CAL_CLOSE) && !cal_ack_s)) begin
                cal_gate_s <= 1'b0;
                cal_run_s <= 1'b0;
                cal_mux_s <= '0;
                cal_mask <= '0;
                cal_busy <= 1'b0;
                cal_done <= 1'b0;
            end
        end else if (start && !clk_busy && locked &&
                     |(cal_wmask & idle)) begin
            cal_ch <= cal_wch;
            cal_mask <= cal_wmask;
            cal_mux_s <= cal_wmask;
            cal_time <= '0;
            cal_run_s <= 1'b1;
            cal_busy <= 1'b1;
            cal_done <= 1'b0;
        end
        if (!rst_s_n) begin
            cal_ch <= '0;
            cal_mask <= '0;
            cal_mux_s <= '0;
            cal_gate_s <= 1'b0;
            cal_run_s <= 1'b0;
            cal_busy <= 1'b0;
            cal_done <= 1'b0;
            for (int k = 0; k < BINS; k++) cal_count[k] <= '0;
        end
    end
endmodule
