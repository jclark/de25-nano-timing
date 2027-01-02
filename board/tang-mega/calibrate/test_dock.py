import errno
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
from skewcal.boards import _dock, identify
from skewcal.boards.tang_mega import BOARD
from skewcal.boards.tang_mega_osides import BOARD as MIXED
from skewcal.boards._fifo import Bar, Device, TICK
from skewcal.measure import Q32, summarize


class Fake:
    def __init__(self):
        self.data = {0xc: 0x101, 0x84: 2047}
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
        self.reader.enabled = 2047

    def test_pins(self):
        layout = BOARD.export("pcie")
        self.assertEqual(layout["source"], ("J13", 14))
        self.assertEqual([BOARD.input_pin(i)["n"] for i in BOARD.inputs], [11, 12, 9, 10, 7, 8, 5, 6, 38, 16])
        self.assertEqual([p["kind"] for p in layout["pins"][10:12]], ["power", "gnd"])

        self.assertEqual([BOARD.input_pin(i)["header"] for i in BOARD.inputs],
                         ["J9"] * 8 + ["J13"] * 2)
        self.assertEqual([p["kind"] for p in layout["pins"][40:44]],
                         ["power", "power", "gnd", "gnd"])
        self.assertEqual(BOARD.internal, 10)

    def test_mixed(self):
        self.assertEqual(MIXED.export("pcie")["source"], ("J13", 4))
        self.assertEqual([MIXED.input_name(i) for i in MIXED.inputs],
                         [f"{h} pin {n}" for h in ("J8", "J9") for n in (5, 7, 9, 11)])
        for i in MIXED.inputs:
            fine = i in (0, 1, 5, 6)
            self.assertIn("OSIDES64" if fine else "IDES8", MIXED.input_pin(i)["long"])
            self.assertEqual(MIXED.indices(i), list(range(64) if fine else range(4, 64, 8)))
        for pin in MIXED.export("pcie")["pins"]:
            if pin["header"] in ("J8", "J9") and pin["n"] % 2 == 0:
                self.assertIsNone(pin["channel"])
        self.assertEqual(MIXED.indices(10), [2, 6, 11, 16, 20, 25, 29, 34, 38, 43, 48, 52, 57, 61])
        for i, count in enumerate((64, 64, 8, 8, 8, 64, 64, 8, 14, 14, 14)):
            centers = MIXED.physical_centers(i, [(k+.5)*10/64 for k in range(64)])
            self.assertEqual(centers, [(k+.5)*10/count for k in range(count)])
            self.assertEqual(MIXED.physical_centers(i, list(range(64))), MIXED.indices(i))
        rows = {f"channel{i}": {"bin_centers": " ".join(["0.0"]*64)} for i in range(11)}
        reader = Device(self.bar, MIXED, MIXED.sources[0], {}, rows)
        self.bar.data[0x90] = 64
        reader.initialize()
        self.assertEqual(len(reader.bins(10)), 14)
        self.assertEqual(self.bar.ops.count((0x9c, 63)), 11)
        self.bar.data[0x90] = 14
        with self.assertRaises(CalError):
            reader.initialize()

    def test_mixed_layout(self):
        m = dict(bins=64, part="GW5AST-138C", board="neo-dock-31005", frequency=100000000,
                 inputs="AA19 AA20 AB21 Y21 R18 P16 T21 P19 C13 A13".split(),
                 skew="C14", perout="E13", samples_per_tick=list(MIXED.samples_per_tick),
                 divmask=0x300, nref=0, mctc=3, internal=1, automatic=False)
        self.assertEqual(_dock.layout(m), 64)
        for change in (dict(bins=14), dict(perout_copy="R18"), dict(skew="A15"),
                       dict(inputs="Y21 AA20 AA19 AB20 P19 P16 R18 T18 C13 A13".split()),
                       dict(samples_per_tick=[64, 64, 8, 8, 64, 64, 8, 8, 14, 14, 14]),
                       dict(inputs=m["inputs"][::-1]), dict(samples_per_tick=[64]*11)):
            with self.assertRaises(ValueError):
                _dock.layout(dict(m, **change))
        with tempfile.TemporaryDirectory() as directory:
            dev = Path(directory)
            (dev/"driver").symlink_to("ptp-jclark-mctc")
            for i in range(11):
                ch = dev/f"channel{i}"
                ch.mkdir()
                (ch/"bin_centers").write_text(" ".join(["0.0"]*64))
                (ch/"skew").write_text("0.0")
                if i in (8, 9):
                    (ch/"prescaler").write_text("10000000")
            self.assertIs(identify(str(dev)), MIXED)
            rows = _dock.snapshot(dev)
            (dev/"channel1/skew").write_text("0.5")
            with self.assertRaises(ValueError):
                _dock.restore(dev, rows, 14)
            _dock.restore(dev, rows, 64)
            self.assertEqual(rows, _dock.snapshot(dev))
            (dev/"channel0/bin_centers").write_text(" ".join(["0.0"]*14))
            self.assertIs(identify(str(dev)), BOARD)

    def test_prescalers(self):
        clock = ptp.Device.__new__(ptp.Device)
        clock.enabled, clock.saved_prescaler = [], {}
        clock.prescaler_fd = {8: 80, 9: 90}
        values = {80: b"10000", 90: b"10000000"}
        original = values.copy()

        def write(fd, data, offset):
            values[fd] = data
            return len(data)

        with (patch("os.pread", side_effect=lambda fd, *_: values[fd]),
              patch("os.pwrite", side_effect=write), patch.object(clock, "read"),
              patch.object(clock, "_extts") as enable):
            clock.listen([0, 8, 9])
            self.assertEqual(values, {80: b"1", 90: b"1"})
            clock.release()
            self.assertEqual(values, original)
            enable.side_effect = [None, OSError(22, "unsupported"), None]
            with self.assertRaises(CalError):
                clock.listen([8, 9])
            self.assertEqual(values, original)
            self.assertEqual(clock.enabled, [])

    def test_busy_prescaler(self):
        clock = ptp.Device.__new__(ptp.Device)
        clock.enabled, clock.saved_prescaler = [], {}
        clock.prescaler_fd = {8: 80}
        with (patch("os.pread", return_value=b"10000"),
              patch("os.pwrite", side_effect=OSError(errno.EBUSY, "busy")) as write,
              patch.object(clock, "read"), self.assertRaisesRegex(CalError, "busy")):
            clock.listen([8])
        write.assert_called_once_with(80, b"1", 0)
        self.assertFalse(clock.saved_prescaler)

    def test_offline_dividers(self):
        self.bar.data[0x90] = 14
        self.reader.rows = {f"channel{i}": {"bin_centers": "0.0"} for i in range(11)}
        for measurement, reload in ((True, 9999), (False, 0)):
            self.bar.ops.clear()
            self.reader.initialize(measurement=measurement)
            divs = []
            for op in self.bar.ops:
                if isinstance(op, tuple):
                    if op[0] == 0x8c:
                        channel = op[1]
                    if op[0] == 0x94:
                        divs.append((channel, op[1]))
            self.assertEqual(divs, [(8, reload), (9, reload)])
            self.assertEqual(self.reader.enabled, 0)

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
