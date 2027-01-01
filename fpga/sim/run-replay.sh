#!/bin/sh
# Check the actual driver reads against Lean with an RTL FIFO.
set -eu
cd "$(dirname "$0")"
out=$PWD/../../build/verify/replay
mkdir -p "$out"
../lean/check.sh
(cd ../lean && PATH="$HOME/.elan/bin:$PATH" lake env lean --run Layout.lean) > "$out/layout"
python3 check-offsets.py "$out/layout" "$out/offsets.hpp"
(cd ../lean && PATH="$HOME/.elan/bin:$PATH" lake env lean --run DriverReplay.lean) > "$out/driver.rows"
python3 driver.py "$out/driver.rows"
(cd ../lean && PATH="$HOME/.elan/bin:$PATH" lake env lean --run Replay.lean) > "$out/rows"
cc -Wall -Wextra -Werror -c pop.c -o "$out/pop.o"
verilator -CFLAGS "-I$out" --cc --exe --build -j 4 --top-module replay --Mdir "$out" \
    replay.sv ../src/ts_axi_lite_regs.sv ../src/ts_fifo.sv "$PWD/replay.cpp" "$out/pop.o" >/dev/null
"$out/Vreplay" < "$out/rows"
"$out/Vreplay" fault < "$out/rows"
"$out/Vreplay" duplicate < "$out/rows"
