"""The board: the MCTC and the Ethernet PHC through Linux's PTP interface."""

import ctypes
import errno
import fcntl
import json
import os
import select
import struct
import time

from . import CalError
from .layout import INPUTS, INTERNAL
from .measure import Q32

SYSFS = "/sys/bus/platform/devices/20011000.mctc"
BUILD_INFO = "/usr/share/doc/de25-nano-core-timing/build-info.json"
MCTC_DEV = "/dev/ptp_mctc"
EMAC_DEV = "/dev/ptp_emac0"
EMAC_OUTPUT = 1                 # the periodic output on JP1 pin 6


def _iow(nr, size):
    return 1 << 30 | size << 16 | ord("=") << 8 | nr


EXTTS_FMT = "=II8x"
EXTTS_REQUEST2 = _iow(11, struct.calcsize(EXTTS_FMT))
PEROUT_FMT = "=qI4xqI4xII16x"
PEROUT_REQUEST = _iow(3, struct.calcsize(PEROUT_FMT))
EVENT = struct.Struct("=qIiII8x")
ENABLE, RISING, FRAC = 1, 2, 32


class Board:
    """The MCTC and the Ethernet PHC, through the Linux PTP interface."""

    dry_run = False

    def __init__(self, reclaim=False, source=None):
        try:
            self.mctc = os.open(MCTC_DEV, os.O_RDWR | os.O_NONBLOCK)
            try:
                self.source_fd = os.open(SYSFS + "/skew_source", os.O_RDWR)
            except FileNotFoundError:
                self.source_fd = None
            self.source = source or ("ring" if self.source_fd is not None else "ethernet")
            if self.source == "ethernet":
                self.emac = os.open(EMAC_DEV, os.O_RDWR)
            elif self.source_fd is None:
                raise CalError("This core and driver do not provide a ring output. "
                               "Use --source ethernet with independent clocks.")
        except OSError as e:
            raise CalError("cannot open %s: %s. Run as root, with the timing core "
                           "loaded." % (e.filename, e.strerror))
        # Opened for writing now, while still root, and used only to ask the
        # driver whether a channel is enabled.
        self.skew_fd = {}
        for ch in (*INPUTS, INTERNAL):
            self.skew_fd[ch] = os.open("%s/channel%d/skew" % (SYSFS, ch), os.O_RDWR)
        self.reclaim = reclaim
        self.enabled = []
        self.output_on = self.ring_on = False
        self.libc = ctypes.CDLL(None, use_errno=True)
        self.build = read_build()

    def skew_text(self, ch):
        return os.pread(self.skew_fd[ch], 64, 0).decode().strip()

    def skew_ps(self, ch):
        return float(self.skew_text(ch)) * 1000

    def bins(self, ch):
        with open("%s/channel%d/bin_centers" % (SYSFS, ch)) as f:
            return [float(x) for x in f.read().split()]

    def in_use(self):
        """Channels another program has enabled.

        The driver refuses to change the skew of an enabled channel. Writing
        back the value just read changes nothing on the others.
        """
        busy = []
        for ch, fd in self.skew_fd.items():
            if ch in self.enabled or self.reclaim:
                continue
            try:
                os.pwrite(fd, (self.skew_text(ch) + "\n").encode(), 0)
            except OSError as e:
                if e.errno != errno.EBUSY:
                    raise CalError("channel %d: %s" % (ch, e.strerror))
                busy.append(ch)
        return busy

    def _extts(self, ch, flags):
        fcntl.ioctl(self.mctc, EXTTS_REQUEST2, struct.pack(EXTTS_FMT, ch, flags))

    def listen(self, channels):
        """Timestamp rising edges on these channels and forget old events."""
        self.release()
        self.read(0)
        for ch in channels:
            try:
                self._extts(ch, ENABLE | FRAC | RISING)
            except OSError as e:
                self.release()
                if e.errno in (errno.EOPNOTSUPP, errno.EINVAL):
                    raise CalError("This kernel does not report fractions of a "
                                   "nanosecond, which the measurement needs.")
                raise CalError("cannot enable channel %d: %s" % (ch, e.strerror))
            self.enabled.append(ch)

    def release(self):
        errors = []
        for ch in self.enabled.copy():
            try:
                self._extts(ch, 0)
                self.enabled.remove(ch)
            except OSError as e:
                errors.append("channel %d: %s" % (ch, e.strerror))
        if errors:
            raise CalError("Cannot stop capture on " + ", ".join(errors))

    def set_source(self, mode):
        try:
            data = (mode + "\n").encode()
            if os.pwrite(self.source_fd, data, 0) != len(data):
                raise CalError("Incomplete skew source write.")
            # A failed readback still leaves us responsible for a successful start.
            self.ring_on = mode != "off"
            if os.pread(self.source_fd, 32, 0).decode().strip() != mode:
                raise CalError("The skew source changed unexpectedly.")
        except OSError as e:
            raise CalError("Cannot set skew source to %s: %s." % (mode, e.strerror))

    def prepare(self):
        """Always select the source with channel 20 disabled."""
        if self.reclaim:
            for ch in (INTERNAL, *INPUTS):
                self._extts(ch, 0)
            if self.source_fd is not None:
                self.set_source("off")
            self.reclaim = False
        if self.source_fd is None:
            return
        previous = os.pread(self.source_fd, 32, 0).decode().strip()
        if previous != "off":
            raise CalError("The skew output is already on. Stop its owner or use --reclaim "
                           "after a crash.")
        if self.source != "ethernet":
            self.set_source(self.source)

    def output(self, period_ns):
        """Square wave from the Ethernet PHC on JP1 pin 6. Zero turns it off."""
        # The Ethernet MAC can miss a start time that is too close and then stay
        # silent, so start 100 ms from now.
        req = struct.pack(PEROUT_FMT, 0, 100_000_000, period_ns // 10**9,
                          period_ns % 10**9, EMAC_OUTPUT, 0)
        for _ in range(50):
            try:
                fcntl.ioctl(self.emac, PEROUT_REQUEST, req)
                self.output_on = period_ns != 0
                return
            except OSError as e:
                if e.errno != errno.EBUSY:
                    raise CalError("cannot set the output on JP1 pin 6: %s" % e.strerror)
                time.sleep(0.02)
        raise CalError("The output on JP1 pin 6 is busy.")

    def read(self, timeout):
        events = []
        while select.select([self.mctc], [], [], timeout)[0]:
            timeout = 0
            try:
                data = os.read(self.mctc, EVENT.size * 30)
            except BlockingIOError:
                break
            except OSError as e:
                raise CalError("reading timestamps: %s" % e.strerror)
            for sec, nsec, frac, index, _ in EVENT.iter_unpack(data):
                events.append((index, (sec * 10**9 + nsec) * Q32 + frac))
        return events

    def rate(self):
        """PHC time per nominal time, from the clock's frequency adjustment."""
        buf = ctypes.create_string_buffer(256)      # struct timex, modes = 0
        if self.libc.clock_adjtime((~self.mctc << 3) | 3, buf) < 0:
            raise CalError("cannot read the MCTC's frequency adjustment")
        return 1 + struct.unpack_from("@l", buf, 16)[0] / 65536e6

    def close(self):
        try:
            self.release()
        finally:
            if self.ring_on:
                self.set_source("off")
            if self.output_on:
                self.output(0)


def read_build():
    try:
        with open(BUILD_INFO) as f:
            build = json.load(f)["build"]
        return {"version": str(build["version"]), "fpga_sha256": str(build["fpga_sha256"])}
    except (OSError, ValueError, KeyError) as e:
        raise CalError("cannot identify the FPGA image from %s: %s" % (BUILD_INFO, e))
