#!/bin/bash
# How even are the bins of N phases at 400 MHz, with and without a skew constraint on the routes from
# each pin to its samplers? 16 channels on the header pins, each header's samplers in a region of its own.
# Usage: [SKEW=ns] [CUT=1] place-multiphase.sh N LAYOUT SEED
#   N       4, 6, 8, 10 or 12 phases
#   LAYOUT  the region's LABs: h2 two side by side, v2 two stacked, col, col4, col5, col6 three to six
#           in a column, box 2 x 2, six 2 x 3
#   SKEW    the bound given to set_max_skew, in ns (default: no constraint)
#   CUT     the pins' paths are false paths, as in the real design
# Native Quartus 26.3 on the build machine; builds in ../work/multiphase. Prints window-multiphase.py's
# summary of the sampling instants.
set -u; n=$1 lay=$2 seed=$3
src=$(cd "$(dirname "$0")" && pwd);  Q=$HOME/altera/26.3/quartus/bin
tag=${CUT:+-cut}${SKEW:+-sk$SKEW}; w=$src/../work/multiphase/$n-$lay$tag-s$seed; rm -rf "$w"; mkdir -p "$w"; cd "$w"; cp "$src/place-multiphase.sv" "$src/window-multiphase.tcl" "$src/tic4p.sdc" .
mac=
case $n in 4) sh=(0 0 625);; 6) sh=(0 0 416.7 833.3); mac="GE6=1";; 8) sh=(0 0 312.5 625 937.5); mac="GE6=1 GE8=1";; 10) sh=(0 0 250 500 750 1000); mac="GE6=1 GE8=1 GE10=1";; 12) sh=(0 0 208.3 416.7 625 833.3 1041.7); mac="GE6=1 GE8=1 GE10=1 GE12=1";; esac
export PHASES="$(seq -s' ' 0 $((n-1)))"
for i in 0 1 2 3 4 5 6 7; do
 [ -n "${CUT:-}" ] && echo "set_false_path -from [get_ports {tin[$i] tin[$((i+8))]}]"
 [ -n "${SKEW:-}" ] && { echo "set_max_skew -from [get_ports {tin[$i]}] -to [get_registers {u_cap_a|r*[$i]}] $SKEW"
 echo "set_max_skew -from [get_ports {tin[$((i+8))]}] -to [get_registers {u_cap_b|r*[$i]}] $SKEW"; }
done >> tic4p.sdc
p=(); for i in ${!sh[@]}; do p+=(--component-parameter=gui_output_clock_frequency$i=400.0 --component-parameter=gui_ps_units$i=ps --component-parameter=gui_phase_shift$i=${sh[$i]}); done
$HOME/altera/26.3/qsys/bin/ip-deploy --family="Agilex 5" --part=A5EB013BB23BE4SCS --component-name=altera_iopll --output-name=pll \
 --component-parameter=gui_reference_clock_frequency=50.0 --component-parameter=gui_number_of_clocks=${#sh[@]} "${p[@]}" --component-parameter=gui_use_locked=true > ip.log 2>&1 || { echo "$w ip failed"; tail -20 ip.log; exit 1; }
case $lay in col5) A="X119 Y47 X119 Y51" B="X119 Y7 X119 Y11";; col6) A="X119 Y46 X119 Y51" B="X119 Y6 X119 Y11";; col4) A="X119 Y47 X119 Y50" B="X119 Y7 X119 Y10";; h2) A="X119 Y49 X120 Y49" B="X119 Y9 X120 Y9";; v2) A="X119 Y49 X119 Y50" B="X119 Y8 X119 Y9";; box) A="X119 Y49 X120 Y50" B="X119 Y8 X120 Y9";; col) A="X119 Y48 X119 Y50" B="X119 Y8 X119 Y10";; six) A="X119 Y48 X120 Y50" B="X119 Y8 X120 Y10";; esac
{ cat <<Q
set_global_assignment -name FAMILY "Agilex 5"
set_global_assignment -name DEVICE A5EB013BB23BE4SCS
set_global_assignment -name TOP_LEVEL_ENTITY tic4p
set_global_assignment -name SYSTEMVERILOG_FILE place-multiphase.sv
set_global_assignment -name IP_FILE pll.ip
set_global_assignment -name SDC_FILE tic4p.sdc
set_global_assignment -name SEED $seed
set_global_assignment -name NUM_PARALLEL_PROCESSORS 6
set_global_assignment -name VERILOG_MACRO "NPH=$n"
$(for x in $mac; do echo "set_global_assignment -name VERILOG_MACRO \"$x\""; done)
set_location_assignment PIN_DJ35 -to tic_clk50
set_instance_assignment -name IO_STANDARD "1.1-V" -to tic_clk50
set_location_assignment PIN_DF35 -to locked_led
set_instance_assignment -name IO_STANDARD "1.1-V" -to locked_led
set_instance_assignment -name IO_STANDARD "3.3-V LVCMOS" -to tin[*]
Q
for g in "a $A" "b $B"; do set -- $g; u=u_cap_$1; shift
echo "set_instance_assignment -name PLACE_REGION \"$*\" -to \"$u\""
echo "set_instance_assignment -name RESERVE_PLACE_REGION ON -to \"$u\""
echo "set_instance_assignment -name CORE_ONLY_PLACE_REGION OFF -to \"$u\""; done
cat $src/place17.pins; } > tic4p.qsf
echo 'PROJECT_REVISION = "tic4p"' > tic4p.qpf
$Q/quartus_ipgenerate --run_default_mode_op tic4p > ipgen.log 2>&1 || { echo "$w ipgen failed"; tail ipgen.log; exit 1; }
$Q/quartus_sh --flow compile tic4p > compile.log 2>&1 || { echo "$w compile failed"; grep -m10 ^Error compile.log; exit 1; }
sed -i '/set_false_path -from/d' tic4p.sdc; $Q/quartus_sta -t window-multiphase.tcl > window.log 2>&1
echo "== $n $lay$tag seed $seed"; python3 $src/window-multiphase.py rptw
