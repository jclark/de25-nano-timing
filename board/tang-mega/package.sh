#!/bin/bash
# Assemble a local release from an already checked fit. Never program the board.
set -euo pipefail
[[ $# == 1 || ($# == 2 && $2 == --osides) ]] || { echo 'usage: package.sh PROJECT [--osides]' >&2; exit 2; }
project=$(realpath "$1")
cd "$(dirname "$0")"/../..
[[ -f "$project/manifest.json" ]]
python3 -B board/tang-mega/check.py "$project" "${@:2}"
out=$(mktemp -d "$PWD/build/tang-mega/138c/release.XXXXXXXX")
name=jclark-mctc-pci
pkg=$name-dkms
version=$(cat kernel/VERSION)${REVISION:--1}
[[ $version =~ ^[0-9.]+-[0-9]+$ ]]
root=$out/pkg
src=$root/usr/src/$name-$version
mkdir -p "$root/DEBIAN" "$src" "$root/usr/share/doc/$pkg"
cp kernel/driver/{mctc_*.h,mctc_main.c,mctc_pci.c} "$src/"
{ echo 'MCTC_PCI := y'; cat kernel/driver/Kbuild; } >"$src/Kbuild"
install -Dm644 kernel/80-ptp-mctc.rules "$root/usr/lib/udev/rules.d/80-ptp-mctc.rules"
cat >"$src/dkms.conf" <<EOF
PACKAGE_NAME="$name"
PACKAGE_VERSION="$version"
BUILT_MODULE_NAME[0]="ptp_jclark_mctc_core"
DEST_MODULE_LOCATION[0]="/updates/dkms"
BUILT_MODULE_NAME[1]="ptp_jclark_mctc_pci"
DEST_MODULE_LOCATION[1]="/updates/dkms"
AUTOINSTALL="yes"
EOF
cat >"$root/usr/share/doc/$pkg/copyright" <<EOF
Copyright 2026 James Clark
GPL-2.0-only. See /usr/share/common-licenses/GPL-2.
EOF
cat >"$root/DEBIAN/control" <<EOF
Package: $pkg
Version: $version
Architecture: all
Maintainer: James Clark <jjc@jclark.com>
Depends: dkms, gcc, make, udev
Conflicts: jclark-mctc-dkms
Section: kernel
Priority: optional
Description: PCI attachment and common clock for MCTC
 DKMS builds both modules for kernels with matching headers.
 The PCI module requires explicit selection of a checked FPGA build.
EOF
cat >"$root/DEBIAN/postinst" <<EOF
#!/bin/sh
set -e
if [ "\$1" = configure ]; then
    /usr/lib/dkms/common.postinst $name $version /usr/share/$pkg "" "\$2"
    if [ -d /run/udev ]; then udevadm control --reload; fi
fi
EOF
cat >"$root/DEBIAN/prerm" <<EOF
#!/bin/sh
set -e
case "\$1" in
    remove|upgrade|deconfigure)
        if [ -d /sys/module/ptp_jclark_mctc_pci ]; then
            echo "Unload ptp_jclark_mctc_pci and its core first" >&2
            exit 1
        fi
        if [ -n "\$(dkms status -m $name -v $version)" ]; then
            dkms remove -m $name -v $version --all
        fi ;;
esac
EOF
chmod 755 "$root/DEBIAN/"{postinst,prerm}
chmod -R u=rwX,go=rX "$root"
release=$out/mctc-138c
mkdir "$release"
dpkg-deb --root-owner-group -b "$root" "$release/${pkg}_${version}_all.deb"
cp "$project"/{manifest.json,impl/pnr/pcie_dma_demo.fs} "$release/"
cp board/tang-mega/README.md "$release/"
if [[ $# == 2 ]]; then
    mkdir "$release/osides"
    cp board/tang-mega/osides/{README.md,loop_ticks.py} "$release/osides/"
fi
cp board/tang-mega/calibrate/_dock.py "$release/dock.py"
cp board/tang-mega/calibrate/bar.c "$release/"
cp board/tang-mega/test/{measure.py,intervals.py,phc.c,bins.py,pairs.py,offline.py,restore.sh,source.py} "$release/"
calibrate/build.sh
cp build/calibrate/mctc-skew "$release/"
cd "$release"
"$LITEX_PYTHON" - <<'PY'
import hashlib, importlib.metadata, json, pathlib
p = pathlib.Path
if hashlib.sha256(p('pcie_dma_demo.fs').read_bytes()).hexdigest() != json.loads(p('manifest.json').read_text())['sha256']:
    raise SystemExit('image changed while packaging')
for name in ('litex', 'litepcie', 'migen'):
    dist = importlib.metadata.distribution(name)
    license, = [f.locate() for f in dist.files if f.name == 'LICENSE']
    p(name + '.LICENSE').write_bytes(license.read_bytes())
PY
find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum >SHA256SUMS
cd ..
tar -czf mctc-138c.tar.gz mctc-138c
sha256sum "$out/mctc-138c.tar.gz"
