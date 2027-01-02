"""The MCTC through Linux's PTP interface and its driver's files in sysfs."""

import ctypes
import errno
import fcntl
import json
import os
import select
import struct

from . import CalError, boards
from .measure import Q32

MCTC_DEV = "/dev/ptp_mctc"


def iow(nr, size):
    """The number of a PTP ioctl."""
    return 1 << 30 | size << 16 | ord("=") << 8 | nr


EXTTS_FMT = "=II8x"
EXTTS_REQUEST2 = iow(11, struct.calcsize(EXTTS_FMT))
EVENT = struct.Struct("=qIiII8x")
ENABLE, RISING, FRAC = 1, 2, 32


def sysfs(st):
    """The directory in sysfs of the device behind a PTP clock, from its os.stat()."""
    return os.path.realpath("/sys/dev/char/%d:%d/device" % (os.major(st.st_rdev),
                                                            os.minor(st.st_rdev)))


class Device:
    """The MCTC, its timestamps and the calibration signal.

    sim.Device has the same methods. Another way to reach the MCTC needs a
    class of its own, since all of this may go through a different path.
    """

    dry_run = False

    def __init__(self, reclaim=False, source=None):
        self.generator = None
        try:
            self.mctc = os.open(MCTC_DEV, os.O_RDWR | os.O_NONBLOCK)
            self.sysfs = sysfs(os.fstat(self.mctc))
            self.board = boards.identify(self.sysfs)
            try:
                self.source_fd = os.open(self.sysfs + "/skew_source", os.O_RDWR)
            except FileNotFoundError:
                self.source_fd = None
            self.source = self.choose_source(source)
            if self.source.open:
                self.generator = self.source.open()
        except OSError as e:
            raise CalError("cannot open %s: %s. Run as root, with the timing core "
                           "loaded." % (e.filename, e.strerror))
        # Open while still root. Probe for busy channels through skew and
        # temporarily bypass any prescalers for the slow jumper signal.
        self.skew_fd = {}
        self.prescaler_fd = {}
        self.saved_prescaler = {}
        for ch in (*self.board.inputs, self.board.internal):
            self.skew_fd[ch] = os.open("%s/channel%d/skew" % (self.sysfs, ch), os.O_RDWR)
            path = "%s/channel%d/prescaler" % (self.sysfs, ch)
            if os.path.exists(path):
                self.prescaler_fd[ch] = os.open(path, os.O_RDWR)
        self.reclaim = reclaim
        self.enabled = []
        self.output_on = self.ring_on = False
        self.libc = ctypes.CDLL(None, use_errno=True)
        self.build = read_build(self.board, self.sysfs)
        self.tick_ns = 1e9 / self.build["counter_hz"]

    def choose_source(self, name):
        """The named source, or the first that works with this core and driver."""
        usable = [s for s in self.board.sources if self.source_fd is not None or not s.mode]
        wanted = self.board.source(name) if name else None
        if wanted in usable:
            return wanted
        if usable and not wanted:
            return usable[0]
        raise CalError("This core and driver do not provide a ring output." + "".join(
            " Use --source %s with independent clocks." % s.name for s in usable))

    def skew_text(self, ch):
        return os.pread(self.skew_fd[ch], 64, 0).decode().strip()

    def skew_ps(self, ch):
        return float(self.skew_text(ch)) * 1000

    def bins(self, ch):
        with open("%s/channel%d/bin_centers" % (self.sysfs, ch)) as f:
            return self.board.physical_centers(ch, [float(x) for x in f.read().split()])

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

    def _prescale(self, ch, value, save=False):
        fd = self.prescaler_fd[ch]
        if save:
            previous = os.pread(fd, 64, 0).strip()
        written = os.pwrite(fd, value, 0)
        if save:
            self.saved_prescaler[ch] = previous
        if written != len(value) or os.pread(fd, 64, 0).strip() != value:
            raise OSError(errno.EIO, "prescaler readback failed")

    def listen(self, channels):
        """Timestamp rising edges on these channels and forget old events."""
        self.release()
        self.read(0)
        for ch in channels:
            try:
                if ch in self.prescaler_fd:
                    self._prescale(ch, b"1", save=True)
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
        for ch, value in list(getattr(self, "saved_prescaler", {}).items()):
            if ch in self.enabled:
                continue
            try:
                self._prescale(ch, value)
                del self.saved_prescaler[ch]
            except OSError as e:
                errors.append("channel %d prescaler: %s" % (ch, e.strerror))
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
        """Always select the source with the internal channel disabled."""
        if self.reclaim:
            for ch in (self.board.internal, *self.board.inputs):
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
        if self.source.mode:
            self.set_source(self.source.mode)

    def output(self, period_ns):
        """Start a source that has periods to choose from. Zero turns it off."""
        self.generator.set(period_ns)
        self.output_on = period_ns != 0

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


def read_build(board, device=None):
    if callable(board.build_info):
        return board.build_info(device)
    try:
        with open(board.build_info) as f:
            build = json.load(f)["build"]
        return {"version": str(build["version"]), "fpga_sha256": str(build["fpga_sha256"]),
                "counter_hz": int(build["counter_hz"])}
    except (OSError, ValueError, KeyError) as e:
        raise CalError("cannot identify the FPGA image from %s: %s" % (board.build_info, e))
