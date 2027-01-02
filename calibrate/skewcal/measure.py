"""Arithmetic on timestamps. Times are integers in units of 2^-32 ns."""

import bisect
import collections
import statistics

Q32 = 1 << 32
PAIR_WINDOW = 1000 * Q32        # an edge and its internal copy, at most 1 us apart
MAX_UNEVEN = 0.10               # see unevenness()
MAX_GAP = 0.02                  # see gap()
MAX_SPREAD_PS = 500
MAX_SHIFT_PS = 30               # between the halves of one measurement, see max_shift()


def paired(ref, ext):
    """Corresponding rising edges. Both lists are in order."""
    out, i = [], 0
    for t in ext:
        while i < len(ref) and ref[i] < t - PAIR_WINDOW:
            i += 1
        if i == len(ref):
            break
        if ref[i] <= t + PAIR_WINDOW:
            out.append((ref[i], t))
            i += 1
    return out


def match(ref, ext):
    return [b - a for a, b in paired(ref, ext)]


def ring_period(times):
    """Estimate the typical spacing, without assuming a steady phase step."""
    if len(times) < 10:
        raise ValueError("Too few edges to measure the ring rate.")
    period = statistics.median(b - a for a, b in zip(times, times[1:])) / Q32
    if period <= 0:
        raise ValueError("Invalid ring period.")
    return period


def unevenness(times, centers, rate, tick_ns):
    """How far the edges are from covering the counter's tick evenly, 0 to 1.

    Compares the share of edges in each bin of the channel with the bin's
    width. Only an even cover makes the rounding to bin centres average out.
    """
    if not times:
        return 1.0
    edge, widths = 0, []
    for c in centers:               # a centre is halfway between two edges
        widths.append(2 * (c - edge))
        edge = 2 * c - edge
    tick = tick_ns * rate * Q32
    phases = [((t - times[0]) % tick) / rate / Q32 for t in times]

    def nearest(p):
        i = bisect.bisect_left(centers, p)
        return min((abs(p - centers[k % len(centers)] - tick_ns * (k // len(centers))),
                    k % len(centers)) for k in (i - 1, i))

    # PHC time says nothing about where the tick starts. Try each bin for the
    # first edge and keep the one that puts the other edges on centres.
    start = min(centers, key=lambda c: sum(nearest((p + c) % tick_ns)[0]
                                           for p in phases[:200]))
    counts = collections.Counter(nearest((p + start) % tick_ns)[1] for p in phases)
    return sum(abs(counts[k] / len(phases) - w / tick_ns) for k, w in enumerate(widths)) / 2


def gap(times, rate, tick_ns):
    """Largest part of a tick that a steady sweep of these edges leaves out.

    The clocks differ by a nearly constant amount, so each edge is a fixed
    step further into the tick than the last. After a step of 0.04 ticks, for
    example, the edges only ever fall at 25 places. That can look even and
    still be too coarse to average out the rounding.
    """
    if len(times) < 3:
        return 1.0
    period = statistics.median(b - a for a, b in zip(times, times[1:]))
    index = [round((t - times[0]) / period) for t in times]
    slope = statistics.linear_regression(index, [t - times[0] for t in times]).slope
    step = slope / (tick_ns * rate * Q32)
    places = sorted(n * step % 1 for n in index)
    return max(places[0] + 1 - places[-1], *(b - a for a, b in zip(places, places[1:])))


def coverage(times, centers, rate, tick_ns):
    """How badly the edges cover the counter's tick. Up to 1 is good enough."""
    return max(unevenness(times, centers, rate, tick_ns) / MAX_UNEVEN,
               gap(times, rate, tick_ns) / MAX_GAP)


def summarize(diffs, cover, rate=1.0):
    # The driver scales both elapsed time and its skew correction. Convert
    # differences back to nominal ps before adding the saved correction.
    ps = [d * 1000 / Q32 / rate for d in diffs]
    mid = statistics.median(ps)
    kept = [p for p in ps if abs(p - mid) < 5000]
    half = len(kept) // 2
    shift = statistics.fmean(kept[half:]) - statistics.fmean(kept[:half])
    return {"mean": statistics.fmean(kept), "spread": statistics.stdev(kept),
            "pairs": len(kept), "stray": len(ps) - len(kept), "shift": shift,
            "cover": cover}


def max_shift(tick_ns, bins):
    """MAX_SHIFT_PS suits twelve bins in 2.5 ns. Wider bins add noise in proportion."""
    return MAX_SHIFT_PS * max(1, tick_ns * 12 / (2.5 * bins))


def problems(r, shift_limit):
    out = []
    if r["cover"] > 1:
        out.append("The edges did not cover the counter's tick evenly.")
    if r["spread"] > MAX_SPREAD_PS or r["stray"] > r["pairs"] / 100:
        out.append("The delay varies too much from edge to edge.")
    if abs(r["shift"]) > shift_limit:
        out.append("The delay changed by %.0f ps during the measurement." % abs(r["shift"]))
    return out
