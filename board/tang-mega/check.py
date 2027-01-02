#!/usr/bin/env python3
"""Reject stale sources, pin changes and failed timing before a trial."""
import hashlib
import json
from pathlib import Path
import re
import sys
import tempfile
from prepare import prepare, pins
from routes import OSIDES_SAMPLES, check_routes


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def check(project, osides=False):
    image_id = (project / 'build-id').read_text().strip()
    require(re.fullmatch('[0-9a-f]{32}', image_id), 'bad image ID')
    with tempfile.TemporaryDirectory(dir=project.parent) as temp:
        fresh = Path(temp) / 'project'
        prepare(fresh, image_id, osides)
        for src in [fresh / 'build.tcl', fresh / 'pcie_dma_demo.gprj',
                    *(fresh / 'src').rglob('*')]:
            if src.is_file():
                path = src.relative_to(fresh)
                require(src.read_bytes() == (project / path).read_bytes(), f'stale {path}')
    word = "24'hB000C8, 32'h4D4322C2"
    require((project / 'src/include/serdes_reinit_rom.vh').read_text().count(word) == 1,
            'wrong PCI identity in late reference replay')
    pnr = project / 'impl/pnr'
    image = pnr / 'pcie_dma_demo.fs'
    require('Bitstream generation completed' in (project / 'build.log').read_text(), 'incomplete build')
    with image.open('rb') as f:
        header = f.read(1024).decode('ascii').splitlines()
    for field in ('Device Version: C', 'Device-package: GW5AST-138C-PBGA484A',
                  'Part Number: GW5AST-LV138PG484AC1/I0', 'LoadingRate: 105.000MHz',
                  'CRCCheck: ON', 'JTAGAsRegularIO: OFF', 'BackgroundProgramming: OFF'):
        require('//' + field in header, 'missing ' + field)
    report = (pnr / 'pcie_dma_demo.rpt.txt').read_text()
    ports = report.split('7. Pinout by Port Name')[-1].split('8. All Package Pins')[0]
    expected = dict(sys_clk_p='V22', pcie_rstn='W11', rst_n='AB13', pout='C18', skew_pad='A15')
    expected.update({"osc[0]": "E19", "osc[1]": "B20"})
    inputs = 'AA19 AA20 AB21 Y21 R18 P16 T21 P19'.split() if osides else pins
    if osides:
        expected.update(pout='E13', skew_pad='C14')
        expected.update({"osc[0]": "C13", "osc[1]": "A13"})
    expected.update({f'pps[{i}]': pin for i, pin in enumerate(inputs)})
    for line in ports.splitlines():
        if '|' not in line or 'Port Name' in line:
            continue
        fields = [field.strip() for field in line.split('|')]
        name, _, pad, fixed, direction, _, _, standard, drive, pull = fields[:10]
        require(fields[16] == '3.3', 'wrong bank voltage ' + name)
        if name.startswith('osc[') or (osides and name.startswith('pps[')):
            require(pull == 'DOWN', 'undriven oscillator input ' + name)
        require(drive == ('8' if name in ('pout', 'skew_pad') else 'OFF'), line)
        require(expected.pop(name, None) == pad.split('/')[0] and fixed == 'Y' and
                direction == dict(pout='out', skew_pad='io').get(name, 'in') and standard == 'LVCMOS33',
                'unexpected pin ' + line)
    require(not expected, f'missing pins {expected}')
    tr = (pnr / 'pcie_dma_demo.tr').read_text()
    require('<Device Version>: C\n' in tr, 'wrong silicon')
    require(re.search(r'TC_FALSE_PATH +Actived .*u_serdes_reinit/div_3_s0.*u_serdes_reinit/s_0_s0', tr),
            'missing reference monitor constraint')
    require(not re.search(r'^ +TC_\w+ +(?! *Actived)\w+', tr, re.M), 'inactive constraint')
    for clk, rate in [('div_clk',100), ('f0',100), ('serdes_refclk',100)]:
        require(re.search(rf' +{clk} +(?:Generated|Base) +[.0-9]+ +{rate}\.000MHz', tr), clk)
    if osides:
        for i in range(4):
            require(re.search(rf' phase{i} +Generated +2\.500 +400\.000MHz +{i*.625:.3f} +.*clocks/pll/CLKOUT{i}', tr),
                    f'phase {i}')
        for clk, rate in [('fast14', 700), ('word14', 100)]:
            require(re.search(rf' {clk} +Generated +[.0-9]+ +{rate}\.000MHz', tr), clk)
        require(re.search(r'--IDES14 +\| 3\b', report) and
                re.search(r'--OSIDES64 +\| 4\b', report) and re.search(r'--IDES8 +\| 4\b', report),
                'wrong sampler count')
    else:
        require(re.search(r' +fast +Generated +[.0-9]+ +700\.000MHz', tr), 'fast')
        require(re.search(r'--IDES14 +\| 11\b', report) and re.search(r'fast +\| HCLK', report),
                    'missing input cells or HCLK')
    for analysis in ('Setup Paths','Hold Paths','Recovery Paths','Removal Paths','Minimum Pulse Width'):
        table = tr.split(analysis + ' Table\n')[-1].split('\n\n')[0]
        slacks = re.findall(r'^ +\d+ +(-?\d+\.\d+) +', table, re.M)
        require(slacks, 'missing ' + analysis)
        worst = min(map(float, slacks))
        print(analysis, worst, 'ns')
        require(worst >= 0, 'negative slack')
    for kind in ('Setup','Hold'):
        require(f'<Numbers of {kind} Violated Endpoints>:0\n' in tr, kind)
    check_routes(project, tr, osides)
    digest = hashlib.sha256(image.read_bytes()).hexdigest()
    manifest = dict(image_id=image_id, sha256=digest, part='GW5AST-138C',
                    board='neo-dock-31005', pci_id='22c2:4d43', mctc=3, frequency=100000000,
                    bins=64 if osides else 14, inputs=inputs + ['E19', 'B20'], perout='C18', skew='A15',
                    internal=1, divmask=0x300, nref=0, automatic=False)
    if osides:
        manifest.update(inputs=inputs + ['C13', 'A13'], perout='E13', skew='C14',
                        samples_per_tick=list(OSIDES_SAMPLES))
    record = project / 'manifest.json'
    if record.exists():
        require(json.loads(record.read_text()) == manifest, 'original manifest mismatch')
    else:
        with record.open('x') as f:
            f.write(json.dumps(manifest, indent=2) + '\n')
    print(digest, image)


if __name__ == '__main__':
    if sys.argv[2:] not in ([], ['--osides']):
        sys.exit("usage: check.py PROJECT [--osides]")
    check(Path(sys.argv[1]), bool(sys.argv[2:]))
