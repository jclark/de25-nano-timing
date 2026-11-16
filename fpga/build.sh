#!/bin/sh
# Build the FPGA design with the time interval counter.
#
# Usage: fpga/build.sh            (from tic/, or give its path)
# Output: fpga/out/fpga.rbf, fpga.dtbo, de25-nano.hps.rpd, de25-nano.hps.jic (as the base build
#         names them; see de25-nano-debian's fpga/README.md)
#
# The base is de25-nano-debian at the tag in BASE_TAG, checked out in fpga/work/de25-nano-debian.
# Its build does the work (Quartus container, Altera's design at its tag, compile, overlay,
# first-stage image); this script puts the TIC's changes in after the base's and before the
# compile. Start again from clean after a source change: rm -rf fpga/work/de25-nano-debian/work/agilex5-ed-hps-baseline
#
# Needs what the base build needs: Docker; the Quartus licence in the base checkout's
# work/quartus-home (fetched at the first fitter run if missing); the SPL hex in its
# out/u-boot/u-boot-spl-dtb.hex (de25-nano-debian Task B).
# BASE_REPO (default the public GitHub repo) and DESIGN_REPO (Altera's design) may point at
# local clones to avoid downloads.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
work=$here/work; out=$here/out
fail() { echo "tic build.sh: $*" >&2; exit 1; }
BASE_REPO=${BASE_REPO:-https://github.com/jclark/de25-nano-debian}
BASE_REF=$(cat "$here/BASE_TAG")
base=$work/de25-nano-debian
mkdir -p "$work" "$out"

[ -d "$base/.git" ] || git clone -q --depth 1 -b "$BASE_REF" "$BASE_REPO" "$base"
[ -f "$base/out/u-boot/u-boot-spl-dtb.hex" ] || fail "no $base/out/u-boot/u-boot-spl-dtb.hex: copy it from a base build"

src=$base/work/agilex5-ed-hps-baseline
design=$src/terasic-de25-nano-devkit/baseline-a55
if [ ! -d "$src/.git" ]; then
    git clone -q --depth 1 -b "$(cat "$base/fpga/ALTERA_TAG")" \
        "${DESIGN_REPO:-https://github.com/altera-fpga/agilex5-ed-hps-baseline}" "$src"
fi
if [ ! -e "$design/src/tic.sv" ]; then
    # The container sees the base checkout only: give it a copy of this directory there.
    rm -rf "$base/work/tic"; mkdir -p "$base/work/tic"
    cp -r "$here/apply.sh" "$here/src" "$here/tcl" "$here/constraints" "$here/tic.patch" \
        "$here/tic.qsf" "$base/work/tic/"
    (cd "$design" && "$base/fpga/q" "$base/fpga/apply.sh" .)
    (cd "$design" && "$base/fpga/q" "$base/work/tic/apply.sh" .)
fi
# The TIC's device tree nodes go into the base checkout's overlay source: the base's file as
# committed, then ours, afresh on every build.
dtso=$base/fpga/overlay/de25-nano-fabric.dtso.in
git -C "$base" checkout -q -- fpga/overlay/de25-nano-fabric.dtso.in
# The base's comments name JP1's old pins (PINOUT.md moves them): put the new ones in.
sed -i -e 's|JP1 pin 9$|JP1 pin 14|' -e 's|^ \* (PPS in). The PPS output is on pin 7.| * (PPS in). The PPS output is on pin 6.|' \
    -e 's|on JP1: pin 3 SDA, pin 5 SCL.|on JP1: pin 36 SCL, pin 38 SDA.|' \
    -e 's|on JP1: pin 19 MOSI, 21 MISO, 23 SCLK, 24 SS0.|on JP1: pin 33 SCLK, 35 MOSI, 37 MISO, 39 SS0, 40 SS1.|' "$dtso"
[ "$(grep -c -E 'JP1 pin 14$|output is on pin 6\.|pin 36 SCL, pin 38 SDA|39 SS0, 40 SS1' "$dtso")" -eq 4 ] ||
    fail "the base overlay's pin comments did not match"
cat "$here/overlay/tic.dtso" >> "$dtso"
# The base build skips its own apply step (it finds its changes there) and compiles.
"$base/fpga/build.sh"
cp "$base/out/fpga/"* "$out/"
ls -l "$out"
