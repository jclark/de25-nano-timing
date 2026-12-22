// Calibration on the system clock. Any writes, lock, reset and clock-switch
// response, including during a burst. cal.sby replaces the synchronised gate
// acknowledgement with an arbitrary bit. No fast clock progress is assumed.
// The properties concern the controller, not the histogram or oscillator.
// Verilator exercises full bursts. Covers here reach the counting window,
// a competing enable, a refused start and aborts by reset and loss of lock.
module cal_fv (
    // Independent of sampler implementation, latency and input spacing.
    input logic cal_in,
    input logic [1:0] tin, hit, falling,
    input logic [63:0] tick [2],
    input logic [1:0] bin [2],
    input logic clk, rst_n, lock, clk_done, wr,
    input logic [7:0] addr,
    input logic [31:0] data,
    input logic [3:0] be
);
    wire cal_run;
    wire [1:0] sample_data;
    ts #(.NCH(2), .FIFO_AW(1), .NREF(1), .NOW_TO(4)) dut (
        .clk_s(clk), .rst_s_n(rst_n), .avs_address(addr), .avs_read(1'b0),
        .avs_write(wr), .avs_writedata(data), .avs_byteenable(be),
        .avs_readdata(), .avs_readdatavalid(), .avs_waitrequest(),
        .clk_f(clk), .cnt_f(), .sample_data, .hit, .falling, .tick, .bin,
        .pll_locked(lock),
        .tin, .cal_in, .cal_run, .cnt_out(), .pout(), .irq(), .clk_sel(), .clk_req(),
        .clk_done(clk_done), .clk_cur(3'd0), .clk_fail(1'b0), .clk_lost(1'b0),
        .ref_ok(7'd0), .ref_valid(1'b0));

    wire [1:0] enabled = dut.en_s | dut.fall_s;
    wire [1:0] mask = dut.cal_mask;
    wire busy = dut.cal_busy;
    wire [16:0] age = dut.u_cal.cal_time;
    wire start = wr && addr[7:2] == 6'h26 && &be[1:0] && data[8];
    wire eligible = rst_n && !busy && start && dut.lock_m[1] && !dut.clk_busy &&
                    |(dut.idle & (2'b01 << data[4:0]));
    logic past = 1'b0;
    always_ff @(posedge clk) begin
        past <= 1'b1;
        No_conflict: assert (!(|(enabled & mask)));
        No_stale_done: assert (!(busy && dut.cal_done));
        Selection: assert (mask == (busy ? (2'b01 << dut.cal_ch) : 2'b00));
        One_channel: assert (!busy || dut.cal_ch < 2);
        Run: assert (cal_run == (busy && age <= dut.u_cal.CAL_RESTORE));
        Switch: assert (dut.cal_mux_s == (cal_run ? mask : 2'b00));
        Inputs: assert (sample_data == ((tin & ~dut.cal_mux_s) | ({2{cal_in}} & dut.cal_mux_s)));
        Gate: assert (dut.u_cal.cal_gate_s == (busy && age > dut.u_cal.CAL_OPEN && age <= dut.u_cal.CAL_CLOSE));
        // With or without acknowledgement, the age cannot wrap or stall.
        Bounded: assert (!busy || age <= dut.u_cal.CAL_FINISH);
        if (past) begin
            if ($past(eligible)) Accept: assert (busy);
            if ($past(busy && age == dut.u_cal.CAL_OPEN && dut.u_cal.cal_ack_s))
                Stale_gate: assert (!busy && !dut.cal_done && !dut.u_cal.cal_gate_s);
            C_retry: cover (busy && $past(eligible && dut.u_cal.cal_ack_s));
            if (busy && !$past(busy)) begin
                Accepted: assert ($past(start && rst_n && dut.lock_m[1] && !dut.clk_busy));
                Idle_input: assert (|($past(dut.idle) & mask));
                Requested: assert (dut.cal_ch == $past(data[4:0]) && age == 0);
            end
            if (busy && $past(busy)) begin
                Same_input: assert (mask == $past(mask));
                Progress: assert (age == $past(age) + 1'b1);
            end
            if (!$past(rst_n)) Reset: assert (!busy && !dut.cal_done);
            if ($past(busy && (!dut.lock_m[1] || dut.clk_busy)))
                Abort: assert (!busy && !dut.cal_done);
            if (dut.cal_done && !$past(dut.cal_done))
                Complete: assert ($past(busy && age == dut.u_cal.CAL_FINISH && !dut.u_cal.cal_ack_s));
            C_counting: cover (dut.u_cal.cal_gate_s && mask == 2 && enabled == 1);
            C_compete: cover (busy && mask == 1 && $past(busy && wr && addr == 8'h3c && be[0] && data[0]));
            C_refuse: cover (!busy && $past(!busy && rst_n && start && data[4:0] == 0 && enabled[0]));
            C_reset: cover (!busy && $past(dut.u_cal.cal_gate_s && !rst_n));
            C_lost: cover (!busy && $past(dut.u_cal.cal_gate_s && rst_n && !dut.lock_m[1]));
        end
    end
endmodule
