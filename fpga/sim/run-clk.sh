#!/bin/sh
# Simulate src/tsclk.sv with src/ts.sv (tb_clk.sv): reference detection, the counter clock's
# switch, the MAC clock's choice and the dividers. Verilator 5. Builds in sim/obj_clk (not in git).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
cd "$here"
verilator --lint-only -Wall ../src/tsclk.sv
verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -j 0 --Mdir obj_clk \
    --top-module tb_clk tb_clk.sv ../src/ts.sv ../src/ts_*.sv ../src/tsclk.sv -o tb_clk >/dev/null
exec obj_clk/tb_clk "$@"
