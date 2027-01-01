# Soft UARTs for the GNSS receiver blocks, Platform Designer part in fabric_subsys.qsys: three of
# Altera's 16550-compatible UARTs (altera_16550_uart; Linux's 8250 driver) behind the peripheral
# bridge on the SoC's lightweight HPS-to-FPGA bridge, at offsets 0x12000, 0x12200, 0x12400 (512
# bytes each), on the 100 MHz system clock. FIFO 128 bytes, no hardware or software flow control
# (the receivers have no CTS/RTS wires), no DMA. Exported per UART n (1 to 3): uartN_serial
# (sin, sout, sout_oe), uartN_modem (inputs tied off at the top level), uartN_irq.
#   uart1: JP1 3.3 V block (pins 26 TX, 28 RX)
#   uart2: JP2 5 V block (pins 8 TX, 10 RX)
#   uart3: JP2 3.3 V block (pins 26 TX, 28 RX)
# Run: qsys-script --quartus-project=top.qpf --system-file=fabric_subsys.qsys --script=uart_fabric.tcl
package require qsys
proc setp {k v} { if {[catch {set_component_parameter_value $k $v} e]} { puts "SKIP $k: $e" } }

foreach {n offset} {1 0x00012000 2 0x00012200 3 0x00012400} {
    set u u_uart$n
    add_component $u ip/fabric_subsys/uart$n.ip altera_16550_uart
    load_component $u
    setp FIFO_MODE 1
    setp FIFO_DEPTH 128
    setp FIFO_WATERMARK 0
    setp FIFO_HWFC 0
    setp FIFO_SWFC 0
    setp DMA_EXTRA 0
    setp clockRate 100000000
    save_component
    reload_component_footprint $u

    add_connection u_system_clock.out_clk $u.clock
    add_connection u_system_reset.out_reset $u.reset_sink
    add_connection u_peripherals_mm_bridge.m0 $u.avalon_slave
    set_connection_parameter_value u_peripherals_mm_bridge.m0/$u.avalon_slave baseAddress $offset

    add_interface uart${n}_serial conduit end
    set_interface_property uart${n}_serial EXPORT_OF $u.RS_232_Serial
    add_interface uart${n}_modem conduit end
    set_interface_property uart${n}_modem EXPORT_OF $u.RS_232_Modem
    add_interface uart${n}_irq interrupt sender
    set_interface_property uart${n}_irq EXPORT_OF $u.irq_sender
}
foreach i [get_instance_interfaces u_uart1] { puts "IF u_uart1 $i" }
save_system
puts SAVED
