# Soft UARTs, Platform Designer part in baseline_top.qsys: pass fabric_subsys's uartN_serial,
# uartN_modem and uartN_irq (uart_fabric.tcl) up to the top level, where the serial lines go to
# the header pins, the modem inputs are tied off and the interrupts go to fpga2hps_interrupt_irq1.
# Run after uart_fabric.tcl and tic_base.tcl:
#   qsys-script --quartus-project=top.qpf --system-file=baseline_top.qsys --script=uart_base.tcl
package require qsys
reload_component_footprint u_fabric_subsys
foreach n {1 2 3} {
    add_interface uart${n}_serial conduit end
    set_interface_property uart${n}_serial EXPORT_OF u_fabric_subsys.uart${n}_serial
    add_interface uart${n}_modem conduit end
    set_interface_property uart${n}_modem EXPORT_OF u_fabric_subsys.uart${n}_modem
    add_interface uart${n}_irq interrupt sender
    set_interface_property uart${n}_irq EXPORT_OF u_fabric_subsys.uart${n}_irq
}
save_system
puts SAVED
