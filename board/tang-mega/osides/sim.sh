#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(realpath "$here/../../..")
out=$root/build/sim/osides
mkdir -p "$out"
(cd "$root/fpga/lean"
 lake build TsSpec.Micro.Serdes
 lake env lean -DwarningAsError=true --run "$here/Transfer.lean" >"$out/indices"
 lake env lean -DwarningAsError=true --run "$here/Align.lean" >"$out/grid")
"$here/../test/oversample/sim.sh"
cd "$out"
iverilog -g2012 -s tb -o tb "$here"/{tb,clock,sampler}.sv \
    "$root/fpga/src"/{ts_serial_start,ts_serdes_decode}.sv ../oversample/clock_model.v
timeout 15 vvp tb
iverilog -g2012 -s tb_transfer -o transfer "$here"/{tb_transfer,sampler}.sv \
    "$root/fpga/src"/{ts_ides_align,ts_serdes_decode}.sv ../oversample/clock_model.v
for phase in 1 20 151 349 351 490 679 699; do
    timeout 20 vvp transfer +phase=$phase
done
echo "PASS IDES14 transfer across eight phases"
sed '/^    dock_endpoint #/,$d' "$here/endpoint.vh" >bank.vh
iverilog -g2012 -s tb_bank -o bank "$here"/{tb_bank,clock,sampler}.sv \
    "$root/fpga/src"/{ts_ides_align,ts_serial_start,ts_serdes_decode,ts_skew_div}.sv \
    ../oversample/clock_model.v
timeout 30 vvp bank
