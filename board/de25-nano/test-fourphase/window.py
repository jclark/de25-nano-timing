# Sampling instant of each register relative to a rising edge at the pin (ns):
# setup: data must arrive by clk + s_incr (s_incr = the uTsu row's increment, = -tsu)
# hold:  data must stay until clk + h_incr (h_incr = the uTh row's increment, = th)
# window centre = clk + (s_incr + h_incr)/2, minus the pin-to-register route.
import re, glob, sys, collections
def parse(f, k, i, kind):
    t = open(f).read()
    arr, req = t.split('Data Required Path')[0].split('Data Arrival Path')[1], t.split('Data Required Path')[1]
    tot = lambda l: float(l.split(';')[1])
    launch = tot([l for l in arr.splitlines() if 'out_clk[' in l][0]) if 'out_clk[' in arr else None
    darr = float(re.search(r'Data Arrival Time\s*;\s*([-\d.]+)', t).group(1))
    latch = float(re.search(r';\s*([-\d.]+)\s*;\s*[-\d.]+\s*;[^\n]*latch edge time', req).group(1))
    clk = tot([l for l in req.splitlines() if re.search(r'u_cap\|q%d\|clk' % k, l)][0])
    row = [l for l in req.splitlines() if (' uTsu ' if kind == 'setup' else ' uTh ') in l][0]
    return darr - launch, clk - latch, float(row.split(';')[2])
res = collections.defaultdict(dict)
for f in glob.glob(sys.argv[1] + '/*_setup.rpt'):
    corner, rest = f.split('/')[-1][:-4].split('__'); i, k, _ = rest.split('_'); i, k = int(i), int(k)
    r_s, c_s, s = parse(f, k, i, 'setup')
    r_h, c_h, h = parse(f.replace('_setup', '_hold'), k, i, 'hold')
    res[corner][(i, k)] = (r_s, c_s, s, h, c_s + (s + h) / 2 - r_s)
for corner in sorted(res):
    print('==', corner)
    for i in range(4):
        b = res[corner][(i, 0)][4]
        print('  ch%d' % i + ''.join('  ph%d %+4.0f (tsu %+.3f th %+.3f)' % (k, (res[corner][(i, k)][4] - b) * 1000, res[corner][(i, k)][2], res[corner][(i, k)][3]) for k in range(4)))
