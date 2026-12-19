#!/usr/bin/env python3
"""Exercise table generation and the board loader without root or a board."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

fpga = Path(__file__).resolve().parents[1]


def corner(name, delta):
    rows = [f'== {name} (ps)']
    for ch in range(20):
        ps = (0, -100, 300)[ch % 3] + (delta if ch else 0)
        rows.append(f'  ch{ch} +0 +0 +0 spread 0 route 2.012 phase 0 vs ch0 {ps:+d}')
    return '\n'.join(rows) + '\n'


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    out = root / 'boot/firmware'
    out.mkdir(parents=True)
    image = out / 'fpga.rbf'
    image.write_bytes(b'image')
    report = out / 'window6.txt'
    table = out / 'skew.ns'
    loader = out / 'load-skew.sh'
    shutil.copy(fpga / loader.name, loader)
    skew = root / 'sys/bus/platform/devices/20011000.mctc/skew'
    skew.mkdir(parents=True)
    files = [skew / f'channel{i}' for i in range(21)]

    def run(*args, succeeds=True):
        result = subprocess.run(args, env=dict(os.environ, MCTC_ROOT=tmp),
                                capture_output=True, text=True)
        assert (result.returncode == 0) == succeeds, result

    header = 'Gray corner fast\nGray corner slow\nGray corner other\n'
    text = header + corner('fast', -1) + corner('slow', 100) + corner('other', 99)
    for bad in [header, header + corner('fast', 0), text + corner('fast', 0),
                text.replace('ch5 ', 'ch6 '), text.replace('ch5 ', 'missing ')]:
        report.write_text(bad)
        run(fpga / 'skew.py', out, succeeds=False)
    report.write_text(text)
    run(fpga / 'skew.py', out)
    original = table.read_text()
    for f in files:
        f.write_text('1.5\n')
    run(loader)
    expected = [f.read_text() for f in files]
    assert expected[:3] == ['0.0000\n', '0.0505\n', '-0.3495\n']
    assert expected[19:] == ['0.0505\n', '1.5\n']
    files[1].write_text('2.5\n')
    image.write_bytes(b'other')
    run(loader, succeeds=False)
    image.write_bytes(b'image')
    for bad in [original.replace('19 ', '18 '), original.replace('19 ', '19 x ')]:
        table.write_text(bad)
        run(loader, succeeds=False)
    assert files[1].read_text() == '2.5\n'
    table.write_text(original)
    files[12].unlink()
    run(loader, succeeds=False)
    assert files[1].read_text() == '2.5\n'

print('Skew estimates, image check, table validation and rollback passed')
