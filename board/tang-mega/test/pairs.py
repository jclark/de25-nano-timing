#!/usr/bin/env python3
"""Capture an independent square wave and compare all pairs on held-out data."""
import argparse
import itertools
import json
import math
from pathlib import Path
import statistics
import sys
import time
import uuid


def frames(events, channels, half_ns):
    # The two mask writes can straddle an edge. Ignore the first group.
    group = {}
    start = None
    for ch, falling, stamp in events:
        if ch not in channels:
            raise ValueError("unexpected channel")
        if start is None or stamp - start > half_ns * 0.1:
            if start is not None:
                if polarity == falling or abs(stamp-start-half_ns) > half_ns * 0.1:
                    raise ValueError("missing edge or wrong period")
                if not first:
                    if group.keys() != set(channels):
                        raise ValueError("incomplete edge")
                    yield polarity, [group[c] for c in channels]
            first = start is None
            polarity, start, group = falling, stamp, {}
        if falling != polarity or ch in group or abs(stamp-start) > half_ns * 0.1:
            raise ValueError("misaligned or duplicate edge")
        group[ch] = stamp


def capture(args):
    sys.path.insert(0, str(Path("mctc-skew").resolve()))
    from skewcal import ptp
    from skewcal.boards import _offline, tang_mega
    from skewcal.calfile import skew_q32
    from skewcal.measure import Q32
    dev = Path("/sys/bus/pci/devices") / args.bdf
    clock, = (dev/"ptp").glob("ptp[0-9]*")
    ptp.MCTC_DEV = "/dev/" + clock.name
    _offline.LIBRARY = Path("mctc-bar.so").resolve()
    if args.config:
        tang_mega.CONFIG = args.config
    board = tang_mega.configured()
    channels = [board.internal] if args.internal else list(range(8))
    half_ns = 655360 if args.internal else 5e8 / args.hz
    with _offline.exclusive(board, "pcie-fixed") as device:
        rows = [device.rows[f"channel{i}"] for i in channels]
        skew = [skew_q32(row["skew"])/Q32 for row in rows]
        if args.internal:
            device.prepare()
        device.listen(channels, both=True)
        deadline = time.monotonic() + 2 + args.cycles * half_ns * 3e-9

        def events():
            while time.monotonic() < deadline:
                for ch, fall, stamp in device.read_edges(0.05):
                    yield ch, fall, stamp/Q32
            raise TimeoutError("missing stimulus")

        groups = list(itertools.islice(frames(events(), channels, half_ns), 2*args.cycles))
        device.losses()
        device.healthy()
        result = dict(build=device.build, rows=rows, channels=channels, skew=skew,
                      half_ns=half_ns, run=uuid.uuid4().hex, groups=groups)
    with args.file.open("x") as f:
        json.dump(result, f)
    print(len(groups), "complete edges on", channels, "half-period ns", half_ns)


def compare(train, test):
    if train["run"] == test["run"] or train["groups"] == test["groups"]:
        raise ValueError("need independent captures")
    for key in ("build", "rows", "channels", "skew", "half_ns"):
        if train[key] != test[key]:
            raise ValueError("mismatched " + key)
    if test["channels"] != list(range(8)):
        raise ValueError("need the external split signal")
    print("pair edge train_ps applied_mean_ps applied_rms_ps residual_rms_ps p99_ps max_ps drift_ps")
    worst = 0
    for a, b in itertools.combinations(range(8), 2):
        skew = test["skew"][b] - test["skew"][a]
        for fall in (False, True):
            def delays(run):
                return [1000 * (t[b]-t[a]) for f, t in run["groups"] if f == fall]
            offset = statistics.mean(delays(train))
            raw = delays(test)
            applied = [d - 1000*skew for d in raw]
            residual = [d - offset for d in raw]
            tail = sorted(map(abs, residual))
            n = len(tail)
            drift = statistics.mean(raw[n//2:]) - statistics.mean(raw[:n//2])
            rms = math.sqrt(statistics.mean(x*x for x in residual))
            worst = max(worst, rms)
            row = (offset, statistics.mean(applied), math.sqrt(statistics.mean(x*x for x in applied)),
                   rms, tail[math.ceil(.99*n)-1], tail[-1], drift)
            print(f"{a}-{b}", "fall" if fall else "rise", *(f"{x:.1f}" for x in row))
    print("worst residual RMS ps", round(worst, 1))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(required=True)
    take = modes.add_parser("capture")
    take.add_argument("bdf")
    take.add_argument("file", type=Path)
    take.add_argument("--config", type=Path)
    take.add_argument("--hz", type=float, default=997)
    take.add_argument("--cycles", type=int, default=4096)
    take.add_argument("--internal", action="store_true", help="reader check on channel 10 alone")
    check = modes.add_parser("compare")
    check.add_argument("train", type=Path)
    check.add_argument("test", type=Path)
    args = parser.parse_args()
    if hasattr(args, "test"):
        compare(json.loads(args.train.read_text()), json.loads(args.test.read_text()))
    elif not 1 <= args.hz <= 100000 or not 16 <= args.cycles <= 65536:
        parser.error("require 1–100000 Hz and 16–65536 cycles")
    else:
        capture(args)


if __name__ == "__main__":
    main()
