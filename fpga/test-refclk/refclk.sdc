create_clock -period 100 [get_ports ref_jp2_1]
create_clock -period 100 [get_ports ref_jp1_1]
derive_clock_uncertainty
set_false_path -to [get_ports {out_a out_b}]
