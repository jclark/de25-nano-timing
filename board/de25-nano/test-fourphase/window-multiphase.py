"""Summarise the timing trial from place-multiphase.sh.

Usage: python3 window-multiphase.py DIR/rptw [-v]
Report bin widths in ps and RMS quantisation error for uniform edges.
"""
from collections import defaultdict
from pathlib import Path
import re
import statistics
import sys

PERIOD = 2500  # ps


def parse(path, kind):
    """Pin delay, clock delay from the latch edge and register increment in ns."""
    arrival, required = path.read_text().split('Data Required Path', 1)
    summary, arrival = arrival.split('Data Arrival Path', 1)

    def total(line):
        return float(line.split(';')[1])

    launch = total(next(line for line in arrival.splitlines()
                        if 'clock path' in [x.strip() for x in line.split(';')]))
    data = float(re.search(r'Data Arrival Time\s*;\s*([-\d.]+)', summary)[1])
    latch = float(re.search(r';\s*([-\d.]+)\s*;\s*[-\d.]+\s*;[^\n]*latch edge time', required)[1])
    clock = total(next(line for line in required.splitlines()
                       if re.search(r'u_cap_[ab]\|r\[\d+\]\[\d+\]\|clk', line)))
    field = ' uTsu ' if kind == 'setup' else ' uTh '
    row = next(line for line in required.splitlines() if field in line)
    return data - launch, clock - latch, float(row.split(';')[2])


def main(directory, verbose):
    reports = defaultdict(dict)
    for path in directory.glob('*_setup.rpt'):
        corner, key = path.stem.split('__')
        ch, k, _ = key.split('_')
        route, clock, setup = parse(path, 'setup')
        _, _, hold = parse(path.with_name(path.name.replace('_setup', '_hold')), 'hold')
        reports[corner][int(ch), int(k)] = 1000 * (clock + (setup + hold)/2 - route)
    if not reports:
        sys.exit('no timing reports')
    n = 1 + max(k for v in reports.values() for _, k in v)
    for corner, values in sorted(reports.items()):
        widths, errors = [], []
        unordered = 0
        for ch in range(16):
            offsets = [values[ch, k] - values[ch, 0] for k in range(n)]
            phases = [PERIOD*k/n + d for k, d in enumerate(offsets)]
            unordered += any(b <= a for a, b in zip(phases, phases[1:] + [PERIOD]))
            edges = sorted(x % PERIOD for x in phases) + [PERIOD]
            bins = [b-a for a, b in zip(edges, edges[1:])]
            rms = (sum(x**3 for x in bins)/(12*PERIOD))**0.5
            widths.extend(bins)
            errors.append(rms)
            if verbose:
                print(f'  ch{ch:<2} off', *(f'{x:+5.0f}' for x in offsets),
                      ' bins', *(f'{x:4.0f}' for x in bins), f' rms {rms:3.0f}')
        print(f'{corner:22} bins {min(widths):4.0f}-{max(widths):4.0f}  '
              f'rms median {statistics.median(errors):3.0f} worst {max(errors):3.0f}  '
              f'out-of-order channels {unordered}')


if __name__ == '__main__':
    main(Path(sys.argv[1]), '-v' in sys.argv)
