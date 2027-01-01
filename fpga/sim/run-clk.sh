#!/bin/sh
# Simulate src/tsclk.sv with src/ts.sv (tb_clk.sv): reference detection, the counter clock's
# switch, the MAC clock's choice and the dividers. Verilator 5. Builds in build/sim/clk.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
cd "$here"
out=../../build/sim/clk
mkdir -p "$out"
verilator --lint-only -Wall ../src/tsclk.sv
verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -j 0 --Mdir "$out" \
    --top-module tb_clk tb_clk.sv ../src/ts.sv ../src/ts_*.sv ../src/tsclk.sv -o tb_clk >/dev/null
exec "$out"/tb_clk "$@"
