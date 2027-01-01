#!/bin/sh
# Build the timing core image and its package.
#
# Usage: board/de25-nano/build.sh
# Output: build/fpga/fpga.rbf                         the core image
#         build/fpga/fpga.dtbo                        its device tree overlay
#         build/fpga/window6.txt                      the sampling instants per channel
#         build/fpga/doc/build-info.json              the build, its pins and timing estimates
#         build/fpga/check.json                       the checks of the compile (check.py)
#         build/fpga/de25-nano-core-timing_<version>_arm64.deb
# The package is made only if check.py passes.
#
# This directory is a design built on de25-nano-debian's base FPGA design: see "Building on
# this design" in that repository's fpga/README.md. Its build does the work (Quartus,
# Altera's design at its tag, the base's changes, then this directory's through
# the base's hooks, compile, overlay). The core image loads on the base's HPS image
# (de25-nano-hps-image-base): the base's build fails if this design changes the SoC's settings.
#
# The base is a checkout of de25-nano-debian:
#   BASE        the path of one, on its main branch; or
#   BASE_REPO   its main branch, cloned into build/base (or brought up to
#               date there)
# It must have out/u-boot/u-boot-spl-dtb.hex (its Task B, u-boot/build.sh): the step that
# splits the compiled design needs it. Docker, and the Quartus image and licence, as the base
# build needs them.
#
# Start again from clean after a source change: rm -rf build/quartus
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
build=$root/build out=$build/fpga core=$build/core
fail() { echo "timing build.sh: $*" >&2; exit 1; }
[ $# -eq 0 ] || { sed -n '2,26p' "$0"; exit 2; }
BASE_REPO=${BASE_REPO:-https://github.com/jclark/de25-nano-debian}
if [ -z "${BASE:-}" ]; then
    BASE=$build/base
    if [ -d "$BASE/.git" ]; then
        git -C "$BASE" fetch -q "$BASE_REPO" main && git -C "$BASE" checkout -q --detach FETCH_HEAD ||
            fail "could not bring $BASE to the base's main: delete it, and it is cloned again"
    else git clone -q -b main "$BASE_REPO" "$BASE"; fi
fi
[ -x "$BASE/fpga/build.sh" ] && [ -x "$BASE/packages/mkdeb-core" ] || fail "$BASE is not a de25-nano-debian checkout with hooks"
[ -f "$BASE/out/u-boot/u-boot-spl-dtb.hex" ] || fail "no $BASE/out/u-boot/u-boot-spl-dtb.hex: run $BASE/u-boot/build.sh"

export PYTHONDONTWRITEBYTECODE=1
# The base takes a derived design from one directory, with its RTL in src/.
rm -rf "$core"
mkdir -p "$core"
for f in core.conf platform-designer.txt assignments.qsf ext tcl constraints overlay; do
    cp -R "$here/$f" "$core/"
done
cp -R "$root/fpga/src" "$core/"
WORK=$build/quartus OUT=$out "$BASE/fpga/build.sh" "$core"
BASE=$BASE "$here/test-fourphase/window6.sh" > "$out/window6.txt"
"$here/check.py" --window6 "$out/window6.txt" --json "$out/check.json" ||
    fail "the checks failed: see above, and $out/check.json"
mkdir -p "$out/doc"
"$here/build-info.py" "$build/quartus/agilex5-ed-hps-baseline/terasic-de25-nano-devkit/baseline-a55" \
    "$out/fpga.rbf" > "$out/doc/build-info.json"
DESCRIPTION="The timing core: the base core plus a multi-channel timestamping clock (MCTC)
with 21 timestamping channels (16 inputs and four 10 MHz inputs on the GPIO headers, one
internal) and a periodic output, its counter's clock from the board's oscillator or a
10 MHz input, read by the ptp_jclark_mctc driver, and three more serial ports." \
    "$BASE/packages/mkdeb-core" timing "$(cat "$here/VERSION")" "$out" "$out"
ls -l "$out"
