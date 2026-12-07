#!/bin/sh
# Build the timing core image and its package.
#
# Usage: fpga/build.sh
# Output: fpga/out/fpga.rbf                         the core image
#         fpga/out/fpga.dtbo                        its device tree overlay
#         fpga/out/window6.txt                      the sampling instants per channel
#         fpga/out/check.json                       the checks of the compile (check.py)
#         fpga/out/de25-nano-core-timing_<version>_arm64.deb
# The package is made only if check.py passes.
#
# This directory is a design built on de25-nano-debian's base FPGA design: see "Building on
# this design" in that repository's fpga/README.md. Its build does the work (Quartus,
# Altera's design at its tag, the base's changes, then this directory's through
# the base's hooks, compile, overlay). The core image loads on the base's HPS image
# (de25-nano-hps-image-base): the base's build fails if this design changes the SoC's settings.
#
# The base is a checkout of de25-nano-debian:
#   BASE        the path of one (for work against a base that is not released yet); or
#   BASE_REPO   cloned at the tag in BASE_TAG into fpga/work/de25-nano-debian
# It must have out/u-boot/u-boot-spl-dtb.hex (its Task B, u-boot/build.sh): the step that
# splits the compiled design needs it. Docker, and the Quartus image and licence, as the base
# build needs them.
#
# Start again from clean after a source change: rm -rf fpga/work/build
set -eu
here=$(cd "$(dirname "$0")" && pwd)
fail() { echo "timing build.sh: $*" >&2; exit 1; }
[ $# -eq 0 ] || { sed -n '2,25p' "$0"; exit 2; }
BASE_REPO=${BASE_REPO:-https://github.com/jclark/de25-nano-debian}
if [ -z "${BASE:-}" ]; then
    BASE=$here/work/de25-nano-debian
    [ -d "$BASE/.git" ] || git clone -q --depth 1 -b "$(cat "$here/BASE_TAG")" "$BASE_REPO" "$BASE"
fi
[ -x "$BASE/fpga/build.sh" ] && [ -x "$BASE/packages/mkdeb-core" ] || fail "$BASE is not a de25-nano-debian checkout with hooks (v0.3 or later)"
[ -f "$BASE/out/u-boot/u-boot-spl-dtb.hex" ] || fail "no $BASE/out/u-boot/u-boot-spl-dtb.hex: run $BASE/u-boot/build.sh"

WORK=$here/work/build OUT=$here/out "$BASE/fpga/build.sh" "$here"
BASE=$BASE "$here/test-fourphase/window6.sh" > "$here/out/window6.txt"
"$here/check.py" --window6 "$here/out/window6.txt" --json "$here/out/check.json" ||
    fail "the checks failed: see above, and $here/out/check.json"
DESCRIPTION="The timing core: the base core plus a multi-channel timestamping clock (MCTC)
with 21 timestamping channels (16 on the GPIO headers, the timing board's four 10 MHz
inputs, one internal), the counter's and the Ethernet PHC's clocks from a timing board's
TCXO, read by the ptp_jclark_mctc driver, and three more serial ports." \
    "$BASE/packages/mkdeb-core" timing "$(cat "$here/VERSION")" "$here/out" "$here/out"
ls -l "$here/out"
