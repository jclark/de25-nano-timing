#!/usr/bin/env python3
"""Tests with the simulated board and no front end: python3 test_skew.py"""

import argparse
import os
import re
import tempfile
import threading
import time
import unittest

from skewcal import CalError, calfile, guide, layout, sim
from skewcal.session import Session

WIRING = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "wiring.md")


class Procedure(unittest.TestCase):
    def setUp(self):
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
        with self.assertRaises(CalError):               # invented numbers
            calfile.load(argparse.Namespace(file=state["file"]["path"], force=True))

    def test_refusals(self):
        for bad in ([0], [0, 0], [0, 16], [0, True], "01", None):
            self.assertIsNotNone(self.session.submit("start", bad), bad)
        self.assertIsNotNone(self.session.submit("run"))


class Data(unittest.TestCase):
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
