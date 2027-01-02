#!/bin/sh
set -eu
cd "$(dirname "$0")"
out=../../../build/sim/tang-mega
src=../../../fpga/src
mkdir -p "$out"
for top in tb_ides start skew; do
    iverilog -g2012 -s "$top" -o "$out/$top" "$top.sv" ../clock.sv ../ides14.sv \
        "$src/ts_skew_div.sv" "$src/ts_ides_align.sv" "$src/ts_serial_start.sv" "$src/ts_serdes_decode.sv" \
        "${GOWIN_IDE:?set GOWIN_IDE to the IDE directory}/simlib/gw5a/prim_sim.v"
    timeout 15 vvp "$out/$top"
done
