#!/usr/bin/env python3
"""Read simultaneous unrounded intervals on an idle Dock with 10 MHz on pin 38."""
import argparse
import json
from collections import Counter
from pathlib import Path
import statistics
import sys
import time

sys.path.insert(0, str(Path("mctc-skew").resolve()))
from skewcal import ptp
from skewcal.boards import _offline, tang_mega
from skewcal.measure import Q32


def report(ch, stamps, nominal):
    intervals = [(b-a)/Q32 for a, b in zip(stamps, stamps[1:])]
    mean = statistics.mean(intervals)
    print(ch, len(intervals), "intervals, mean ns", mean, "SD ps",
          statistics.pstdev(intervals)*1000, "range ns", min(intervals), max(intervals))
    # FIFO timestamps on both channels share an integer tick origin.
    counts = Counter((v // (10 * Q32)) % 4 for v in stamps)
    print(ch, "tick modulo 4 counts", [counts[i] for i in range(4)],
          "estimated widths ns (uniform phase only)",
          [round(40 * counts[i] / len(stamps), 3) for i in range(4)])
    if ch == 8:
        spans = [(b-a)/Q32 for a, b in zip(stamps[::4], stamps[4::4])]
        print("4 ms nonoverlapping spans", len(spans), "SD ps",
              statistics.pstdev(spans)*1000)
    if abs(mean-nominal) > nominal/500 or max(abs(v-mean) for v in intervals) >= 50:
        raise ValueError("wrong rate or interval outlier")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bdf")
    parser.add_argument("--save", required=True, type=Path)
    args = parser.parse_args()
    dev = Path("/sys/bus/pci/devices") / args.bdf
    clock, = (dev/"ptp").glob("ptp[0-9]*")
    ptp.MCTC_DEV = "/dev/" + clock.name
    _offline.LIBRARY = Path("mctc-bar.so").resolve()
    tang_mega.CONFIG = Path("dock-test.json")
    tang_mega.CONFIG.write_text(json.dumps(dict(unit="test", manifest=json.loads(
        Path("manifest.json").read_text()))))
    streams = {8: [], 10: []}
    with args.save.open("x") as out:
        with _offline.exclusive(tang_mega.configured(), "pcie-fixed", measurement=True) as device:
            device.prepare()
            device.listen(streams)
            deadline = time.monotonic()+25
            while min(map(len, streams.values())) < 10001:
                if time.monotonic() >= deadline:
                    raise ValueError("missing signal")
                for ch, stamp in device.read(0.05):
                    streams[ch].append(stamp)
            device.losses()
        json.dump(dict(q32_ns=streams, rows=device.rows, build=device.build), out)
    report(8, streams[8], 1000000)
    report(10, streams[10], 1310720)


if __name__ == "__main__":
    main()
