# Time interval counter (src/tic.sv), Platform Designer part in baseline_top.qsys:
#  - passes up fabric_subsys's tic_csr (the TIC's registers);
#  - the TIC's clocks: a PLL fed from the board's 50 MHz CLOCK0_50, which nothing else uses, with
#    four 400 MHz outputs: 0 the counter and the TIC's fast-side logic (tic_clk); 1 the same at 90
#    degrees, for one hop of the four-phase samples (tic_clk90); 2 and 3 the samplers only, at 0
#    and 90 degrees (tic_sclk0, tic_sclk90: nothing else on them, so that their trees reach the
#    samplers alike; NOTES.md, "Four-phase capture: what was tried", variant D).
# Run after tic_fabric.tcl:
#   qsys-script --quartus-project=top.qpf --system-file=baseline_top.qsys --script=tic_base.tcl
package require qsys
proc setp {k v} { if {[catch {set_component_parameter_value $k $v} e]} { puts "SKIP $k: $e" } }
proc mk {inst type} { add_component $inst ip/baseline_top/$inst.ip $type; load_component $inst }
proc done {inst} { save_component; reload_component_footprint $inst }

reload_component_footprint u_fabric_subsys
add_interface tic_csr avalon master
set_interface_property tic_csr EXPORT_OF u_fabric_subsys.tic_csr

mk tic_refclk altera_clock_bridge
setp EXPLICIT_CLOCK_RATE 50000000
setp NUM_CLOCK_OUTPUTS 1
done tic_refclk

mk tic_pll altera_iopll
setp gui_reference_clock_frequency 50.0
setp gui_operation_mode direct
setp gui_use_locked true
setp gui_number_of_clocks 4
foreach {i ps} {0 0.0 1 625.0 2 0.0 3 625.0} {
    setp gui_output_clock_frequency$i 400.0
    setp gui_ps_units$i ps
    setp gui_phase_shift$i $ps
}
done tic_pll

add_connection tic_refclk.out_clk tic_pll.refclk
add_connection u_shell_subsys.system_reset_n tic_pll.reset

add_interface tic_clk50 clock sink
set_interface_property tic_clk50 EXPORT_OF tic_refclk.in_clk
add_interface tic_clk clock source
set_interface_property tic_clk EXPORT_OF tic_pll.outclk0
add_interface tic_clk90 clock source
set_interface_property tic_clk90 EXPORT_OF tic_pll.outclk1
add_interface tic_sclk0 clock source
set_interface_property tic_sclk0 EXPORT_OF tic_pll.outclk2
add_interface tic_sclk90 clock source
set_interface_property tic_sclk90 EXPORT_OF tic_pll.outclk3
add_interface tic_pll_locked conduit end
set_interface_property tic_pll_locked EXPORT_OF tic_pll.locked
save_system
puts SAVED
