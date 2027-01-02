"""The DE25-Nano, as seen from above: its pins, drawing and calibration signals.

Millimetres from the corner by the DC jack, with JP1 along the top. The pins
follow ../doc/wiring.md. The positions come from the photographs in Terasic's
manual, scaled by the 2.54 mm pitch of the headers.
"""

import errno
import fcntl
import os
import struct
import time

from skewcal import CalError
from skewcal.board import Board, Source
from skewcal.ptp import iow

WIDTH, HEIGHT, PITCH = 107, 68, 2.54

# x, y, width, height, label, kind
PARTS = [
    (-2, 5.9, 15, 10.4, "DC 5 V", "jack"),
    (-0.5, 23, 9.6, 15.8, "HDMI", "metal"),
    (0.2, 42, 4.6, 17.4, "", "white"),
    (16.4, 45.8, 12.8, 6.8, "Fan", "white"),
    (16.4, 55, 8.4, 7, "", "chip"),
    (97.4, 7.5, 10.2, 9.2, "USB-C", "metal"),
    (97.4, 20.2, 10.2, 9.2, "USB-C", "metal"),
    (84, 32.8, 26, 18.4, "Ethernet", "metal"),
    (39, 22.4, 23.2, 23.2, "", "fpga"),
    (45.8, 29.8, 9.6, 9, "FPGA", "die"),
    (31.1, 7.2, 7.4, 7, "", "chip"),
    (41.7, 7.2, 7.4, 7, "", "chip"),
    (51, 7.2, 14.6, 9.5, "", "chip"),
    (43.3, 50.5, 14.6, 10, "", "chip"),
    (20.2, 31.8, 10.2, 11.2, "", "chip"),
    (24.2, 17.4, 6.6, 9, "", "chip"),
    (73.9, 15.9, 8.2, 8.6, "", "chip"),
    (70.6, 44.2, 7.6, 7.6, "", "chip"),
    (80.8, 54, 4, 7.8, "", "switch"), (86.1, 54, 4, 7.8, "", "switch"),
    (91.2, 54, 4, 7.8, "", "switch"), (96.2, 54, 4, 7.8, "", "switch"),
    (88.3, 64.1, 4.6, 3.4, "", "chip"), (94.4, 64.1, 4.6, 3.4, "", "chip"),
]
HOLES = [(2.9, 3.1, 3), (104, 3.1, 3), (2.9, 65, 3), (104, 65, 3),
         (67.8, 16.6, 1.8), (32.8, 51.5, 1.8)]


def _function(header, n):
    """Kind, label and description of a pin."""
    if n == 11:
        return "power", "5 V", "5 V supply"
    if n == 29:
        return "power", "3.3 V", "3.3 V supply"
    if n in (12, 30):
        return "gnd", "GND", "ground"
    if 14 <= n <= 28 and n % 2 == 0:
        ch = (0 if header == "JP1" else 8) + (n - 14) // 2
        return "input", "in %d" % ch, "timestamp input, channel %d" % ch
    if n == 6:
        return "other", "out", "output of the %s" % ("Ethernet PHC" if header == "JP1" else "MCTC")
    if n in (1, 3):
        return "other", "10M", "10 MHz input"
    if n in (2, 4, 5) or 13 <= n <= 27:
        return "other", "low", "fake ground"
    if n in (8, 10, 32, 34):
        return "other", "UART", "serial port"
    if n in (36, 38):
        return "other", "I2C", "I2C"
    return "other", "", "not connected"


def pin(header, n):
    """One pin. Even pins are in the outer row, along the edge of the board."""
    col, outer = (n - 1) // 2, n % 2 == 0
    if header == "JP1":
        x, y = 23.3 + PITCH * col, 1.7 if outer else 4.24
    else:
        x, y = 71.56 - PITCH * col, 66.3 if outer else 63.76
    kind, short, long = _function(header, n)
    channel = (0 if header == "JP1" else 8) + (n - 14) // 2 if kind == "input" else None
    return {"header": header, "n": n, "x": round(x, 2), "y": y, "kind": kind,
            "short": short, "long": long, "channel": channel}


def _drawing():
    art = [("part", *p) for p in PARTS]
    art.append(("text", 90.5, 57.9, 2.3, "silk halo", "Switches"))
    art += [("hole", *h) for h in HOLES]
    # The small header in line with JP2 is easy to mistake for part of it.
    art.append(("rect", 5.9, 62.4, 12.9, 5.2, "header", 0.4))
    art += [("rect", 7.27 + PITCH * i - 0.35, y - 0.35, 0.7, 0.7, "stub", 0.1)
            for i in range(5) for y in (63.76, 66.3)]
    art.append(("text", 12.3, 59.6, 2, "silk", "ADC"))
    return {
        "width": WIDTH, "height": HEIGHT, "pitch": PITCH, "art": art,
        "connectors": [
            {"name": "JP1", "kind": "header", "out": (0, -1), "rim": 0,
             "box": (21.95, 0.35, 50.96, 5.25), "label": (76.8, 2.95),
             "ends": [("pin 1", "DC jack", -1), ("pin 40", "USB-C", 1)]},
            {"name": "JP2", "kind": "header", "out": (0, 1), "rim": HEIGHT,
             "box": (21.95, 62.4, 50.96, 5.25), "label": (76.8, 65),
             "ends": [("pin 1", "switches", 1), ("pin 40", "ADC", -1)]},
        ]}


# The jumper crosses the board where there are no pins, beside the headers.
_ROUTE = [(20.4, -11.5), (20.4, 1), (20.4, 16), (25, 24), (23.4, 36), (22, 47), (20.4, 52),
          (20.4, 66), (20.4, HEIGHT + 12)]
_JP1_VIEW = {"view": (-3.5, -17, WIDTH + 7, HEIGHT + 28), "routes": {"JP2": _ROUTE}}
_JP2_VIEW = {"view": (-3.5, -11, WIDTH + 7, HEIGHT + 28),
             "routes": {"JP1": [(x, HEIGHT - y) for x, y in _ROUTE]}}


# -- the Ethernet PHC

EMAC_DEV = "/dev/ptp_emac0"
EMAC_OUTPUT = 1                 # the periodic output on JP1 pin 6
PEROUT_FMT = "=qI4xqI4xII16x"
PEROUT_REQUEST = iow(3, struct.calcsize(PEROUT_FMT))


class EthernetOutput:
    """The square wave from the Ethernet PHC on JP1 pin 6."""

    def __init__(self):
        self.fd = os.open(EMAC_DEV, os.O_RDWR)

    def set(self, period_ns):
        """Start the output with this period. Zero turns it off."""
        # The Ethernet MAC can miss a start time that is too close and then stay
        # silent, so start 100 ms from now.
        req = struct.pack(PEROUT_FMT, 0, 100_000_000, period_ns // 10**9,
                          period_ns % 10**9, EMAC_OUTPUT, 0)
        for _ in range(50):
            try:
                fcntl.ioctl(self.fd, PEROUT_REQUEST, req)
                return
            except OSError as e:
                if e.errno != errno.EBUSY:
                    raise CalError("cannot set the output on JP1 pin 6: %s" % e.strerror)
                time.sleep(0.02)
        raise CalError("The output on JP1 pin 6 is busy.")


def matches(device):
    """Whether the MCTC is in this board's own FPGA, and not on a card in some slot."""
    if os.path.basename(os.path.realpath(device + "/subsystem")) != "platform":
        return False
    try:
        with open("/proc/device-tree/compatible", "rb") as f:
            return b"terasic,de25-nano" in f.read().split(b"\0")
    except FileNotFoundError:
        return False


_RING = {"pin": ("JP2", 40), "long": "skew calibration output",
         "setup": "The FPGA supplies the signal. You don’t need a 10 MHz reference.",
         "hint": "Pin 40 is the end pin on the outer row of JP2, next to the small ADC header."}

BOARD = Board(
    name="de25-nano",
    inputs=tuple(range(16)),
    internal=20,
    sources=(
        Source("ring", mode="ring", **_RING),
        Source("fixed", mode="fixed", **_RING),
        # One period can keep the edges at the same few places within a counter
        # tick, if the two clocks differ by an unlucky amount.
        Source("ethernet", pin=("JP1", 6), long="output of the Ethernet PHC",
               setup="Use independent clocks for Ethernet and the MCTC.",
               periods=(2_000_000, 1_900_000, 2_130_000, 2_310_000, 1_970_000, 2_070_000),
               clock="Ethernet PHC", open=EthernetOutput),
    ),
    pins=tuple(pin(h, n) for h in ("JP1", "JP2") for n in range(1, 41)),
    drawing=_drawing(),
    views={"ring": _JP2_VIEW, "fixed": _JP2_VIEW, "ethernet": _JP1_VIEW},
    jumper=("Get **one Dupont jumper**, 10–20 cm long, with a female socket on each end.",
            "The jumper carries a 3.3 V signal. **Keep it off the red pins.** Connecting it to "
            "5 V can damage the FPGA."),
    matches=matches,
    build_info="/usr/share/doc/de25-nano-core-timing/build-info.json",
    tick_ps=2500,
    bins=12,
)
