#!/bin/sh
# Check the multi-phase sampler against the times of random edges, for 4, 8 and 12 phases.
set -eu
cd "$(dirname "$0")"
for p in 4 8 12; do
    out=../../build/sim/multiphase$p
    mkdir -p "$out"
    verilator --binary --timing -j 4 -Wall -GPHASES=$p --Mdir "$out" \
        --top-module tb_multiphase tb_multiphase.sv ../src/ts_multiphase.sv >/dev/null
    "$out"/Vtb_multiphase "$@"
done
