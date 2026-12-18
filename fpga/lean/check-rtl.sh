#!/bin/sh
# Check all modules or just those named on the command line.
set -eu
cd "$(dirname "$0")"
./check.sh
exec python3 -B equiv/check.py "$@"
