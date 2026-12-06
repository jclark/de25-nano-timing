# Timestamper (src/ts.sv): the counter clock (its own 400 MHz PLL) and the system
# clock are unrelated. Every crossing is a synchroniser (*_m1) or a value held stable by the
# handshake before the other side reads it (ts_f, now_f). Cut them by register name, as for the
# HDMI block. The inputs (header pins, and the MAC's PPS output) are asynchronous: their first
# registers are the four-phase samplers (ts_capv), the start of each channel's synchroniser.
# The samplers' hops into the counter clock's domain (sampler clocks to ts_clk and ts_clk90)
# are between outputs of one PLL and stay timed.
set_false_path -to   [get_registers {*u_ts|en_m1[*]}]
set_false_path -to   [get_registers {*u_ts|ack_m1[*]}]
set_false_path -to   [get_registers {*u_ts|snap_m1}]
set_false_path -to   [get_registers {*u_ts|*u_cap_*|r*}]
set_false_path -to   [get_registers {*u_ts|req_m1[*]}]
set_false_path -to   [get_registers {*u_ts|miss_m1[*]}]
set_false_path -to   [get_registers {*u_ts|snap_ack_m1}]
set_false_path -to   [get_registers {*u_ts|lock_m[0]}]
set_false_path -from [get_registers {*u_ts|ts_f*}]
set_false_path -from [get_registers {*u_ts|now_f[*]}]
# The fake grounds are constant 0: no timing.
set_false_path -to   [get_ports {jp1_gnd[*] jp2_gnd[*]}]
# The soft UARTs' serial lines are asynchronous (115200 baud and the like): no timing.
set_false_path -to   [get_ports {jp1_32_uart1_tx jp2_8_uart2_tx jp2_32_uart3_tx}]
set_false_path -from [get_ports {jp1_34_uart1_rx jp2_10_uart2_rx jp2_34_uart3_rx}]
# The clock controller (src/tsclk.sv) runs on the board's 50 MHz (ts_clk50). The PLLs'
# references reach them through its clock muxes; each PLL's IP traces its reference clock back
# through the mux to one source and puts a 10 MHz clock there, which is enough for the PLL:
# every source is a nominal 10 MHz. The source it picks may be ts_clk50 itself (through the
# divider's registers), so the 50 MHz clock is added beside it, and the two are exclusive:
# tsclk's logic is timed at 50 MHz.
create_clock -add -name ts_clk50 -period 20.000 [get_ports ts_clk50]
set_clock_groups -exclusive -group [get_clocks ts_clk50] \
    -group [get_clocks {*ts_pll|altera_iopll_inst_refclk *ts_mac_pll|altera_iopll_inst_refclk}]
# Its asynchronous inputs: the 10 MHz pins (as data, into the detectors' synchronisers), the
# PLLs' locked signals, and the timestamper's request toggle (ts_sel is held still before it).
set_false_path -to   [get_registers {*u_tsclk|m1[*]}]
set_false_path -to   [get_registers {*u_tsclk|tl[0]}]
set_false_path -to   [get_registers {*u_tsclk|ml[0]}]
set_false_path -to   [get_registers {*u_tsclk|rq[0]}]
set_false_path -from [get_registers {*u_ts|clksel[*]}]
# Into the timestamper's system side: the controller's done toggle and the values set before it,
# and its status (each a synchroniser's first stage).
set_false_path -to   [get_registers {*u_ts|cd_m1}]
set_false_path -to   [get_registers {*u_ts|cur_m1[*]}]
set_false_path -to   [get_registers {*u_ts|fail_m1}]
set_false_path -to   [get_registers {*u_ts|rok_m1[*]}]
set_false_path -to   [get_registers {*u_ts|msrc_m1[*]}]
set_false_path -to   [get_registers {*u_ts|mch_m1[*]}]
# The dividers: written only while their channel is disabled, read by the fast side once it
# is enabled again (two synchroniser stages later at least).
set_false_path -from [get_registers {*u_ts|div_s*}]
