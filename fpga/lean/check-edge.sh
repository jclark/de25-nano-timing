#!/bin/sh
# Compare the Lean model with the sampler pipeline in the production RTL.
set -eu
cd "$(dirname "$0")"
PATH=$HOME/.elan/bin:$PATH
out=.lake/obj_edge
mkdir -p "$out"
lake build TsSpec.Edge >/dev/null
lake env lean --run EdgeVectors.lean > "$out/vectors"
verilator --binary --timing -Wno-PINMISSING -j 4 --Mdir "$out" \
    --top-module tb_edge ../sim/tb_edge.sv ../src/ts.sv >/dev/null
cd "$out"
exec ./Vtb_edge
