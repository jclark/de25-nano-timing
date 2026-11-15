#!/bin/sh
# Simulate src/tic.sv with Verilator 5 (tb_tic.sv). Usage: [BRIDGE=DIR] sim/run-tic.sh [+seed=N] [+us=N]
# BRIDGE: the generated ip/fabric_subsys/tic_bridge directory of a built design; the bench then
# reaches the TIC through Platform Designer's Avalon bridge, as in the design.
# Builds in sim/obj_tic (not in git).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
cd "$here"
verilator --lint-only -Wall ../src/tic.sv
extra=
if [ -n "${BRIDGE:-}" ]; then
    extra="-DWITH_BRIDGE $BRIDGE/sim/tic_bridge.v $(ls "$BRIDGE"/altera_avalon_mm_bridge_*/sim/*.v)"
fi
# shellcheck disable=SC2086
verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -j 0 --Mdir obj_tic \
    --top-module tb_tic tb_tic.sv ../src/tic.sv $extra -o tb_tic >/dev/null
exec obj_tic/tb_tic "$@"
