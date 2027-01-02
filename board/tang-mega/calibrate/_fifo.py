"""Exclusive FIFO reader for the 138C Dock. Times are nominal Q32 ns."""
import ctypes
import mmap
import time

from skewcal import CalError
from skewcal.calfile import skew_q32
from skewcal.measure import Q32

MASK = 0x7ff
TICK = 10 * Q32
WRITABLE = {0x10, 0x14, 0x18, 0x3c, 0x8c, 0x94, 0x9c, 0xbc, 0x108}


def check(ok, message):
    if not ok:
        raise CalError(message)


class Bar:
    def __init__(self, fd, library):
        self.lib = ctypes.CDLL(str(library))
        self.lib.dock_read.argtypes = ctypes.c_void_p, ctypes.c_uint
        self.lib.dock_read.restype = ctypes.c_uint32
        self.lib.dock_write.argtypes = ctypes.c_void_p, ctypes.c_uint, ctypes.c_uint32
        self.lib.dock_write.restype = None
        self.mapping = mmap.mmap(fd, mmap.PAGESIZE, flags=mmap.MAP_SHARED,
                                 prot=mmap.PROT_READ | mmap.PROT_WRITE)
        self.base = ctypes.addressof(ctypes.c_char.from_buffer(self.mapping))

    def read(self, offset):
        check(0 <= offset < 0x120 and not offset % 4, "invalid BAR read")
        return self.lib.dock_read(self.base, offset)

    def write(self, offset, value):
        check(offset in WRITABLE, "invalid BAR write")
        self.lib.dock_write(self.base, offset, value)


class Device:
    dry_run = False
    tick_ns = 10

    def __init__(self, bar, board, source, build, rows):
        self.board, self.source, self.build = board, source, build
        self.rows = rows
        self.rd, self.wr = bar.read, bar.write
        self.mode = 0
        self.enabled = 0
        self.origin = None

    def identity(self):
        for off, val in ((0, 0x4d435431), (0x80, 3), (0x100, 0x4d534931), (0x104, 1),
                         (4, 0xb0060b), (8, 100000000), (0x1c, 1024),
                         (0x60, 0), (0x64, 0), (0x68, 0x300)):
            check(self.rd(off) == val, f"wrong Dock register at {off:#x}")
        image = "".join(f"{self.rd(off):08x}" for off in range(0x110, 0x120, 4))
        check(int(image, 16) and image == self.build["version"], "wrong FPGA build")
        check(not any(self.rd(i) for i in (0x10, 0x18, 0x3c, 0xbc, 0x108)) and
              not self.rd(0x98) & 512, "card is busy")

    def initialize(self, *, measurement=False):
        self.wr(0x108, 0)
        check(self.rd(0x108) == 0, "MSI active")
        self.release()
        for ch in range(11):
            self.wr(0x8c, ch)
            if ch in (8, 9):
                # Bypass for slow jumper calibration only. An external
                # oscillator must be divided before enabling capture.
                reload = 9999 if measurement else 0
                self.wr(0x94, reload)
                check(self.rd(0x94) == reload, "prescaler readback failed")
            check(self.rd(0x90) == self.board.bins, "wrong channel capabilities")
            for k, expected in enumerate(self.rows[f"channel{ch}"]["bin_centers"].split()):
                self.wr(0x9c, k)
                actual = self.rd(0xa4) | self.rd(0xa8) << 32
                check(actual == skew_q32(expected), f"channel {ch} bin {k} changed")
        self.wr(0x14, 1)
        self.healthy()

    def healthy(self):
        check(self.rd(0x0c) & 0x3ff == 0x101, "clock stopped, switched or reset")

    def losses(self):
        check(not any(self.rd(off) for off in (0x40, 0x44, 0x48, 0x88)), "capture lost edges")
        check(self.rd(0xbc) == self.mode and self.rd(0x108) == 0, "source or MSI changed")

    def release(self):
        self.wr(0x18, 0)
        self.wr(0x3c, 0)
        end = time.monotonic() + 0.1
        while self.rd(0x84) & MASK != MASK:
            check(time.monotonic() < end, "disable timeout")
        self.enabled = 0

    def close(self):
        self.release()
        self.wr(0xbc, 0)
        check(self.rd(0xbc) == 0, "source still enabled")
        self.mode = 0

    def prepare(self):
        self.release()
        self.healthy()
        self.mode = {"ring": 1, "fixed": 3}[self.source.mode]
        self.wr(0xbc, self.mode)
        self.losses()
        time.sleep(0.00001)

    def listen(self, channels, *, both=False):
        self.release()
        self.losses()
        # No CLEAR here. A relock must remain visible across capture intervals.
        for _ in range(65):
            if not self.rd(0x28):
                break
            self.rd(0x2c)
            self.rd(0x30)
            self.healthy()
        else:
            raise CalError("FIFO did not drain")
        self.healthy()
        check(all(ch in range(11) for ch in channels), "invalid channel")
        self.enabled = sum(1 << ch for ch in set(channels))
        if both:
            self.wr(0x3c, self.enabled)
            check(self.rd(0x3c) == self.enabled, "falling enable failed")
        self.wr(0x18, self.enabled)
        check(self.rd(0x18) == self.enabled, "channel enable failed")

    def read(self, timeout):
        events = self.read_edges(timeout)
        check(not any(fall for _, fall, _ in events), "unexpected falling event")
        return [(ch, stamp) for ch, _, stamp in events]

    def read_edges(self, timeout):
        end = time.monotonic() + timeout
        events = []
        while len(events) < 64:
            evt = self.rd(0x28)
            if not evt:
                self.healthy()
                if events or time.monotonic() >= end:
                    break
                time.sleep(0.0001)
                continue
            check(evt & 0xbf000000 == 0x80000000, "invalid event")
            tick = self.rd(0x2c) | self.rd(0x30) << 32
            self.healthy()
            ch = (evt >> 16) & 255
            check(self.enabled & (1 << ch), "event outside capture")
            if self.origin is None:
                self.origin = tick
            elapsed = ((tick - self.origin + (1 << 63)) % (1 << 64)) - (1 << 63)
            events.append((ch, bool(evt & 0x40000000),
                           elapsed * TICK + ((evt & 65535) * TICK >> 16)))
        self.losses()
        return events

    def in_use(self):
        return []

    def bins(self, ch):
        values = list(map(float, self.rows[f"channel{ch}"]["bin_centers"].split()))
        return self.board.physical_centers(ch, values)

    def skew_ps(self, ch):
        return 0.0  # FIFO precedes the driver's correction

    def rate(self):
        return 1.0  # fixed nominal scale throughout offline capture
