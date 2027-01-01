#!/bin/sh
# The sampling instants of every header channel's samplers, from the timing model of the
# design built by board/de25-nano/build.sh (or of the build tree DESIGN names): runs window6.tcl there (a
# few minutes) and prints window6.py's table.
# Usage: BASE=/path/to/de25-nano-debian [DESIGN=dir] board/de25-nano/test-fourphase/window6.sh
set -eu
export PYTHONDONTWRITEBYTECODE=1
here=$(cd "$(dirname "$0")" && pwd)
: "${BASE:?set BASE to a checkout of de25-nano-debian}"
design=${DESIGN:-$here/../../../build/quartus/agilex5-ed-hps-baseline/terasic-de25-nano-devkit/baseline-a55}
[ -f "$design/output_files/baseline_a55.sof" ] || { echo "window6.sh: no built design in $design" >&2; exit 1; }
TS_PHASES=$(cd "$here" && python3 -c 'import window6; print(window6.PHASES)')
export TS_PHASES
cp "$here/window6.tcl" "$design/"
(cd "$design" && rm -rf rptw6 && "$BASE/fpga/q" quartus_sta -t window6.tcl > window6.log 2>&1)
grep -E '^Gray corner |Worst-case slack is .*set_max_skew ' "$design/window6.log"
python3 "$here/window6.py" "$design/rptw6" --check-mux
echo "sampler registers per location (line counts from timing reports):"
grep -h -o -E "FF_X[0-9]+_Y[0-9]+_N[0-9]+ *;[^;]*;[^;]*u_cap_[ab]\|r\[[0-9]+\]\[[0-9]+\]" "$design"/rptw6/Slow_fix4_0C_Model__*_setup.rpt |
    sed -E 's/_N[0-9]+ .*(u_cap_[ab])\|r\[([0-9]+)\].*/ \1 phase \2/' | sort | uniq -c
