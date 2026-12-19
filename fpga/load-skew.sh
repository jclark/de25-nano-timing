#!/bin/sh
# Load a timing build's estimates for the twenty header inputs.
set -eu
fail() { echo "load-skew: $*" >&2; exit 1; }
[ "$#" -le 1 ] || fail "usage: load-skew.sh [skew.ns]"
table=${1:-$(dirname "$0")/skew.ns}
root=${MCTC_ROOT:-}
dir=$root/sys/bus/platform/devices/20011000.mctc/skew
[ -d "$dir" ] || fail "missing $dir (requires the MCTC skew interface)"
hash=$(sha256sum < "$root/boot/firmware/fpga.rbf")
# Check the entire file before writing anything. Never execute table contents.
rows=$(LC_ALL=C awk -v hash="${hash%% *}" '
    NR == 1 { if ($0 != "# fpga.rbf sha256 " hash) exit 1; next }
    /^#/ { next }
    NF != 2 || $1 !~ /^[0-9]+$/ || $1 != n+0 || $2 !~ /^-?[0-9]+\.[0-9]+$/ { exit 1 }
    { print n+0, $2; n++ }
    END { if (n != 20) exit 1 }
' "$table") || fail "invalid table or wrong FPGA image: $table"

# A busy channel rejects the write. Restore the preceding inputs on error.
undo=
while read -r ch ns; do
    file=$dir/channel$ch
    if old=$(cat "$file") && printf '%s\n' "$ns" > "$file"; then
        undo="$ch $old
$undo"
    else
        echo "load-skew: failed on channel $ch, restoring previous values" >&2
        while read -r prev value; do
            [ -n "$prev" ] || break
            printf '%s\n' "$value" > "$dir/channel$prev" ||
                echo "load-skew: could not restore channel $prev" >&2
        done <<EOF
$undo
EOF
        exit 1
    fi
done <<EOF
$rows
EOF
