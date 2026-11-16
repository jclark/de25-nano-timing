# v6 (full design): for each header channel's four samplers, the setup and hold checks of a
# rising edge from its pin, at every corner, into rptw6/. The pin-to-sampler paths are false
# paths in tic.sdc; an input delay on the pins gives them a launch clock and -false_path reports
# them. Run in the design directory: fpga/q quartus_sta -t window6.tcl. Parse with window6.py.
project_open top -revision baseline_a55
create_timing_netlist
read_sdc
set clk [get_clocks {u_baseline_top|tic_pll|altera_iopll_inst_outclk0}]
set ports {jp1_14_ptp_trig jp1_tic[0] jp1_tic[1] jp1_tic[2] jp1_tic[3] jp1_tic[4] jp1_tic[5] jp1_tic[6]
           jp2_tic[0] jp2_tic[1] jp2_tic[2] jp2_tic[3] jp2_tic[4] jp2_tic[5] jp2_tic[6] jp2_tic[7]}
foreach p $ports { set_input_delay -clock $clk 0 [get_ports $p] }
update_timing_netlist
file mkdir rptw6
foreach_in_collection oc [get_available_operating_conditions] {
  set_operating_conditions $oc
  update_timing_netlist
  set name [string map {" " _} [get_operating_conditions_info $oc -display_name]]
  for {set ch 0} {$ch < 16} {incr ch} {
    set p [lindex $ports $ch]
    if {$ch < 8} { set reg "u_tic|u_cap_a|r%d\[$ch\]" } else { set reg "u_tic|g_b.u_cap_b|r%d\[[expr {$ch - 8}]\]" }
    foreach k {0 1 2 3} {
      foreach t {setup hold} {
        report_timing -rise_from [get_ports $p] -to [get_registers [format $reg $k]] -$t -false_path \
          -npaths 1 -detail full_path -file "rptw6/${name}__${ch}_${k}_$t.rpt"
      }
    }
  }
}
project_close
