// Random edges on several channels: every one is reported once, in order, with the tick, bin and
// direction that its time gives.
`timescale 1ps/1ps
module tb_multiphase;
    parameter int PHASES = 12;
    localparam int NCH = 5, T = 2400, H = PHASES/2, STEP = T/PHASES;
    logic clk_f = 0, clk_f90 = 0; logic [H-1:0] clk_s = '0; logic [63:0] cnt_f = 64'hffff_ffff_ffff_ff00;
    logic [NCH-1:0] in = '0, hit, falling; logic [63:0] tick [NCH]; logic [$clog2(PHASES)-1:0] bin [NCH];
    longint t0 = 10*T;                       // time of the edge that loads the first count
    initial begin #(t0); forever begin clk_f = 1; #(T/2); clk_f = 0; #(T/2); end end
    initial begin #(t0 + T/4); forever begin clk_f90 = 1; #(T/2); clk_f90 = 0; #(T/2); end end
    for (genvar k = 0; k < H; k++) initial begin #(t0 + k*STEP); forever begin clk_s[k] = 1; #(T/2); clk_s[k] = 0; #(T/2); end end
    always_ff @(posedge clk_f) cnt_f <= cnt_f + 1;
    ts_multiphase #(.NCH(NCH), .PHASES(PHASES), .CAP_B(5'b01010), .CAP_C(5'b10000)) dut (.sample_in(in), .*);
    typedef struct {logic [63:0] tick; int bin; bit fall;} ev_t;
    ev_t q [NCH][$]; int seen = 0, bad = 0, histo [PHASES];
    for (genvar i = 0; i < NCH; i++) begin : g
        initial begin
            #(t0 + 20*T + 7*i);
            for (int n = 0; n < 20000; n++) begin
                longint u, r; ev_t e;
                #(T + 60 + $urandom_range(0, 3*T));
                r = ($time - t0) % STEP;                    // keep clear of the sampling instants
                if (r < 10) #(10 - r); else if (r > STEP - 10) #(STEP + 10 - r);
                u = $time - t0;
                e.tick = 64'hffff_ffff_ffff_ff00 + 64'(u / T) + 1; e.bin = int'((u % T) / STEP); e.fall = in[i];
                in[i] = ~in[i]; q[i].push_back(e);
            end
        end
        always @(negedge clk_f) if (hit[i] && $time > t0 + 10*T) begin
            if (q[i].size() == 0) begin bad++; $display("ch%0d unexpected hit", i); end
            else begin
                automatic ev_t e = q[i].pop_front(); seen++; histo[e.bin]++;
                if (tick[i] != e.tick || int'(bin[i]) != e.bin || falling[i] != e.fall) begin
                    bad++; if (bad < 10) $display("ch%0d got %h.%0d %b want %h.%0d %b", i, tick[i], bin[i], falling[i], e.tick, e.bin, e.fall);
                end
            end
        end
    end
    initial begin
        #(64'(20000)*5*T);
        for (int i = 0; i < NCH; i++) if (q[i].size() != 0) begin bad++; $display("ch%0d %0d lost", i, q[i].size()); end
        $display("PHASES %0d: %0d edges, %0d errors, bins %p", PHASES, seen, bad, histo);
        if (bad != 0 || seen != NCH*20000) $fatal(1, "FAIL"); $finish;
    end
endmodule
