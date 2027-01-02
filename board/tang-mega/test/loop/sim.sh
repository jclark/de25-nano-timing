#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(realpath "$here/../../../..")
out=$root/build/sim/loop
mkdir -p "$out"
(cd "$root/fpga/lean" && lean --run "$here/Loop.lean") > "$out/vectors"
cd "$out"
iverilog -g2012 -s tb -o tb "$here"/{capture,tb}.sv
vvp tb
