#!/bin/sh
# Simulate src/ts.sv with Verilator 5 (tb_ts.sv). Usage: sim/run-ts.sh [+seed=N] [+us=N]
# Builds in build/sim/ts.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
cd "$here"
out=../../build/sim/ts
mkdir -p "$out"
verilator --lint-only -Wall --top-module ts_multiphase -GNCH=21 "-GCAP_B=32'h000c_ff00" "-GCAP_C=32'h0010_0000" ../src/ts_multiphase.sv
verilator --lint-only -Wall --top-module ts ../src/ts.sv ../src/ts_*.sv
verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -j 0 --Mdir "$out" \
    --top-module tb_ts tb_ts.sv ../src/ts.sv ../src/ts_*.sv -o tb_ts >/dev/null
verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -j 4 --Mdir "$out" \
    --top-module tb_recovery tb_recovery.sv ../src/ts.sv ../src/ts_*.sv -o tb_recovery >/dev/null
"$out"/tb_recovery
exec "$out"/tb_ts "$@"
