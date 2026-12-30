#!/usr/bin/env python3
"""Write what a user of the core might want to know about its build, as JSON.

Usage: fpga/build-info.py DESIGN FPGA_RBF > build-info.json
  DESIGN    the built design, with the reports of test-fourphase/window6.sh in rptw6/
  FPGA_RBF  the core image made from it
Run it from the checkout that the image was built from: the version and commit are its own.

The output has four parts:
  build      the image and what made it
  models     Quartus's timing models, by its identifier for each
  channels   the header pin and FPGA pin of each channel, in channel order
  estimates  for each channel and model, Quartus's estimate of
      delay_ps  how much later than at the pin a rising edge is timestamped, before any
                correction, taking the counter clock at its PLL's output as time zero. min has
                the earliest data and latest clock arrival, max the latest and earliest.
      bins_ps   the size of each bin, bin 0 first. The driver measures the real sizes.
"""
import csv
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / 'test-fourphase'))
import window6

# The header pin of each channel, as in wiring.md.
PINS = ([('JP1', pin) for pin in range(14, 30, 2)] + [('JP2', pin) for pin in range(14, 30, 2)] +
        [('JP1', 1), ('JP1', 3), ('JP2', 1), ('JP2', 3)])
INTERNAL = 20


def ps(ns):
    return round(ns * 1000)


def build(pin_report, image):
    version = re.search(r'Quartus Prime Version (\S+)', pin_report)
    device = re.search(r'ASSIGNED TO AN: (\S+)', pin_report)
    commit = subprocess.run(['git', '-C', str(HERE), 'describe', '--always', '--dirty', '--abbrev=40', '--exclude=*'],
                            check=True, capture_output=True, text=True).stdout.strip()
    return {'version': (HERE / 'VERSION').read_text().strip(), 'commit': commit,
            'fpga_sha256': hashlib.sha256(image).hexdigest(),
            'quartus_version': version[1], 'device': device[1],
            'counter_hz': round(1e9 / window6.PERIOD), 'bins': window6.PHASES}


def read_models(path):
    """{name in the reports: (identifier, properties)}"""
    models = {}
    with open(path, newline='') as f:
        for row in csv.DictReader(f, delimiter='\t'):
            row['temperature_c'] = int(row['temperature_c'])
            models[row.pop('report')] = (row.pop('id'), row)
    return models


def channels(reports, pin_report):
    located = dict(re.findall(r'^(\S+)\s*: (\w+)\s*: input ', pin_report, re.M))
    for ch, (header, pin) in enumerate(PINS):
        report = next(reports.glob(f'*__{ch}_0_setup.rpt')).read_text()
        port = re.search(r'^; From Node +; (\S+)', report, re.M)[1]
        yield {'channel': ch, 'header': header, 'pin': pin, 'fpga_pin': located[port]}
    yield {'channel': INTERNAL, 'internal': True}


def bins(paths, ch):
    """The gaps between successive sampling instants, from phase 0's."""
    n, period = window6.PHASES, window6.PERIOD
    at = [window6.instant(paths[(ch, k)])[1] for k in range(n)]
    offset = sorted((period / n * k + at[k] - at[0]) % period for k in range(n))
    edges = [ps(x) for x in offset] + [ps(period)]
    return [b - a for a, b in zip(edges, edges[1:])]


def delay(paths, kind):
    route, clock, pll, _ = paths[kind]
    return ps(route - (clock - pll) - (paths['setup'][3] + paths['hold'][3]) / 2)


def main(design, rbf):
    reports = design / 'rptw6'
    pin_report = (design / 'output_files/baseline_a55.pin').read_text()
    image = rbf.read_bytes()
    if not image:
        raise ValueError(f'empty {rbf}')
    paths, models = window6.read_reports(str(reports)), read_models(reports / 'models.tsv')
    if paths.keys() != models.keys() or len({i for i, _ in models.values()}) != len(models):
        raise ValueError('the reports and models.tsv have different timing models')
    estimates = [{'channel': ch, 'model': models[name][0],
                  'delay_ps': {'min': delay(paths[name][(ch, 0)], 'hold'),
                               'max': delay(paths[name][(ch, 0)], 'setup')},
                  'bins_ps': bins(paths[name], ch)}
                 for ch in range(len(PINS)) for name in models]
    for e in estimates:
        if e['delay_ps']['min'] > e['delay_ps']['max'] or min(e['bins_ps']) <= 0:
            raise ValueError(f'impossible estimate: {e}')
    # One record a line.
    rows = lambda items: ',\n'.join('    ' + item for item in items)
    print('{\n  "build": %s,\n  "models": {\n%s\n  },\n  "channels": [\n%s\n  ],\n  "estimates": [\n%s\n  ]\n}' % (
        json.dumps(build(pin_report, image)),
        rows(f'{json.dumps(i)}: {json.dumps(m)}' for i, m in models.values()),
        rows(json.dumps(c) for c in channels(reports, pin_report)),
        rows(json.dumps(e) for e in estimates)))


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit('usage: build-info.py DESIGN FPGA_RBF')
    try:
        main(Path(sys.argv[1]), Path(sys.argv[2]))
    except (ValueError, OSError, KeyError) as exc:
        sys.exit(f'build-info.py: {exc!r}')
