#!/bin/sh
# From any directory. Use the same production source tree for all comparisons.
set -eu
cd "$(dirname "$0")/../.."
mkdir -p fpga/work/driver
export TMPDIR="$PWD/fpga/work/driver"
fpga/sim/run-replay.sh
fpga/sim/skew.py
kernel/test/time.py
exec kernel/verify/check.py
