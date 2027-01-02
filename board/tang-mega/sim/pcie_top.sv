// Simulation harness. The digital switch ahead of IDES14 models the
// sampler contract without assuming this route exists on a physical pad.
module pcie_top #(parameter integer N = 17, BINS = 14) (
    input wire clk, rst, clk_f, fast, locked, cal_in,
    input wire [N-1:0] tin,
`ifdef DIRECT
    input wire [$clog2(BINS)-1:0] cal_bin,
`endif
    output wire cal_run,
    output wire [1:0] skew_mode,
    output wire pout,
    input wire [12:0] busdev,
    input wire rx_sop, rx_eop,
    input wire [7:0] rx_valid, rx_err,
    input wire [255:0] rx_data,
    input wire [5:0] bar,
    output wire rx_wait, tx_sop, tx_eop,
    output wire [7:0] tx_valid,
    output wire [255:0] tx_data,
    input wire tx_wait, int_ack,
    output wire int_req, int_status
);
    wire [N-1:0] sample_data, hit, falling;
    wire [63:0] cnt_f, tick [N];
    wire [$clog2(BINS)-1:0] bin [N];
    dock_endpoint #(.IMAGE(128'h12345678_91abcdef_789abcde_00224466),
                    .NCH(N), .BINS(BINS), .PRESCALE(N == 11 ? 32'h300 : 0), .HAS_SKEW(N != 8), .AUTO_CAL(N == 17)) endpoint (.*);
    for (genvar k=0; k<N; k++) begin: ch
`ifdef DIRECT
        // Only the Verilator transport bench uses resolved samples.
        logic prev = 0;
        always @(posedge clk_f) prev <= sample_data[k];
        assign hit[k] = locked && prev != sample_data[k];
        assign falling[k] = prev;
        assign tick[k] = cnt_f;
        assign bin[k] = cal_run && k == 0 ? cal_bin : $clog2(BINS)'(BINS-1);
`else
        ts_ides14 sampler (.fast, .clk_f, .locked, .pin(sample_data[k]), .cnt_f,
            .hit(hit[k]), .falling(falling[k]), .tick(tick[k]), .bin(bin[k]), .ambiguous());
`endif
    end
endmodule
