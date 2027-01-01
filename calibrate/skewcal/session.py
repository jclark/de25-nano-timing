"""The calibration procedure, independent of any front end."""

import collections
import os
import queue
import socket
import statistics
import threading
import time
import traceback

from . import CalError, calfile, layout
from .layout import INPUTS, INTERNAL
from .measure import Q32, coverage, match, paired, problems, ring_period, summarize, unevenness, MAX_UNEVEN

# Output periods to choose from. One can keep the edges at the same few places
# within a counter tick, if the two clocks differ by an unlucky amount.
PERIODS_NS = (2_000_000, 1_900_000, 2_130_000, 2_310_000, 1_970_000, 2_070_000)
RECENT_S = 0.4                  # window for deciding which input the jumper is on
BAD_S = 1.0                     # bad contact for this long is reported
SETTLE_S = 2.0                  # steady signal needed before measuring
COMMANDS = ("start", "stop", "skip", "redo", "accept", "plug")


class Session:
    """The procedure, for any front end.

    A front end calls state() as often as it likes to learn what to show and
    submit() to act. Both can be called from any thread. The thread that
    runs run() owns the board.
    """

    def __init__(self, board, pairs, outdir):
        self.ring = board.source != "ethernet"
        self.board, self.pairs, self.outdir = board, pairs, outdir
        self.lock = threading.Lock()
        self.commands = queue.Queue()
        self.quit = False
        self.reset()
        self.busy = board.in_use()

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
        self.period = PERIODS_NS[0]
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
                any(type(c) is not int or c not in INPUTS for c in channels)):
            return "Bad list of channels."
        if len(channels) < 2:
            return "Choose at least two inputs. Skew is a difference between inputs."
        self.busy = self.board.in_use()
        if INTERNAL in self.busy:
            return "Another program is using channel 20, which this needs."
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
        self.board.close()
        self.reset()
        self.busy = self.board.in_use()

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
            self.busy = self.board.in_use()
            if INTERNAL in self.busy or self.steps[i]["channel"] in self.busy:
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
        if not self.board.dry_run:
            return "Only for a dry run."
        if channel is not None and channel not in INPUTS:
            return "No such input."
        self.board.plug(channel)

    # -- procedure

    def listen(self):
        channels = [c for c in INPUTS if c not in self.busy]
        self.board.listen([INTERNAL, *channels])
        self.last_ref = time.monotonic()
        self.recent = {c: collections.deque() for c in (INTERNAL, *channels)}

    def coverage(self, times):
        return coverage(times, self.board.bins(INTERNAL), self.board.rate())

    def collect(self, seconds):
        times, end = [], time.monotonic() + seconds
        while time.monotonic() < end:
            times += [t for ch, t in self.board.read(0.05) if ch == INTERNAL]
        return times

    def begin(self):
        """Measure the ring rate or choose an Ethernet period."""
        self.board.prepare()
        if self.ring:
            self.listen()
            times = self.collect(0.5)
            try:
                self.period = ring_period(times)
            except ValueError as e:
                raise CalError("Channel 20 cannot see the ring output on JP2 pin 40. " + str(e))
            self.go(self.first)
            return
        best, seen = None, False
        for period in PERIODS_NS:
            self.board.output(period)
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
            raise CalError("Channel 20 does not see the output that should be on JP1 pin 6.")
        if best[0] > 5:
            raise CalError("The Ethernet PHC and the MCTC counter seem to run from the same "
                           "clock, so every edge falls at the same place in the counter's "
                           "tick. Give one of them a different reference.")
        self.period = best[1]
        self.board.output(self.period)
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
        self.board.close()
        self.phase, self.cur = "done", None
        self.save()

    def locate(self):
        """Which inputs see the output's edges, judged over the last moments."""
        ref = self.recent[INTERNAL]
        if len(ref) < 2:
            return "none", None
        full = RECENT_S * 1e9 / self.period
        good, some = [], []
        for ch, q in self.recent.items():
            if ch == INTERNAL or not q:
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
        ref = self.recent[INTERNAL]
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
        events = self.board.read(0.05)
        with self.lock:
            if any(ch == INTERNAL for ch, _ in events):
                self.last_ref = time.monotonic()
            elif time.monotonic() - self.last_ref > 1.0:
                raise CalError("Channel 20 stopped receiving calibration pulses.")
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
            if len(self.recent[INTERNAL]) > 0.8 * RECENT_S * 1e9 / self.period:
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
        self.ref, self.ext, self.count, self.checked = [], [], 0, 0
        self.last_edge = time.monotonic()

    def tick_measure(self, events):
        ch = self.steps[self.cur]["channel"]
        now = time.monotonic()
        for c, t in events:
            if c == INTERNAL:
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
        if self.ring and self.ref:
            # A dropped block of events can leave both channels equally short.
            expected = max(expected, 1 + (self.ref[-1] - self.ref[0]) / Q32 / self.period)
        if len(pairs) < 0.9 * expected:
            self.notice = "Too many edges were missing. Push both sockets fully on."
            return self.go(self.cur)
        if len(pairs) < self.pairs:
            return
        if self.ring:
            rate = self.board.rate()
            # Only pairs used for the mean count towards phase coverage.
            cover = max(unevenness(times, self.board.bins(c), rate)
                        for c, times in zip((INTERNAL, ch), zip(*pairs))) / MAX_UNEVEN
        else:
            cover = self.coverage(self.ref)
        if cover > 1:
            self.checked = max(len(self.ref), len(self.ext))
            if self.count < 3 * self.pairs:
                return
            if not self.ring and self.retry < len(PERIODS_NS) - 1:
                k = PERIODS_NS.index(self.period)
                self.period = PERIODS_NS[(k + 1) % len(PERIODS_NS)]
                self.board.output(self.period)
                return self.measure(self.retry + 1)
        diffs = [b - a for a, b in pairs]
        r = summarize(diffs, cover)
        r["skew_in_use"] = self.board.skew_ps(ch)
        r["warnings"] = problems(r)
        if r["warnings"]:
            self.pending = r
            self.phase = "check"
            return
        self.steps[self.cur]["result"] = r
        self.next_step()

    # -- results

    def results(self):
        """Skew of every measured input. The reference is the mean of its two runs."""
        def delay(step):                # from channel 20, with no correction applied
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
        self.text = calfile.render(self.results(), self.board, now)
        name = "mctc-skew-%s%s.txt" % ("dry-run-" if self.board.dry_run else "",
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
                "source": self.board.source, "pin": layout.source_name(self.board.source),
                "dry_run": self.board.dry_run, "host": socket.gethostname(),
                "core": self.board.build["version"], "phase": self.phase,
                "error": self.error, "notice": self.notice, "busy": self.busy,
                "steps": [{"channel": s["channel"], "kind": s["kind"],
                           "skipped": s["skipped"], "done": s["result"] is not None}
                          for s in self.steps],
                "current": self.cur, "jumper": self.jumper, "signal": self.signal,
                "from": self.origin(), "verdict": self.verdict(),
                "settle": self.settle, "count": self.count,
                "pairs": self.pairs,
                "sim_jumper": self.board.jumper if self.board.dry_run else None,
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
            self.board.close()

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
                self.board.close()
            except (CalError, OSError) as e:
                message += " Failed to release the source. Check skew_source. " + str(e)
            self.reset()
            self.error = message
