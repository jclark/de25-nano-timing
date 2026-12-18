#!/bin/sh
# Exercise the core without compiling a physical sampler.
set -eu
cd "$(dirname "$0")"
verilator --binary --timing -j 4 --Mdir obj_bins --top-module tb_bins \
    tb_bins.sv ../src/ts.sv ../src/ts_capture.sv ../src/ts_fifo.sv \
    ../src/ts_snapshot.sv ../src/ts_cal.sv ../src/ts_perout.sv >/dev/null
exec obj_bins/Vtb_bins
