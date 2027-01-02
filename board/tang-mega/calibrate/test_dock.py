import os
import subprocess
from types import SimpleNamespace
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[3]/"calibrate"))
from skewcal import CalError, ptp, calfile
from skewcal.boards.tang_mega import BOARD
from skewcal.boards._fifo import Bar, Device, TICK
from skewcal.measure import Q32, summarize


class Fake:
    def __init__(self):
        self.data = {0xc: 0x101, 0x84: 511}
        self.ops = []

    def write(self, off, val):
        self.ops.append((off, val))
        self.data[off] = val

    def read(self, off):
        self.ops.append(off)
        if off == 0x28:
            return self.data.pop(off, 0)
        return self.data.get(off, 0)


class TestDock(unittest.TestCase):
    def setUp(self):
        self.bar = Fake()
        self.reader = Device(self.bar, BOARD, BOARD.sources[0], {}, {})
        self.reader.enabled = 511

    def test_pins(self):
        layout = BOARD.export("pcie")
        self.assertEqual(layout["source"], ("J14", 14))
        self.assertEqual([BOARD.input_pin(i)["n"] for i in BOARD.inputs], [2, 1, 4, 3, 6, 5, 8, 7])
        self.assertEqual([p["kind"] for p in layout["pins"][10:12]], ["power", "gnd"])

    def test_order_and_fault(self):
        self.bar.data.update({0x28: 0x80000000, 0xc: 0x109})
        with self.assertRaises(CalError):
            self.reader.read(0)
        self.assertEqual(self.bar.ops, [0x28, 0x2c, 0x30, 0xc])
        self.bar.data.update({0xc: 0x101, 0x48: 1})
        with self.assertRaises(CalError):
            self.reader.read(0)
        self.bar.ops.clear()
        self.reader.close()
        self.assertEqual(self.bar.ops, [(0x18, 0), (0x3c, 0), 0x84, (0xbc, 0), 0xbc])

    def test_edges(self):
        self.reader.listen([0, 7], both=True)
        self.assertEqual(self.bar.data[0x3c], 129)
        self.bar.data[0x28] = 0xc0078000
        self.assertEqual(self.reader.read_edges(0), [(7, True, TICK//2)])
        self.reader.listen([7])
        self.assertEqual(self.bar.data[0x3c], 0)
        self.bar.data[0x28] = 0xc0078000
        with self.assertRaisesRegex(CalError, "falling"):
            self.reader.read(0)

    def test_wrong_id(self):
        with self.assertRaises(CalError):
            self.reader.identity()
        self.assertEqual(self.bar.ops, [0])

    def test_nominal_rate(self):
        for rate in (0.9995, 1, 1.0005):
            diffs = [round(0.75 * Q32 * rate)] * 20
            self.assertAlmostEqual(summarize(diffs, 0, rate)["mean"] + 250, 1000, places=6)

    def test_vectors(self):
        # Unequal bin widths 1, 2, 3, 4 ns. Start two ticks before wrap.
        base = (1 << 64) - 2
        mult = TICK + 1789901
        skew = -Q32 // 4
        clock = ptp.Device.__new__(ptp.Device)
        clock.mctc = 3
        for n, center in enumerate((0.5, 2, 4.5, 8)):
            tick = (base + n) % (1 << 64)
            frac = int(center * 65536 / 10 + 0.5)
            self.bar.data.update({0x28: 0x80000000 | frac, 0x2c: tick & 0xffffffff,
                                  0x30: tick >> 32})
            (_, raw), = self.reader.read(0)
            expected = n * mult + (frac * mult >> 16) + ((-skew) * mult // TICK)
            ns = (expected + Q32//2) // Q32
            packet = ptp.EVENT.pack(0, ns, expected - ns * Q32, 0, 0)
            with patch("select.select", side_effect=[([3], [], []), ([], [], [])]), \
                    patch("os.read", return_value=packet):
                (_, corrected), = clock.read(0)
            self.assertLessEqual(abs(corrected - (raw-skew) * mult // TICK), 1)

    def test_saved_path(self):
        build = dict(path_id="card", fpga_sha256="image", version="abc")
        device = SimpleNamespace(board=BOARD, source=BOARD.sources[0], build=build, dry_run=False)
        results = dict(repeat=None, reference=0, channels=[dict(channel=0, skew=-123.4)])
        with tempfile.TemporaryDirectory() as directory:
            dev = Path(directory)
            (dev/"channel0").mkdir()
            args = SimpleNamespace(file=dev/"saved", force=True)
            args.file.write_text(calfile.render(results, device, time.localtime()))
            with (patch.object(ptp, "MCTC_DEV", dev), patch.object(ptp, "sysfs", return_value=dev),
                  patch("skewcal.boards.identify", return_value=BOARD),
                  patch.object(ptp, "read_build", return_value=build)):
                calfile.load(args)
                self.assertEqual((dev/"channel0/skew").read_text(), "-0.1234\n")
                build["path_id"] = "changed"
                with self.assertRaisesRegex(CalError, "wrong card"):
                    calfile.load(args)

    def test_native(self):
        with tempfile.TemporaryDirectory() as directory, tempfile.TemporaryFile() as f:
            library = Path(directory)/"dock.so"
            subprocess.run(["cc", "-Wall", "-Werror", "-O2", "-shared", "-fPIC",
                            Path(__file__).with_name("bar.c"), "-o", library], check=True)
            f.truncate(os.sysconf("SC_PAGE_SIZE"))
            bar = Bar(f.fileno(), library)
            with bar.mapping:
                bar.write(0x18, 0xffffffff)
                self.assertEqual(bar.read(0x18), 0xffffffff)
                with self.assertRaises(CalError):
                    bar.write(0x20, 0)


if __name__ == "__main__":
    unittest.main()
