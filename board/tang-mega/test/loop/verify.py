"""Check the J9 loopback diagnostic before a volatile load."""
from pathlib import Path
import hashlib
import re
import sys
import tempfile
from make import generate


def need(ok, name):
    if not ok:
        raise SystemExit(name)


def verify(out):
    ident = (out / 'build-id').read_text().strip()
    need(re.fullmatch('[0-9a-f]{32}', ident), 'build ID')
    with tempfile.TemporaryDirectory(dir=out.parent) as d:
        root = Path(d) / 'project'
        generate(root, ident)
        for src in [root / 'build.tcl', root / 'pcie_dma_demo.gprj', *(root / 'src').rglob('*')]:
            if src.is_file():
                need(src.read_bytes() == (out / src.relative_to(root)).read_bytes(), str(src))
    need('Bitstream generation completed' in (out / 'build.log').read_text(), 'incomplete')
    p = out / 'impl/pnr/pcie_dma_demo'
    image = p.with_suffix('.fs').read_bytes()
    for k in ('Device Version: C', 'Device-package: GW5AST-138C-PBGA484A',
              'Part Number: GW5AST-LV138PG484AC1/I0', 'LoadingRate: 105.000MHz',
              'CRCCheck: ON', 'JTAGAsRegularIO: OFF', 'BackgroundProgramming: OFF'):
        need(('//' + k).encode() in image[:1024].splitlines(), k)
    rpt = p.with_suffix('.rpt.txt').read_text()
    pads = dict(sys_clk_p='V22', pcie_rstn='W11', rst_n='AB13',
                send='R18', return_in='P16', ref10='E19', feedback='B20', pout='C18')
    for line in rpt.split('7. Pinout by Port Name')[-1].split('8. All Package Pins')[0].splitlines():
        if '|' not in line or 'Port Name' in line:
            continue
        name, _, pad, fixed, io, _, _, std, drive, pull, *rest = map(str.strip, line.split('|'))
        need(pads.pop(name, None) == pad.split('/')[0] and fixed == 'Y', line)
        expected = ('out', '8', 'NONE') if name in ('send','pout') else (
            'in', 'OFF', 'DOWN' if name in ('ref10','feedback','return_in') else 'UP')
        need((io, drive, pull) == expected and std == 'LVCMOS33' and rest[6] == '3.3', line)
        print(name, pad, io)
    need(not pads and re.search(r'--OSIDES64 +\| 1\b', rpt), 'pad or sampler')
    tr = p.with_suffix('.tr').read_text()
    need('<Device Version>: C\n' in tr, 'device')
    need(not re.search(r'^ +TC_\w+ +(?! *Actived)\w+', tr, re.M), 'inactive constraint')
    for k in ('Setup', 'Hold'):
        need(f'<Numbers of {k} Violated Endpoints>:0\n' in tr, k)
    for name in ('Setup Paths','Hold Paths','Recovery Paths','Removal Paths','Minimum Pulse Width'):
        tab = tr.split(name + ' Table\n')[-1].split('\n\n')[0]
        worst = min(map(float, re.findall(r'^ +\d+ +(-?\d+\.\d+) +', tab, re.M)))
        print(name, worst)
        need(worst >= 0, name)
    vg = (out / 'impl/gwsynthesis/pcie_dma_demo.vg').read_text()
    for i, code in enumerate((0,12,25,37)):
        need(f'defparam dut.C_STATIC_DLY_{i}={code};' in vg, 'tap')
        need(re.search(rf' f{90*i} +Generated +2.500 +400.000MHz +{i*.625:.3f} +.*capture/pll/CLKOUT{i}', tr), 'phase')
    need(re.search(r' wordclk +Generated +10.000 +100.000MHz', tr), 'wordclk')
    sdf = p.with_suffix('.sdf').read_text().replace('\\', '')
    need('(TIMESCALE 1 ns)' in sdf, 'units')
    nets = {dst:(src, tuple(map(float, delay.split(':')))) for src,dst,delay in
            re.findall(r'\(INTERCONNECT (\S+) (\S+) \(([^)]+)\)', sdf)}
    def wire(dst, src):
        need(nets[dst][0] == src, dst)
        return nets[dst][1]
    lane = 'capture/sampler/dut/'
    wire(lane+'D', 'return_in_ibuf/O')
    wire(lane+'PCLK', 'capture/divider/CLKOUT')
    for i in range(64):
        wire(f'endpoint/regs/observed_{i}_s0/D', lane+f'Q{i}')
    delay = wire('capture/divider/HCLKIN', 'capture/pll/CLKOUT0')
    need(delay == (0.003,0.004,0.005), 'divider')
    for i, phase in enumerate(('P','QP','N','QN')):
        need(wire(lane+'FCLK'+phase, f'capture/pll/CLKOUT{i}') == delay, phase)
        wire(f'capture/pll/ENCLK{i}', 'capture/gate_start/settle_7_s0/Q')
    cells = dict(re.findall(r'\(INSTANCE (\S+)\)\n(.*?)\n  \)', sdf, re.S))
    def arc(cell, pins):
        return max(map(float, re.search(r'\(IOPATH '+pins+r' \(([^)]+)\)', cells[cell])[1].split(':')))
    status = 'capture/gate_start/settle_3_s0'
    inv = nets[lane+'RESET'][0].removesuffix('/O')
    need('(CELLTYPE "INV")\n   (INSTANCE '+inv+')' in sdf, 'inversion')
    reset = max(wire(inv+'/I', status+'/Q')) + arc(inv,'I O') + max(wire(lane+'RESET', inv+'/O'))
    last = max(reset, max(wire('capture/divider/RESETN', status+'/Q')))
    last += max(wire(status+'/CLK', 'uut_div2/CLKOUT')) + arc(status,'CLK Q')
    need(last < 40, 'late reset')
    print('reset release ns', last)
    print(ident, hashlib.sha256(image).hexdigest())


if __name__ == '__main__':
    verify(Path(sys.argv[1]))
