#!/bin/sh
# Make mctc-skew, the one file to copy to a machine and run there. It is a zip archive of
# the program and every board's description, which Python 3 runs without unpacking.
#
# Usage: calibrate/build.sh
# Output: build/calibrate/mctc-skew
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
out=$root/build/calibrate
rm -rf "$out"
mkdir -p "$out/src"
cp -R "$here/skewcal" "$out/src/"
cp "$here/skew.py" "$out/src/__main__.py"
for f in "$root"/board/*/calibrate/*.py; do
    case ${f##*/} in test_*) ;; *) cp "$f" "$out/src/skewcal/boards/" ;; esac
done
find "$out/src" -name __pycache__ -prune -exec rm -r {} +
python3 -m zipapp "$out/src" -c -p "/usr/bin/env python3" -o "$out/mctc-skew"
rm -r "$out/src"
echo "$out/mctc-skew"
