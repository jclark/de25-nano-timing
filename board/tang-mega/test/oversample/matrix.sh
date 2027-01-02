#!/bin/bash
set -eu
cd "$(dirname "$0")"
status=0
for selection in "$@"; do
    echo "Probing $selection"
    ./fit.sh "$selection" || { echo "Failed: $selection"; status=1; }
done
exit "$status"
