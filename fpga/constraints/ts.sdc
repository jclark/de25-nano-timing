# Timestamper (src/ts.sv) and its clock controller (src/tsclk.sv). Three clocks are unrelated:
# the counter clock (400 MHz from the timestamper's PLL), the system clock (100 MHz) and the
# controller's 50 MHz (ts_clk50). Every crossing between them is one of:
# - a synchroniser: its first stage is cut by register name (as for the HDMI block);
# - a value read some clocks after the toggle that announces it: cut toward the other clock
#   only, so that same-clock paths from the same registers (the bus read-back) stay timed;
#   where a value and its toggle may change together, their nets' delays are bounded
#   (set_net_delay) so that they reach their first stages within half a system clock.
# The inputs (header pins, and the MAC's PPS output) are asynchronous: their first registers
# are the four-phase samplers (ts_capv), the start of each channel's synchroniser. The
# samplers' hops into the counter clock's domain (sampler clocks to ts_clk and ts_clk90) are
# between outputs of one PLL and stay timed.
set CNT_CLK [get_clocks {*ts_pll|altera_iopll_inst_outclk0}]
set SYS_CLK [get_clocks {*u_sys_pll|iopll_0_outclk0}]

# Counter clock <-> system clock: synchronisers.
set_false_path -to   [get_registers {*u_ts|en_m1[*]}]
set_false_path -to   [get_registers {*u_ts|ack_m1[*]}]
set_false_path -to   [get_registers {*u_ts|snap_m1}]
set_false_path -to   [get_registers {*u_ts|*u_cap_*|r*}]
set_false_path -to   [get_registers {*u_ts|req_m1[*]}]
set_false_path -to   [get_registers {*u_ts|miss_m1[*]}]
set_false_path -to   [get_registers {*u_ts|snap_ack_m1}]
set_false_path -to   [get_registers {*u_ts|lock_m[0]}]
# Held values: a channel's timestamp and the counter snapshot are taken two system clocks or
# more after the toggle that announces them reaches the system side; a divider is read by the
# counter side once its channel's enable has passed two counter clocks.
set_false_path -from [get_registers {*u_ts|ts_f*}]    -to $SYS_CLK
set_false_path -from [get_registers {*u_ts|now_f[*]}] -to $SYS_CLK
set_false_path -from [get_registers {*u_ts|div_s*}]   -to $CNT_CLK

# The fake grounds are constant 0: no timing.
set_false_path -to   [get_ports {jp1_gnd[*] jp2_gnd[*]}]
# The soft UARTs' serial lines are asynchronous (115200 baud and the like): no timing.
set_false_path -to   [get_ports {jp1_32_uart1_tx jp2_8_uart2_tx jp2_32_uart3_tx}]
set_false_path -from [get_ports {jp1_34_uart1_rx jp2_10_uart2_rx jp2_34_uart3_rx}]

# The controller's clocks. ts_clk50 is the board's 50 MHz. The four 10 MHz pins get clocks of
# their own, so that none is "a clock without a clock" and each is analysed alike, whichever
# one the PLL's IP picks: the IP traces its reference back through tsclk's mux to one source
# and puts a 10 MHz clock there (a pin, or ts_clk50 through the divider's registers), which is
# enough for the PLL: every source is a nominal 10 MHz. Hence -add on every one. (The pins are
# the base's ports; its own PLL for eth0, behind its own mux, has a clock of its own on its
# reference input, which stops these there: the base's ptp_refclk_in.sdc.)
# Clocks on different pins are asynchronous; an IP's clock on the same pin as one of these is
# physically exclusive with it (which pin that is changes from build to build, so it is
# looked up). Nothing is clocked by a 10 MHz pin: the pins reach logic only as data (the
# detectors' synchronisers, the samplers) and the PLLs' references. (So the Design
# Assistant's CDC-50001 and CDC-50012 for the samplers of channels 17-20 are expected: the
# four-phase samplers are those inputs' first synchroniser stage.)
create_clock -add -name ts_clk50 -period 20.000  [get_ports ts_clk50]
create_clock -add -name ts_ref1  -period 100.000 [get_ports jp1_1_10m]
create_clock -add -name ts_ref2  -period 100.000 [get_ports jp1_3_10m]
create_clock -add -name ts_ref3  -period 100.000 [get_ports jp2_1_10m]
create_clock -add -name ts_ref4  -period 100.000 [get_ports jp2_3_10m]
set ts_on_pin [dict create ts_clk50 ts_clk50 jp1_1_10m ts_ref1 jp1_3_10m ts_ref2 \
                   jp2_1_10m ts_ref3 jp2_3_10m ts_ref4]
set ts_groups [dict create ts_clk50 {ts_clk50} ts_ref1 {ts_ref1} ts_ref2 {ts_ref2} \
                   ts_ref3 {ts_ref3} ts_ref4 {ts_ref4}]
foreach ts_ipc {{*ts_pll|altera_iopll_inst_refclk}} {
    set ts_c [get_clocks -nowarn $ts_ipc]
    if {[get_collection_size $ts_c] == 0} { continue }
    set ts_cname [get_clock_info -name $ts_c]
    set ts_mine ""
    foreach_in_collection ts_t [get_clock_info -targets $ts_c] {
        set ts_tname [get_node_info -name $ts_t]
        if {[dict exists $ts_on_pin $ts_tname]} { set ts_mine [dict get $ts_on_pin $ts_tname] }
    }
    if {$ts_mine ne ""} {
        set_clock_groups -physically_exclusive -group [get_clocks $ts_mine] -group $ts_c
        dict lappend ts_groups $ts_mine $ts_cname
    } else {
        dict set ts_groups $ts_cname [list $ts_cname]
    }
}
# (The Design Assistant reports this and the physically exclusive pair above as partly
# overriding each other, TMC-20025: both cut every path between the clocks concerned.)
set ts_args {}
dict for {ts_k ts_v} $ts_groups { lappend ts_args -group [get_clocks $ts_v] }
set_clock_groups -asynchronous {*}$ts_args

# The controller's inputs: the 10 MHz pins (as data, into the detectors' synchronisers), the
# PLL's locked signal, and the timestamper's request toggle with the reference it asks for
# (read two 50 MHz clocks after the toggle arrives).
set_false_path -to   [get_registers {*u_tsclk|m1[*]}]
set_false_path -to   [get_registers {*u_tsclk|tl[0]}]
# (the reset's release, from the system clock's domain, into its synchroniser)
set_false_path -from $SYS_CLK -to [get_registers {*u_tsclk|rs[*]}]
set_false_path -to   [get_registers {*u_tsclk|rq[0]}]
set_false_path -from [get_registers {*u_ts|clksel[*]}] -to [get_clocks ts_clk50]
# Into the timestamper's system side: the controller's done toggle and the values it announces
# (set before it, at the latest with it). Their nets are bounded so that they reach their
# first stages within half a system clock of each other (the toggle has one stage more, so
# a value is always in place when its toggle is seen); its status (synchronisers of
# independent bits, or of values read long after they settle).
set_false_path -to   [get_registers {*u_ts|cd_m1}]
set_false_path -to   [get_registers {*u_ts|cur_m1[*]}]
set_false_path -to   [get_registers {*u_ts|fail_m1}]
set_net_delay -max 5.000 \
    -from [get_registers {*u_tsclk|ts_done *u_tsclk|ts_mux[*] *u_tsclk|ts_fail}] \
    -to   [get_registers {*u_ts|cd_m1 *u_ts|cur_m1[*] *u_ts|fail_m1}]
set_false_path -to   [get_registers {*u_ts|rok_m1[*]}]
set_false_path -to   [get_registers {*u_ts|cst_m1[*]}]
