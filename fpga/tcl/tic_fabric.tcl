# Time interval counter (src/tic.sv), Platform Designer part in fabric_subsys.qsys:
# an Avalon-MM bridge for its registers behind the peripheral bridge on the SoC's lightweight
# HPS-to-FPGA bridge, at offset 0x11000 (256 bytes), exported as tic_csr.
# Run: qsys-script --quartus-project=top.qpf --system-file=fabric_subsys.qsys --script=tic_fabric.tcl
package require qsys
proc setp {k v} { if {[catch {set_component_parameter_value $k $v} e]} { puts "SKIP $k: $e" } }

add_component u_tic_bridge ip/fabric_subsys/tic_bridge.ip altera_avalon_mm_bridge
load_component u_tic_bridge
# As u_peripherals_mm_bridge, with 8 address bits.
setp DATA_WIDTH 32
setp SYMBOL_WIDTH 8
setp ADDRESS_UNITS SYMBOLS
setp USE_AUTO_ADDRESS_WIDTH 0
setp ADDRESS_WIDTH 8
setp BURSTCOUNT_WIDTH 1
setp MAX_BURST_SIZE 1
setp MAX_PENDING_RESPONSES 1
setp PIPELINE_COMMAND 1
setp PIPELINE_RESPONSE 1
setp USE_RESPONSE 0
setp USE_WRITERESPONSE 0
setp LINEWRAPBURSTS 0
save_component
reload_component_footprint u_tic_bridge

add_connection u_system_clock.out_clk u_tic_bridge.clk
add_connection u_system_reset.out_reset u_tic_bridge.reset
add_connection u_peripherals_mm_bridge.m0 u_tic_bridge.s0
set_connection_parameter_value u_peripherals_mm_bridge.m0/u_tic_bridge.s0 baseAddress 0x00011000

add_interface tic_csr avalon master
set_interface_property tic_csr EXPORT_OF u_tic_bridge.m0
save_system
puts SAVED
