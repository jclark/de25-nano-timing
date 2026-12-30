# Sampling instant of each v6 sampler for a rising edge at its pin, relative to the channel's
# phase 0, in ps (0 = the nominal phase). As window.py: the centre of the register's
# setup/hold window = (clock arrival - latch edge) + (uTsu incr + uTh incr) / 2 - pin-to-register
# route. Usage: python3 window6.py DIR/rptw6 [--check-mux]
import re, glob, sys, collections
from pathlib import Path
# Channels window6.tcl reports (20 is internal, not on a pin).
CHANNELS = list(range(20))
BOARD = Path(__file__).resolve().parents[1] / 'ext/logic.svh'
PHASES = int(re.search(r'localparam int TS_BINS = (\d+);', BOARD.read_text())[1])
PERIOD = 2.5  # ns
# A separate copy of the mux per sampler could give calibration edges
# different skew from input edges. Check the fitted cell on all paths.
mux = {}
def parse(f, kind, ch, check_mux=False):
    """One report, in ns: the route from the pin to the register, the clock's arrival there
    after its latch edge, the same at the PLL's output, and the setup or hold increment."""
    t = open(f).read()
    arr, req = t.split('Data Required Path')[0].split('Data Arrival Path')[1], t.split('Data Required Path')[1]
    if kind == 'setup' and check_mux:
        cells = re.findall(r';\s*(\w+_X\d+_Y\d+_N\d+)\s*;[^;\n]*;\s*u_ts\|u_raw\|sample_in\[%d\]\|combout\s*;' % ch, arr)
        if len(cells) != 1 or mux.setdefault(ch, cells[0]) != cells[0]:
            sys.exit('window6.py: expected one shared calibration switch on channel %d (%s)' % (ch, f))
    tot = lambda l: float(l.split(';')[1])
    # The launch: the "clock path" line, which ends at the PLL output when a PLL clock launches
    # and at the pad when the pin carries a clock of its own (a 10 MHz input).
    launch = tot([l for l in arr.splitlines() if 'clock path' in [x.strip() for x in l.split(';')]][0])
    darr = float(re.search(r'Data Arrival Time\s*;\s*([-\d.]+)', t).group(1))
    latch = float(re.search(r';\s*([-\d.]+)\s*;\s*[-\d.]+\s*;[^\n]*latch edge time', req).group(1))
    clk = tot([l for l in req.splitlines() if re.search(r'u_cap_[ab]\|r\[\d+\]\[\d+\]\|clk', l)][0])
    pll = tot([l for l in req.splitlines() if re.search(r'ts_pll\|\S*\|out_clk\[\d+\]', l)][0])
    row = [l for l in req.splitlines() if (' uTsu ' if kind == 'setup' else ' uTh ') in l][0]
    return darr - launch, clk - latch, pll - latch, float(row.split(';')[2])

def read_reports(directory, check_mux=False):
    """{corner: {(channel, phase): {'setup': parse(), 'hold': parse()}}}"""
    res = collections.defaultdict(dict)
    for f in glob.glob(directory + '/*_setup.rpt'):
        corner, rest = f.split('/')[-1][:-4].split('__'); ch, k, _ = rest.split('_'); ch, k = int(ch), int(k)
        res[corner][(ch, k)] = {'setup': parse(f, 'setup', ch, check_mux),
                                'hold': parse(f.replace('_setup', '_hold'), 'hold', ch)}
    missing = [(cn, ch, k) for cn in sorted(res) for ch in CHANNELS for k in range(PHASES) if (ch, k) not in res[cn]]
    if not res or missing:
        sys.exit('window6.py: reports missing: %s' % (missing[:8] if missing else 'all'))
    return res

def instant(paths):
    """The route and the sampling instant at the pin, ns, from the setup report's delays."""
    r, c, _, s = paths['setup']
    return r, c + (s + paths['hold'][3]) / 2 - r

def bin_edges(at):
    """The decoder counts old levels, so interior samples can trade places.
    Phase zero anchors the reported delay. The final sample decides the hit
    and must precede the next window without overtaking an interior sample.
    """
    offsets = [PERIOD * k / PHASES + x - at[0] for k, x in enumerate(at)]
    if not all(0 < x < offsets[-1] < PERIOD for x in offsets[1:-1]):
        raise ValueError(f'sampling instants cross a window boundary: {offsets}')
    return sorted(offsets) + [PERIOD]

def main():
    res = read_reports(sys.argv[1], '--check-mux' in sys.argv)
    for corner in sorted(res):
        print('==', corner, '(phases relative to phase 0, ps; bins, ps; rms error of a calibrated timestamp; spread = max - min; route of phase 0, ns)')
        worst = 0
        at = {key: instant(paths) for key, paths in res[corner].items()}
        for ch in sorted({c for c, _ in at}):
            v = [at[(ch, k)][1] for k in range(PHASES)]
            d = [(x - v[0]) * 1000 for x in v]
            worst = max(worst, max(d) - min(d))
            try:
                edges = bin_edges(v)
            except ValueError as e:
                sys.exit(f'{corner} ch{ch}: {e}')
            bins = [1000 * (b-a) for a, b in zip(edges, edges[1:])]
            rms = (sum(b ** 3 for b in bins) / (12000 * PERIOD)) ** 0.5
            print('  ch%-2d %s   bins %s   rms %3.0f   spread %4.0f   route %.3f   phase 0 vs ch0 %+5.0f' % (
                ch, ' '.join('%+4.0f' % x for x in d), ' '.join('%3.0f' % b for b in bins), rms,
                max(d) - min(d), at[(ch, 0)][0], (v[0] - at[(0, 0)][1]) * 1000))
        print('  worst spread %.0f ps' % worst)

if __name__ == '__main__':
    main()
