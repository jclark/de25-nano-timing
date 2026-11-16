#!/bin/sh
# Build the TIC's kernel module for one kernel, and its package.
#
# Usage: kernel/build.sh KDIR
#   KDIR   the build tree of the kernel the board runs: de25-nano-debian's work/linux-obj, or
#          one made by kernel/prepare.sh
# Output: kernel/out/ptp_de25_tic.ko
#         kernel/out/de25-nano-tic-modules-<release>_<version>_arm64.deb
#
# The module is built for exactly that kernel: the package installs it in
# /lib/modules/<release>/updates and depends on linux-image-<release>. A new kernel needs a
# new build. The version is in kernel/VERSION.
#
# On an x86 machine set ARCH=arm64 and CROSS_COMPILE=aarch64-linux-gnu- in the environment.
# Needs dpkg-deb for the package.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
fail() { echo "kernel/build.sh: $*" >&2; exit 1; }
[ $# -eq 1 ] || { sed -n '2,15p' "$0"; exit 2; }
[ -f "$1/include/config/kernel.release" ] || fail "$1 is not a prepared kernel build tree"
kdir=$(cd "$1" && pwd)
release=$(cat "$kdir/include/config/kernel.release")
version=$(cat "$here/VERSION")
out=$here/out
mkdir -p "$out"

make -C "$here/driver" KDIR="$kdir" clean >/dev/null
make -C "$here/driver" KDIR="$kdir"
ko=$here/driver/ptp_de25_tic.ko
modinfo "$ko" | grep -q "^vermagic: *$release " || fail "the module's vermagic is not $release"
cp "$ko" "$out/"

pkg=de25-nano-tic-modules-$release
root=$out/pkg
rm -rf "$root"
mkdir -p "$root/DEBIAN" "$root/lib/modules/$release/updates" "$root/usr/share/doc/$pkg"
cp "$ko" "$root/lib/modules/$release/updates/"
chmod 644 "$root/lib/modules/$release/updates/ptp_de25_tic.ko"
cat > "$root/usr/share/doc/$pkg/copyright" <<EOF
Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/
Source: https://github.com/jclark/de25-nano-tic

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
Provides: de25-nano-tic-modules
Section: kernel
Priority: optional
Description: PTP clock driver for the DE25-Nano time interval counter
 The kernel module ptp_de25_tic, built for the kernel $release.
 It is loaded when the core image de25-nano-core-tic is the one running.
EOF
for s in postinst postrm; do
    printf '#!/bin/sh\nset -e\nif [ -d /lib/modules/%s ]; then depmod %s || true; fi\n' "$release" "$release" > "$root/DEBIAN/$s"
    chmod 755 "$root/DEBIAN/$s"
done
dpkg-deb --root-owner-group -b "$root" "$out/${pkg}_${version}_arm64.deb" >/dev/null
rm -rf "$root"
ls -l "$out"
