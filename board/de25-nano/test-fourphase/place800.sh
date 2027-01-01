#!/bin/bash
# Do sampler clocks at 800 MHz close timing (plan/archive/external-timestamps.md)? place800.sv: place17.sv
# with the samplers on two 800 MHz clocks, both edges, on the 16 header input pins, each
# header's samplers in the design's placement region (assignments.qsf; REGIONS=0: none).
# Native Quartus 26.3 on the build machine; builds in build/trials/place800-V[-sSEED][-noreg].
# Usage: [SEED=n] [REGIONS=0] place800.sh [a|b]   a: shortest hop 625 ps; b: 937.5 ps (HOP3, default)
# Afterwards: the timing analyser's summaries (setup, hold, minimum pulse width) of the PLL's
# clocks; their setup figures for the sampler clocks are of the paths from the pins, which are
# asynchronous. worst.txt has the worst paths between registers, the pins left out. Then
# window800.py's table of the sampling instants (from window800.tcl's reports in rptw).
set -u
v=${1:-b}
Q=$HOME/altera/26.3/quartus/bin
src=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
w=$src/../../../build/trials/place800-$v${SEED:+-s$SEED}
[ "${REGIONS:-1}" = 0 ] && w=$w-noreg
rm -rf "$w"; mkdir -p "$w"; cd "$w"
cp "$src/place800.sv" "$src/tic4p.sdc" "$src/window800.tcl" .
$HOME/altera/26.3/qsys/bin/ip-deploy --family="Agilex 5" --part=A5EB013BB23BE4SCS --component-name=altera_iopll \
  --output-name=pll --component-parameter=gui_reference_clock_frequency=50.0 \
  --component-parameter=gui_number_of_clocks=5 \
  --component-parameter=gui_output_clock_frequency0=400.0 --component-parameter=gui_output_clock_frequency1=800.0 \
  --component-parameter=gui_output_clock_frequency2=800.0 --component-parameter=gui_output_clock_frequency3=800.0 \
  --component-parameter=gui_output_clock_frequency4=800.0 \
  --component-parameter=gui_ps_units0=ps --component-parameter=gui_phase_shift0=0.0 \
  --component-parameter=gui_ps_units1=ps --component-parameter=gui_phase_shift1=0.0 \
  --component-parameter=gui_ps_units2=ps --component-parameter=gui_phase_shift2=312.5 \
  --component-parameter=gui_ps_units3=ps --component-parameter=gui_phase_shift3=0.0 \
  --component-parameter=gui_ps_units4=ps --component-parameter=gui_phase_shift4=312.5 \
  --component-parameter=gui_use_locked=true > ip_deploy.log 2>&1 || { echo "ip_deploy failed"; tail -20 ip_deploy.log; exit 1; }
{
cat <<Q
set_global_assignment -name FAMILY "Agilex 5"
set_global_assignment -name DEVICE A5EB013BB23BE4SCS
set_global_assignment -name TOP_LEVEL_ENTITY tic4p
set_global_assignment -name SYSTEMVERILOG_FILE place800.sv
set_global_assignment -name IP_FILE pll.ip
set_global_assignment -name SDC_FILE tic4p.sdc
set_location_assignment PIN_DJ35 -to tic_clk50
set_instance_assignment -name IO_STANDARD "1.1-V" -to tic_clk50
set_location_assignment PIN_DF35 -to locked_led
set_instance_assignment -name IO_STANDARD "1.1-V" -to locked_led
set_instance_assignment -name IO_STANDARD "3.3-V LVCMOS" -to tin[*]
Q
[ "$v" = b ] && echo 'set_global_assignment -name VERILOG_MACRO "HOP3=1"'
[ -n "${SEED:-}" ] && echo "set_global_assignment -name SEED $SEED"
[ "${REGIONS:-1}" = 0 ] || cat <<'Q'
set_instance_assignment -name PLACE_REGION "X119 Y49 X120 Y50" -to "u_cap_a"
set_instance_assignment -name RESERVE_PLACE_REGION ON -to "u_cap_a"
set_instance_assignment -name CORE_ONLY_PLACE_REGION OFF -to "u_cap_a"
set_instance_assignment -name PLACE_REGION "X119 Y8 X120 Y9" -to "u_cap_b"
set_instance_assignment -name RESERVE_PLACE_REGION ON -to "u_cap_b"
set_instance_assignment -name CORE_ONLY_PLACE_REGION OFF -to "u_cap_b"
Q
cat "$src/place17.pins"
} > tic4p.qsf
echo 'PROJECT_REVISION = "tic4p"' > tic4p.qpf
$Q/quartus_ipgenerate --run_default_mode_op tic4p > ipgen.log 2>&1 || { echo "ipgenerate failed"; tail -20 ipgen.log; exit 1; }
$Q/quartus_sh --flow compile tic4p > compile.log 2>&1 || { echo "compile failed"; grep -m20 ^Error compile.log; }
cat > worst.tcl <<'T'
project_open tic4p
create_timing_netlist
read_sdc
# The pins are asynchronous: tic4p.sdc times them only for the sampling-instant reports.
set_false_path -from [get_ports tin*]
update_timing_netlist
foreach_in_collection oc [get_available_operating_conditions] {
  set_operating_conditions $oc
  update_timing_netlist
  puts "== [get_operating_conditions_info $oc -display_name]"
  foreach t {setup hold} {
    report_timing -$t -npaths 12 -detail summary -panel_name x -stdout
  }
  report_min_pulse_width -nworst 12 -stdout
}
project_close
T
$Q/quartus_sta -t worst.tcl > worst.txt 2>&1
r=tic4p.sta.rpt
[ -f $r ] || { echo "no timing report"; exit 1; }
grep -E "outclk[0-9] +;.*MHz" $r | cut -c1-140
for s in "Setup Summary" "Hold Summary" "Minimum Pulse Width Summary"; do
  awk -v s="; $s" 'index($0, s) == 1 { p = 1 } p { print } p && /^\+-/ && ++n == 4 { exit }' $r | cut -c1-200
done
$Q/quartus_sta -t window800.tcl > window800.log 2>&1
python3 "$src/window800.py" rptw
