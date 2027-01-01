# Timestamper (src/ts.sv) and its clock controller (src/tsclk.sv). Unrelated clocks:
# the counter clock (400 MHz from the timestamper's PLL), the system clock (100 MHz) and the
# controller's 50 MHz (ts_clk50). Every crossing between them is one of:
# - a synchroniser: its first stage is cut by register name (as for the HDMI block);
# - a value read some clocks after the toggle that announces it: cut toward the other clock
#   only, so that same-clock paths from the same registers (the bus read-back) stay timed;
#   where a value and its toggle may change together, their nets' delays are bounded
#   (set_net_delay) so that they reach their first stages within half a system clock.
# The inputs (header pins, and the MAC's PPS output) are asynchronous: their first registers
# are the samplers (ts_capn), the start of each channel's synchroniser. The
# samplers' hops into the counter clock's domain (sampler clocks to ts_clk, by way of the 90-degree one) are
# between outputs of one PLL and stay timed.
set CNT_CLK [get_clocks {*ts_pll|altera_iopll_inst_outclk0}]
set SYS_CLK [get_clocks {*u_sys_pll|iopll_0_outclk0}]

# Counter clock <-> system clock: synchronisers.
set_false_path -to   [get_registers {*u_ts|u_raw|u_capture|en_m1[*]}]
set_false_path -to   [get_registers {*u_ts|u_raw|u_capture|fall_m1[*]}]
set_false_path -to   [get_registers {*u_ts|u_raw|u_capture|ack_m1[*]}]
set_false_path -to   [get_registers {*u_ts|u_raw|u_snapshot|snap_m1}]
set_false_path -to   [get_registers {*u_sampler|*u_cap_*|r*}]

# For the fitter only. Each input reaches its samplers alike: the bins are as even as these
# routes, and the router works to this bound although the paths are false ones. The timing
# analyser's figure for it has some 2 ns of allowances in it whatever the routes, so it is not a
# pass or fail there: test-fourphase/window6.sh measures the sampling instants and check.py checks
# them. (Channel 20 is internal and left out.) All setup paths at 400 MHz get
# 100 ps more margin, so that a change elsewhere in the design does not break them.
if {$::quartus(nameofexecutable) eq "quartus_fit"} {
foreach {ts_pin ts_sampler} {
    jp1_14_ptp_trig  g_a.u_cap_a|r[*][0]
    jp1_ts[0]        g_a.u_cap_a|r[*][1]
    jp1_ts[1]        g_a.u_cap_a|r[*][2]
    jp1_ts[2]        g_a.u_cap_a|r[*][3]
    jp1_ts[3]        g_a.u_cap_a|r[*][4]
    jp1_ts[4]        g_a.u_cap_a|r[*][5]
    jp1_ts[5]        g_a.u_cap_a|r[*][6]
    jp1_ts[6]        g_a.u_cap_a|r[*][7]
    jp1_1_10m        g_a.u_cap_a|r[*][8]
    jp1_3_10m        g_a.u_cap_a|r[*][9]
    jp2_ts[0]        g_b.u_cap_b|r[*][0]
    jp2_ts[1]        g_b.u_cap_b|r[*][1]
    jp2_ts[2]        g_b.u_cap_b|r[*][2]
    jp2_ts[3]        g_b.u_cap_b|r[*][3]
    jp2_ts[4]        g_b.u_cap_b|r[*][4]
    jp2_ts[5]        g_b.u_cap_b|r[*][5]
    jp2_ts[6]        g_b.u_cap_b|r[*][6]
    jp2_ts[7]        g_b.u_cap_b|r[*][7]
    jp2_1_10m        g_b.u_cap_b|r[*][8]
    jp2_3_10m        g_b.u_cap_b|r[*][9]
} {
    set_max_skew -from [get_ports $ts_pin] -to [get_registers "*u_sampler|$ts_sampler"] 0.100
}
set_clock_uncertainty -add -setup -from [get_clocks {*ts_pll|altera_iopll_inst_outclk[0-6]}] \
    -to [get_clocks {*ts_pll|altera_iopll_inst_outclk0 *ts_pll|altera_iopll_inst_outclk4}] 0.100
# The enables' two-stage synchronisers: time for the first stage to settle (check.py, MTBF).
set_max_delay -from [get_registers {*u_ts|u_raw|u_capture|en_m1[*] *u_ts|u_raw|u_capture|fall_m1[*]}] 1.200
set_max_delay -from [get_registers {*u_ts|u_raw|u_capture|en_f[*] *u_ts|u_raw|u_capture|fall_f[*]}] -to $CNT_CLK 2.200
}
set_false_path -to   [get_registers {*u_ts|u_raw|u_capture|req_m1[*]}]
set_false_path -to   [get_registers {*u_ts|u_raw|u_capture|miss_m1*}]
# One Gray bit can change per fast edge. Keep all bit delays within
# one fast period, including across the two groups of channels.
set_net_delay -max 2.400 -from [get_registers {*u_ts|u_raw|u_capture|gray_f*}] \
    -to [get_registers {*u_ts|u_raw|u_capture|miss_m1*}]
set_false_path -to [get_registers {*u_ts|u_raw|u_capture|ping_m1 *u_ts|u_raw|u_capture|pong_m1}]
set_false_path -from [get_registers {*u_ts|u_raw|u_capture|disabled_f[*]}] -to $SYS_CLK
set_false_path -to   [get_registers {*u_ts|u_raw|u_snapshot|snap_ack_m1}]
set_false_path -to   [get_registers {*u_ts|u_raw|lock_m[0]}]
# Break only the oscillator loop for timing analysis. The last delay cell
# drives the asynchronous sampler inputs and the skew divider.
set_disable_timing [get_cells {u_ts_ring|ring_gate}]
# Budget 200 MHz for the ring (nominal period about 20 ns). Only the
# reset synchronizer and the first fixed-mode stage accept async inputs.
# Time the release of level's clear, and the full divider, on this clock.
create_clock -name ts_ring -period 5.000 [get_pins -compatibility_mode {*u_ts_ring|g_delay*62*.delay_cell|combout}]
set_false_path -from $SYS_CLK -to [get_registers {*u_ts_skew_div|release_n[*] *u_ts_skew_div|fixed_sync[0]}]
set_false_path -to [get_ports {jp2_40_skew}]
# Calibration: one-hot selection settles 16 system clocks before the gate.
# Counts are held when the gate closes, 16 system clocks before readout.
set_false_path -to [get_registers {*u_ts|u_raw|u_cal|cal_sel_m1[*]}]
set_false_path -to [get_registers {*u_ts|u_raw|u_cal|cal_gate_m1}]
set_false_path -to [get_registers {*u_ts|u_raw|u_cal|cal_ack_m1}]
set_false_path -from [get_registers {*u_ts|u_raw|u_cal|cal_count_f*}] -to $SYS_CLK
# (the periodic output's: armed and enable to the counter side; armed, the pulse toggle and
# the output's level back)
set_false_path -to   [get_registers {*u_ts|u_raw|u_perout|parm_m1}]
set_false_path -to   [get_registers {*u_ts|u_raw|u_perout|pen_m1}]
set_false_path -to   [get_registers {*u_ts|u_raw|u_perout|pack_m1}]
set_false_path -to   [get_registers {*u_ts|u_raw|u_perout|pfr_m1}]
set_false_path -to   [get_registers {*u_ts|u_raw|u_perout|plv_m1}]
# The counter PLL's locked signal clears the periodic output's registers and the enable's
# synchroniser asynchronously: it falls and rises with no relation to the counter clock (which
# may not be running at all), and the output is not in use when it rises.
set_false_path -from [get_keepers {*ts_pll|altera_iopll_inst|tennm_ph2_iopll~pll_ctrl_reg}] \
    -to [get_registers {*u_ts|u_raw|u_perout|pout_r *u_ts|u_raw|u_perout|plv_f *u_ts|u_raw|u_perout|pen_m1 *u_ts|u_raw|u_perout|pen_f}]
# Held values: a channel's timestamp (with its edge) and the counter snapshot are taken two system clocks or
# more after the toggle that announces them reaches the system side; a divider is read by the
# counter side once its channel's enable has passed two counter clocks.
set_false_path -from [get_registers {*u_ts|u_raw|u_capture|ts_f*}]    -to $SYS_CLK
set_false_path -from [get_registers {*u_ts|u_raw|u_capture|edg_f[*]}] -to $SYS_CLK
set_false_path -from [get_registers {*u_ts|u_raw|u_snapshot|now_f[*]}] -to $SYS_CLK
set_false_path -from [get_registers {*u_ts|u_raw|div_s*}]   -to $CNT_CLK
# The periodic output's target and target + width are read by the counter side only while the
# output is armed, and are written only while it is not; armed reaches the counter side's
# first stage a system clock or more after the last write.
set_false_path -from [get_registers {*u_ts|u_raw|u_perout|pt_s[*]}]  -to $CNT_CLK
set_false_path -from [get_registers {*u_ts|u_raw|u_perout|pf_s[*]}]  -to $CNT_CLK

# The fake grounds are constant 0: no timing.
set_false_path -to   [get_ports {jp1_gnd[*] jp2_gnd[*]}]
# The periodic output leaves from a register of its own on the counter clock; nothing outside
# is timed against that clock.
set_false_path -to   [get_ports {jp2_6_pps}]
# The soft UARTs' serial lines are asynchronous (115200 baud and the like): no timing.
set_false_path -to   [get_ports {jp1_32_uart1_tx jp2_8_uart2_tx jp2_32_uart3_tx}]
set_false_path -from [get_ports {jp1_34_uart1_rx jp2_10_uart2_rx jp2_34_uart3_rx}]

# The controller's clocks. ts_clk50 is the board's 50 MHz. The four 10 MHz pins get clocks of
# their own, so that none is "a clock without a clock". The PLL's reference has its own clock,
# ts_ref_in, on the PLL's input (ts_pll_in.sdc), which stops these there. All are asynchronous
# to each other. Nothing is clocked by a 10 MHz pin: the pins reach logic only as data (the
# detectors' synchronisers, the samplers) and the PLL's reference. (So the Design Assistant's
# CDC-50001 and CDC-50012 for the samplers of channels 16-19 are expected: the
# samplers are those inputs' first synchroniser stage.)
create_clock -add -name ts_clk50 -period 20.000  [get_ports ts_clk50]
create_clock -add -name ts_ref1  -period 100.000 [get_ports jp1_1_10m]
create_clock -add -name ts_ref2  -period 100.000 [get_ports jp1_3_10m]
create_clock -add -name ts_ref3  -period 100.000 [get_ports jp2_1_10m]
create_clock -add -name ts_ref4  -period 100.000 [get_ports jp2_3_10m]
set_clock_groups -asynchronous -group [get_clocks ts_clk50] -group [get_clocks ts_ref1] \
    -group [get_clocks ts_ref2] -group [get_clocks ts_ref3] -group [get_clocks ts_ref4] \
    -group [get_clocks ts_ref_in]

# The controller's inputs: the 10 MHz pins (as data, into the detectors' synchronisers), the
# PLL's locked signal, and the timestamper's request toggle with the reference it asks for
# (read two 50 MHz clocks after the toggle arrives).
set_false_path -to   [get_registers {*u_tsclk|m1[*]}]
set_false_path -to   [get_registers {*u_tsclk|tl[0]}]
# (the reset's release, from the system clock's domain, into its synchroniser)
set_false_path -from $SYS_CLK -to [get_registers {*u_tsclk|rs[*]}]
set_false_path -to   [get_registers {*u_tsclk|rq[0]}]
set_false_path -from [get_registers {*u_ts|u_raw|clksel[*]}] -to [get_clocks ts_clk50]
# Into the timestamper's system side: the controller's done toggle and the values it announces
# (set before it, at the latest with it). Their nets are bounded so that they reach their
# first stages within half a system clock of each other (the toggle has one stage more, so
# a value is always in place when its toggle is seen); its status (synchronisers of
# independent bits, or of values read long after they settle).
set_false_path -to   [get_registers {*u_ts|u_raw|cd_m1}]
set_false_path -to   [get_registers {*u_ts|u_raw|cur_m1[*]}]
set_false_path -to   [get_registers {*u_ts|u_raw|fail_m1}]
set_net_delay -max 5.000 \
    -from [get_registers {*u_tsclk|ts_done *u_tsclk|ts_mux[*] *u_tsclk|ts_fail}] \
    -to   [get_registers {*u_ts|u_raw|cd_m1 *u_ts|u_raw|cur_m1[*] *u_ts|u_raw|fail_m1}]
set_false_path -to   [get_registers {*u_ts|u_raw|rok_m1[*]}]
set_false_path -to   [get_registers {*u_ts|u_raw|cst_m1[*]}]
