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
verilator --binary --timing -j 2 -DDIRECT -Wno-fatal --top-module tb_pcie \
    --Mdir "$d/obj" "$tb" "${files[@]}" >"$d/verilator.log" 2>&1 ||
    { tail -25 "$d/verilator.log"; exit 1; }
timeout 60 "$d/obj/Vtb_pcie"
# Icarus repeatedly schedules the generated combinational processes.
# Lower those processes alone for the pre-synthesis vendor simulation.
yosys -ql "$d/lower.log" -p "read_verilog $d/bridge.v; hierarchy -top litepcie_bridge;
    proc; opt_clean; scc -expect 0; write_verilog -noattr $d/lowered.v"
iverilog -g2012 -s tb_pcie -o "$d/rtl" "$tb" "$d/lowered.v" "${files[@]:1}" "$lib" \
    2>"$d/compile.log" || { tail -25 "$d/compile.log"; exit 1; }
timeout 90 vvp "$d/rtl"
yosys -ql "$d/synth.log" -m slang -p "read_slang --top pcie_top ${files[*]} $b/sim/cell.v;
    synth -top pcie_top -flatten -noabc; check -assert; scc -expect 0;
    clean -purge; write_verilog -noattr $d/net.v"
iverilog -g2012 -DNETLIST -s tb_pcie -o "$d/net" "$tb" "$d/net.v" "$lib"
timeout 120 vvp "$d/net"
