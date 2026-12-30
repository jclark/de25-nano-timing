#!/bin/sh
# Exercise the core without compiling a physical sampler.
set -eu
cd "$(dirname "$0")"
mkdir -p obj_bins
cc -Wall -Werror -c ../../kernel/test/time.c -o obj_bins/reference.o
cc -Wall -Werror -c centers.c -o obj_bins/centers.o
verilator --binary --timing -j 4 --Mdir obj_bins --top-module tb_bins \
    tb_bins.sv "$PWD/obj_bins/reference.o" "$PWD/obj_bins/centers.o" ../src/ts.sv ../src/ts_*.sv >/dev/null
exec obj_bins/Vtb_bins
