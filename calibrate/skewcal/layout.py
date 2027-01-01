"""The board as seen from above: where the pins are and what they do.

Millimetres from the corner by the DC jack, with JP1 along the top. The pins
follow wiring.md. The positions come from the photographs in Terasic's
manual, scaled by the 2.54 mm pitch of the headers.
"""

INPUTS = range(16)
INTERNAL = 20                   # internal copy of the selected signal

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
# What is at the pin 1 end and at the pin 40 end of each header.
LANDMARKS = {"JP1": ("DC jack", "USB-C"), "JP2": ("switches", "ADC")}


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
        return (("source", "OUT", "output of the Ethernet PHC") if header == "JP1" else
                ("other", "out", "output of the MCTC"))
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
    return {"header": header, "n": n, "col": col, "x": round(x, 2), "y": y, "kind": kind,
            "short": short, "long": long, "channel": channel}


def input_pin(channel):
    return pin("JP1" if channel < 8 else "JP2", 14 + 2 * (channel % 8))


def input_name(channel):
    p = input_pin(channel)
    return "%s pin %d" % (p["header"], p["n"])


def source_pin(source):
    return ("JP1", 6) if source == "ethernet" else ("JP2", 40)


def source_name(source):
    return "%s pin %d" % source_pin(source)


def export(source):
    pins = [pin(h, n) for h in ("JP1", "JP2") for n in range(1, 41)]
    if source != "ethernet":
        for p in pins:
            if p["kind"] == "source":
                p.update(kind="other", short="out")
            if (p["header"], p["n"]) == source_pin(source):
                p.update(kind="source", short="OUT", long="skew calibration output")
    return {"width": WIDTH, "height": HEIGHT, "pitch": PITCH, "parts": PARTS, "holes": HOLES,
            "landmarks": LANDMARKS, "source": source_pin(source),
            "pins": pins}
