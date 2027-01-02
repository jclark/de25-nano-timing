#!/usr/bin/env python3
"""Check unbind, feedback phase coverage and restoration with no jumper."""
from collections import Counter
import json
import os
from pathlib import Path
import signal
import sys
import time
from types import SimpleNamespace

sys.path.insert(0, str(Path("mctc-skew").resolve()))
from skewcal import CalError, ptp
from skewcal.boards import _dock, _offline, tang_mega
from skewcal.measure import MAX_UNEVEN, Q32, unevenness

dev = Path("/sys/bus/pci/devices") / sys.argv[1]
clock_dir, = (dev/"ptp").glob("ptp[0-9]*")
ptp.MCTC_DEV = "/dev/" + clock_dir.name
_offline.LIBRARY = Path("mctc-bar.so").resolve()
tang_mega.CONFIG = Path("dock-test.json")
tang_mega.CONFIG.write_text(json.dumps(dict(unit="test", manifest=json.loads(
    Path("manifest.json").read_text()))))
board = tang_mega.configured()
initial = _dock.snapshot(dev)
if not board.matches(dev):
    raise SystemExit("wrong card")
board.build_info(dev)
clock = ptp.Device()
try:
    try:
        with _offline.exclusive(board, None):
            raise AssertionError("detached an open PHC")
    except CalError as exc:
        if "device in use" not in str(exc):
            raise
        print("PASS busy PHC rejected", flush=True)
    clock.listen([board.internal])
except CalError as exc:
    if "fractions" not in str(exc):
        raise
    print("Fractional PTP unsupported", flush=True)
else:
    print("Fractional PTP accepted", flush=True)
finally:
    clock.close()
    os.close(clock.mctc)
    for fd in [clock.source_fd, *clock.skew_fd.values(), *clock.prescaler_fd.values()]:
        os.close(fd)


def interrupt(args, device):
    device.prepare()
    device.listen([board.internal])
    os.kill(os.getpid(), signal.SIGKILL)


try:
    _dock.write(dev/"channel0/skew", "-0.375")
    _dock.write(dev/"channel1/bin_centers", " ".join(str(i/(8 if board.bins == 64 else 2)) for i in range(board.bins)))
    _dock.write(dev/"channel8/prescaler", "10000")
    wanted = _dock.snapshot(dev)
    for mode in ("pcie", "pcie-fixed", "pcie"):
        with _offline.exclusive(board, mode) as device:
            backup = json.loads(_offline.BACKUP.read_text())
            if backup["rows"] != wanted or backup["manifest"]["image_id"] != device.build["version"]:
                raise CalError("invalid recovery file")
            device.prepare()
            device.listen([board.internal])
            times = []
            end = time.monotonic() + 12
            # Match Session.tick_measure: keep the existing observations
            # and check another half batch, up to three full batches.
            for target in range(2048, 6145, 1024):
                while len(times) < target:
                    times.extend(stamp for ch, stamp in device.read(0.05) if ch == board.internal)
                    if time.monotonic() > end:
                        raise CalError("internal signal timeout")
                counts = Counter(t % (10*Q32) for t in times)
                score = unevenness(times, device.bins(board.internal), 1, 10)
                print(mode, len(times), "edges", len(counts), "phases", round(score, 4),
                      "unevenness", sorted(counts.values()), flush=True)
                if len(counts) == 14 and score <= MAX_UNEVEN:
                    break
            else:
                raise CalError("poor coverage")
        if wanted != _dock.snapshot(dev):
            raise CalError("restore mismatch")
    try:
        _offline.run(board, SimpleNamespace(source=None), interrupt)
    except CalError as exc:
        if "interrupted" not in str(exc):
            raise
    else:
        raise CalError("missed interruption")
    if wanted != _dock.snapshot(dev) or _dock.read(dev/"skew_source") != "off":
        raise CalError("failed interrupt recovery")
    print("PASS interrupted capture, binding and correction recovery")
finally:
    _dock.restore(dev, initial, board.bins)
