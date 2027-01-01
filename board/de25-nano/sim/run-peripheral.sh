#!/bin/bash
# Exercise Platform Designer's complete lightweight path after IP generation.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=$(realpath -m "$here/../../../build/sim/peripheral")
cd "${1:-$here/../../../build/quartus/agilex5-ed-hps-baseline/terasic-de25-nano-devkit/baseline-a55}"
if (( $# )); then shift; fi
mkdir -p "$out"
python3 "$here/peripheral.py" > "$out/tb.sv"
ip=ip/fabric_subsys
paths=(fabric_subsys "$ip"/{lwh2f_axi_bridge,peripherals_mm_bridge,ts_bridge})
video=()
if grep -q '^`define HDLCD' "$out/tb.sv"; then
    paths+=("$ip/hdlcd_bridge")
    video=(axi/axi_lite_regs.sv src/hdlcd_regs.sv)
fi
find "${paths[@]}" -path '*/synth/*' \( -name '*.v' -o -name '*.sv' \) \
    ! -name fabric_subsys.v | awk -F/ '!seen[$NF]++' > "$out/files"
# Verilator 5.032 needs the AXI lock assertions in a clocked process.
# Change only the simulation copy, as for HDLCD's memory cosimulation.
while read -r src; do
    case $src in
        */altera_merlin_axi_master_ni_*/synth/*.sv)
            copy=$out/${src##*/}
            sed '/This generate blocks disables the assertion/,/synthesis translate_on/ {
                s/always @(\*)/always @(posedge aclk)/
                s/if (count >= 15)/if (aresetn \&\& count >= 15)/
                s/assert property (@(posedge aclk)/assert (/
                s/disable iff (!aresetn || $isunknown(aresetn)) //
            }' "$src" > "$copy"
            echo "$copy" ;;
        *) echo "$src" ;;
    esac
done < "$out/files" > "$out/sources"
verilator --binary --timing -j 4 -Wno-fatal -Wno-lint -Wno-style --top-module tb \
    --Mdir "$out/obj" -I"$here" "$out/tb.sv" "$here/../../../fpga/sim/axi_target.sv" \
    src/ts.sv src/ts_*.sv "${video[@]}" -f "$out/sources" >/dev/null
exec "$out/obj/Vtb" "$@"
