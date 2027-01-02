#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
d=build/sim/tang-pcie
mkdir -p "$d/tmp"
export TMPDIR="$PWD/$d/tmp"
b=board/tang-mega
lib=${GOWIN_IDE:?}/simlib/gw5a/prim_sim.v
"${LITEX_PYTHON:?}" "$b/bridge.py" >"$d/bridge.v"
files=("$d/bridge.v" "$b/dock_endpoint.sv" "$b/ides14.sv" "$b/sim/pcie_top.sv"
       fpga/src/ts.sv fpga/src/ts_*.sv)
tb=$b/sim/tb_pcie.sv
# Run the unmodified generated RTL with a digital sampler in Verilator.
# Icarus repeatedly schedules the generated combinational processes.
# Lower those processes alone for the pre-synthesis vendor simulation.
yosys -ql "$d/lower.log" -p "read_verilog $d/bridge.v; hierarchy -top litepcie_bridge;
    proc; opt_clean; scc -expect 0; write_verilog -noattr $d/lowered.v"
for variant in 11-64 11 8 17; do
    n=${variant%-*}
    bins=14
    if [[ $variant == 11-64 ]]; then bins=64; fi
    echo "PCIe simulation with $n channels and $bins bins"
    dir=$d/$variant
    mkdir -p "$dir"
    verilator --binary --timing -j 2 -DDIRECT -Wno-fatal --top-module tb_pcie -GN="$n" -GBINS="$bins" \
        --Mdir "$dir/obj" "$tb" "${files[@]}" >"$dir/verilator.log" 2>&1 ||
        { tail -25 "$dir/verilator.log"; exit 1; }
    timeout 60 "$dir/obj/Vtb_pcie"
    if [[ $bins == 64 ]]; then continue; fi  # Vendor samplers run in osides/sim.sh.
    iverilog -g2012 -s tb_pcie -Ptb_pcie.N="$n" -o "$dir/rtl" "$tb" "$d/lowered.v" "${files[@]:1}" "$lib" \
        2>"$dir/compile.log" || { tail -25 "$dir/compile.log"; exit 1; }
    timeout 90 vvp "$dir/rtl"
    yosys -ql "$dir/synth.log" -m slang -p "read_slang --top pcie_top -G N=$n ${files[*]} $b/sim/cell.v;
        synth -top pcie_top -flatten -noabc; check -assert; scc -expect 0;
        clean -purge; write_verilog -noattr $dir/net.v"
    iverilog -g2012 -DNETLIST -s tb_pcie -Ptb_pcie.N="$n" -o "$dir/net" "$tb" "$dir/net.v" "$lib"
    timeout 120 vvp "$dir/net"
done
