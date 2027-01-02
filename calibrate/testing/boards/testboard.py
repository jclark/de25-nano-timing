"""An invented board for the tests, as unlike the DE25-Nano as possible.

One connector is on the right edge and one is inland. The channels have gaps and
do not follow the pins. The counter's tick is 10 ns with 14 bins.
"""

from skewcal.board import Board, Source

CHANNELS = {("P7", 3): 9, ("P7", 4): 2, ("P7", 5): 11, ("P7", 6): 3, ("P7", 8): 5,
            ("CN2", 2): 17, ("CN2", 5): 12}


def pin(header, n):
    col, outer = (n - 1) // 2, n % 2 == 0
    along = 2.54 * col
    x, y = ((78.3 if outer else 75.76, 20 + along) if header == "P7" else
            (60 - along, 86.3 if outer else 83.76))
    channel = CHANNELS.get((header, n))
    return {"header": header, "n": n, "x": round(x, 2), "y": round(y, 2),
            "kind": "input" if channel is not None else "power" if n == 1 else "other",
            "short": "" if channel is None else "in %d" % channel,
            "long": "not connected" if channel is None else "channel %d" % channel,
            "channel": channel}


DRAWING = {
    "width": 80, "height": 100, "pitch": 2.54,
    "art": [("part", 10, 10, 20, 20, "FPGA", "fpga"), ("hole", 4, 4, 3)],
    "connectors": [
        {"name": "P7", "kind": "header", "out": (1, 0), "rim": 80,
         "box": (74.4, 18.6, 5.3, 12.9), "label": (77, 35),
         "ends": [("pin 1", "the top", -1), ("pin 10", "the bottom", 1)]},
        {"name": "CN2", "kind": "header", "out": (0, 1), "rim": 88,
         "box": (48.5, 82.4, 12.9, 5.3), "label": (66, 85),
         "ends": [("pin 1", "the right", 1), ("pin 10", "the left", -1)]},
    ]}
# One route is given. Without one, the jumper goes straight across.
VIEWS = {"ring": {"view": (-3, -3, 104, 120), "routes": {"P7": [(50, 99), (66, 97), (70, 60)]}},
         "pps": {"view": (-3, -3, 104, 120), "routes": {}}}

BOARD = Board(
    name="testboard",
    inputs=tuple(sorted(CHANNELS.values())),
    internal=30,
    sources=(Source("ring", pin=("CN2", 9), long="calibration output", mode="ring",
                    setup="Nothing else is needed."),
             Source("pps", pin=("P7", 10), long="clock output", clock="other clock",
                    periods=(2_000_000, 1_900_000, 2_130_000), setup="Use **two** clocks.",
                    hint="Pin 10 is at the bottom.")),
    pins=tuple(pin(h, n) for h in ("P7", "CN2") for n in range(1, 11)),
    drawing=DRAWING,
    views=VIEWS,
    jumper=("Get a **jumper**.", "Keep it off <5 V."),
    matches=lambda device: False,
    build_info="/nonexistent/build-info.json",
    tick_ps=10000,
    bins=14,
)
