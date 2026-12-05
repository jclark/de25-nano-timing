# Timestamper (src/ts.sv), Platform Designer part in fabric_subsys.qsys:
# an Avalon-MM bridge for its registers behind the peripheral bridge on the SoC's lightweight
# HPS-to-FPGA bridge, at offset 0x11000 (256 bytes), exported as ts_csr.
# Run: qsys-script --quartus-project=top.qpf --system-file=fabric_subsys.qsys --script=ts_fabric.tcl
package require qsys
proc setp {k v} { if {[catch {set_component_parameter_value $k $v} e]} { puts "SKIP $k: $e" } }

add_component u_ts_bridge ip/fabric_subsys/ts_bridge.ip altera_avalon_mm_bridge
load_component u_ts_bridge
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
reload_component_footprint u_ts_bridge

add_connection u_system_clock.out_clk u_ts_bridge.clk
add_connection u_system_reset.out_reset u_ts_bridge.reset
add_connection u_peripherals_mm_bridge.m0 u_ts_bridge.s0
set_connection_parameter_value u_peripherals_mm_bridge.m0/u_ts_bridge.s0 baseAddress 0x00011000

add_interface ts_csr avalon master
set_interface_property ts_csr EXPORT_OF u_ts_bridge.m0
save_system
puts SAVED
