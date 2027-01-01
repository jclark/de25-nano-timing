#!/usr/bin/env python3
"""Tests with the simulated board and no front end: python3 test_skew.py"""

import argparse
import os
import random
import re
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

from skewcal import CalError, calfile, guide, layout, ptp, sim
from skewcal.measure import Q32
from skewcal.session import Session

WIRING = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "board", "de25-nano", "doc", "wiring.md")


class Procedure(unittest.TestCase):
    def setUp(self):
        random.seed(25)
        self.dir = tempfile.TemporaryDirectory()
        self.board = sim.SimBoard()
        self.session = Session(self.board, 1000, self.dir.name)
        self.worker = threading.Thread(target=self.session.run)
        self.worker.start()

    def tearDown(self):
        self.session.quit = True
        self.worker.join()
        self.dir.cleanup()

    def wait(self, test, seconds=20):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            state = self.session.state()
            if test(state):
                return state
            time.sleep(0.02)
        self.fail("still %s, %s" % (state["phase"], guide.describe(state)))

    def at_step(self, i):
        return self.wait(lambda s: s["phase"] == "connect" and s["current"] == i)

    def test_calibration(self):
        self.assertIsNone(self.session.submit("start", [0, 1, 9]))
        self.at_step(0)
        self.session.submit("plug", 0)
        self.at_step(1)

        self.session.submit("plug", 2)
        state = self.wait(lambda s: s["verdict"] == "wrong")
        self.assertEqual(guide.describe(state)["title"], "Move the end on JP1 pin 18 to pin 16")

        self.session.submit("plug", 1)
        self.wait(lambda s: s["phase"] == "measure")
        self.session.submit("plug", None)               # pulled off too early
        state = self.wait(lambda s: s["phase"] == "connect")
        self.assertEqual(state["current"], 1)
        self.assertIn("lost", state["notice"])
        self.session.submit("plug", 1)
        self.at_step(2)
        self.session.submit("plug", 9)
        self.assertEqual(self.at_step(3)["steps"][3]["kind"], "repeat")
        self.session.submit("plug", 0)
        state = self.wait(lambda s: s["phase"] == "done")

        for row in state["results"]["channels"]:
            true = self.board.delay[row["channel"]] - self.board.delay[0]
            self.assertAlmostEqual(row["skew"], true, delta=20)
        with open(state["file"]["path"]) as f:
            head, skew = calfile.parse(f.read())
        self.assertEqual(sorted(skew), [0, 1, 9])
        self.assertEqual(head["reference"], "channel0")
        self.assertEqual(head["source"], "ring")
        self.assertFalse(self.board.period)
        with self.assertRaises(CalError):               # invented numbers
            calfile.load(argparse.Namespace(file=state["file"]["path"], force=True))
        self.assertIsNone(self.session.submit("redo", 1))
        self.at_step(1)
        self.assertTrue(self.board.period)
        self.assertIsNone(self.session.submit("stop"))
        self.assertFalse(self.board.period or self.board.channels)

    def test_stopped_ring(self):
        self.session.submit("start", [0, 1])
        self.at_step(0)
        self.board.stopped = True
        self.assertIn("stopped", self.wait(lambda s: s["error"])["error"])
        self.assertFalse(self.board.period or self.board.channels)
        self.session.submit("start", [0, 1])
        self.assertIn("Too few edges", self.wait(lambda s: s["error"])["error"])
        self.assertFalse(self.board.period or self.board.channels)

    def test_refusals(self):
        for bad in ([0], [0, 0], [0, 16], [0, True], "01", None):
            self.assertIsNotNone(self.session.submit("start", bad), bad)
        self.assertIsNotNone(self.session.submit("run"))


class Data(unittest.TestCase):
    @patch("skewcal.ptp.read_build", return_value={})
    def test_source_discovery(self, _):
        def device(path, flags):
            if path.endswith("/skew_source") and legacy:
                raise FileNotFoundError
            return 5
        for legacy in (False, True):
            with patch("os.open", side_effect=device) as opened:
                board = ptp.Board()
                self.assertEqual(board.source, "ethernet" if legacy else "ring")
                self.assertEqual(any(c.args[0] == ptp.EMAC_DEV for c in opened.call_args_list),
                                 legacy)
                if legacy:
                    with self.assertRaises(CalError):
                        ptp.Board(source="ring")

    @patch("skewcal.sim.time")
    def test_all_inputs(self, clock):
        # Advance simulated time in batches through the same read and pairing
        # paths as the live procedure. The threaded test covers contact bounce.
        clock.monotonic.return_value = 0
        def advance(seconds):
            clock.monotonic.return_value += seconds
        clock.sleep.side_effect = advance
        for mode in ("ring", "fixed", "ethernet"):
            random.seed(25)
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as out:
                b = sim.SimBoard(mode)
                s = Session(b, 2000, out)
                s.cmd_start(list(layout.INPUTS))
                with patch("skewcal.session.time", clock):
                    s.begin()
                for i, ch in enumerate([*layout.INPUTS, 0]):
                    self.assertEqual(s.cur, i)
                    b.plug(ch)
                    advance(3)
                    s.measure()
                    advance(2003 * b.period / 1e9)
                    s.tick_measure(b.read(0))
                    self.assertIsNotNone(s.steps[i]["result"], (i, s.state()["warnings"]))
                self.assertEqual(s.phase, "done")
                self.assertFalse(b.period or b.channels)
                for row in s.results()["channels"]:
                    true = b.delay[row["channel"]] - b.delay[0]
                    self.assertAlmostEqual(row["skew"], true, delta=25)

    def test_sources(self):
        for mode in ("ethernet", "fixed", "ring"):
            b = sim.SimBoard(mode)
            s = Session(b, 1000, ".")
            s.cmd_start([0, 8])
            s.begin()
            pins = [p for p in layout.export(mode)["pins"] if p["kind"] == "source"]
            self.assertEqual([(p["header"], p["n"]) for p in pins],
                             [("JP1", 6) if mode == "ethernet" else ("JP2", 40)])
            self.assertAlmostEqual(s.period, b.period, delta=10000)
            s.cmd_stop(None)
            self.assertFalse(b.period or b.channels)

    def test_bad_edges(self):
        b = sim.SimBoard()
        s = Session(b, 100, ".")
        s.cmd_start([0, 8])
        s.go(0)
        s.measure()
        # Quantise the external signal to just one phase.
        def events(indices):
            for n in indices:
                t = n * s.period * 1000
                yield 20, b._stamp(20, t + n * 131)
                yield 0, b._stamp(0, t + 13000)

        s.tick_measure(list(events(range(100))))
        self.assertEqual(s.phase, "measure")
        s.tick_measure(list(events(range(100, 300))))
        self.assertEqual(s.phase, "check")
        self.assertIn("evenly", s.pending["warnings"][0])
        s.measure()
        s.tick_measure(list(events(range(0, 200, 2))))
        self.assertIn("missing", s.notice)
        self.assertEqual(s.phase, "connect")
        s.measure()
        s.tick_measure([(20, n * s.period * Q32) for n in range(100)])
        self.assertEqual(s.phase, "connect")

    def test_release_order(self):
        b = ptp.Board.__new__(ptp.Board)
        b.source, b.source_fd, b.enabled = "ring", 5, []
        b.reclaim = b.ring_on = b.output_on = False
        calls = []
        b._extts = lambda ch, flags: calls.append((ch, flags))
        def write(fd, data, offset):
            calls.append(data)
            return len(data)
        with patch("os.pwrite", write), patch("os.pread", side_effect=[
                b"off", b"ring", b"off", b"off", OSError(5, "read failed"), b"off", b"fixed"]):
            b.prepare()
            b.enabled.append(20)
            b.close()
            with self.assertRaises(CalError):
                b.prepare()
            b.close()
            with self.assertRaises(CalError):
                b.prepare()   # another user's output
            b.close()
        self.assertEqual(calls, [b"ring\n", (20, 0), b"off\n", b"ring\n", b"off\n"])

    def test_layout_agrees_with_wiring(self):
        with open(WIRING) as f:
            page = f.read()
        for header in ("JP1", "JP2"):
            table = page.split("\n## %s\n" % header)[1].split("\n#")[0]
            rows = re.findall(r"^\| (.*?) \| (\d+) \| (\d+) \| (.*?) \|$", table, re.M)
            self.assertEqual(len(rows), 20)
            for left, odd, even, right in rows:
                for n, words in ((int(odd), left), (int(even), right)):
                    p = layout.pin(header, n)
                    m = re.match(r"Channel (\d+)", words)
                    self.assertEqual(p["channel"], int(m[1]) if m else None, (header, n))
                    if words.startswith("**"):
                        self.assertEqual(p["short"], words.strip("*"))
                    self.assertEqual("fake ground" in words, p["long"] == "fake ground", (header, n))

    def test_file_format(self):
        for bad in ("channel1 1", "channel1 +-1.0", "channel1 .5", "channel1 1.12345678901",
                    "channel1 1.0 2.0", "# nothing"):
            with self.assertRaises(CalError, msg=bad):
                calfile.parse(bad)
        self.assertEqual(calfile.parse("a b\nchannel3 -0.12 # x")[1], {3: "-0.12"})


if __name__ == "__main__":
    unittest.main()
