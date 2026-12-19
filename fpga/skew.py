#!/usr/bin/env python3
"""Derive default input skew in ns from a build's window6.txt and fpga.rbf."""
import hashlib
import re
import sys
from pathlib import Path


def offsets(report):
    # window6 gives the phase-0 sampling instant at the pin. An earlier
    # instant means the same edge is timestamped later, hence the minus.
    corners = {}
    values = None
    for line in report.splitlines():
        if line.startswith('== '):
            name = line.split()[1]
            if name in corners:
                raise ValueError(f'duplicate timing corner {name}')
            values = corners[name] = {}
        elif line.lstrip().startswith('ch') and 'spread' in line:
            row = re.fullmatch(r'\s*ch(\d+)\s+.*phase 0 vs ch0\s+([+-]?\d+)\s*', line)
            if values is None or not row or int(row[1]) in values:
                raise ValueError(f'unexpected sampler row: {line}')
            values[int(row[1])] = -int(row[2])

    expected = set(re.findall(r'^Gray corner (\S+)$', report, re.M))
    if not corners or (expected and expected != corners.keys()):
        raise ValueError('missing or inconsistent timing corners')
    for name, values in corners.items():
        if values.keys() != set(range(20)) or values[0] != 0:
            raise ValueError(f'{name}: expected inputs 0 to 19 relative to channel 0')
    for ch in range(20):
        ps = [v[ch] for v in corners.values()]
        # Midrange minimises the largest discrepancy with any reported corner.
        yield (min(ps) + max(ps)) / 2000


def main(out):
    ns = list(offsets((out / 'window6.txt').read_text()))
    image = (out / 'fpga.rbf').read_bytes()
    if not image:
        raise ValueError('empty fpga.rbf')
    rows = [f'# fpga.rbf sha256 {hashlib.sha256(image).hexdigest()}',
            '# channel  skew in ns relative to channel 0 (positive means late)']
    rows.extend(f'{ch} {value:.4f}' for ch, value in enumerate(ns))
    (out / 'skew.ns').write_text('\n'.join(rows) + '\n')


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('usage: skew.py FPGA_OUTPUT_DIRECTORY')
    try:
        main(Path(sys.argv[1]))
    except (ValueError, OSError) as exc:
        sys.exit(f'skew.py: {exc}')
