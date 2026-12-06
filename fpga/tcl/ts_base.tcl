# Timestamper (src/ts.sv), Platform Designer part in baseline_top.qsys:
#  - passes up fabric_subsys's ts_csr (the timestamper's registers);
#  - the timestamper's clocks: a PLL with a 10 MHz reference from the fabric (src/tsclk.sv's
#    clock mux: the board's 50 MHz divided by 5, or a 10 MHz input on header pin 1 or 3), with
#    four 400 MHz outputs: 0 the counter and the timestamper's fast-side logic (ts_clk); 1 the
#    same at 90 degrees, for one hop of the four-phase samples (ts_clk90); 2 and 3 the samplers
#    only, at 0 and 90 degrees (ts_sclk0, ts_sclk90: nothing else on them, so that their trees
#    reach the samplers alike; NOTES.md, "Four-phase capture", variant D). Its reset is
#    exported: tsclk holds it while the mux changes.
#  - the Ethernet MAC's PTP reference clock: a second PLL, 10 MHz from tsclk's other mux to
#    400 MHz (ts_mac_clk), its reset exported too.
# Header pins 1 and 3 reach a PLL only through the fabric's clock network (pin 3 has no route
# to any PLL; pin 1's PLLs are the base's system PLL on JP1 and one on JP2): both PLLs are
# placed where the fitter finds room for a fabric-fed one.
# Run after ts_fabric.tcl:
#   qsys-script --quartus-project=top.qpf --system-file=baseline_top.qsys --script=ts_base.tcl
package require qsys
proc setp {k v} { if {[catch {set_component_parameter_value $k $v} e]} { puts "SKIP $k: $e" } }
proc mk {inst type} { add_component $inst ip/baseline_top/$inst.ip $type; load_component $inst }
proc done {inst} { save_component; reload_component_footprint $inst }

reload_component_footprint u_fabric_subsys
add_interface ts_csr avalon master
set_interface_property ts_csr EXPORT_OF u_fabric_subsys.ts_csr

# The timestamper's PLL
mk ts_refclk altera_clock_bridge
setp EXPLICIT_CLOCK_RATE 10000000
setp NUM_CLOCK_OUTPUTS 1
done ts_refclk

mk ts_pll altera_iopll
setp gui_reference_clock_frequency 10.0
setp gui_operation_mode direct
setp gui_use_locked true
setp gui_number_of_clocks 4
foreach {i ps} {0 0.0 1 625.0 2 0.0 3 625.0} {
    setp gui_output_clock_frequency$i 400.0
    setp gui_ps_units$i ps
    setp gui_phase_shift$i $ps
}
done ts_pll

add_connection ts_refclk.out_clk ts_pll.refclk

add_interface ts_ref clock sink
set_interface_property ts_ref EXPORT_OF ts_refclk.in_clk
add_interface ts_pll_reset reset sink
set_interface_property ts_pll_reset EXPORT_OF ts_pll.reset
add_interface ts_clk clock source
set_interface_property ts_clk EXPORT_OF ts_pll.outclk0
add_interface ts_clk90 clock source
set_interface_property ts_clk90 EXPORT_OF ts_pll.outclk1
add_interface ts_sclk0 clock source
set_interface_property ts_sclk0 EXPORT_OF ts_pll.outclk2
add_interface ts_sclk90 clock source
set_interface_property ts_sclk90 EXPORT_OF ts_pll.outclk3
add_interface ts_pll_locked conduit end
set_interface_property ts_pll_locked EXPORT_OF ts_pll.locked

# The MAC's PLL
mk ts_mac_refclk altera_clock_bridge
setp EXPLICIT_CLOCK_RATE 10000000
setp NUM_CLOCK_OUTPUTS 1
done ts_mac_refclk

mk ts_mac_pll altera_iopll
setp gui_reference_clock_frequency 10.0
setp gui_operation_mode direct
setp gui_use_locked true
setp gui_number_of_clocks 1
setp gui_output_clock_frequency0 400.0
done ts_mac_pll

add_connection ts_mac_refclk.out_clk ts_mac_pll.refclk

add_interface ts_mac_ref clock sink
set_interface_property ts_mac_ref EXPORT_OF ts_mac_refclk.in_clk
add_interface ts_mac_pll_reset reset sink
set_interface_property ts_mac_pll_reset EXPORT_OF ts_mac_pll.reset
add_interface ts_mac_clk clock source
set_interface_property ts_mac_clk EXPORT_OF ts_mac_pll.outclk0
add_interface ts_mac_pll_locked conduit end
set_interface_property ts_mac_pll_locked EXPORT_OF ts_mac_pll.locked
save_system
puts SAVED
