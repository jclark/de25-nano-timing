# Sampling instant of each v6 sampler for a rising edge at its pin, relative to the channel's
# phase 0, in ps (0 = an exact quarter period). As window.py: the centre of the register's
# setup/hold window = (clock arrival - latch edge) + (uTsu incr + uTh incr) / 2 - pin-to-register
# route. Usage: python3 window6.py DIR/rptw6 [--check-mux]
import re, glob, sys, collections
# Channels window6.tcl reports (20 is internal, not on a pin).
CHANNELS = list(range(20))
# A separate copy of the mux per sampler could give calibration edges
# different skew from input edges. Check the fitted cell on all four paths.
mux = {}
def parse(f, kind, ch):
    t = open(f).read()
    arr, req = t.split('Data Required Path')[0].split('Data Arrival Path')[1], t.split('Data Required Path')[1]
    if kind == 'setup' and '--check-mux' in sys.argv:
        cells = re.findall(r';\s*(\w+_X\d+_Y\d+_N\d+)\s*;[^;\n]*;\s*u_ts\|sample_in\[%d\]\|combout\s*;' % ch, arr)
        if len(cells) != 1 or mux.setdefault(ch, cells[0]) != cells[0]:
            sys.exit('window6.py: expected one shared calibration switch on channel %d (%s)' % (ch, f))
    tot = lambda l: float(l.split(';')[1])
    # The launch: the "clock path" line, which ends at the PLL output when a PLL clock launches
    # and at the pad when the pin carries a clock of its own (a 10 MHz input).
    launch = tot([l for l in arr.splitlines() if 'clock path' in [x.strip() for x in l.split(';')]][0])
    darr = float(re.search(r'Data Arrival Time\s*;\s*([-\d.]+)', t).group(1))
    latch = float(re.search(r';\s*([-\d.]+)\s*;\s*[-\d.]+\s*;[^\n]*latch edge time', req).group(1))
    clk = tot([l for l in req.splitlines() if re.search(r'u_cap_[ab]\|r\d\[\d+\]\|clk', l)][0])
    row = [l for l in req.splitlines() if (' uTsu ' if kind == 'setup' else ' uTh ') in l][0]
    return darr - launch, clk - latch, float(row.split(';')[2])
res = collections.defaultdict(dict)
corners = set()
for f in glob.glob(sys.argv[1] + '/*_setup.rpt'):
    corner, rest = f.split('/')[-1][:-4].split('__'); ch, k, _ = rest.split('_'); ch, k = int(ch), int(k)
    corners.add(corner)
    r, c, s = parse(f, 'setup', ch)
    _, _, h = parse(f.replace('_setup', '_hold'), 'hold', ch)
    res[corner][(ch, k)] = (r, c + (s + h) / 2 - r)
missing = [(cn, ch, k) for cn in sorted(corners) for ch in CHANNELS for k in range(4) if (ch, k) not in res[cn]]
if not corners or missing:
    sys.exit('window6.py: reports missing: %s' % (missing[:8] if missing else 'all'))
for corner in sorted(res):
    print('==', corner, '(phases 1-3 relative to phase 0, ps; spread = max - min of the four; route of phase 0, ns)')
    worst = 0
    for ch in sorted({c for c, _ in res[corner]}):
        v = [res[corner][(ch, k)][1] for k in range(4)]
        d = [(x - v[0]) * 1000 for x in v]
        worst = max(worst, max(d) - min(d))
        print('  ch%-2d %+5.0f %+5.0f %+5.0f   spread %4.0f   route %.3f   phase 0 vs ch0 %+5.0f' % (
            ch, d[1], d[2], d[3], max(d) - min(d), res[corner][(ch, 0)][0], (v[0] - res[corner][(0, 0)][1]) * 1000))
    print('  worst spread %.0f ps' % worst)
