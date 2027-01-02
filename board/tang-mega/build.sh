#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[[ $# == 0 || ( $# == 1 && $1 == --osides ) ]] || { echo 'usage: build.sh [--osides]' >&2; exit 2; }
root=$here/../../build/tang-mega/138c
mkdir -p "$root"
kind=serial
if [[ $# == 1 ]]; then kind=osides; fi
out=$(mktemp -d "$root/$kind.XXXXXXXX")
echo "$out"
python3 "$here/prepare.py" "$out/project" "$@"
cd "$out/project"
"${GOWIN:?}" gw_sh build.tcl >build.log 2>&1 || { tail -25 build.log; exit 1; }
python3 -B "$here/check.py" "$PWD" "$@"
