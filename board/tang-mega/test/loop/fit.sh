#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$here/../../../../build/tang-mega/138c
mkdir -p "$root"
out=$(mktemp -d "$root/loop.XXXXXXXX")/project
echo "$out"
python3 -B "$here/make.py" "$out"
cd "$out"
"${GOWIN:?}" gw_sh build.tcl >build.log 2>&1 || { tail -25 build.log; exit 1; }
grep -E 'OSIDES|HCLK|BSRAM' impl/pnr/pcie_dma_demo.rpt.txt | head -15
grep 'Violated Endpoints' impl/pnr/pcie_dma_demo.tr
python3 -B "$here/verify.py" "$out"
