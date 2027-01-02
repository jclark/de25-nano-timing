#!/bin/sh
# Build the MCTC's kernel modules as a check, and its DKMS package.
#
# Usage: kernel/build.sh
# Output: build/kernel/ptp_jclark_mctc.ko and ptp_jclark_mctc_core.ko
#         build/kernel/jclark-mctc-dkms_<version>_all.deb
#
# The package holds the driver's source, which dkms on the board compiles for every installed
# kernel that has its headers, and again whenever a kernel or its headers are installed. It
# depends on dkms, gcc, make and linux-headers-de25-nano, the base's package for the headers
# of its newest kernel. The version is in kernel/VERSION.
#
# Before packaging, the modules are compiled against the build tree of de25-nano-debian's kernel
# (its Task K, kernel/build.sh), work/linux-obj, with the compiler that built that kernel; the
# modules are in build/kernel, for loading by hand on a board that runs that kernel.
#
# The base is found as in board/de25-nano/build.sh:
#   BASE        the path of a checkout of de25-nano-debian; or
#   BASE_REPO   its main branch, cloned into build/base (or brought up to
#               date there)
# KDIR in the environment names another kernel build tree instead, for a kernel built
# elsewhere.
#
# Needs what the base's kernel build used: the same compiler on this machine, or else
# Docker, for the base's kernel container.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$(dirname "$here")/build/kernel
fail() { echo "kernel/build.sh: $*" >&2; exit 1; }
[ $# -eq 0 ] || { sed -n '2,25p' "$0"; exit 2; }
BASE_REPO=${BASE_REPO:-https://github.com/jclark/de25-nano-debian}
if [ -z "${BASE:-}" ]; then
    BASE=$(dirname "$here")/build/base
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
obj=$out/obj
rm -rf "$obj"
mkdir -p "$obj"

# The source files of the modules: those tracked in kernel/driver, but not the Makefile, which
# dkms does not use.
sources=$(git -C "$here/driver" ls-files | grep -v -x Makefile)
[ -n "$sources" ] || fail "no source files in $here/driver"

build='make -C "$here/driver" KDIR="$kdir" OUT="$obj"'
# The modules must be compiled by the compiler that compiled the kernel, which the kernel's
# configuration records. Use it if it is on this machine, and the base's kernel container
# otherwise.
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
container() {
    [ -f "$BASE/kernel/Dockerfile" ] || fail "no $BASE/kernel/Dockerfile"
    docker build -q --pull --platform linux/amd64 -t de25-nano-kernel "$(cd "$BASE/kernel" && pwd)" >/dev/null
}
if [ $native = yes ]; then
    here=$here kdir=$kdir obj=$obj ARCH=arm64 CROSS_COMPILE=$cross sh -euc "$build"
else
    echo "kernel/build.sh: building in the base's kernel container (the kernel's compiler, $want, is not on this machine)"
    container
    base=$(cd "$BASE" && pwd)
    docker run --rm --platform linux/amd64 --user "$(id -u):$(id -g)" -e HOME=/tmp -e here="$here" -e kdir="$kdir" -e obj="$obj" \
        -v "$base":"$base" -v "$kdir":"$kdir" -v "$here":"$here":ro -v "$out":"$out" -w "$here" de25-nano-kernel sh -euc "$build"
fi
# Check both modules and the platform autoload path without requiring modinfo.
platform=ptp_jclark_mctc
core=${platform}_core
for module in "$core" "$platform"; do
    strings "$obj/$module.ko" | grep -q "^vermagic=$release " ||
        fail "$module vermagic is not $release"
done
strings "$obj/$platform.ko" | grep -E "^depends=([^,]+,)*$core(,|$)" >/dev/null ||
    fail "$platform does not depend on $core"
strings "$obj/$platform.ko" | grep -Fxq 'alias=of:N*T*Cjclark,mctc' ||
    fail "missing platform alias"
for option in clock:int ref_rate:uint; do
    strings "$obj/$platform.ko" | grep -Fxq "parmtype=$option" ||
        fail "missing platform parameter $option"
done
cp "$obj/$core.ko" "$obj/$platform.ko" "$out/"

# The DKMS package. The DKMS parts of its maintainer scripts follow dh_dkms.
pkg=jclark-mctc-dkms
name=jclark-mctc
root=$out/pkg
src=$root/usr/src/$name-$version
rm -rf "$root"
mkdir -p "$root/DEBIAN" "$src" "$root/usr/share/doc/$pkg"
install -Dm644 "$here/80-ptp-mctc.rules" "$root/usr/lib/udev/rules.d/80-ptp-mctc.rules"
for f in $sources; do cp "$here/driver/$f" "$src/"; done
cat > "$src/dkms.conf" <<EOF
PACKAGE_NAME="$name"
PACKAGE_VERSION="$version"
BUILT_MODULE_NAME[0]="$core"
DEST_MODULE_LOCATION[0]="/updates/dkms"
BUILT_MODULE_NAME[1]="$platform"
DEST_MODULE_LOCATION[1]="/updates/dkms"
AUTOINSTALL="yes"
EOF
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
Architecture: all
Maintainer: James Clark <jjc@jclark.com>
Depends: dkms, gcc, make, linux-headers-de25-nano
Section: kernel
Priority: optional
Description: PTP clock driver for the multi-channel timestamping clock (MCTC), for DKMS
 The source of the platform module $platform and its dependency
 $core. DKMS builds both for each installed kernel with
 headers. The platform module loads when the core image
 de25-nano-core-timing is the one running. A udev rule gives the clock the
 stable name /dev/ptp_mctc.
EOF
cat > "$root/DEBIAN/postinst" <<EOF
#!/bin/sh
set -e
DKMS_NAME=$name
DKMS_PACKAGE_NAME=\$DKMS_NAME-dkms
DKMS_VERSION=$version

postinst_found=0

case "\$1" in
	configure)
		for DKMS_POSTINST in /usr/lib/dkms/common.postinst /usr/share/\$DKMS_PACKAGE_NAME/postinst; do
			if [ -f \$DKMS_POSTINST ]; then
				\$DKMS_POSTINST \$DKMS_NAME \$DKMS_VERSION /usr/share/\$DKMS_PACKAGE_NAME "" \$2
				postinst_found=1
				break
			fi
		done
		if [ "\$postinst_found" -eq 0 ]; then
			echo "ERROR: DKMS version is too old and \$DKMS_PACKAGE_NAME was not"
			echo "built with legacy DKMS support."
			echo "You must either rebuild \$DKMS_PACKAGE_NAME with legacy postinst"
			echo "support or upgrade DKMS to a more current version."
			exit 1
		fi
		if [ -d /run/udev ]; then
			udevadm control --reload || true
			udevadm trigger --settle --subsystem-match=ptp --attr-match='clock_name=jclark MCTC' || true
		fi
	;;
esac
EOF
cat > "$root/DEBIAN/prerm" <<EOF
#!/bin/sh
set -e
DKMS_NAME=$name
DKMS_VERSION=$version

case "\$1" in
    remove|upgrade|deconfigure)
      if [  "\$(dkms status -m \$DKMS_NAME -v \$DKMS_VERSION)" ]; then
         dkms remove -m \$DKMS_NAME -v \$DKMS_VERSION --all
      fi
    ;;
esac
EOF
chmod 755 "$root/DEBIAN/postinst" "$root/DEBIAN/prerm"
chmod -R u=rwX,go=rX "$root"
rm -f "$out"/jclark-mctc-dkms_*.deb "$out"/jclark-mctc-modules-*.deb "$out"/de25-nano-tic-modules-*.deb
if command -v dpkg-deb >/dev/null; then
    dpkg-deb --root-owner-group -b "$root" "$out/${pkg}_${version}_all.deb" >/dev/null
else
    container
    docker run --rm --platform linux/amd64 --user "$(id -u):$(id -g)" -v "$out":"$out" de25-nano-kernel \
        dpkg-deb --root-owner-group -b "$root" "$out/${pkg}_${version}_all.deb" >/dev/null
fi
rm -rf "$root"
ls -l "$out"
