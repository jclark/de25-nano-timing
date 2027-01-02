#!/bin/sh
set -eu
cd "$(dirname "$0")"
out=$PWD/../../build/sim/serial
export LEAN_NUM_THREADS=${LEAN_NUM_THREADS:-2}
export PATH="$HOME/.elan/bin:$PATH"
mkdir -p "$out"
(cd ../lean && lake build TsSpec.Micro.Serdes)
for n in 4 8 14; do
    mkdir -p "$out/$n"
    (cd ../lean && lake env lean --run SerialVectors.lean "$n") >"$out/$n/vectors"
    verilator --lint-only -Wall -GBINS=$n ../src/ts_serdes_decode.sv
    verilator --binary --timing -j 2 --Mdir "$out/$n" --top tb_serial -GN=$n \
        tb_serial.sv ../src/ts_serdes_decode.sv >/dev/null
    (cd "$out/$n" && ./Vtb_serial)
done
