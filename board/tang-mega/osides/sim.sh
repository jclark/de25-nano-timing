#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(realpath "$here/../../..")
out=$root/build/sim/osides
mkdir -p "$out"
(cd "$root/fpga/lean"
 lake build TsSpec.Micro.Serdes
 lake env lean --run "$here/Align.lean" >"$out/grid")
"$here/../test/oversample/sim.sh"
cd "$out"
iverilog -g2012 -s tb -o tb "$here"/{tb,clock,sampler}.sv \
    "$root/fpga/src"/{ts_serial_start,ts_serdes_decode}.sv ../oversample/clock_model.v
timeout 15 vvp tb
