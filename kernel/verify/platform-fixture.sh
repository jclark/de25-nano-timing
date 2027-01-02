#!/bin/bash
# Add a healthy idle 400 MHz platform clock to a virt DTB in the guest
# test directory. Limit guest Linux to 384 MiB to reserve the page.
set -eu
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
