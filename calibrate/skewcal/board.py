"""What the program needs to know about a board. See boards/ for the boards."""

import dataclasses
from collections.abc import Callable

from . import CalError


@dataclasses.dataclass(frozen=True)
class Source:
    """A signal that the board can send to its inputs through a jumper.

    The FPGA's own sources run freely, and the driver starts one when its mode
    is written to skew_source. Any other source has an output that open()
    gives, with set(period_ns) to start it and set(0) to stop it. It keeps a
    steady phase step against the counter, so it needs periods to choose from.
    """

    name: str
    pin: tuple                      # connector and number
    long: str                       # the pin's function, in words
    setup: str                      # what the user should know before starting
    hint: str | None = None         # how to find the pin
    mode: str | None = None
    periods: tuple = ()             # in ns
    clock: str | None = None        # what the periods are counted by
    open: Callable | None = None


@dataclasses.dataclass(frozen=True)
class Board:
    """A board, seen from above. Lengths are in millimetres from a corner.

    pins        a list of dicts: header, n, x, y, kind (input, source, gnd, power or
                other), short and long (its function), and channel or None
    drawing     what static/board.js draws, apart from the pins. See there.
    views       for each source, the part of the plane to show and the jumper's route to
                each of the other connectors
    """

    name: str
    inputs: tuple                   # channels, in the order of the list on the page
    internal: int                   # channel with the internal copy of the signal
    sources: tuple                  # Source, the preferred one first
    pins: tuple
    drawing: dict
    views: dict
    jumper: tuple                   # what the user needs and what to avoid, **bold** allowed
    matches: Callable               # whether a device, a directory in sysfs, is on this board
    build_info: str | Callable      # build-info.json or a device-specific reader
    tick_ps: int                    # for the simulation
    bins: int                       # for the simulation

    offline: Callable | None = None

    # A sampler can address a subset of the common correction table.
    samples_per_tick: tuple = ()

    def indices(self, ch):
        n = self.samples_per_tick[ch] if self.samples_per_tick else self.bins
        return [(2*i+1)*self.bins//(2*n) for i in range(n)]

    def physical_centers(self, ch, values):
        """Centres for estimating phase coverage, in ns."""
        if not self.samples_per_tick:
            return values
        indices = self.indices(ch)
        tick = self.tick_ps / 1000
        # The default table rounds to a grid finer than the sampler.
        # Inferring widths from rounded centres compounds that error.
        if all(abs(values[i] - tick*(i+0.5)/self.bins) < 1e-6 for i in indices):
            return [tick*(i+0.5)/len(indices) for i in range(len(indices))]
        return [values[i] for i in indices]

    def source(self, name):
        for s in self.sources:
            if s.name == name:
                return s
        raise CalError("This board has no source %s. It has %s." %
                       (name, ", ".join(s.name for s in self.sources)))

    def input_pin(self, channel):
        return next(p for p in self.pins if p["channel"] == channel)

    def input_name(self, channel):
        p = self.input_pin(channel)
        return "%s pin %s" % (p["header"], p["n"])

    def source_name(self, name):
        return "%s pin %s" % self.source(name).pin

    def export(self, name):
        """All that a front end needs to draw the board and list its inputs."""
        source = self.source(name)
        pins = []
        for p in self.pins:
            if (p["header"], p["n"]) == source.pin:
                p = {**p, "kind": "source", "short": "OUT", "long": source.long}
            pins.append(p)
        return {**self.drawing, **self.views[name], "pins": pins, "source": source.pin,
                "inputs": list(self.inputs), "setup": source.setup, "jumper": self.jumper}
