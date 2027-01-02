#!/bin/bash
# Run as root with an idle checked SRAM image and compatible wiring.
set -euo pipefail
[[ $# == 2 || ($# == 3 && $3 == --osides) ]]
[[ $1 =~ ^[[:xdigit:]]{4}:[[:xdigit:]]{2}:[[:xdigit:]]{2}\.[0-7]$ ]]
bdf=$1
image_id=$2
[[ $image_id =~ ^[0-9a-f]{32}$ ]]
bins=14
if [[ $# == 3 ]]; then bins=64; fi
profile=("${@:3}")
here=$(cd "$(dirname "$0")" && pwd)
cd "/sys/bus/pci/devices/$bdf"
[[ $(cat vendor) == 0x22c2 && $(cat device) == 0x4d43 ]]
[[ $(cat current_link_width) == 1 && $(cat current_link_speed) == "5.0 GT/s PCIe" ]]
[[ ! -e driver && ! -d /sys/module/ptp_jclark_mctc_core && $(cat enable) == 0 ]]
[[ $(setpci -s "$bdf" COMMAND) == 0000 ]]
registers() (
    [[ ! -e driver && $(setpci -s "$bdf" COMMAND) == 0000 ]]
    setpci -s "$bdf" COMMAND=0002:0002
    trap 'setpci -s "$bdf" COMMAND=0000:0002' EXIT
    "$here/bar" "$1" "${profile[@]}"
)
interrupts() {
    awk -v irq="$irq:" '$1==irq {s=0; for (i=2; $i~/^[0-9]+$/; i++) s+=$i; print s}' /proc/interrupts
}
registers "$image_id"
insmod "$here/ptp_jclark_mctc_core.ko"
trap 'rmmod ptp_jclark_mctc_core' EXIT
insmod "$here/ptp_jclark_mctc_pci.ko" pci_bdf="$bdf" image_id="$image_id"
trap 'rmmod ptp_jclark_mctc_pci; rmmod ptp_jclark_mctc_core' EXIT
[[ $(basename "$(readlink driver)") == ptp-jclark-mctc ]]
vectors=(msi_irqs/*)
[[ ${#vectors[@]} == 1 && -f ${vectors[0]} ]]
irq=${vectors[0]##*/}
clocks=(ptp/ptp*)
[[ ${#clocks[@]} == 1 && $(cat "${clocks[0]}/clock_name") == "jclark MCTC" ]]
ptp=/dev/${clocks[0]##*/}
echo "$bdf $ptp MSI $irq"
for ch in {0..10}; do
    file=channel$ch/bin_centers
    initial=$(cat "$file")
    [[ $(wc -w <<<"$initial") == "$bins" ]]
    values=$(awk -v n=$bins 'BEGIN {for (i=0; i<n; i++) {
        v=sprintf("%.3f", i/(n==64 ? 8 : 2))
        sub(/0+$/, "", v)
        sub(/[.]$/, ".0", v)
        printf "%s%s", i?" ":"", v
    }}')
    echo "$values" >"$file"
    [[ $(cat "$file") == "$values" ]]
    # A partial row must leave the previous row intact.
    if echo '0.0 1.0' >"$file" 2>/dev/null; then exit 1; fi
    [[ $(cat "$file") == "$values" ]]
    echo default >"$file"
    [[ $(cat "$file") == "$initial" ]]
    echo -1.375 >channel"$ch"/skew
    [[ $(cat channel"$ch"/skew) == -1.375 ]]
    echo default >channel"$ch"/skew
done
[[ $(cat channel8/prescaler) == 10000000 && $(cat channel9/prescaler) == 10000000 ]]
for c in 8 9; do
    echo 10000 >channel$c/prescaler
    [[ $(cat channel$c/prescaler) == 10000 ]]
    if echo 0 >channel$c/prescaler 2>/dev/null; then exit 1; fi
done
echo 10000000 >channel9/prescaler
[[ $(cat channel8/prescaler) == 10000 && $(cat channel9/prescaler) == 10000000 ]]
# A rebind resets both the PHC epoch and the table.
echo "$values" >channel0/bin_centers
echo "$bdf" >driver/unbind
echo "$bdf" >/sys/bus/pci/drivers/ptp-jclark-mctc/bind
[[ $(cat channel0/bin_centers) == "$initial" && $(cat channel8/prescaler) == 10000000 ]]
clocks=(ptp/ptp*)
ptp=/dev/${clocks[0]##*/}
vectors=(msi_irqs/*)
irq=${vectors[0]##*/}
first=$(interrupts)
"$here/phc" "$ptp" output
last=$(interrupts)
echo "MSI count $first -> $last"
[[ -n $first && -n $last && $((last-first)) -ge 64 ]]
rmmod ptp_jclark_mctc_pci
rmmod ptp_jclark_mctc_core
trap - EXIT
[[ ! -e driver && ! -e $ptp && $(cat enable) == 0 ]]
registers "$image_id"
[[ $(setpci -s "$bdf" COMMAND) == 0000 ]]
