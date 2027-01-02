#!/bin/bash
# From the unpacked release directory, with the installed driver unloaded.
set -euo pipefail
bdf=$1
id=$(python3 -c 'import json; print(json.load(open("manifest.json"))["image_id"])')
dev=/sys/bus/pci/devices/$bdf
[[ ! -e $dev/driver && ! -d /sys/module/ptp_jclark_mctc_pci ]]
modprobe ptp_jclark_mctc_pci pci_bdf="$bdf" image_id="$id"
trap 'modprobe -r ptp_jclark_mctc_pci' EXIT
temp=$(mktemp -d)
dock() { python3 dock.py "$1" "$bdf" manifest.json "$temp/$2"; }
dock save initial
echo -1.375 >"$dev/channel0/skew"
echo '0.0 0.5 1.0 1.5 2.0 2.5 3.0 3.5 4.0 4.5 5.0 5.5 6.0 6.5' >"$dev/channel7/bin_centers"
echo 10000 >"$dev/channel8/prescaler"
dock save wanted
echo "$bdf" >"$dev/driver/unbind"
echo "$bdf" >/sys/bus/pci/drivers/ptp-jclark-mctc/bind
dock save rebound
cmp "$temp/initial" "$temp/rebound"
sed 's/"image_id": "/&0/' "$temp/wanted" >"$temp/bad"
if dock restore bad 2>"$temp/error"; then exit 1; fi
grep 'different slot or image' "$temp/error"
sed 's/6.0 6.5/6.0 99.5/' "$temp/wanted" >"$temp/bad"
if dock restore bad 2>"$temp/error"; then exit 1; fi
dock save after
cmp "$temp/initial" "$temp/after"
echo 0.125 >"$dev/channel4/skew"
dock restore wanted
dock save restored
cmp "$temp/wanted" "$temp/restored"
dock restore initial
echo 'PASS corrections and rollback'
