#!/bin/sh
# Simulate src/ts.sv with Verilator 5 (tb_ts.sv). Usage: [BRIDGE=DIR] sim/run-ts.sh [+seed=N] [+us=N]
# BRIDGE: the generated ip/fabric_subsys/ts_bridge directory of a built design; the bench then
# reaches the timestamper through Platform Designer's Avalon bridge, as in the design.
# Builds in sim/obj_ts (not in git).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
cd "$here"
verilator --lint-only -Wall --top-module ts_fourphase -GNCH=21 "-GCAP_B=32'h000c_ff00" ../src/ts_fourphase.sv ../src/ts_decode.sv
verilator --lint-only -Wall --top-module ts ../src/ts.sv ../src/ts_*.sv
extra=
if [ -n "${BRIDGE:-}" ]; then
    extra="-DWITH_BRIDGE $BRIDGE/sim/ts_bridge.v $(ls "$BRIDGE"/altera_avalon_mm_bridge_*/sim/*.v)"
fi
# shellcheck disable=SC2086
verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -j 0 --Mdir obj_ts \
    --top-module tb_ts tb_ts.sv ../src/ts.sv ../src/ts_*.sv $extra -o tb_ts >/dev/null
verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -j 4 --Mdir obj_ts \
    --top-module tb_recovery tb_recovery.sv ../src/ts.sv ../src/ts_*.sv -o tb_recovery >/dev/null
obj_ts/tb_recovery
exec obj_ts/tb_ts "$@"
