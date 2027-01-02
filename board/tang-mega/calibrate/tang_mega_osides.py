"""Mixed sampler image. Calibrate relative skew within the PMOD group."""
from functools import partial

from skewcal.board import Board, Source
from . import tang_mega as dock
from ._dock import OSIDES_SAMPLES

INPUTS = tuple((h, n) for h in ("J8", "J9") for n in (5, 7, 9, 11))
DRAWING = {
    **dock.DRAWING,
    "art": [(*part[:5], "", "metal") if part[5:6] == ("J8",) else part
            for part in dock.DRAWING["art"]],
    "connectors": [
        *dock.DRAWING["connectors"],
        {"name": "J8", "kind": "header", "out": (0, -1), "rim": 0,
         "box": (36.7, 0, 15.4, 5.2), "label": (44.4, 10),
         "ends": [("11/12", "J9", -1), ("1/2", "HDMI", 1)]},
    ]}


def pin(h, n):
    p = dock.pin(h, n, INPUTS, perout=2)
    if p["channel"] is not None:
        sampler = "OSIDES64" if OSIDES_SAMPLES[p["channel"]] == 64 else "IDES8"
        p.update(long=f"{h} socket, {sampler}")
    elif h == "J13" and n in (6, 8):
        p.update(short="10M", long="10 MHz input")
    return p


def source(name, mode):
    return Source(name, pin=("J13", 4), long="divided PCIe reference", mode=mode,
                  hint="Pin 4 is the second pin in the PCIe row from the DIP switch end.",
                  setup="Disconnect all inputs and the camera. Check both running and boot images.")


BOARD = Board(
    name="tang-mega-osides", inputs=tuple(range(8)), internal=10,
    sources=(source("pcie", "ring"), source("pcie-fixed", "fixed")),
    pins=tuple(pin(h, n) for h, count in (("J13", 40), ("J9", 12), ("J8", 12))
               for n in range(1, count+1)), drawing=DRAWING,
    views={name: {"view": (-3, -15, 135, 104),
                  "routes": {h: [(4, 84), (4, 42), (4, -11)] for h in ("J8", "J9")}}
           for name in ("pcie", "pcie-fixed")},
    jumper=("Start on **J13 pin 4**. Use a male plug for J8 or J9. "
            "Use pins 5, 7, 9 and 11 in the row farther from the PCB.",
            "Avoid **J13 pin 11 (5 V)**, pin 2 and PMOD pins 1–4."),
    matches=partial(dock.matches, bins=64),
    build_info=partial(dock.discover, bins=64, inputs=INPUTS, output=4),
    offline=dock.offline, tick_ps=10000, bins=64, samples_per_tick=OSIDES_SAMPLES)
