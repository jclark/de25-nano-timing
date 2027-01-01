#!/bin/bash
# How even are the bins of N phases at 400 MHz, with and without a skew constraint on the routes from
# each pin to its samplers? 16 channels on the header pins, each header's samplers in a region of its own.
# Usage: [SKEW=ns] [CUT=1] place-multiphase.sh N LAYOUT SEED
#   N       4, 6, 8, 10 or 12 phases
#   LAYOUT  the region's LABs: h2 two side by side, v2 two stacked, col, col4, col5, col6 three to six
#           in a column, box 2 x 2, six 2 x 3
#   SKEW    the bound given to set_max_skew, in ns (default: no constraint)
#   CUT     the pins' paths are false paths, as in the real design
# Native Quartus 26.3 on the build machine; builds in build/trials/multiphase. Prints window-multiphase.py's
# summary of the sampling instants.
set -euo pipefail
if [[ $# != 3 || ! $1 =~ ^(4|6|8|10|12)$ || ! $3 =~ ^[0-9]+$ ]]; then
    echo "usage: $0 PHASES LAYOUT SEED" >&2
    exit 2
fi
n=$1 lay=$2 seed=$3
case $lay in
    h2)   A="X119 Y49 X120 Y49" B="X119 Y9 X120 Y9" ;;
    v2)   A="X119 Y49 X119 Y50" B="X119 Y8 X119 Y9" ;;
    col)  A="X119 Y48 X119 Y50" B="X119 Y8 X119 Y10" ;;
    col4) A="X119 Y47 X119 Y50" B="X119 Y7 X119 Y10" ;;
    col5) A="X119 Y47 X119 Y51" B="X119 Y7 X119 Y11" ;;
    col6) A="X119 Y46 X119 Y51" B="X119 Y6 X119 Y11" ;;
    box)  A="X119 Y49 X120 Y50" B="X119 Y8 X120 Y9" ;;
    six)  A="X119 Y48 X120 Y50" B="X119 Y8 X120 Y10" ;;
    *) echo "unknown layout: $lay" >&2; exit 2 ;;
esac
[[ -z ${SKEW:-} || $SKEW =~ ^[0-9]+([.][0-9]+)?$ ]] || { echo 'invalid skew' >&2; exit 2; }
src=$(cd "$(dirname "$0")" && pwd)
root=${DE25_QUARTUS:-$HOME/altera/26.3}
export PATH="$root/quartus/bin:$root/qsys/bin:$PATH"
tag=${CUT:+-cut}${SKEW:+-sk$SKEW}
mkdir -p "$src/../../../build/trials/multiphase"
w=$(mktemp -d "$src/../../../build/trials/multiphase/$n-$lay$tag-s$seed.XXXXXX")
echo "Trial in $w"
cd "$w"
cp "$src"/{place-multiphase.sv,window-multiphase.tcl,tic4p.sdc,../../../fpga/src/ts_multiphase.sv} .
export PHASES=$n

{
    if [[ -n ${CUT:-} ]]; then echo 'set_false_path -from [get_ports {tin[*]}]'; fi
    if [[ -n ${SKEW:-} ]]; then
        # As in ts.sdc, this guides routing only. Judge the result by the bins.
        echo 'if {$::quartus(nameofexecutable) eq "quartus_fit"} {'
        for ((i=0; i<16; i++)); do
            group=a
            if ((i >= 8)); then group=b; fi
            echo "    set_max_skew -from [get_ports {tin[$i]}] -to [get_registers {u_cap_$group|r[*][$((i%8))]}] $SKEW"
        done
        echo '}'
    fi
} >> tic4p.sdc

params=()
for ((i=0; i<=n/2; i++)); do
    shift_ps=0
    if ((i > 0)); then
        shift_ps=$(LC_ALL=C awk -v k="$((i-1))" -v n="$n" 'BEGIN {printf "%.1f", 2500*k/n}')
        echo ".outclk_$i(s[$((i-1))])," >> sampler_clocks.svh
    fi
    params+=(--component-parameter=gui_output_clock_frequency$i=400.0
             --component-parameter=gui_ps_units$i=ps --component-parameter=gui_phase_shift$i="$shift_ps")
done
ip-deploy --family="Agilex 5" --part=A5EB013BB23BE4SCS --component-name=altera_iopll --output-name=pll \
    --component-parameter=gui_reference_clock_frequency=50.0 --component-parameter=gui_number_of_clocks=$((1+n/2)) \
    "${params[@]}" --component-parameter=gui_use_locked=true > ip.log 2>&1 || { tail -20 ip.log; exit 1; }
{ cat <<Q
set_global_assignment -name FAMILY "Agilex 5"
set_global_assignment -name DEVICE A5EB013BB23BE4SCS
set_global_assignment -name TOP_LEVEL_ENTITY tic4p
set_global_assignment -name SYSTEMVERILOG_FILE ts_multiphase.sv
set_global_assignment -name SYSTEMVERILOG_FILE place-multiphase.sv
set_global_assignment -name IP_FILE pll.ip
set_global_assignment -name SDC_FILE tic4p.sdc
set_global_assignment -name SEED $seed
set_global_assignment -name NUM_PARALLEL_PROCESSORS 6
set_global_assignment -name VERILOG_MACRO "NPH=$n"
set_location_assignment PIN_DJ35 -to tic_clk50
set_instance_assignment -name IO_STANDARD "1.1-V" -to tic_clk50
set_location_assignment PIN_DF35 -to locked_led
set_instance_assignment -name IO_STANDARD "1.1-V" -to locked_led
set_instance_assignment -name IO_STANDARD "3.3-V LVCMOS" -to tin[*]
Q
for group in a b; do
    region=$A
    if [[ $group == b ]]; then region=$B; fi
    echo "set_instance_assignment -name PLACE_REGION \"$region\" -to u_cap_$group"
    echo "set_instance_assignment -name RESERVE_PLACE_REGION ON -to u_cap_$group"
    echo "set_instance_assignment -name CORE_ONLY_PLACE_REGION OFF -to u_cap_$group"
done
cat "$src/place17.pins"
} > tic4p.qsf
echo 'PROJECT_REVISION = "tic4p"' > tic4p.qpf
quartus_ipgenerate --run_default_mode_op tic4p > ipgen.log 2>&1 || { tail ipgen.log; exit 1; }
quartus_sh --flow compile tic4p > compile.log 2>&1 || { grep -m10 ^Error compile.log; exit 1; }
sed -i '/set_false_path -from/d' tic4p.sdc
quartus_sta -t window-multiphase.tcl > window.log 2>&1 || { tail window.log; exit 1; }
echo "== $n $lay$tag seed $seed"
python3 "$src/window-multiphase.py" rptw
