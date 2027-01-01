#!/bin/bash
# Where do the four-phase samplers land next to the new layout's 16 input pins (wiring.md:
# JP1 and JP2 pins 14, 16, ..., 28)? Variant D (variants/tic4p_D.sv, two sampler clocks, both
# edges) widened to 16 channels (place17.sv), no placement regions. Native Quartus 26.3 on
# the build machine; builds in build/trials/place17. Afterwards: locations.txt, every sampler register's and every
# input pin's location, from which the .qsf's placement regions are chosen.
set -u
Q=$HOME/altera/26.3/quartus/bin
src=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
w=$src/../../../build/trials/place17
rm -rf "$w"; mkdir -p "$w"; cd "$w"
cp "$src/place17.sv" "$src/tic4p.sdc" .
$HOME/altera/26.3/qsys/bin/ip-deploy --family="Agilex 5" --part=A5EB013BB23BE4SCS --component-name=altera_iopll \
  --output-name=pll --component-parameter=gui_reference_clock_frequency=50.0 \
  --component-parameter=gui_number_of_clocks=4 \
  --component-parameter=gui_output_clock_frequency0=400.0 --component-parameter=gui_output_clock_frequency1=400.0 \
  --component-parameter=gui_output_clock_frequency2=400.0 --component-parameter=gui_output_clock_frequency3=400.0 \
  --component-parameter=gui_ps_units0=ps --component-parameter=gui_phase_shift0=0.0 \
  --component-parameter=gui_ps_units1=ps --component-parameter=gui_phase_shift1=625.0 \
  --component-parameter=gui_ps_units2=ps --component-parameter=gui_phase_shift2=0.0 \
  --component-parameter=gui_ps_units3=ps --component-parameter=gui_phase_shift3=625.0 \
  --component-parameter=gui_use_locked=true > ip_deploy.log 2>&1 || { echo "ip_deploy failed"; tail -20 ip_deploy.log; exit 1; }
{
cat <<Q
set_global_assignment -name FAMILY "Agilex 5"
set_global_assignment -name DEVICE A5EB013BB23BE4SCS
set_global_assignment -name TOP_LEVEL_ENTITY tic4p
set_global_assignment -name SYSTEMVERILOG_FILE place17.sv
set_global_assignment -name IP_FILE pll.ip
set_global_assignment -name SDC_FILE tic4p.sdc
set_location_assignment PIN_DJ35 -to tic_clk50
set_instance_assignment -name IO_STANDARD "1.1-V" -to tic_clk50
set_location_assignment PIN_DF35 -to locked_led
set_instance_assignment -name IO_STANDARD "1.1-V" -to locked_led
set_instance_assignment -name IO_STANDARD "3.3-V LVCMOS" -to tin[*]
Q
cat "$src/place17.pins"
} > tic4p.qsf
echo 'PROJECT_REVISION = "tic4p"' > tic4p.qpf
$Q/quartus_ipgenerate --run_default_mode_op tic4p > ipgen.log 2>&1 || { echo "ipgenerate failed"; tail -20 ipgen.log; exit 1; }
$Q/quartus_sh --flow compile tic4p > compile.log 2>&1 || { echo "compile failed"; grep -m20 ^Error compile.log; exit 1; }
cat > loc.tcl <<'T'
project_open tic4p
create_timing_netlist
foreach_in_collection n [get_registers {*u_cap|q*}] {
  puts "REG [get_node_info -name $n] [get_node_info -location $n]"
}
foreach_in_collection n [get_pins -compatibility_mode {tin*}] {
  puts "PIN [get_pin_info -name $n] [get_node_info -location [get_pin_info -node $n]]"
}
project_close
T
$Q/quartus_sta -t loc.tcl > loc.log 2>&1
grep -E '^(REG|PIN) ' loc.log > locations.txt
echo "done: $(wc -l < locations.txt) lines in $w/locations.txt"
