#!/bin/sh
# Build the MCTC's kernel module for de25-nano-debian's kernel, and its package.
#
# Usage: kernel/build.sh
# Output: kernel/out/ptp_jclark_mctc.ko
#         kernel/out/jclark-mctc-modules-<release>_<version>_arm64.deb
#
# The module is built for exactly one kernel, the one built in a checkout of de25-nano-debian
# (its Task K, kernel/build.sh), against that build's tree, work/linux-obj. The package
# installs it in /lib/modules/<release>/updates and depends on linux-image-<release>. A new
# kernel needs a new build. The version is in kernel/VERSION.
#
# The base is found as in fpga/build.sh:
#   BASE        the path of a checkout of de25-nano-debian; or
#   BASE_REPO   its main branch, cloned into fpga/work/de25-nano-debian (or brought up to
#               date there)
# KDIR in the environment names another kernel build tree instead, for a kernel built
# elsewhere.
#
# Needs what the base's kernel build used: the same compiler on this machine, or else
# Docker, for the base's kernel container.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
fail() { echo "kernel/build.sh: $*" >&2; exit 1; }
[ $# -eq 0 ] || { sed -n '2,21p' "$0"; exit 2; }
BASE_REPO=${BASE_REPO:-https://github.com/jclark/de25-nano-debian}
if [ -z "${BASE:-}" ]; then
    BASE=$here/../fpga/work/de25-nano-debian
    if [ -z "${KDIR:-}" ]; then
        if [ -d "$BASE/.git" ]; then
            git -C "$BASE" fetch -q "$BASE_REPO" main && git -C "$BASE" checkout -q --detach FETCH_HEAD ||
                fail "could not bring $BASE to the base's main: delete it, and it is cloned again"
        else git clone -q -b main "$BASE_REPO" "$BASE"; fi
    fi
fi
kdir=${KDIR:-$BASE/work/linux-obj}
[ -f "$kdir/include/config/kernel.release" ] && [ -f "$kdir/Module.symvers" ] ||
    fail "$kdir is not a built kernel tree: run $BASE/kernel/build.sh"
kdir=$(cd "$kdir" && pwd)
release=$(cat "$kdir/include/config/kernel.release")
version=$(cat "$here/VERSION")
out=$here/out
mkdir -p "$out"

build='make -C "$here/driver" KDIR="$kdir" clean >/dev/null && make -C "$here/driver" KDIR="$kdir"'
# The module must be compiled by the compiler that compiled the kernel, which the kernel's
# configuration records. The base builds its kernel on this machine when the tools are here
# and in its container otherwise: do as it did.
want=$(sed -n 's/^CONFIG_CC_VERSION_TEXT="\(.*\)"$/\1/p' "$kdir/.config")
case $(uname -m) in
    aarch64) cross= ;;
    *) cross=aarch64-linux-gnu- ;;
esac
native=no
if command -v ${cross}gcc >/dev/null && command -v make >/dev/null &&
   [ "$(${cross}gcc --version | head -n 1)" = "$want" ]; then
    native=yes
fi
if [ $native = yes ]; then
    here=$here kdir=$kdir ARCH=arm64 CROSS_COMPILE=$cross sh -euc "$build"
else
    echo "kernel/build.sh: building in the base's kernel container (the kernel's compiler, $want, is not on this machine)"
    [ -f "$BASE/kernel/Dockerfile" ] || fail "no $BASE/kernel/Dockerfile"
    base=$(cd "$BASE" && pwd)
    docker build -q -t de25-nano-kernel "$base/kernel" >/dev/null
    docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -e here="$here" -e kdir="$kdir" \
        -v "$base":"$base" -v "$kdir":"$kdir" -v "$here":"$here" -w "$here" de25-nano-kernel sh -euc "$build"
fi
ko=$here/driver/ptp_jclark_mctc.ko
# The module's version string, read from the file itself (modinfo may not be on this machine).
strings "$ko" | grep -q "^vermagic=$release " || fail "the module's vermagic is not $release"
cp "$ko" "$out/"

pkg=jclark-mctc-modules-$release
root=$out/pkg
rm -rf "$root"
mkdir -p "$root/DEBIAN" "$root/lib/modules/$release/updates" "$root/usr/share/doc/$pkg"
cp "$ko" "$root/lib/modules/$release/updates/"
chmod 644 "$root/lib/modules/$release/updates/ptp_jclark_mctc.ko"
cat > "$root/usr/share/doc/$pkg/copyright" <<EOF
Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/
Source: https://github.com/jclark/de25-nano-timing

Files: *
Copyright: 2026 James Clark
License: GPL-2
 On Debian systems the text of the GNU General Public License version 2 is in
 /usr/share/common-licenses/GPL-2.
EOF
cat > "$root/DEBIAN/control" <<EOF
Package: $pkg
Version: $version
Architecture: arm64
Maintainer: James Clark <jjc@jclark.com>
Depends: linux-image-$release
Provides: jclark-mctc-modules
Conflicts: de25-nano-tic-modules
Replaces: de25-nano-tic-modules
Section: kernel
Priority: optional
Description: PTP clock driver for the multi-channel timestamping clock (MCTC)
 The kernel module ptp_jclark_mctc, built for the kernel $release.
 It is loaded when the core image de25-nano-core-timing is the one running.
EOF
for s in postinst postrm; do
    printf '#!/bin/sh\nset -e\nif [ -d /lib/modules/%s ]; then depmod %s || true; fi\n' "$release" "$release" > "$root/DEBIAN/$s"
    chmod 755 "$root/DEBIAN/$s"
done
rm -f "$out"/jclark-mctc-modules-*.deb "$out"/de25-nano-tic-modules-*.deb
if command -v dpkg-deb >/dev/null; then
    dpkg-deb --root-owner-group -b "$root" "$out/${pkg}_${version}_arm64.deb" >/dev/null
else
    docker run --rm --user "$(id -u):$(id -g)" -v "$out":"$out" de25-nano-kernel \
        dpkg-deb --root-owner-group -b "$root" "$out/${pkg}_${version}_arm64.deb" >/dev/null
fi
rm -rf "$root"
ls -l "$out"
