#!/usr/bin/env python3
"""Tests of the procedure with simulated boards and no front end: python3 test_skew.py

The boards are the DE25-Nano and an invented one in testing/boards/. Each real
board has tests of its own in board/NAME/calibrate/.
"""

import argparse
import os
import random
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

from skewcal import CalError, boards, calfile, guide, measure, sim
from skewcal.measure import Q32
from skewcal.session import Session

boards.__path__.append(os.path.join(os.path.dirname(os.path.abspath(__file__)), "testing", "boards"))
DE25, OTHER = (boards.load()[name] for name in ("de25-nano", "testboard"))


class Procedure(unittest.TestCase):
    def setUp(self):
        random.seed(25)
        self.dir = tempfile.TemporaryDirectory()
        self.device = sim.Device(DE25)
        self.session = Session(self.device, 1000, self.dir.name)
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
        self.fail("still %s, %s" % (state["phase"], guide.describe(state, DE25)))

    def at_step(self, i):
        return self.wait(lambda s: s["phase"] == "connect" and s["current"] == i)

    def test_calibration(self):
        self.assertIsNone(self.session.submit("start", [0, 1, 9]))
        self.at_step(0)
        self.session.submit("plug", 0)
        self.at_step(1)

        self.session.submit("plug", 2)
        state = self.wait(lambda s: s["verdict"] == "wrong")
        self.assertEqual(guide.describe(state, DE25)["title"], "Move the end on JP1 pin 18 to pin 16")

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
            true = self.device.delay[row["channel"]] - self.device.delay[0]
            self.assertAlmostEqual(row["skew"], true, delta=20)
        with open(state["file"]["path"]) as f:
            head, skew = calfile.parse(f.read())
        self.assertEqual(sorted(skew), [0, 1, 9])
        self.assertEqual(head["reference"], "channel0")
        self.assertEqual(head["source"], "ring")
        self.assertFalse(self.device.period)
        with self.assertRaises(CalError):               # invented numbers
            calfile.load(argparse.Namespace(file=state["file"]["path"], force=True))
        self.assertIsNone(self.session.submit("redo", 1))
        self.at_step(1)
        self.assertTrue(self.device.period)
        self.assertIsNone(self.session.submit("stop"))
        self.assertFalse(self.device.period or self.device.channels)

    def test_stopped_ring(self):
        self.session.submit("start", [0, 1])
        self.at_step(0)
        self.device.stopped = True
        self.assertIn("stopped", self.wait(lambda s: s["error"])["error"])
        self.assertFalse(self.device.period or self.device.channels)
        self.session.submit("start", [0, 1])
        self.assertIn("Too few edges", self.wait(lambda s: s["error"])["error"])
        self.assertFalse(self.device.period or self.device.channels)

    def test_refusals(self):
        for bad in ([0], [0, 0], [0, 16], [0, True], "01", None):
            self.assertIsNotNone(self.session.submit("start", bad), bad)
        self.assertIsNotNone(self.session.submit("run"))


class Data(unittest.TestCase):
    @patch("skewcal.sim.time")
    def test_all_inputs(self, clock):
        # Advance simulated time in batches through the same read and pairing
        # paths as the live procedure. The threaded test covers contact bounce.
        clock.monotonic.return_value = 0
        def advance(seconds):
            clock.monotonic.return_value += seconds
        clock.sleep.side_effect = advance
        for board, mode in [(b, s.name) for b in (DE25, OTHER) for s in b.sources]:
            random.seed(25)
            with (self.subTest(board=board.name, mode=mode),
                  tempfile.TemporaryDirectory() as out):
                b = sim.Device(board, mode)
                s = Session(b, 2000, out)
                s.cmd_start(list(board.inputs))
                with patch("skewcal.session.time", clock):
                    s.begin()
                for i, ch in enumerate([*board.inputs, board.inputs[0]]):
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
                    true = b.delay[row["channel"]] - b.delay[board.inputs[0]]
                    self.assertAlmostEqual(row["skew"], true, delta=25 * b.tick / 2500)

    def test_sources(self):
        for board in (DE25, OTHER):
            for source in board.sources:
                b = sim.Device(board, source.name)
                s = Session(b, 1000, ".")
                s.cmd_start(list(board.inputs[:2]))
                s.begin()
                pins = [p for p in board.export(source.name)["pins"] if p["kind"] == "source"]
                self.assertEqual([(p["header"], p["n"]) for p in pins], [source.pin])
                self.assertAlmostEqual(s.period, b.period, delta=10000)
                hint = guide.describe(s.state(), board)["text"][0]
                self.assertEqual(hint, source.hint or "Push one end of the jumper onto each pin.")
                s.cmd_stop(None)
                self.assertFalse(b.period or b.channels)
        with self.assertRaises(CalError):
            sim.Device(OTHER, "ethernet")

    def test_messages_name_the_board(self):
        s = Session(sim.Device(OTHER), 1000, ".")
        s.cmd_start([2, 17])
        s.device.stopped = True
        with self.assertRaisesRegex(CalError, "Channel 30 cannot see .* on CN2 pin 9"):
            s.begin()
        self.assertEqual(guide.move(OTHER, 2, 17, "x"), "Move the end on P7 pin 4 to CN2 pin 2")
        self.assertEqual(guide.move(OTHER, 2, 9, "x"), "Move the end on P7 pin 4 to pin 3")

    def test_shift_limit(self):
        self.assertEqual(measure.max_shift(2.5, 12), 30)
        self.assertAlmostEqual(measure.max_shift(10, 14), 102.9, delta=0.1)

    def test_bad_edges(self):
        b = sim.Device(DE25)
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

    def test_file_format(self):
        for bad in ("channel1 1", "channel1 +-1.0", "channel1 .5", "channel1 1.12345678901",
                    "channel1 1.0 2.0", "# nothing"):
            with self.assertRaises(CalError, msg=bad):
                calfile.parse(bad)
        self.assertEqual(calfile.parse("a b\nchannel3 -0.12 # x")[1], {3: "-0.12"})


if __name__ == "__main__":
    unittest.main()
