"""The NEO Dock from above, PMOD sockets up and PCIe contacts down."""
import hashlib
import json
from pathlib import Path
import re

from skewcal import CalError
from skewcal.board import Board, Source

CONFIG = Path("/etc/mctc/dock.json")
# Channel order is a module property. The Dock geometry stays the same.
INPUTS = (("J9", 11), ("J9", 12), ("J9", 9), ("J9", 10), ("J9", 7),
          ("J9", 8), ("J9", 5), ("J9", 6), ("J13", 38), ("J13", 16))
DRAWING = {
    "width": 129, "height": 85, "pitch": 2.54,
    "art": [("part", 13, 0, 16, 13, "", "metal"),
            ("part", 36, 0, 16, 13, "J8", "metal"),
            ("part", 60, 0, 15, 10, "HDMI", "metal"),
            ("part", 82, 0, 13, 15, "USB", "metal"),
            ("part", 0, 20, 12, 16, "LAN", "metal"),
            ("part", 50, 27, 42, 33, "Tang Mega", "fpga"),
            ("part", 12, 16, 51, 5, "J14 · unused", "metal"),
            ("part", 46, 77, 33, 8, "PCIe", "metal"),
            ("part", 117, 33, 9, 20, "DIP", "metal"),
            ("hole", 6.5, 10, 3), ("hole", 6.5, 68, 3)],
    "connectors": [
        {"name": "J13", "kind": "header", "out": (0, 1), "rim": 69.2,
         "box": (11.2, 64, 51, 5.2), "label": (37, 61),
         "ends": [("40", "LAN", -1), ("1", "DIP", 1)]},
        {"name": "J9", "kind": "header", "out": (0, -1), "rim": 0,
         "box": (13.7, 0, 15.4, 5.2), "label": (21.4, 10),
         "ends": [("11/12", "LAN", -1), ("1/2", "J8", 1)]},
    ]}


def pin(header, n, inputs=INPUTS, perout=40):
    # Unfold the right-angle sockets above the board.
    pmod = header in ("J9", "J8")
    x = {"J9": 27.77, "J8": 50.77, "J13": 60.83}[header] - (n-1)//2 * 2.54
    y = (1.33 if n % 2 else 3.87) if pmod else (65.29 if n % 2 else 67.83)
    channel = inputs.index((header, n)) if (header, n) in inputs else None
    kind, short, name = "other", "", "unused"
    if channel is not None:
        kind, short = "input", "in %d" % channel
        name = header + " socket" if pmod else "10 MHz input"
    elif pmod and n <= 2:
        kind, short, name = "power", "3V3", "3.3 V supply"
    elif (pmod and n in (3, 4)) or (header == "J13" and n == 12):
        kind, short, name = "gnd", "GND", "ground"
    elif pmod:
        pass
    elif n == 11:
        kind, short, name = "power", "5 V", "5 V supply"
    elif n == perout:
        kind, short, name = "other", "OUT", "PEROUT output"
    elif n in (29, 30):
        kind, short, name = "power", "avoid", "configurable link"
    return dict(header=header, n=n, x=round(x, 2), y=y, kind=kind,
                short=short, long=name, channel=channel)


def matches(device, bins=14):
    dev = Path(device)
    return ((dev/"driver").resolve().name == "ptp-jclark-mctc" and
            len((dev/"channel0/bin_centers").read_text().split()) == bins)


def configured():
    from ._dock import layout
    from .tang_mega_osides import BOARD as mixed
    return mixed if layout(json.loads(CONFIG.read_text())["manifest"]) == 64 else BOARD


def discover(device, bins=14, inputs=INPUTS, output=14):
    from ._dock import identify, snapshot, validate
    path = CONFIG
    try:
        config = json.loads(path.read_text())
        unit, manifest = config["unit"], config["manifest"]
        if not re.fullmatch("[A-Za-z0-9_-]+", unit):
            raise ValueError("invalid card label")
        dev = identify(Path(device).name, manifest)
        if (not dev.samefile(device) or manifest["mctc"] != 3 or manifest["internal"] != 1
                or manifest["bins"] != bins or not (dev/"skew_source").exists()):
            raise ValueError("wrong source or device")
        rows = snapshot(dev)
        validate(rows, 11, bins)
        tables = [rows[f"channel{i}"]["bin_centers"] for i in range(11)]
        key = json.dumps([unit, dev.name, manifest["image_id"], f"J13-{output}", inputs, tables])
        return dict(version=manifest["image_id"], fpga_sha256=manifest["sha256"],
                    counter_hz=manifest["frequency"], path_id=hashlib.sha256(key.encode()).hexdigest())
    except (OSError, ValueError, KeyError, TypeError) as e:
        raise CalError(f"Check {path} and the active Dock image: {e}") from e


def source(name, mode):
    return Source(name, pin=("J13", 14), long="divided PCIe reference", mode=mode,
                  hint="Pin 14 is in the PCIe row, next to ground pin 12.",
                  setup="Disconnect both 10 MHz sources and all PPS inputs. Leave J14 empty. "
                        "Check both boot and running images before connecting anything.")


def offline(board, args, serve):
    from ._offline import run
    run(board, args, serve)


BOARD = Board(
    name="tang-mega-138k", inputs=tuple(range(len(INPUTS))), internal=len(INPUTS),
    sources=(source("pcie", "ring"), source("pcie-fixed", "fixed")),
    pins=tuple(pin(h, n) for h, count in (("J13", 40), ("J9", 12)) for n in range(1, count+1)), drawing=DRAWING,
    views={name: {"view": (-3, -15, 135, 104), "routes": {"J9": [(4, 84), (4, 42), (4, -11)]}} for name in ("pcie", "pcie-fixed")},
    jumper=("Start on **J13 pin 14**. Use a male plug for J9. The drawing shows its socket face "
            "with the upper row first. Check the pin numbers before connecting.",
            "Avoid **J13 pin 11 (5 V)**, pin 40 and J9 pins 1–4. Disconnect all other signals."),
    matches=matches, build_info=discover, offline=offline, tick_ps=10000, bins=14)
