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
