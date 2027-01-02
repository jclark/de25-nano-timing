#!/usr/bin/env python3
"""Read unrounded J13.2 to J8.7 loopback on a checked, idle, unbound OSIDES endpoint."""
from collections import Counter
import ctypes
import fcntl
import mmap
from pathlib import Path
import statistics
import subprocess
import time


def capture(read, write, period, width, pulses):
    def ticks():
        return read(0x20) | (read(0x24) << 32)

    if (read(0xc) & 0x1ff != 0x101 or read(0x6c) & 0x77 or
            read(0x84) != 0x7ff or read(0x18) or read(0x3c)):
        raise ValueError("clock or channels busy")
    write(0x14, 1)
    output = [[], []]
    try:
        write(0x18, 2)
        write(0x3c, 2)
        write(0x78, width)
        write(0x7c, 0)
        target = ticks() + period
        deadline = time.monotonic() + pulses*period/1e8 + 2
        for i in range(pulses):
            if read(0x6c) & 0x15 or ticks()+2000 >= target:
                raise ValueError(f"missed rearm at {i}")
            write(0x70, target & 0xffffffff)
            write(0x74, target >> 32)
            write(0x6c, 3)
            for edge in range(2):
                while not (event := read(0x28)):
                    if time.monotonic() > deadline:
                        raise ValueError("missing edge")
                if event >> 16 != (0x8001 | edge << 14) or event % 1024 != 512:
                    raise ValueError(f"unexpected channel, edge or bin {event:#x}")
                tick = read(0x2c) | (read(0x30) << 32)
                offset = (tick-target-edge*width)*65536 + (event & 0xffff)
                if abs(offset) > 3*65536:
                    raise ValueError("edge outside 30 ns of target")
                output[edge].append(offset)
            target += period
        if read(0x28) or read(0x40) or read(0x88) or read(0xc) & 0x1ff != 0x101:
            raise ValueError("extra events, lost edges or clock fault")
    finally:
        write(0x6c, 0)
        write(0x18, 0)
        write(0x3c, 0)
        read(0xc)
    for name, values in zip(("rise", "fall"), output):
        ps = 10000 / 65536
        errors = [(b-a)*ps for a, b in zip(values, values[1:])]
        print(period, width, name, len(values), "mean ps", statistics.mean(values)*ps,
              "SD ps", statistics.pstdev(values)*ps,
              "offset counts (ps)", dict(Counter(x*ps for x in values)), flush=True)
        print("interval error ps (min, max, RMS)", min(errors), max(errors),
              statistics.mean(x*x for x in errors)**0.5, flush=True)


def main():
    here = Path(__file__).resolve().parent
    lib = ctypes.CDLL(str(here/"mctc-bar.so"))
    lib.dock_read.argtypes = ctypes.c_void_p, ctypes.c_uint32
    lib.dock_write.argtypes = ctypes.c_void_p, ctypes.c_uint32, ctypes.c_uint32
    lib.dock_read.restype = ctypes.c_uint32
    lib.dock_write.restype = None
    with open("resource0", "r+b", buffering=0) as resource:
        fcntl.flock(resource, fcntl.LOCK_EX | fcntl.LOCK_NB)
        subprocess.run([here/"bar", (here/"build-id").read_text().strip(), "--osides"], check=True)
        with mmap.mmap(resource.fileno(), 4096) as mem:
            base = ctypes.c_void_p(ctypes.addressof(ctypes.c_uint32.from_buffer(mem)))
            for period, width, pulses in [(100000000, 10000000, 5), (10000000, 1000000, 50),
                                          (1000000, 100000, 500), (100000, 10000, 5000),
                                          (100001, 10001, 2000)]:
                capture(lambda off: lib.dock_read(base, off),
                        lambda off, v: lib.dock_write(base, off, v), period, width, pulses)


if __name__ == "__main__":
    main()
