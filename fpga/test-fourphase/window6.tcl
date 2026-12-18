# v6 (full design): for each header channel's four samplers, the setup and hold checks of a
# rising edge from its pin, at every corner, into rptw6/. The pin-to-sampler paths are false
# paths in ts.sdc; an input delay on the pins gives them a launch clock and -false_path reports
# them. Run in the design directory: fpga/q quartus_sta -t window6.tcl. Parse with window6.py.
project_open top -revision baseline_a55
create_timing_netlist
read_sdc
# ts.sdc bounds individual nets during fitting. Check total skew on
# the routed paths too, including clock skew, before packaging.
set src [get_registers {*u_ts|u_capture|gray_f*}]
set dst [get_registers {*u_ts|u_capture|miss_m1*}]
if {[get_collection_size $src] != 84 || [get_collection_size $dst] != 84} {
  error "expected 21 four-bit Gray counters and their synchronisers"
}
set_max_skew -from $src -to $dst 2.400
set clk [get_clocks {u_baseline_top|ts_pll|altera_iopll_inst_outclk0}]
# {channel pin sampler-group position-in-group}: channels 0-15 and the 10 MHz inputs, 16-19
set chans {
  {0 jp1_14_ptp_trig a 0} {1 jp1_ts[0] a 1} {2 jp1_ts[1] a 2} {3 jp1_ts[2] a 3} {4 jp1_ts[3] a 4}
  {5 jp1_ts[4] a 5} {6 jp1_ts[5] a 6} {7 jp1_ts[6] a 7}
  {8 jp2_ts[0] b 0} {9 jp2_ts[1] b 1} {10 jp2_ts[2] b 2} {11 jp2_ts[3] b 3} {12 jp2_ts[4] b 4}
  {13 jp2_ts[5] b 5} {14 jp2_ts[6] b 6} {15 jp2_ts[7] b 7}
  {16 jp1_1_10m a 8} {17 jp1_3_10m a 9} {18 jp2_1_10m b 8} {19 jp2_3_10m b 9}
}
foreach c $chans { set_input_delay -clock $clk 0 [get_ports [lindex $c 1]] }
update_timing_netlist
file mkdir rptw6
foreach_in_collection oc [get_available_operating_conditions] {
  set_operating_conditions $oc
  update_timing_netlist
  set name [string map {" " _} [get_operating_conditions_info $oc -display_name]]
  puts "Gray corner $name"
  report_max_skew -detail summary -stdout
  foreach c $chans {
    lassign $c ch p g i
    if {$g eq "a"} { set reg "u_sampler|u_cap_a|r%d\[$i\]" } else { set reg "u_sampler|g_b.u_cap_b|r%d\[$i\]" }
    foreach k {0 1 2 3} {
      foreach t {setup hold} {
        report_timing -rise_from [get_ports $p] -to [get_registers [format $reg $k]] -$t -false_path \
          -npaths 1 -detail full_path -file "rptw6/${name}__${ch}_${k}_$t.rpt"
      }
    }
  }
}
project_close
