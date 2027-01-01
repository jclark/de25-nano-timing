# place800: the sampling instants of each channel's four samplers for a rising edge at its pin,
# from window800.tcl's reports, as window6.py finds them (the centre of the register's setup
# and hold window). The four repeat every 800 MHz period (1250 ps), 312.5 ps apart if exact.
# Per channel: each sampler's instant relative to exact spacing from sampler 0 (ps), the four
# steps between successive instants (ps; the last wraps to sampler 0 of the next period), and
# the rms error of a timestamp from those steps alone, sqrt(sum step^3 / (12 * 1250)): 90 ps
# for exact steps, 180 ps for exact 625 ps steps. Usage: python3 window800.py DIR/rptw
import re, glob, sys, collections
def parse(f, kind):
    t = open(f).read()
    arr, req = t.split('Data Required Path')[0].split('Data Arrival Path')[1], t.split('Data Required Path')[1]
    tot = lambda l: float(l.split(';')[1])
    launch = tot([l for l in arr.splitlines() if 'clock path' in [x.strip() for x in l.split(';')]][0])
    darr = float(re.search(r'Data Arrival Time\s*;\s*([-\d.]+)', t).group(1))
    latch = float(re.search(r';\s*([-\d.]+)\s*;\s*[-\d.]+\s*;[^\n]*latch edge time', req).group(1))
    clk = tot([l for l in req.splitlines() if re.search(r'u_cap_[ab]\|r\d\[\d+\]\|clk', l)][0])
    row = [l for l in req.splitlines() if (' uTsu ' if kind == 'setup' else ' uTh ') in l][0]
    return darr - launch, clk - latch, float(row.split(';')[2])
res = collections.defaultdict(dict)
for f in glob.glob(sys.argv[1] + '/*_setup.rpt'):
    corner, rest = f.split('/')[-1][:-4].split('__'); ch, k, _ = rest.split('_'); ch, k = int(ch), int(k)
    r, c, s = parse(f, 'setup')
    _, _, h = parse(f.replace('_setup', '_hold'), 'hold')
    res[corner][(ch, k)] = c + (s + h) / 2 - r
if not res or any(len(v) != 64 for v in res.values()):
    sys.exit('window800.py: reports missing')
for corner in sorted(res):
    print('==', corner)
    allsteps, rmss = [], []
    for ch in range(16):
        v = [res[corner][(ch, k)] * 1000 for k in range(4)]
        d = [x - v[0] for x in v]
        t = sorted((312.5 * k + d[k]) % 1250 for k in range(4))
        steps = [t[(k + 1) % 4] - t[k] + (1250 if k == 3 else 0) for k in range(4)]
        rms = (sum(s ** 3 for s in steps) / (12 * 1250)) ** 0.5
        allsteps += steps; rmss.append(rms)
        print('  ch%-2d  off %+5.0f %+5.0f %+5.0f   steps %4.0f %4.0f %4.0f %4.0f   rms %4.0f' % (ch, d[1], d[2], d[3], *steps, rms))
    print('  steps %.0f to %.0f ps; rms %.0f to %.0f ps' % (min(allsteps), max(allsteps), min(rmss), max(rmss)))
