#!/bin/bash
# Boot the base kernel on virt. Linux uses the first 384 MiB of 512 MiB.
# A page above that limit stands in for a healthy, idle register block.
set -eu
cd "$(dirname "$0")/../.."
base=$(realpath "${BASE:?set BASE to the built de25-nano-debian checkout}")
image=$(realpath "${1:-$base/out/sdimage/de25-nano.img}")
version=$(cat kernel/VERSION)
mkdir -p build/verify/qemu
cd build/verify/qemu
export TMPDIR=$PWD

qemu=(qemu-system-aarch64 -machine virt -cpu cortex-a72 -smp 2 -m 512 -display none -nic none -no-reboot)
"${qemu[@]}" -machine dumpdtb=virt.dtb
node=/mctc@5e000000
fdtput -c virt.dtb "$node"
fdtput -t s virt.dtb "$node" compatible jclark,mctc
fdtput -t x virt.dtb "$node" reg 0 5e000000 0 100
fdtput -t i virt.dtb "$node" interrupts 0 100 4
python3 - <<'PY'
import struct
regs = [0] * 64
regs[:4] = [0x4d435431, 0x800202, 400000000, 0x101]  # two channels, locked and measured
regs[7] = 2  # internal channel 1 for skew
regs[32:34] = [3, 3]  # version 0.3, both idle
with open('regs', 'wb') as f:
    f.write(struct.pack('<64I', *regs))
PY

# Supply init and the package on read-only disks. Only the guest's
# temporary snapshot receives writes. Use the built modules directly.
tar -cf test.tar -C ../../kernel ptp_jclark_mctc.ko ptp_jclark_mctc_core.ko \
    "jclark-mctc-dkms_${version}_all.deb"
cat >guest <<'GUEST'
#!/bin/bash
set -ex
export LC_ALL=C
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
mount -t proc proc /proc
mount -t sysfs sys /sys
mount -t tmpfs tmpfs /run
mkdir -p /run/udev
cd /run
tar xf /dev/vdc
dpkg-deb -x *.deb /
source /usr/src/jclark-mctc-*/dkms.conf
test "$AUTOINSTALL" = yes
test "${#BUILT_MODULE_NAME[@]}" = 2
for n in 0 1; do
    test "${DEST_MODULE_LOCATION[n]}" = /updates/dkms
    install -Dm644 "${BUILT_MODULE_NAME[n]}.ko" \
        "/lib/modules/$(uname -r)${DEST_MODULE_LOCATION[n]}/${BUILT_MODULE_NAME[n]}.ko"
done
depmod -a
/usr/lib/systemd/systemd-udevd --daemon
echo 'options ptp_jclark_mctc clock=0 ref_rate=10' >/etc/modprobe.d/ptp-jclark-mctc.conf
d=/sys/bus/platform/devices/5e000000.mctc
modprobe "$(cat $d/modalias)"
udevadm settle
ls -l /dev/ptp*
test -L /sys/module/ptp_jclark_mctc_core/holders/ptp_jclark_mctc
test -L /dev/ptp_mctc
test "$(cat /sys/module/ptp_jclark_mctc/parameters/ref_rate)" = 10
test "$(cat /sys/module/ptp_jclark_mctc/parameters/clock)" = 0
test "$(cat $d/skew_source)" = off
echo 1.25 > $d/channel0/skew
test "$(cat $d/channel0/skew)" = 1.25
exec 5<>/dev/ptp_mctc
dd bs=32 count=1 <&5 >/dev/null 2>wait.err &
reader=$!
sleep 1
kill -0 $reader
echo 5e000000.mctc >$d/driver/unbind
if wait "$reader"; then exit 1; fi
grep -i "No such device" wait.err
udevadm settle
test ! -L /dev/ptp_mctc
test ! -e $d/channel0/skew
modprobe -r ptp_jclark_mctc
test ! -e /sys/module/ptp_jclark_mctc_core
modprobe ptp_jclark_mctc
udevadm settle
test -L /dev/ptp_mctc
ls -l /dev/ptp*
test "$(cat /sys/module/ptp_jclark_mctc/parameters/ref_rate)" = 10
test "$(cat $d/channel0/skew)" = 0.0
if dd bs=32 count=1 <&5 >/dev/null 2>old.err; then exit 1; fi
grep -i 'No such device' old.err
exec 5>&-
exec 6<>/dev/ptp_mctc
modprobe -r ptp_jclark_mctc
test ! -e /sys/module/ptp_jclark_mctc_core
exec 6>&-
echo 'MCTC lifecycle passed'
echo o >/proc/sysrq-trigger
GUEST
# Present a whole number of sectors to virtio-blk.
truncate -s %512 guest
timeout 60 "${qemu[@]}" -serial stdio -monitor none -dtb virt.dtb \
    -kernel "$base/work/linux-obj/arch/arm64/boot/Image" \
    -append 'root=PARTUUID=de250001-02 rw rootwait console=ttyAMA0 initcall_blacklist=physmap_init mem=384M panic=1 init=/bin/bash -- /dev/vdb' \
    -device loader,file=regs,addr=0x5e000000,force-raw=on \
    -drive if=virtio,file="$image",format=raw,snapshot=on \
    -drive if=virtio,file=guest,format=raw,readonly=on \
    -drive if=virtio,file=test.tar,format=raw,readonly=on >console.log 2>&1 || {
    tail -40 console.log
    exit 1
}
grep '^MCTC lifecycle passed' console.log || { tail -40 console.log; exit 1; }
