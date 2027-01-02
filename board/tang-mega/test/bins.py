#!/usr/bin/env python3
"""Measure bin occupancy on the internal lane and validate on a later run."""
import argparse
from collections import Counter
import json
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path("mctc-skew").resolve()))
from skewcal import CalError, ptp
from skewcal.boards import _offline, tang_mega
from skewcal.calfile import skew_q32
from skewcal.measure import Q32


def histogram(device, channel, n):
    # Distinct programmed fractions identify the physical bins even with
    # nonuniform tables. Ties would hide the original bin index.
    centers = device.rows[f"channel{channel}"]["bin_centers"].split()
    phases = [min(65535, (skew_q32(value) * 65536 + 5 * Q32) // (10 * Q32))
              for value in (centers[i] for i in device.board.indices(channel))]
    if len(set(phases)) != len(phases):
        raise CalError("install distinct bin centers before measuring")
    counts = Counter()
    device.prepare()
    device.listen([channel])
    deadline = time.monotonic() + n / 500 + 1
    while counts.total() < n:
        if time.monotonic() > deadline:
            raise CalError("missing signal")
        for ch, stamp in device.read(0.05):
            phase = (stamp % (10 * Q32)) // (10 << 16)
            if ch != channel or phase not in phases:
                raise CalError("unexpected event")
            counts[phase] += 1
            if counts.total() == n:
                break
    device.close()
    return [counts[p] for p in phases]


def centers(counts):
    n, before = sum(counts), 0
    out = []
    for count in counts:
        q = min(10*Q32-1, ((2*before+count) * 10 * Q32 + n) // (2*n))
        out.append(f"{q / Q32:.10f}")
        before += count
    return out


def table(board, channel, counts):
    # Fill unused entries with the next active centre for a monotone row.
    active = dict(zip(board.indices(channel), centers(counts), strict=True))
    value = active[max(active)]
    row = []
    for i in reversed(range(board.bins)):
        value = active.get(i, value)
        row.append(value)
    return row[::-1]


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("bdf")
    p.add_argument("--channel", type=int, default=tang_mega.BOARD.internal, choices=range(11))
    p.add_argument("--samples", type=int, default=16384)
    p.add_argument("--compare-variable", action="store_true",
                   help="train with the varying divider instead of the fixed one")
    args = p.parse_args()
    if not 4096 <= args.samples < 524288:
        p.error("need 4096 to 524287 samples")
    dev = Path("/sys/bus/pci/devices") / args.bdf
    clock, = (dev/"ptp").glob("ptp[0-9]*")
    ptp.MCTC_DEV = "/dev/" + clock.name
    _offline.LIBRARY = Path("mctc-bar.so").resolve()
    tang_mega.CONFIG = Path("dock-test.json")
    tang_mega.CONFIG.write_text(json.dumps(dict(unit="test", manifest=json.loads(
        Path("manifest.json").read_text()))))
    board = tang_mega.configured()
    runs = []
    for name in ["pcie" if args.compare_variable else "pcie-fixed", "pcie-fixed"]:
        with _offline.exclusive(board, name) as device:
            counts = histogram(device, args.channel, args.samples)
        runs.append(counts)
        print(name, counts, "widest ps", round(10000 * max(counts)/args.samples, 2), flush=True)
    distance = sum(abs(a-b) for a, b in zip(*runs))/(2*args.samples)
    print("validation total variation", round(distance, 5))
    if min(map(min, runs)) == 0 or distance > 0.05:
        raise CalError("unstable bin counts")
    print("training centers (ns)", *table(board, args.channel, runs[0]))


if __name__ == "__main__":
    main()
