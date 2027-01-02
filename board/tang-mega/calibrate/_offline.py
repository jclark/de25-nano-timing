"""Temporarily detach the Dock. The parent retains responsibility for cleanup."""
import contextlib
import fcntl
import json
import os
from pathlib import Path
import signal
import subprocess
import sys

from skewcal import CalError, ptp
from . import _dock
from ._fifo import Bar, Device, check

OVERRIDE = "mctc-offline"
LIBRARY = "/usr/local/lib/mctc-bar.so"
BACKUP = Path("/run/mctc-dock-recovery.json")


def command(dev, expected, value):
    with (dev/"config").open("r+b", buffering=0) as f:
        def current():
            return int.from_bytes(os.pread(f.fileno(), 2, 4), "little")
        check(current() == expected, "unexpected PCI command")
        check(os.pwrite(f.fileno(), value.to_bytes(2, "little"), 4) == 2 and
              current() == value, "cannot change memory decoding")


@contextlib.contextmanager
def exclusive(board, name, *, measurement=False):
    source = board.source(name) if name else board.sources[0]
    with open("/run/lock/mctc-dock.lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        dev = Path(ptp.sysfs(os.stat(ptp.MCTC_DEV)))
        check(board.matches(dev), "wrong PHC parent")
        build = board.build_info(dev)
        rows = _dock.snapshot(dev)
        _dock.validate(rows, board.internal + 1, board.bins)
        check(build == board.build_info(dev), "tables changed")
        check(_dock.read(dev/"skew_source") == "off", "source is active")
        driver = (dev/"driver").resolve(strict=True)
        override = dev/"driver_override"
        check(_dock.read(override) in ("", "(null)"), "PCI driver override already set")
        check(not BACKUP.exists(), f"recover previous session from {BACKUP} first")
        check((dev/"resource0").stat().st_size == 1 << 20 and
              _dock.read(dev/"vendor") == "0x22c2" and _dock.read(dev/"device") == "0x4d43",
              "wrong PCI function")
        for path in (ptp.MCTC_DEV, dev/"resource0"):
            result = subprocess.run(["fuser", "-s", path])
            check(result.returncode == 1, f"device in use: {path}")
        # The kernel refuses the write if any input already has a listener.
        for channel, row in rows.items():
            _dock.write(dev/channel/"skew", row["skew"])
        from .tang_mega import CONFIG
        manifest = json.loads(CONFIG.read_text())["manifest"]
        check(manifest["image_id"] == build["version"], "configuration changed")
        _dock.save(BACKUP, dict(bdf=dev.name, rows=rows, manifest=manifest))
        try:
            _dock.write(override, OVERRIDE)
            (driver/"unbind").write_text(dev.name)
            check(not (dev/"driver").exists() and _dock.read(dev/"enable") == "0",
                  "PCI device still enabled")
            with (dev/"resource0").open("r+b", buffering=0) as resource:
                fcntl.flock(resource, fcntl.LOCK_EX | fcntl.LOCK_NB)
                command(dev, 0, 2)
                try:
                    bar = Bar(resource.fileno(), LIBRARY)
                    with contextlib.closing(bar.mapping):
                        device = Device(bar, board, source, build, rows)
                        device.identity()
                        try:
                            device.initialize(measurement=measurement)
                            yield device
                        finally:
                            device.close()
                finally:
                    command(dev, 2, 0)
        finally:
            override.write_text("\n")
            check(_dock.read(override) in ("", "(null)"), "override stuck")
            if not (dev/"driver").exists():
                (driver/"bind").write_text(dev.name)
            check(board.matches(dev), "driver rebind failed")
            _dock.restore(dev, rows, board.bins)
            check(board.build_info(dev) == build, "calibration identity changed")
            subprocess.run(["udevadm", "settle", "--timeout=5"], check=True)
            check(Path(ptp.sysfs(os.stat(ptp.MCTC_DEV))) == dev, "PHC link changed")
            BACKUP.unlink()
            print("Restored driver and corrections. Set the new PHC time before starting clients.",
                  file=sys.stderr)


def run(board, args, serve):
    # Block interruption during changes of ownership. The child serves the UI
    # after dropping privileges. Even SIGKILL of that child releases capture.
    signals = {signal.SIGINT, signal.SIGTERM, signal.SIGHUP}
    before = signal.pthread_sigmask(signal.SIG_BLOCK, signals)
    try:
        with exclusive(board, args.source) as device:
            pid = os.fork()
            if not pid:
                try:
                    # The mapping survives close. Do not give the UI the resource fd.
                    os.closerange(3, os.sysconf("SC_OPEN_MAX"))
                    signal.pthread_sigmask(signal.SIG_SETMASK, before)
                    serve(args, device)
                except BaseException as exc:
                    print(f"offline calibration: {exc}", file=sys.stderr)
                    os._exit(1)
                os._exit(0)
            while True:
                done, status = os.waitpid(pid, os.WNOHANG)
                if done:
                    break
                if signal.sigtimedwait(signals, 0.1):
                    try:
                        os.kill(pid, signal.SIGTERM)
                    except ProcessLookupError:
                        pass
            check(status == 0, "offline calibration interrupted")
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, before)
