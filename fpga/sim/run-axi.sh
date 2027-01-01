#!/bin/sh
# AXI4-Lite master with independent request and response timing.
set -eu
cd "$(dirname "$0")"
out=../../build/sim/axi
mkdir -p "$out"
verilator --lint-only -Wall ../src/ts_axi_lite_regs.sv
verilator --binary --timing -j 4 --Mdir "$out" --top-module tb_axi \
    tb_axi.sv axi_target.sv ../src/ts.sv ../src/ts_*.sv >/dev/null
exec "$out"/Vtb_axi "$@"
