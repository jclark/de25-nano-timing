#!/bin/sh
# Check the multi-phase sampler against the times of random edges, for 4, 8 and 12 phases.
set -eu
cd "$(dirname "$0")"
for p in 4 8 12; do
    verilator --binary --timing -j 4 -Wno-fatal -Wno-WIDTH -GPHASES=$p --Mdir obj_multiphase$p \
        --top-module tb_multiphase tb_multiphase.sv ../src/ts_multiphase.sv >/dev/null 2>&1
    obj_multiphase$p/Vtb_multiphase | grep PHASES
done
