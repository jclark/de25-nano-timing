set_device -device_version C GW5AST-LV138PG484AC1/I0
set_option -top_module probe
set_option -verilog_std sysv2017
set_option -use_cpu_as_gpio 1
set_option -use_sspi_as_gpio 1
set_option -gen_sdf 1
set_option -ireg_in_iob 0
set_option -oreg_in_iob 0
foreach source [glob *.sv] { add_file $source }
add_file probe.cst
add_file probe.sdc
run all
