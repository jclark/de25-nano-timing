# v6 (full design): for each header channel's samplers, the setup and hold checks of a
# rising edge from its pin, at every corner, into rptw6/. The pin-to-sampler paths are false
# paths in ts.sdc; an input delay on the pins gives them a launch clock and -false_path reports
# them. Run via window6.sh with TS_PHASES from the board wiring. Parse with window6.py.
project_open top -revision baseline_a55
# Include the first stages in the MTBF estimate for this analysis only.
# Automatic identification alone omits them from the design MTBF.
foreach node {u_ts|u_raw|*_m1* u_ts|u_raw|lock_m* u_tsclk|m1* u_tsclk|rq* u_tsclk|tl* u_tsclk|rs* u_ts_skew_div|fixed_sync* u_ts_skew_div|release_n*} {
  set_instance_assignment -name SYNCHRONIZER_IDENTIFICATION "FORCED IF ASYNCHRONOUS" -to $node
}
create_timing_netlist
read_sdc
# ts.sdc bounds individual nets during fitting. Check total skew on
# the routed paths too, including clock skew, before packaging.
set src [get_registers {*u_ts|u_raw|u_capture|gray_f*}]
set dst [get_registers {*u_ts|u_raw|u_capture|miss_m1*}]
if {[get_collection_size $src] != 84 || [get_collection_size $dst] != 84} {
  error "expected 21 four-bit Gray counters and their synchronisers"
}
set_max_skew -from $src -to $dst 2.400
# FIRED travels with the arm acknowledgement, and clock results with
# done. Allow half a 100 MHz period of skew including clock paths.
set fire [get_registers {*u_ts|u_raw|u_perout|pfire_f *u_ts|u_raw|u_perout|parm_f}]
set notice [get_registers {*u_ts|u_raw|u_perout|pfr_m1 *u_ts|u_raw|u_perout|pack_m1}]
set result [get_registers {*u_tsclk|ts_done *u_tsclk|ts_mux[*] *u_tsclk|ts_fail}]
set status [get_registers {*u_ts|u_raw|cd_m1 *u_ts|u_raw|cur_m1[*] *u_ts|u_raw|fail_m1}]
if {[get_collection_size $fire] < 2 || [get_collection_size $notice] != 2 ||
    [get_collection_size $result] != 5 || [get_collection_size $status] != 5} {
  error "missing periodic output or clock result paths"
}
set_max_skew -from $fire -to $notice 5.000
set_max_skew -from $result -to $status 5.000
set clk [get_clocks {u_baseline_top|ts_pll|altera_iopll_inst_outclk0}]
# The payload and its request launch together. Include the FIFO input
# mux and every registered destination, including the RAM bypass.
set payload [get_registers {*u_ts|u_raw|u_capture|ts_f* *u_ts|u_raw|u_capture|edg_f*}]
set request [get_registers {*u_ts|u_raw|u_capture|req_f*}]
set first [get_registers {*u_ts|u_raw|u_capture|req_m1*}]
# NOW launches both halves of the counter with the acknowledgement.
set snapshot [get_registers {*u_ts|u_raw|u_snapshot|now_f*}]
set ack [get_registers {*u_ts|u_raw|u_snapshot|snap_ack_f*}]
set ack_first [get_registers {*u_ts|u_raw|u_snapshot|snap_ack_m1*}]
# DIV crosses in the other direction. Either edge enable can release
# a channel from idle, so include both first stages on every divider.
set dividers [get_registers {*u_ts|u_raw|div_s*}]
set enables [get_registers {*u_ts|u_raw|en_s* *u_ts|u_raw|fall_s*}]
set stages {}
foreach ch {16 17 18 19} {
  foreach signal {en fall} {
    lappend stages [format {*u_ts|u_raw|u_capture|%s_m1[%d]} $signal $ch]
  }
}
set enable_first [get_registers $stages]
set pulse [get_registers {*u_ts|u_raw|u_perout|pt_s* *u_ts|u_raw|u_perout|pf_s*}]
set arm [get_registers {*u_ts|u_raw|u_perout|parm_s*}]
set arm_first [get_registers {*u_ts|u_raw|u_perout|parm_m1}]
set counts [get_registers {*u_ts|u_raw|u_cal|cal_count_f*}]
set gate [get_registers {*u_ts|u_raw|u_cal|cal_ack_f*}]
set gate_first [get_registers {*u_ts|u_raw|u_cal|cal_ack_m1}]
set disabled [get_registers {*u_ts|u_raw|u_capture|disabled_f*}]
set pong [get_registers {*u_ts|u_raw|u_capture|pong_f*}]
set pong_first [get_registers {*u_ts|u_raw|u_capture|pong_m1}]
set selection [get_registers {*u_ts|u_raw|clksel*}]
set creq [get_registers {*u_ts|u_raw|creq*}]
set rq_first [get_registers {*u_tsclk|rq[0]}]
set ref [get_clocks ts_clk50]
set sys [get_clocks {*u_sys_pll|iopll_0_outclk0}]
proc held_paths {out kind src dst launch latch} {
  # One worst path per pair, without the default report length limit.
  set paths [get_timing_paths -$kind -false_path -from $src -to $dst -pairs_only -npaths 0]
  foreach_in_collection p $paths {
    set from [get_node_info -name [get_path_info -from $p]]
    set to [get_node_info -name [get_path_info -to $p]]
    if {[get_clock_info -name [get_path_info -from_clock $p]] ne $launch ||
        [get_clock_info -name [get_path_info -to_clock $p]] ne $latch ||
        [get_path_info -from_clock_is_inverted $p] || [get_path_info -to_clock_is_inverted $p]} {
      error "unexpected crossing clocks from $from to $to"
    }
    puts $out [join [list $kind $from $to [get_path_info -clock_relationship $p] \
        [get_path_info -slack $p]] "\t"]
  }
}
# {channel pin sampler-group position-in-group}: channels 0-15 and the 10 MHz inputs, 16-19
set chans {
  {0 jp1_14_ptp_trig a 0} {1 jp1_ts[0] a 1} {2 jp1_ts[1] a 2} {3 jp1_ts[2] a 3} {4 jp1_ts[3] a 4}
  {5 jp1_ts[4] a 5} {6 jp1_ts[5] a 6} {7 jp1_ts[6] a 7}
  {8 jp2_ts[0] b 0} {9 jp2_ts[1] b 1} {10 jp2_ts[2] b 2} {11 jp2_ts[3] b 3} {12 jp2_ts[4] b 4}
  {13 jp2_ts[5] b 5} {14 jp2_ts[6] b 6} {15 jp2_ts[7] b 7}
  {16 jp1_1_10m a 8} {17 jp1_3_10m a 9} {18 jp2_1_10m b 8} {19 jp2_3_10m b 9}
}
foreach c $chans { set_input_delay -clock $clk 0 [get_ports [lindex $c 1]] }
# Also give the asynchronous output a timing endpoint for tracing the
# divided edge to both the pad and the internal sampler after fitting.
set skew_pin [get_ports jp2_40_skew]
set skew_level [get_registers {*u_ts_skew_div|level}]
set skew_samplers [get_registers {*u_sampler|g_c.u_cap_c|r[*][0]}]
set_output_delay -clock [get_clocks ts_ring] 0 $skew_pin
update_timing_netlist
file mkdir rptw6
# The timing models, for ../build-info.py: the name used for the reports, then Quartus's
# identifier and properties, separated by tabs.
set models [open rptw6/models.tsv w]
puts $models [join {report id display_name speed_grade speed voltage temperature_c temperature_grade} "\t"]
foreach_in_collection oc [get_available_operating_conditions] {
  set_operating_conditions $oc
  update_timing_netlist
  set name [string map {" " _} [get_operating_conditions_info $oc -display_name]]
  puts "Gray corner $name"
  set row [list $name]
  foreach p {name display_name speed model voltage temperature grade} {
    lappend row [get_operating_conditions_info $oc -$p]
  }
  puts $models [join $row "\t"]
  set out [open "rptw6/${name}_skew.tsv" w]
  foreach dest [list $skew_pin $skew_samplers] {
    set paths [get_timing_paths -setup -false_path -from $skew_level -to $dest -pairs_only -npaths 0]
    foreach_in_collection p $paths {
      puts $out [join [list [get_clock_info -name [get_path_info -from_clock $p]] \
          [get_node_info -name [get_path_info -from $p]] [get_node_info -name [get_path_info -to $p]]] "\t"]
    }
  }
  close $out
  report_metastability -nchains 1000 -file "rptw6/${name}_chains.rpt"
  report_max_skew -detail summary -stdout
  if {[get_collection_size $clk] != 1 || [get_collection_size $sys] != 1} {
    error "expected one counter clock and one system clock"
  }
  foreach_in_collection c $clk {
    set counter_clock [get_clock_info -name $c]
    if {[get_clock_info -period $c] != 2.5} { error "expected a 400 MHz counter clock" }
  }
  foreach_in_collection c $sys {
    set system_clock [get_clock_info -name $c]
    if {[get_clock_info -period $c] != 10.0} { error "expected a 100 MHz system clock" }
  }
  foreach {group bits toggle stage} [list \
      fifo $payload $request $first now $snapshot $ack $ack_first \
      cal_counts $counts $gate $gate_first idle $disabled $pong $pong_first] {
    set out [open "rptw6/${name}_${group}.tsv" w]
    held_paths $out setup $bits $sys $counter_clock $system_clock
    held_paths $out hold $toggle $stage $counter_clock $system_clock
    close $out
  }
  foreach {group bits ctrl stage} [list divider $dividers $enables $enable_first pulse $pulse $arm $arm_first] {
    set out [open "rptw6/${name}_${group}.tsv" w]
    held_paths $out setup $bits $clk $system_clock $counter_clock
    held_paths $out hold $ctrl $stage $system_clock $counter_clock
    close $out
  }
  if {[get_collection_size $ref] != 1} { error "expected one reference controller clock" }
  foreach_in_collection c $ref {
    set ref_clock [get_clock_info -name $c]
    if {[get_clock_info -period $c] != 20.0} { error "expected a 50 MHz controller clock" }
  }
  set out [open "rptw6/${name}_clksel.tsv" w]
  held_paths $out setup $selection $ref $system_clock $ref_clock
  held_paths $out hold $creq $rq_first $system_clock $ref_clock
  close $out
  foreach c $chans {
    lassign $c ch p g i
    set reg [format {u_sampler|g_%s.u_cap_%s|r[%%d][%d]} $g $g $i]
    for {set k 0} {$k < $::env(TS_PHASES)} {incr k} {
      foreach t {setup hold} {
        report_timing -rise_from [get_ports $p] -to [get_registers [format $reg $k]] -$t -false_path \
          -npaths 1 -detail full_path -file "rptw6/${name}__${ch}_${k}_$t.rpt"
      }
    }
  }
}
close $models
project_close -dont_export_assignments
