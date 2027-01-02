#!/bin/bash
# Boot an isolated arm64 guest with a synthetic vfio-user PCI endpoint.
set -euo pipefail
cd "$(dirname "$0")"/../../..
[[ $# == 2 || $# == 3 ]] || { echo 'usage: run.sh Image pci-modules [platform-modules]' >&2; exit 2; }
image=$(realpath "$1")
modules=$(realpath "$2")
platform=
if [[ $# -eq 3 ]]; then platform=$(realpath "$3"); fi
src=$PWD/kernel/verify/pci
mkdir -p build/verify
cd "$(mktemp -d build/verify/pci.XXXXXXXX)"
echo "$PWD"
mkdir -p ram/dev ram/sys
cp "$modules/ptp_jclark_mctc_core.ko" ram/core.ko
cp "$modules/ptp_jclark_mctc_pci.ko" ram/pci.ko
machine=( -machine virt,gic-version=3 -cpu cortex-a72 -smp 2 -m 512 -display none -nic none -no-reboot )
extra=()
flags=()
reserve=
if [[ -n $platform ]]; then
    cp "$platform/ptp_jclark_mctc.ko" ram/platform.ko
    qemu-system-aarch64 "${machine[@]}" -machine dumpdtb=virt.dtb
    bash "$src/../platform-fixture.sh"
    extra=(-dtb virt.dtb -device loader,file=regs,addr=0x5e000000,force-raw=on)
    flags=(-DWITH_PLATFORM)
    reserve=mem=384M
fi
aarch64-linux-gnu-gcc "${flags[@]}" -Wall -Werror -fno-stack-protector -ffreestanding -nostdlib -static -O2 \
    "$src/init.c" -o ram/init
(cd ram && find . | cpio -o -H newc) >initrd
python3 -u "$src/device.py" >device.log 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
for i in {1..100}; do [[ -S device.sock ]] && break; sleep 0.02; done
timeout 25 qemu-system-aarch64 "${machine[@]}" "${extra[@]}" -serial stdio -monitor none -kernel "$image" \
    -initrd initrd -append "console=ttyAMA0 initcall_blacklist=physmap_init panic=1 $reserve" \
    -device '{"driver":"vfio-user-pci","socket":{"type":"unix","path":"device.sock"},"addr":"03.0"}' \
    >guest.log 2>&1 || { tail -20 guest.log; exit 1; }
grep '^PASS fractional PCI' guest.log || { tail -20 guest.log; exit 1; }
if [[ -n $platform ]]; then grep '^PASS shared platform and PCI core' guest.log; fi
