#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
d=build/sim/tang-prescale
mkdir -p "$d/tmp"
export TMPDIR="$PWD/$d/tmp"
verilator --binary --timing -Wall -j 2 --top-module prescale --Mdir "$d" \
    board/tang-mega/sim/prescale.sv fpga/src/ts_capture.sv
"$d/Vprescale"
