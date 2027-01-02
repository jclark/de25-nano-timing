#!/usr/bin/env python3
"""Measure 10 MHz inputs and optional simultaneous GPS PPS on an idle Dock."""
import argparse
from contextlib import ExitStack
import fcntl
import json
import os
from pathlib import Path
import re
import select
import statistics
import struct
import time

Q = 1 << 32
SECOND = 10**9 * Q
EVENT = struct.Struct("=qIiII8x")


def summarize(streams, rates, seconds):
    """All timestamps are integer Q32 ns. Subtract before converting to float."""
    result = {}
    for ch, rate in rates.items():
        t = streams[ch]
        # The acquisition window is timed by the host. Allow 0.2% clock
        # difference and one partial period. Check every internal gap below.
        if (len(t)+1)*500 < seconds*rate*499 or len(t) < 4:
            raise ValueError(f"channel {ch} too few samples ({len(t)})")
        delta = [b-a for a, b in zip(t, t[1:])]
        period = statistics.median(delta)
        if abs(period*rate - SECOND) > SECOND/500:
            raise ValueError(f"channel {ch} wrong rate")
        worst = max(abs(dt-period) for dt in delta) / Q
        if worst >= 50:
            raise ValueError(f"channel {ch} interval outlier {worst:.3f} ns")
        result[ch] = dict(count=len(t), worst_ns=worst,
                          period_ns=(t[-1]-t[0])/(len(delta)*Q))
    # Choose the closest first edge, then stride by the exact programmed
    # rate. Re-selecting the nearest edge every second would hide slips.
    ref = next(iter(rates))
    base = streams[ref][::rates[ref]]
    for ch, rate in list(rates.items())[1:]:
        t = streams[ch]
        i = min(range(len(t)), key=lambda k: abs(t[k]-base[0]))
        pairs = list(zip(base, t[i::rate]))
        if len(pairs) < 3:
            raise ValueError("insufficient overlap")
        elapsed = pairs[-1][0] - pairs[0][0]
        scale = (len(pairs)-1)*10**9 / elapsed
        phase = [(b-a)*scale for a, b in pairs]
        result[ch].update(reference=ref, phase_ns=phase,
                          drift_ns_s=(phase[-1]-phase[0])/(len(pairs)-1))
    return result


def capture(dev, rates, seconds, fractional):
    def set_ratio(path, text, restore=None):
        path.write_text(text)
        if restore is not None:
            stack.callback(set_ratio, path, restore)
        if path.read_text().strip() != text:
            raise ValueError(f"{path} readback failed")

    clock, = (dev/"ptp").glob("ptp[0-9]*")
    if ((dev/"driver").resolve().name != "ptp-jclark-mctc" or
            (dev/"skew_source").read_text().strip() != "off" or
            {p.name for p in dev.glob("channel*")} != {f"channel{i}" for i in range(11)}):
        raise ValueError("wrong or busy Dock")
    streams = {ch: [] for ch in rates}
    with ExitStack() as stack:
        fd = os.open("/dev/"+clock.name, os.O_RDWR | os.O_NONBLOCK)
        stack.callback(os.close, fd)

        def enable(ch, flags):
            fcntl.ioctl(fd, 0x40103d0b, struct.pack("=II8x", ch, flags))

        # All channels feed this reader. Probe before draining the queue.
        for ch in range(11):
            skew = dev/f"channel{ch}/skew"
            skew.write_text(skew.read_text())
        for ch, rate in rates.items():
            if ch < 8:
                continue
            path = dev/f"channel{ch}/prescaler"
            old = path.read_text().strip()
            set_ratio(path, str(10000000//rate), old)
        for _ in range(64):
            if not select.select([fd], [], [], 0)[0]:
                break
            if not os.read(fd, 30*EVENT.size):
                raise ValueError("clock removed")
        else:
            raise ValueError("event queue still active")
        for ch in rates:
            enable(ch, 3 | (32 if fractional else 0))
            stack.callback(enable, ch, 0)
        end = time.monotonic() + seconds
        while (left := end-time.monotonic()) > 0:
            if not select.select([fd], [], [], left)[0]:
                break
            data = os.read(fd, 30*EVENT.size)
            if not data:
                raise ValueError("clock removed")
            for sec, ns, frac, ch, flags in EVENT.iter_unpack(data):
                if ch not in streams or ns >= 10**9 or (frac and not fractional):
                    raise ValueError("unexpected event")
                streams[ch].append(sec*SECOND + ns*Q + frac)
    return streams


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bdf")
    parser.add_argument("--pps", type=int, choices=range(8))
    parser.add_argument("--a", type=int, choices=(1, 1000), default=1)
    parser.add_argument("--b", type=int, choices=(1, 1000))
    parser.add_argument("--seconds", type=int, default=10)
    parser.add_argument("--fractional", action="store_true")
    parser.add_argument("--save", type=Path)
    args = parser.parse_args()
    if not re.fullmatch(r"[0-9a-f]{4}:[0-9a-f]{2}:[01][0-9a-f]\.[0-7]", args.bdf):
        parser.error("require a full PCI address")
    if not 5 <= args.seconds <= 3600:
        parser.error("require 5 to 3600 seconds")
    rates = {}
    if args.pps is not None:
        rates[args.pps] = 1
    rates[8] = args.a
    if args.b:
        rates[9] = args.b
    dev = Path("/sys/bus/pci/devices")/args.bdf
    streams = capture(dev, rates, args.seconds, args.fractional)
    if args.save:
        with args.save.open("x") as out:
            json.dump(dict(rates=rates, q32_ns=streams, seconds=args.seconds), out)
    result = summarize(streams, rates, args.seconds)
    if args.pps is not None:
        print("PHC ppm against PPS", (result[args.pps]["period_ns"] - 1e9)/1000)
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
