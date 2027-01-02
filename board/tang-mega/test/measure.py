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


class Loopback:
    """Generate a pulse train and check every rising edge against its target."""

    def __init__(self, channel=9, rate=1):
        self.channel = channel
        self.rate = rate
        self.period = 10**9 // rate

    def start(self, fd):
        self.fd = fd
        self.clock = (~fd << 3) | 3
        self.target = time.clock_gettime_ns(self.clock) + 200000000
        request = struct.pack("=qIIqIIIIqII", *divmod(self.target, 10**9), 0,
                              *divmod(self.period, 10**9), 0, 0, 2, 0, self.period//10, 0)
        fcntl.ioctl(fd, 0x40383d0c, request)  # PTP_PEROUT_REQUEST2

    def stop(self):
        fcntl.ioctl(self.fd, 0x40383d0c, bytes(56))

    def check(self, edges, count):
        if len(edges) != count:
            raise ValueError(f"expected {count} pulses, got {len(edges)}")
        errors = [(t-(self.target+i*self.period)*Q)/Q for i, t in enumerate(edges)]
        if max(map(abs, errors)) > 30:
            raise ValueError("loopback outside 30 ns of target")
        return dict(min_ns=min(errors), max_ns=max(errors), stddev_ns=statistics.pstdev(errors))


def capture(dev, rates, seconds, fractional, loop=None):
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
            ratio = 1 if loop and ch == 9 else 10000000//rate
            set_ratio(path, str(ratio), old)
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

        def collect(end):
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

        if loop:
            # Start at +0.2 s. Stop after the final pulse and continue
            # past the next scheduled edge to check cancellation.
            with ExitStack() as pulse:
                loop.start(fd)
                pulse.callback(loop.stop)
                next_edge = loop.target + seconds*10**9
                deadline = time.monotonic() + seconds*1.01 + 2
                stop = next_edge - loop.period*3//5
                while (left := stop-time.clock_gettime_ns(loop.clock)) > 0:
                    if time.monotonic() > deadline:
                        raise ValueError("PHC timeout")
                    collect(time.monotonic()+min(1, left/1e9))
            collect(time.monotonic()+0.9)
        else:
            collect(time.monotonic()+seconds)
    return streams


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bdf")
    parser.add_argument("--pps", type=int, choices=range(8))
    parser.add_argument("--a", type=int, choices=(1, 1000), default=1)
    second = parser.add_mutually_exclusive_group()
    second.add_argument("--b", type=int, choices=(1, 1000))
    second.add_argument("--loopback", action="store_true",
                        help="drive J13 pin 40 and bypass division on pin 16 for a jumper")
    second.add_argument("--pmod-hz", type=int, choices=(1, 10, 100, 1000),
                        help="OSIDES image only, J9 pin 5 to pin 7")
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
    loop = Loopback() if args.loopback else None
    if args.pmod_hz:
        if args.pps == 1:
            parser.error("J9 loopback already uses channel 1")
        loop = Loopback(1, args.pmod_hz)
    if loop:
        rates[loop.channel] = loop.rate
    dev = Path("/sys/bus/pci/devices")/args.bdf
    if args.pmod_hz and len((dev/"channel1/bin_centers").read_text().split()) != 64:
        parser.error("expected the OSIDES image")
    streams = capture(dev, rates, args.seconds, args.fractional, loop)
    if args.save:
        with args.save.open("x") as out:
            data = dict(rates=rates, q32_ns=streams, seconds=args.seconds)
            if loop:
                data["perout_start_ns"] = loop.target
            json.dump(data, out)
    result = summarize(streams, rates, args.seconds)
    if loop:
        result[loop.channel]["loopback_error"] = loop.check(
            streams[loop.channel], args.seconds*loop.rate)
    if args.pps is not None:
        print("PHC ppm against PPS", (result[args.pps]["period_ns"] - 1e9)/1000)
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
