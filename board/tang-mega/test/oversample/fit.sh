#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root=../../../../build/tang-mega/138c
mkdir -p "$root"
out=$(mktemp -d "$root/oversample.XXXXXXXX")
echo "$out"
here=$PWD
cp probe.{sv,sdc,tcl} "$out/"
if [[ ${1:-f} == *b* ]]; then
    cp ../../clock.sv ../../../../fpga/src/ts_serial_start.sv "$out/"
    cat base.sdc >> "$out/probe.sdc"
fi
cd "$out"
python3 "$here/pins.py" "${1:-f}"
"${GOWIN:?}" gw_sh probe.tcl >build.log 2>&1 || { tail -18 build.log; exit 1; }
grep -E 'OSIDES|HCLK|PLL ' impl/pnr/project.rpt.txt
python3 "$here/check.py" .
