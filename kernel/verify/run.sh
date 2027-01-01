#!/bin/sh
# From any directory. Use the same production source tree for all comparisons.
set -eu
cd "$(dirname "$0")/../.."
mkdir -p build/verify/driver
export TMPDIR="$PWD/build/verify/driver"
fpga/sim/run-replay.sh
kernel/test/time.py
exec kernel/verify/check.py
