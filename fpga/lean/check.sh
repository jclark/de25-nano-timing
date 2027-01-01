#!/bin/sh
# Builds the specifications and proofs: fails on any error, warning or sorry.
set -eu
cd "$(dirname "$0")"
PATH=$HOME/.elan/bin:$PATH
out=$(lake build 2>&1) || { echo "$out"; exit 1; }
if echo "$out" | grep -E -q "warning|sorry"; then echo "$out"; exit 1; fi
lake env lean -DwarningAsError=true Inventory.lean
echo "lean: all proofs check"
