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
    wire [1:0] mode;
    wire [1:0] sample_data;
    ts #(.HAS_SKEW(1), .NCH(2), .FIFO_AW(1), .NREF(1), .NOW_TO(4)) dut (
        .clk_s(clk), .rst_s_n(rst_n), .avs_address(addr), .avs_read(1'b0),
        .avs_write(wr), .avs_writedata(data), .avs_byteenable(be),
        .avs_readdata(), .avs_readdatavalid(), .avs_waitrequest(),
        .clk_f(clk), .cnt_f(), .sample_data, .hit, .falling, .tick, .bin,
        .pll_locked(lock),
        .tin, .cal_in, .skew_mode(mode), .cal_run, .cnt_out(), .pout(), .irq(), .clk_sel(), .clk_req(),
        .clk_done(clk_done), .clk_cur(3'd0), .clk_fail(1'b0), .clk_lost(1'b0),
        .ref_ok(7'd0), .ref_valid(1'b0));

    wire manual_run;

    wire [1:0] manual_data;
    ts #(.AUTO_CAL(0), .NCH(2), .FIFO_AW(1), .NREF(1), .NOW_TO(4)) manual (
        .clk_s(clk), .rst_s_n(rst_n), .avs_address(addr), .avs_read(1'b0),
        .avs_write(wr), .avs_writedata(data), .avs_byteenable(be),
        .avs_readdata(), .avs_readdatavalid(), .avs_waitrequest(),
        .clk_f(clk), .cnt_f(), .sample_data(manual_data), .hit, .falling, .tick, .bin,
        .pll_locked(lock),
        .tin, .cal_in, .skew_mode(), .cal_run(manual_run), .cnt_out(), .pout(), .irq(), .clk_sel(), .clk_req(),
        .clk_done(clk_done), .clk_cur(3'd0), .clk_fail(1'b0), .clk_lost(1'b0),
        .ref_ok(7'd0), .ref_valid(1'b0));

    wire [1:0] enabled = dut.u_raw.en_s | dut.u_raw.fall_s;
    wire [1:0] mask = dut.u_raw.cal_mask;
    wire busy = dut.u_raw.cal_busy;
    wire [16:0] age = dut.u_raw.u_cal.cal_time;
    wire start = wr && data[12:11] == 0 && addr[7:2] == 6'h26 && &be[1:0] && data[8];
    wire eligible = rst_n && !mode[0] && !dut.busy && !busy && start && dut.u_raw.lock_m[1] && !dut.u_raw.clk_busy &&
                    |(dut.u_raw.idle & (2'b01 << data[4:0]));
    wire healthy = rst_n && dut.ready && !dut.skew_fault;
    wire select_skew = wr && addr[7:2] == 6'h2f && be[0] &&
                       dut.idle[1] && !dut.busy && !busy;
    logic past = 1'b0, initialized = 1'b0;
    always_ff @(posedge clk) begin
        Manual_pins: assert (manual_data == tin);
        Manual_off: assert (!manual_run && !manual.cal_busy && !manual.cal_done);
        Manual_start: assert (manual.command != 1 && !(manual.raw_write && addr[7:2] == 6'h26));
        C_manual_default: cover (manual.accept && manual.command == 2);
        C_manual_replace: cover (manual.accept && manual.command == 4);
        C_manual_ignore: cover (start && manual.ready && !manual.accept);
        past <= 1'b1;
        if (!rst_n) initialized <= 1;
        if (initialized && dut.busy) begin
            Reserved: assert (!(|(enabled & (2'b01 << dut.channel))));
            Exclusive: assert (!dut.done && dut.channel < 2);
        end
        No_conflict: assert (!(|(enabled & mask)));
        No_stale_done: assert (!(busy && dut.u_raw.cal_done));
        Selection: assert (mask == (busy ? (2'b01 << dut.u_raw.cal_ch) : 2'b00));
        One_channel: assert (!busy || dut.u_raw.cal_ch < 2);
        Run: assert (cal_run == (busy && age <= dut.u_raw.u_cal.CAL_RESTORE));
        Switch: assert (dut.u_raw.cal_mux_s == (cal_run ? mask : 2'b00));
        Inputs: assert (sample_data == ((tin & ~dut.u_raw.cal_mux_s) | ({2{cal_in}} & dut.u_raw.cal_mux_s)));
        Gate: assert (dut.u_raw.u_cal.cal_gate_s == (busy && age > dut.u_raw.u_cal.CAL_OPEN && age <= dut.u_raw.u_cal.CAL_CLOSE));
        // With or without acknowledgement, the age cannot wrap or stall.
        Bounded: assert (!busy || age <= dut.u_raw.u_cal.CAL_FINISH);
        if (initialized && mode[0]) begin
            No_burst: assert (!cal_run && !busy && !dut.busy);
            No_command: assert (!dut.accept);
        end
        if (past && initialized) begin
            if (!$past(healthy)) Skew_abort: assert (!mode);
            else if ($past(select_skew))
                Skew_select: assert (mode == ($past(data[0]) ? $past(data[1:0]) : 0));
            else Skew_hold: assert (mode == $past(mode));
            C_skew: cover (mode == 1 && enabled[1]);
            C_fixed: cover (mode == 3);
            C_lost_skew: cover (!mode && $past(mode[0] && !dut.ready));
            C_skew_first: cover (mode[0] && $past(mode[0] && start));
            C_cal_first: cover (cal_run && $past(cal_run && wr && addr == 8'hbc && be[0] && data[0]));
        end
        if (past) begin
            if ($past(eligible)) Accept: assert (busy);
            if ($past(busy && age == dut.u_raw.u_cal.CAL_OPEN && dut.u_raw.u_cal.cal_ack_s))
                Stale_gate: assert (!busy && !dut.u_raw.cal_done && !dut.u_raw.u_cal.cal_gate_s);
            C_retry: cover (busy && $past(eligible && dut.u_raw.u_cal.cal_ack_s));
            if (busy && !$past(busy)) begin
                Accepted: assert ($past(start && rst_n && dut.u_raw.lock_m[1] && !dut.u_raw.clk_busy));
                Idle_input: assert (|($past(dut.u_raw.idle) & mask));
                Requested: assert (dut.u_raw.cal_ch == $past(data[4:0]) && age == 0);
            end
            if (busy && $past(busy)) begin
                Same_input: assert (mask == $past(mask));
                Progress: assert (age == $past(age) + 1'b1);
            end
            if (!$past(rst_n)) Reset: assert (!busy && !dut.u_raw.cal_done);
            if ($past(busy && (!dut.u_raw.lock_m[1] || dut.u_raw.clk_busy)))
                Abort: assert (!busy && !dut.u_raw.cal_done);
            if (dut.u_raw.cal_done && !$past(dut.u_raw.cal_done))
                Complete: assert ($past(busy && age == dut.u_raw.u_cal.CAL_FINISH && !dut.u_raw.u_cal.cal_ack_s));
            C_counting: cover (dut.u_raw.u_cal.cal_gate_s && mask == 2 && enabled == 1);
            C_compete: cover (busy && mask == 1 && $past(busy && wr && addr == 8'h3c && be[0] && data[0]));
            C_refuse: cover (!busy && $past(!busy && rst_n && start && data[4:0] == 0 && enabled[0]));
            C_reset: cover (!busy && $past(dut.u_raw.u_cal.cal_gate_s && !rst_n));
            C_lost: cover (!busy && $past(dut.u_raw.u_cal.cal_gate_s && rst_n && !dut.u_raw.lock_m[1]));
        end
    end
endmodule
