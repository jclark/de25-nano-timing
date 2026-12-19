#!/bin/sh
# AXI4-Lite master with independent request and response timing.
set -eu
cd "$(dirname "$0")"
verilator --lint-only -Wall ../src/ts_axi_lite_regs.sv
verilator --binary --timing -j 4 --Mdir obj_axi --top-module tb_axi \
    tb_axi.sv axi_target.sv ../src/ts.sv ../src/ts_*.sv >/dev/null
exec obj_axi/Vtb_axi "$@"
