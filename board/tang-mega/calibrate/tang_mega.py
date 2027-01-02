"""The NEO Dock from above, PMOD sockets up and PCIe contacts down."""
import hashlib
import json
from pathlib import Path
import re

from skewcal import CalError
from skewcal.board import Board, Source

# J14 pin order on the shared Dock. J9 has horizontal sockets, so move
# the jumper only on the vertical header, including its eight J9 aliases.
CONFIG = Path("/etc/mctc/dock.json")
J9 = (12, 11, 10, 9, 8, 7, 6, 5)
DRAWING = {
    "width": 129, "height": 85, "pitch": 2.54,
    "art": [("part", 13, 0, 16, 13, "J9", "metal"),
            ("part", 36, 0, 16, 13, "J8", "metal"),
            ("part", 60, 0, 15, 10, "HDMI", "metal"),
            ("part", 82, 0, 13, 15, "USB", "metal"),
            ("part", 0, 20, 12, 16, "LAN", "metal"),
            ("part", 50, 27, 42, 33, "Tang Mega", "fpga"),
            ("part", 14, 64, 50, 5, "J13", "metal"),
            ("part", 46, 77, 33, 8, "PCIe", "metal"),
            ("part", 117, 33, 9, 20, "DIP", "metal"),
            ("hole", 6.5, 10, 3), ("hole", 6.5, 68, 3)],
    "connectors": [
        {"name": "J14", "kind": "header", "out": (0, -1), "rim": 15.6,
         "box": (11.2, 15.6, 51.1, 5.4), "label": (37, 24),
         "ends": [("pin 1", "the LAN jack", -1), ("pin 40", "HDMI", 1)]},
    ]}


def pin(n):
    channel = (n - 1) ^ 1 if n <= 8 else None
    kind, short, name = "other", "", "unused"
    if channel is not None:
        kind, short, name = "input", "in %d" % channel, "also J9 pin %d" % J9[n-1]
    elif n == 11:
        kind, short, name = "power", "5 V", "5 V supply"
    elif n == 12:
        kind, short, name = "gnd", "GND", "ground"
    elif n in (29, 30):
        kind, short, name = "power", "avoid", "configurable link"
    return dict(header="J14", n=n, x=round(12.58 + (n-1)//2 * 2.54, 2),
                y=19.56 if n % 2 else 17.02, kind=kind, short=short, long=name,
                channel=channel)


def matches(device):
    return (Path(device)/"driver").resolve().name == "ptp-jclark-mctc"


def discover(device):
    from ._dock import identify, snapshot, validate
    path = CONFIG
    try:
        config = json.loads(path.read_text())
        unit, manifest = config["unit"], config["manifest"]
        if not re.fullmatch("[A-Za-z0-9_-]+", unit):
            raise ValueError("invalid card label")
        dev = identify(Path(device).name, manifest)
        if (not dev.samefile(device) or manifest["mctc"] != 3 or manifest["internal"] != 1
                or manifest["skew"] != "W21" or not (dev/"skew_source").exists()):
            raise ValueError("wrong source or device")
        rows = snapshot(dev)
        validate(rows, 9)
        tables = [rows[f"channel{i}"]["bin_centers"] for i in range(9)]
        key = json.dumps([unit, dev.name, manifest["image_id"], "J14", tables])
        return dict(version=manifest["image_id"], fpga_sha256=manifest["sha256"],
                    counter_hz=manifest["frequency"], path_id=hashlib.sha256(key.encode()).hexdigest())
    except (OSError, ValueError, KeyError, TypeError) as e:
        raise CalError(f"Check {path} and the active Dock image: {e}") from e


def source(name, mode):
    return Source(name, pin=("J14", 14), long="divided PCIe reference", mode=mode,
                  hint="Pin 14 is on the PMOD side, next to ground pin 12.",
                  setup="Use a fitted **J14** header. Leave J9 and J8 empty. "
                        "Check both boot and running images before connecting anything.")


def offline(board, args, serve):
    from ._offline import run
    run(board, args, serve)


BOARD = Board(
    name="tang-mega-138k", inputs=tuple(range(8)), internal=8,
    sources=(source("pcie", "ring"), source("pcie-fixed", "fixed")),
    pins=tuple(pin(n) for n in range(1, 41)), drawing=DRAWING,
    views={name: {"view": (-3, -4, 135, 92), "routes": {}} for name in ("pcie", "pcie-fixed")},
    jumper=("Use a **female-to-female jumper** on J14. Keep one end on pin 14.",
            "Avoid **pin 11 (5 V)**. Move the other end only among pins 1 to 8."),
    matches=matches, build_info=discover, offline=offline, tick_ps=10000, bins=14)
