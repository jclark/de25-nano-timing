# Time interval counter (src/tic.sv), Platform Designer part in baseline_top.qsys:
#  - passes up fabric_subsys's tic_csr (the TIC's registers);
#  - the TIC's counter clock: a 400 MHz PLL fed from the board's 50 MHz CLOCK0_50, which nothing
#    else uses.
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
setp gui_number_of_clocks 1
setp gui_output_clock_frequency0 400.0
done tic_pll

add_connection tic_refclk.out_clk tic_pll.refclk
add_connection u_shell_subsys.system_reset_n tic_pll.reset

add_interface tic_clk50 clock sink
set_interface_property tic_clk50 EXPORT_OF tic_refclk.in_clk
add_interface tic_clk clock source
set_interface_property tic_clk EXPORT_OF tic_pll.outclk0
add_interface tic_pll_locked conduit end
set_interface_property tic_pll_locked EXPORT_OF tic_pll.locked
save_system
puts SAVED
