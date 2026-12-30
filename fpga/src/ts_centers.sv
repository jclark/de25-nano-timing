// System-clock calibration for the ordered-bin sampler. The synchronous
// read port serves either the FIFO head or the selected sysfs value.
module ts_centers #(
    parameter int NCH = 21, BINS = 12, FREQ_HZ = 400_000_000,
    localparam int BW = BINS > 1 ? $clog2(BINS) : 1,
    localparam int CW = NCH > 1 ? $clog2(NCH) : 1
) (
    input logic clk_s, rst_s_n, ready, idle, counting, measured,
    input logic [2:0] command,
    input logic [4:0] requested, chsel, event_ch,
    input logic [18:0] counts [BINS],
    input logic select_ch, wr_lo, wr_hi, pop,
    input logic [31:0] data,
    input logic [15:0] calbin,
    input logic [BW-1:0] event_bin,
    output logic [63:0] value,
    output logic [15:0] fraction,
    output logic busy, done, accept,
    output logic [4:0] channel
);
    initial assert (BINS <= 128 && FREQ_HZ >= 1_000_000 && FREQ_HZ <= 1_000_000_000);
    localparam logic [63:0] PERIOD = ((64'd1000000000 << 32) + 64'(FREQ_HZ)/2) / 64'(FREQ_HZ);
    localparam int W = $clog2(PERIOD);
    logic [NCH-1:0] active, custom;
    logic publish, restore, automatic_mode, dividing;
    logic [3:0] phase;
    logic [BW-1:0] k;
    wire last = k == BW'(BINS-1);

    // Each half must have been supplied since the last CHSEL or command.
    logic [31:0] lo [BINS], hi [BINS];
    logic [BINS-1:0] have_lo, have_hi;
    wire complete = &have_lo && &have_hi && requested == chsel;
    always_ff @(posedge clk_s) begin
        if (!rst_s_n || select_ch || accept) begin
            have_lo <= 0;
            have_hi <= 0;
        end else if (!busy && 32'(calbin) < BINS) begin
            if (wr_lo) begin
                lo[BW'(calbin)] <= data;
                have_lo[BW'(calbin)] <= 1;
            end
            if (wr_hi) begin
                hi[BW'(calbin)] <= data;
                have_hi[BW'(calbin)] <= 1;
            end
        end
    end

    // One rising edge at most per fast clock. Reject totals outside
    // the 19-bit counting budget before forming the 20-bit midpoint.
    logic [25:0] total;
    logic [18:0] cumulative;
    logic [19:0] midpoint;
    logic [63:0] manual, quotient;
    logic [W-1:0] center;
    wire [63:0] position_q32 = quotient >= PERIOD ? PERIOD-1 : quotient;
    wire [63:0] candidate = automatic_mode ? position_q32 : manual;
    wire valid = candidate < PERIOD && (k == 0 || candidate >= 64'(center));
    wire enough = total >= 4096 && total < 524288;
    ts_cal_control control (
        .clk_s, .rst_s_n, .ready, .idle, .command, .requested, .counting, .measured,
        .complete, .enough, .valid, .dividing, .last, .busy, .done, .accept, .publish,
        .restore, .automatic_mode, .channel, .phase);

    always_ff @(posedge clk_s) begin
        if (accept) begin
            total <= 0;
            cumulative <= 0;
            k <= 0;
        end
        if (phase == 2) begin
            total <= total + 26'(counts[k]);
            k <= last ? '0 : k + 1'b1;
        end
        if (phase == 3) begin
            manual <= {hi[k], lo[k]};
            midpoint <= {cumulative,1'b0} + 20'(counts[k]);
            cumulative <= cumulative + counts[k];
        end
        if (phase == 6) center <= W'(candidate);
        if (phase == 9) k <= k + 1'b1;
    end

    // Setup.position, then Timestamp.encode. Both round ties upwards.
    wire [63:0] numerator = phase == 4 ? 64'(midpoint)*PERIOD + 64'(total) :
                                         (64'(center) << 16) + PERIOD/2;
    wire [41:0] denominator = phase == 4 ? 42'(total) << 1 : 42'(PERIOD);
    ts_divide divide (.clk_s, .rst_s_n, .start(phase == 4 || phase == 7),
                      .numerator, .denominator, .bits(quotient), .busy(dividing));

    ts_banks #(.NCH(NCH)) banks (.clk_s, .rst_s_n, .publish, .restore, .channel, .active, .custom);
    wire [CW-1:0] writer = CW'(channel);
    wire [CW-1:0] reader = pop ? CW'(event_ch) : CW'(chsel);
    wire [BW-1:0] index = pop ? event_bin : BW'(calbin);
    logic [W+15:0] ram [1 << (CW+1+BW)];
    logic [W+15:0] stored, nominal;
    logic use_ram, in_range;
    wire [W+15:0] defaults [BINS];
    for (genvar j = 0; j < BINS; j++) begin : g_default
        localparam logic [63:0] POS = ((2*j+1)*PERIOD + 64'(BINS))/(2*64'(BINS));
        localparam logic [63:0] FRAC = ((POS << 16) + PERIOD/2)/PERIOD;
        assign defaults[j] = {W'(POS), 16'(FRAC)};
    end
    always_ff @(posedge clk_s) begin
        if (phase == 9)
            ram[{writer, ~active[writer], k}] <= {center, quotient[16] ? 16'hffff : quotient[15:0]};
        stored <= ram[{reader, active[reader], index}];
        nominal <= defaults[index];
        use_ram <= custom[reader];
        in_range <= 32'(chsel) < NCH && 32'(calbin) < BINS;
    end
    assign value = !in_range ? 0 : 64'(use_ram ? stored[W+15:16] : nominal[W+15:16]);
    assign fraction = use_ram ? stored[15:0] : nominal[15:0];
endmodule
