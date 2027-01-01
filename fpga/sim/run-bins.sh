#!/bin/sh
# Exercise the core without compiling a physical sampler.
set -eu
cd "$(dirname "$0")"
out=$PWD/../../build/sim/bins
mkdir -p "$out"
cc -Wall -Werror -c ../../kernel/test/time.c -o "$out/reference.o"
cc -Wall -Werror -c centers.c -o "$out/centers.o"
verilator --binary --timing -j 4 --Mdir "$out" --top-module tb_bins \
    tb_bins.sv "$out/reference.o" "$out/centers.o" ../src/ts.sv ../src/ts_*.sv >/dev/null
exec "$out"/Vtb_bins
