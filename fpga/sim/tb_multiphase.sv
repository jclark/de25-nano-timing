// Check both polarities against elapsed time, including counter wrap.
// Use a period divisible by all tested phase counts for exact picosecond steps.
`timescale 1ps/1ps
module tb_multiphase #(parameter int PHASES = 12);
    localparam int NCH = 5, EVENTS = 20000, HALF = PHASES/2;
    localparam time T = 2400, STEP = T/time'(PHASES), START = 10*T;
    localparam logic [63:0] ORIGIN = 64'hffff_ffff_ffff_ff00;
    logic [HALF-1:0] clocks = '0;
    logic [63:0] cnt_f = ORIGIN;
    logic [NCH-1:0] pins = '0, hit, falling;
    logic [63:0] tick [NCH];
    logic [$clog2(PHASES)-1:0] bin [NCH];

    for (genvar k = 0; k < HALF; k++) begin : phase
        initial begin
            #(START + k*STEP);
            forever begin
                clocks[k] = ~clocks[k];
                #(T/2);
            end
        end
    end
    always_ff @(posedge clocks[0]) cnt_f <= cnt_f + 1;
    ts_multiphase #(.NCH(NCH), .PHASES(PHASES), .CAP_B(32'hA), .CAP_C(32'h10)) dut (
        .clk_f(clocks[0]), .clk_f90(clocks[PHASES/4]), .clk_s(clocks),
        .cnt_f, .sample_in(pins), .hit, .falling, .tick, .bin);

    // Keep each queue local to its channel. Verilator 5.032 can mix
    // channels when indexing an array of queues.
    int received [NCH], coverage [NCH][PHASES][2];
    for (genvar i = 0; i < NCH; i++) begin : channel
        time pending[$];
        initial begin
            #(START + 20*T + 7*i);
            repeat (EVENTS) begin
                time offset;
                #(T + 60 + 64'($urandom_range(0, 3*int'(T))));
                // Keep transitions at least 10 ps from any sampling edge.
                offset = ($time - START) % STEP;
                if (offset < 10) #(10 - offset);
                else if (offset > STEP - 10) #(STEP + 10 - offset);
                pending.push_back($time - START);
                pins[i] = ~pins[i];
            end
        end
        initial forever begin
            @(negedge clocks[0]);
            if (hit[i] && $time > START + 10*T) begin
                time elapsed, expected;
                int slot;
                if (pending.size() == 0) $fatal(1, "ch%0d unexpected hit", i);
                elapsed = pending.pop_front();
                expected = ORIGIN + elapsed/T + 1;
                slot = int'((elapsed % T) / STEP);
                if (tick[i] != expected || int'(bin[i]) != slot || falling[i] != received[i][0])
                    $fatal(1, "ch%0d got %h.%0d %b want %h.%0d %b",
                           i, tick[i], bin[i], falling[i], expected, slot, received[i][0]);
                coverage[i][slot][falling[i]]++;
                received[i]++;
            end
        end
    end
    initial begin
        if (T % time'(PHASES) != 0) $fatal(1, "inexact sampling step");
        #(EVENTS*5*T);
        for (int i = 0; i < NCH; i++) begin
            if (received[i] != EVENTS) $fatal(1, "ch%0d received %0d", i, received[i]);
            for (int k = 0; k < PHASES; k++)
                if (coverage[i][k][0] == 0 || coverage[i][k][1] == 0)
                    $fatal(1, "ch%0d bin %0d missing polarity", i, k);
        end
        $display("PASS %0d phases, %0d edges", PHASES, NCH*EVENTS);
        $finish;
    end
endmodule
