# Timestamper (src/ts.sv), Platform Designer part in fabric_subsys.qsys:
# an AXI4-Lite bridge for its registers behind the peripheral bridge on the SoC's lightweight
# HPS-to-FPGA bridge, at offset 0x11000 (256 bytes), exported as ts_csr.
# Run: qsys-script --quartus-project=top.qpf --system-file=fabric_subsys.qsys --script=ts_fabric.tcl
package require qsys

add_component u_ts_bridge ip/fabric_subsys/ts_bridge.ip altera_axi_bridge
load_component u_ts_bridge
set_component_parameter_value AXI_VERSION AXI4-Lite
set_component_parameter_value DATA_WIDTH 32
set_component_parameter_value ADDR_WIDTH 8
save_component
reload_component_footprint u_ts_bridge
add_connection u_system_clock.out_clk u_ts_bridge.clk
add_connection u_system_reset.out_reset u_ts_bridge.clk_reset
add_connection u_peripherals_mm_bridge.m0 u_ts_bridge.s0
set_connection_parameter_value u_peripherals_mm_bridge.m0/u_ts_bridge.s0 baseAddress 0x00011000
add_interface ts_csr axi4lite master
set_interface_property ts_csr EXPORT_OF u_ts_bridge.m0
save_system
puts SAVED
