create_generated_clock -name fast -source [get_ports {clk50}] -multiply_by 14 [get_pins {baseline/pll/CLKOUT0}]
create_generated_clock -name baseclk -source [get_pins {baseline/pll/CLKOUT0}] -divide_by 7 [get_pins {baseline/divider/CLKOUT}]
