create_clock -period 20 [get_ports tic_clk50]
derive_pll_clocks
derive_clock_uncertainty
# Inputs are asynchronous; constrained against the 0-degree clock only so that the timing
# analyser reports each sampling register's input and clock delays.
set_input_delay -clock [get_clocks {u_pll|*outclk0*}] 0 [get_ports tin*]
set_false_path -to [get_ports {sout locked_led}]
