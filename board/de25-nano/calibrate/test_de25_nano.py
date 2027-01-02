#!/usr/bin/env python3
"""Tests of the DE25-Nano's description and of ptp.py on it: python3 test_de25_nano.py"""

import os
import re
import sys
import unittest
from unittest.mock import mock_open, patch

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "..", "calibrate"))

from skewcal import CalError, boards, calfile, ptp      # noqa: E402

BOARD = boards.load()["de25-nano"]
MODULE = sys.modules["skewcal.boards.de25_nano"]
WIRING = os.path.join(HERE, "..", "doc", "wiring.md")
BUILD = {"version": "0.18", "fpga_sha256": "abc", "counter_hz": 400000000}


class DE25Nano(unittest.TestCase):
    @patch("os.fstat")
    @patch("skewcal.ptp.sysfs", return_value="/sys/devices/mctc")
    @patch("skewcal.ptp.boards.identify", return_value=BOARD)
    @patch("skewcal.ptp.read_build", return_value=BUILD)
    def test_source_discovery(self, *_):
        def device(path, flags):
            if path.endswith("/skew_source") and legacy:
                raise FileNotFoundError
            return 5
        for legacy in (False, True):
            with patch("os.open", side_effect=device) as opened:
                device_ = ptp.Device()
                self.assertEqual(device_.source.name, "ethernet" if legacy else "ring")
                self.assertEqual(device_.tick_ns, 2.5)
                self.assertEqual(any(c.args[0] == MODULE.EMAC_DEV for c in opened.call_args_list),
                                 legacy)
                with self.assertRaisesRegex(CalError, "no source pps"):
                    ptp.Device(source="pps")
                if legacy:
                    with self.assertRaisesRegex(CalError, "--source ethernet"):
                        ptp.Device(source="ring")

    def test_identity(self):
        def identify(bus, compatible):
            with (patch("os.path.realpath", return_value="/sys/bus/" + bus),
                  patch.object(MODULE, "open", mock_open(read_data=compatible), create=True)):
                return BOARD.matches("/sys/devices/x")
        self.assertTrue(identify("platform", b"terasic,de25-nano\0intel,socfpga-agilex5\0"))
        self.assertFalse(identify("pci", b"terasic,de25-nano\0intel,socfpga-agilex5\0"))
        self.assertFalse(identify("platform", b"raspberrypi,5-model-b\0"))

    def test_saved_file(self):
        """A file saved before the program knew of any other board."""
        text = ("# Measured\nsource ring\ncore-version 0.18\nfpga-sha256 abc\n"
                "reference channel0\nchannel0 0.0000  # JP1 pin 14\nchannel9 -0.1234  # JP2 pin 16\n")
        written = {}

        def fake(path, mode="r"):
            f = mock_open(read_data=text)()
            f.write.side_effect = lambda s: written.update({path: s})
            return f
        args = type("Args", (), {"file": "x", "force": False})
        with (patch.object(calfile, "open", fake, create=True), patch("os.stat"),
              patch("skewcal.ptp.sysfs", return_value="/sys/mctc"), patch("builtins.print"),
              patch("skewcal.boards.identify", return_value=BOARD),
              patch("skewcal.ptp.read_build", return_value=BUILD) as build):
            calfile.load(args)
            self.assertEqual(written, {"/sys/mctc/channel0/skew": "0.0000\n",
                                       "/sys/mctc/channel9/skew": "-0.1234\n"})
            build.return_value = {**BUILD, "fpga_sha256": "other"}
            with self.assertRaisesRegex(CalError, "another FPGA image"):
                calfile.load(args)

    def test_release_order(self):
        b = ptp.Device.__new__(ptp.Device)
        b.board, b.source, b.source_fd, b.enabled = BOARD, BOARD.source("ring"), 5, []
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

    def test_pins_agree_with_wiring(self):
        with open(WIRING) as f:
            page = f.read()
        for header in ("JP1", "JP2"):
            table = page.split("\n## %s\n" % header)[1].split("\n#")[0]
            rows = re.findall(r"^\| (.*?) \| (\d+) \| (\d+) \| (.*?) \|$", table, re.M)
            self.assertEqual(len(rows), 20)
            for left, odd, even, right in rows:
                for n, words in ((int(odd), left), (int(even), right)):
                    p = next(q for q in BOARD.pins if (q["header"], q["n"]) == (header, n))
                    m = re.match(r"Channel (\d+)", words)
                    self.assertEqual(p["channel"], int(m[1]) if m else None, (header, n))
                    if words.startswith("**"):
                        self.assertEqual(p["short"], words.strip("*"))
                    self.assertEqual("fake ground" in words, p["long"] == "fake ground", (header, n))


if __name__ == "__main__":
    unittest.main()
