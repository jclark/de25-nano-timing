#!/usr/bin/env python3
"""Exercise the dedicated Dock output through the bound clock's internal lane."""
import collections
import fcntl
import os
from pathlib import Path
import select
import statistics
import struct
import sys
import time

dev = Path("/sys/bus/pci/devices") / sys.argv[1]
source = dev / "skew_source"
clock, = (dev / "ptp").glob("ptp[0-9]*")
event = struct.Struct("=qIiII8x")
fd = os.open("/dev/" + clock.name, os.O_RDWR | os.O_NONBLOCK)


def enable(flags):
    fcntl.ioctl(fd, 0x40103d0b, struct.pack("=II8x", 10, flags))


def capture(mode):
    stamps = []
    while select.select([fd], [], [], 0)[0]:
        os.read(fd, event.size * 30)
    if source.read_text().strip() != "off":
        raise ValueError("source occupied")
    source.write_text(mode)
    try:
        if source.read_text().strip() != mode:
            raise ValueError("source readback")
        enable(7)
        try:
            end = time.monotonic() + 6
            while len(stamps) < 4096:
                if not select.select([fd], [], [], 0.5)[0] or time.monotonic() > end:
                    raise ValueError(f"timeout after {len(stamps)}")
                for sec, ns, frac, ch, flags in event.iter_unpack(os.read(fd, 30 * event.size)):
                    if ch != 10 or frac:
                        raise ValueError("unexpected event")
                    stamps.append(sec * 10**9 + ns)
        finally:
            enable(0)
    finally:
        source.write_text("off")
    delta = [b-a for a, b in zip(stamps, stamps[1:])]
    print(mode, len(stamps), "edges, half-period ns", min(delta),
          statistics.median(delta), max(delta), "rounded phases", sorted(collections.Counter(
              t % 10 for t in stamps).values()), flush=True)
    if min(delta) < 640000 or max(delta) > 665000:
        raise ValueError("missing or spurious edge")


for _ in range(2):
    for mode in ("ring", "fixed"):
        capture(mode)
