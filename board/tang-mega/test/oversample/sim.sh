#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
here=$PWD
root=$(realpath ../../../..)
out=$root/build/sim/oversample
mkdir -p "$out"
(cd "$root/fpga/lean" && lean --run "$here/Grid.lean") >"$out/grid"
cd "$out"
python3 "$here/pins.py" f
iverilog -g2012 -s tb -o tb "$here"/{tb,probe}.sv "${GOWIN_IDE:?}/simlib/gw5a/prim_sim.v"
timeout 15 vvp tb
# Icarus discards the sensitivity list of the PLL's constant-folded
# static phase selectors. Re-evaluate these on CLKIN in simulation only.
# Keep the arithmetic and parameters, and use the stock model for the lane.
python3 - "$GOWIN_IDE/simlib/gw5a/prim_sim.v" <<'PYMODEL'
from pathlib import Path
import re, sys
s = Path(sys.argv[1]).read_text()
prefix, rest = s.split('module PLL (', 1)
pll, suffix = rest.split('endmodule', 1)
pll, n = re.subn(r'always @\(\*\)(?=\s*begin\s*if\(DYN_PE[0-6]_SEL == "TRUE" && DYN_DPA_EN == "TRUE"\))',
               'always @(CLKIN)', pll)
if n != 7:
    sys.exit(f"expected 7 PLL phase selectors, got {n}")
Path('clock_model.v').write_text(prefix + 'module PLL (' + pll + 'endmodule' + suffix)
PYMODEL
iverilog -g2012 -s clock_tb -o clocks "$here"/{clock_tb,probe}.sv clock_model.v
timeout 15 vvp clocks
