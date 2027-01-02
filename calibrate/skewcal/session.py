"""The calibration procedure, independent of any front end."""

import collections
import os
import queue
import socket
import statistics
import threading
import time
import traceback

from . import CalError, calfile
from .measure import (MAX_UNEVEN, Q32, coverage, match, max_shift, paired, problems,
                      ring_period, summarize, unevenness)

RECENT_S = 0.4                  # window for deciding which input the jumper is on
BAD_S = 1.0                     # bad contact for this long is reported
SETTLE_S = 2.0                  # steady signal needed before measuring
COMMANDS = ("start", "stop", "skip", "redo", "accept", "plug")


class Session:
    """The procedure, for any front end.

    A front end calls state() as often as it likes to learn what to show and
    submit() to act. Both can be called from any thread. The thread that
    runs run() owns the device, a ptp.Device or sim.Device.
    """

    def __init__(self, device, pairs, outdir):
        self.device, self.pairs, self.outdir = device, pairs, outdir
        self.board, self.source = device.board, device.source
        self.inputs, self.internal = device.board.inputs, device.board.internal
        # The FPGA's ring runs freely. Other sources have periods to choose from.
        self.periods = device.source.periods
        self.lock = threading.Lock()
        self.commands = queue.Queue()
        self.quit = False
        self.reset()
        self.busy = device.in_use()

    def reset(self):
        self.phase = "setup"            # starting connect measure check done
        self.error = None
        self.notice = None
        self.steps = []
        self.cur = None
        self.previous = None
        self.jumper = None              # input where the signal was last seen
        self.signal = {"status": "none", "channel": None}
        self.settle = 0
        self.bad_since = None
        self.count = 0
        self.file = None
        self.text = None
        self.recent = {}
        self.period = self.periods[0] if self.periods else 2_000_000
        self.first = 0

    # -- commands

    def submit(self, name, arg=None):
        """Carry out one of COMMANDS. Returns None or a message for the user."""
        if name not in COMMANDS:
            return "Unknown command."
        done = queue.Queue()
        self.commands.put((name, arg, done))
        try:
            return done.get(timeout=10)
        except queue.Empty:
            return "The program is not responding."

    def cmd_start(self, channels):
        if self.phase != "setup":
            return "A calibration is already running."
        if (not isinstance(channels, list) or len(set(channels)) != len(channels) or
                any(type(c) is not int or c not in self.inputs for c in channels)):
            return "Bad list of channels."
        if len(channels) < 2:
            return "Choose at least two inputs. Skew is a difference between inputs."
        self.busy = self.device.in_use()
        if self.internal in self.busy:
            return "Another program is using channel %d, which this needs." % self.internal
        if set(channels) & set(self.busy):
            return "Another program is using some of these inputs."
        channels = sorted(channels)
        self.steps = [{"channel": c, "kind": "input", "result": None, "skipped": False}
                      for c in channels]
        self.steps[0]["kind"] = "reference"
        self.steps.append({"channel": channels[0], "kind": "repeat", "result": None,
                           "skipped": False})
        self.error = self.notice = None
        self.phase = "starting"

    def cmd_stop(self, _):
        self.device.close()
        self.reset()
        self.busy = self.device.in_use()

    def cmd_skip(self, _):
        if self.phase not in ("connect", "measure", "check"):
            return "Nothing to skip."
        if self.steps[self.cur]["kind"] == "reference":
            return "The reference input cannot be skipped."
        if self.steps[self.cur]["result"] is None:
            self.steps[self.cur]["skipped"] = True
        self.next_step()

    def cmd_redo(self, i):
        if type(i) is not int or not 0 <= i < len(self.steps):
            return "No such step."
        if self.phase not in ("connect", "check", "done"):
            return "Wait for the measurement to finish."
        if self.phase == "done":
            self.busy = self.device.in_use()
            if self.internal in self.busy or self.steps[i]["channel"] in self.busy:
                return "A channel needed for this measurement is in use."
            self.first = i
            self.phase = "starting"
        else:
            self.go(i)
        self.steps[i]["result"], self.steps[i]["skipped"] = None, False

    def cmd_accept(self, _):
        if self.phase != "check":
            return "Nothing to accept."
        self.steps[self.cur]["result"] = self.pending
        self.next_step()

    def cmd_plug(self, channel):
        if not self.device.dry_run:
            return "Only for a dry run."
        if channel is not None and channel not in self.inputs:
            return "No such input."
        self.device.plug(channel)

    # -- procedure

    def listen(self):
        channels = [c for c in self.inputs if c not in self.busy]
        self.device.listen([self.internal, *channels])
        self.last_ref = time.monotonic()
        self.recent = {c: collections.deque() for c in (self.internal, *channels)}

    def coverage(self, times):
        return coverage(times, self.device.bins(self.internal), self.device.rate(),
                        self.device.tick_ns)

    def collect(self, seconds):
        times, end = [], time.monotonic() + seconds
        while time.monotonic() < end:
            times += [t for ch, t in self.device.read(0.05) if ch == self.internal]
        return times

    def begin(self):
        """Measure the ring rate or choose the output's period."""
        self.device.prepare()
        pin = self.board.source_name(self.source.name)
        if not self.periods:
            self.listen()
            times = self.collect(0.5)
            try:
                self.period = ring_period(times)
            except ValueError as e:
                raise CalError("Channel %d cannot see the ring output on %s. %s" %
                               (self.internal, pin, e))
            self.go(self.first)
            return
        best, seen = None, False
        for period in self.periods:
            self.device.output(period)
            time.sleep(0.05)
            self.listen()
            times = self.collect(1.5)
            seen = seen or len(times) > 100
            c = self.coverage(times) if len(times) > 100 else 100.0
            if best is None or c < best[0]:
                best = c, period
            if c < 0.5:
                break
        if not seen:
            raise CalError("Channel %d does not see the output that should be on %s." %
                           (self.internal, pin))
        if best[0] > 5:
            raise CalError("The %s and the MCTC counter seem to run from the same "
                           "clock, so every edge falls at the same place in the counter's "
                           "tick. Give one of them a different reference." % self.source.clock)
        self.period = best[1]
        self.device.output(self.period)
        self.listen()
        self.go(self.first)

    def go(self, i):
        self.cur, self.phase = i, "connect"
        self.previous = self.jumper       # still being there is no mistake
        self.steady_since = None
        self.settle = 0

    def next_step(self):
        self.notice = None
        for i, s in enumerate(self.steps):
            if s["result"] is None and not s["skipped"]:
                return self.go(i)
        self.device.close()
        self.phase, self.cur = "done", None
        self.save()

    def locate(self):
        """Which inputs see the output's edges, judged over the last moments."""
        ref = self.recent[self.internal]
        if len(ref) < 2:
            return "none", None
        full = RECENT_S * 1e9 / self.period
        good, some = [], []
        for ch, q in self.recent.items():
            if ch == self.internal or not q:
                continue
            n = len(match(ref, q))
            if n > 0.95 * len(ref) and n > 0.8 * full and len(q) <= n + 1:
                good.append(ch)
            elif n > 0.1 * full or len(q) > 0.1 * full:
                some.append(ch)
        if len(good) + len(some) > 1:
            return "several", None
        if good:
            return "steady", good[0]
        return ("unsteady", some[0]) if some else ("none", None)

    def origin(self):
        """The input to move the jumper from, or None if it is not in use yet."""
        return self.jumper if self.cur is not None else None

    def verdict(self):
        """What the signal means for the current step."""
        if self.phase != "connect":
            return None
        status, ch = self.signal["status"], self.signal["channel"]
        if status != "steady":
            return status                       # none, unsteady or several
        if ch == self.steps[self.cur]["channel"]:
            return "right"
        return "still" if ch == self.previous else "wrong"

    def note(self, events):
        for ch, t in events:
            if ch in self.recent:
                self.recent[ch].append(t)
        ref = self.recent[self.internal]
        if ref:
            old = ref[-1] - int(RECENT_S * 1e9) * Q32
            for q in self.recent.values():
                while q and q[0] < old:
                    q.popleft()

    def tick(self):
        if self.phase == "starting":
            return self.begin()
        if self.phase not in ("connect", "measure", "check"):
            time.sleep(0.05)
            return
        events = self.device.read(0.05)
        with self.lock:
            if any(ch == self.internal for ch, _ in events):
                self.last_ref = time.monotonic()
            elif time.monotonic() - self.last_ref > 1.0:
                raise CalError("Channel %d stopped receiving calibration pulses." % self.internal)
            self.note(events)
            status, ch = self.locate()
            # Touching a connector makes the signal come and go. Report bad
            # contact only if it lasts.
            now = time.monotonic()
            if status not in ("unsteady", "several"):
                self.bad_since = None
            elif self.bad_since is None or now - self.bad_since < BAD_S:
                self.bad_since = self.bad_since or now
                status, ch = "none", None
            if len(self.recent[self.internal]) > 0.8 * RECENT_S * 1e9 / self.period:
                self.signal = {"status": status, "channel": ch}
            if status == "steady":
                self.jumper = ch
            if self.phase == "connect":
                self.tick_connect(status, ch)
            elif self.phase == "measure":
                self.tick_measure(events)

    def tick_connect(self, status, ch):
        now = time.monotonic()
        if status != "steady" or ch != self.steps[self.cur]["channel"]:
            self.steady_since, self.settle = None, 0
            return
        if self.steady_since is None:
            self.steady_since = now
        self.settle = min(1, (now - self.steady_since) / SETTLE_S)
        if self.settle == 1:
            self.notice = None
            self.measure()

    def measure(self, retry=0):
        self.phase, self.retry = "measure", retry
        self.listen()
        self.measure_rate = self.device.rate()
        self.ref, self.ext, self.count, self.checked = [], [], 0, 0
        self.last_edge = time.monotonic()

    def tick_measure(self, events):
        ch = self.steps[self.cur]["channel"]
        now = time.monotonic()
        for c, t in events:
            if c == self.internal:
                self.ref.append(t)
            elif c == ch:
                self.ext.append(t)
                self.last_edge = now
        if now - self.last_edge > 0.5:
            self.notice = "The signal was lost during the measurement."
            return self.go(self.cur)
        # The last edge may have been read on one channel only.
        self.count = min(len(self.ref), len(self.ext))
        if max(len(self.ref), len(self.ext)) < self.pairs:
            return
        if self.checked and max(len(self.ref), len(self.ext)) < self.checked + self.pairs // 2:
            return
        pairs = paired(self.ref, self.ext)
        expected = max(len(self.ref), len(self.ext))
        if not self.periods and self.ref:
            # A dropped block of events can leave both channels equally short.
            expected = max(expected, 1 + (self.ref[-1] - self.ref[0]) / Q32 / self.period)
        if len(pairs) < 0.9 * expected:
            self.notice = "Too many edges were missing. Push both sockets fully on."
            return self.go(self.cur)
        if len(pairs) < self.pairs:
            return
        rate = self.device.rate()
        if rate != self.measure_rate:
            raise CalError("PHC rate changed. Stop clock adjustments and repeat calibration.")
        if not self.periods:
            # Only pairs used for the mean count towards phase coverage.
            cover = max(unevenness(times, self.device.bins(c), rate, self.device.tick_ns)
                        for c, times in zip((self.internal, ch), zip(*pairs))) / MAX_UNEVEN
        else:
            cover = self.coverage(self.ref)
        if cover > 1:
            self.checked = max(len(self.ref), len(self.ext))
            if self.count < 3 * self.pairs:
                return
            if self.retry < len(self.periods) - 1:
                k = self.periods.index(self.period)
                self.period = self.periods[(k + 1) % len(self.periods)]
                self.device.output(self.period)
                return self.measure(self.retry + 1)
        diffs = [b - a for a, b in pairs]
        r = summarize(diffs, cover, rate)
        r["skew_in_use"] = self.device.skew_ps(ch)
        r["warnings"] = problems(r, max_shift(self.device.tick_ns, len(self.device.bins(ch))))
        if r["warnings"]:
            self.pending = r
            self.phase = "check"
            return
        self.steps[self.cur]["result"] = r
        self.next_step()

    # -- results

    def results(self):
        """Skew of every measured input. The reference is the mean of its two runs."""
        def delay(step):                # from the internal channel, uncorrected
            return step["result"]["mean"] + step["result"]["skew_in_use"]

        first = self.steps[0]
        if not first["result"]:
            return None
        base = statistics.fmean(delay(s) for s in self.steps if s["kind"] != "input" and s["result"])
        out = {"reference": first["channel"], "channels": [], "repeat": None}
        for i, s in enumerate(self.steps):
            if s["kind"] == "repeat":
                if s["result"]:
                    out["repeat"] = {"step": i, "change": delay(s) - delay(first)}
                continue
            row = {"channel": s["channel"], "step": i, "skipped": s["skipped"]}
            if s["result"]:
                row["skew"] = 0.0 if s is first else delay(s) - base
                row["spread"] = s["result"]["spread"]
                row["warnings"] = s["result"]["warnings"]
            out["channels"].append(row)
        return out

    def save(self):
        now = time.localtime()
        self.text = calfile.render(self.results(), self.device, now)
        name = "mctc-skew-%s%s.txt" % ("dry-run-" if self.device.dry_run else "",
                                       time.strftime("%Y%m%d-%H%M%S", now))
        path = os.path.join(self.outdir, name)
        try:
            with open(path, "x") as f:
                f.write(self.text)
            self.file = {"name": name, "path": path, "error": None}
        except OSError as e:
            self.file = {"name": name, "path": None,
                         "error": "Not saved on the board: %s." % e.strerror}

    def state(self):
        """Everything a front end shows, as plain data. guide.py puts it in words."""
        with self.lock:
            return {
                "source": self.source.name, "pin": self.board.source_name(self.source.name),
                "dry_run": self.device.dry_run, "host": socket.gethostname(),
                "core": self.device.build["version"], "phase": self.phase,
                "error": self.error, "notice": self.notice, "busy": self.busy,
                "steps": [{"channel": s["channel"], "kind": s["kind"],
                           "skipped": s["skipped"], "done": s["result"] is not None}
                          for s in self.steps],
                "current": self.cur, "jumper": self.jumper, "signal": self.signal,
                "from": self.origin(), "verdict": self.verdict(),
                "settle": self.settle, "count": self.count,
                "pairs": self.pairs,
                "sim_jumper": self.device.jumper if self.device.dry_run else None,
                "warnings": self.pending["warnings"] if self.phase == "check" else [],
                "results": self.results() if self.steps else None,
                "file": self.file,
            }

    def run(self):
        try:
            while not self.quit:
                self.obey()
                try:
                    self.tick()
                except CalError as e:
                    self.fail(str(e))
                except Exception as e:
                    traceback.print_exc()
                    self.fail("Internal error: %r" % e)
        finally:
            self.device.close()

    def obey(self):
        while True:
            try:
                name, arg, done = self.commands.get_nowait()
            except queue.Empty:
                return
            try:
                with self.lock:
                    answer = getattr(self, "cmd_" + name)(arg)
            except CalError as e:
                answer = str(e)
            done.put(answer)

    def fail(self, message):
        with self.lock:
            try:
                self.device.close()
            except (CalError, OSError) as e:
                message += " Failed to release the source. Check skew_source. " + str(e)
            self.reset()
            self.error = message
