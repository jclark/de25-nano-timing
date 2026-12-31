"""A pretend board, with the same methods as ptp.Board."""

import bisect
import math
import random
import time

from .layout import INPUTS, INTERNAL
from .measure import Q32


def jitter():
    # Whole picoseconds: these times are too long for a float.
    return round(random.gauss(0, 12))


class SimBoard:
    """A pretend board for --dry-run. The front end says which input its jumper is on."""

    dry_run = True
    build = {"version": "dry-run", "fpga_sha256": "none"}

    def __init__(self):
        rng = random.Random(25)
        self.delay = {ch: 13300 + rng.gauss(0, 90) for ch in INPUTS}
        self.centers = {}
        for ch in (*INPUTS, INTERNAL):
            widths = [rng.uniform(0.7, 1.3) for _ in range(12)]
            scale, at, table = 2500 / sum(widths), 0, []
            for w in widths:
                table.append((at + w * scale, at + w * scale / 2))
                at += w * scale
            self.centers[ch] = table
        self.jumper = None
        self.jumper_since = 0
        self.seat = 0
        self.channels = []
        self.period = 0
        self.last = time.monotonic()

    def plug(self, channel):
        if channel != self.jumper:
            self.jumper, self.jumper_since = channel, time.monotonic()
            self.seat = random.gauss(0, 4)          # no two insertions are alike

    def skew_ps(self, ch):
        return 0.0

    def bins(self, ch):
        return [c / 1000 for _, c in self.centers[ch]]

    def in_use(self):
        return []

    def listen(self, channels):
        self.channels = list(channels)
        self.last = time.monotonic()

    def release(self):
        self.channels = []

    def output(self, period_ns):
        self.period = period_ns

    def rate(self):
        return 1.0

    def _stamp(self, ch, ps):
        tick, phase = divmod(ps, 2500)
        table = self.centers[ch]
        k = min(bisect.bisect_left(table, (phase,)), 11)
        return (int(tick) * 2500 * Q32 + int(table[k][1] * Q32)) // 1000

    def read(self, timeout):
        time.sleep(timeout)
        now, events = time.monotonic(), []
        if self.period and self.channels:
            period = self.period / 1e9
            for n in range(math.ceil(self.last / period), math.ceil(now / period)):
                # The two clocks differ by 3.7 ppm.
                t = n * self.period * 1000 + n * self.period * 37 // 10000
                events.append((INTERNAL, self._stamp(INTERNAL, t + jitter())))
                if self.jumper in self.channels:
                    bounce = n * period - self.jumper_since < 0.5
                    if bounce and random.random() < 0.5:
                        continue
                    d = self.delay[self.jumper] + self.seat
                    events.append((self.jumper, self._stamp(self.jumper, t + round(d) + jitter())))
        self.last = now
        return events

    def close(self):
        pass
