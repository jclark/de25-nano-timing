import re, glob, collections, sys
res = collections.defaultdict(dict)
for f in sorted(glob.glob(sys.argv[1] + '/*.rpt')):
    corner, rest = f.split('/')[-1][:-4].split('__'); i, k = map(int, rest.split('_'))
    t = open(f).read()
    arr_sec, req_sec = t.split('Data Required Path')[0].split('Data Arrival Path')[1], t.split('Data Required Path')[1]
    tot = lambda line: float(line.split(';')[1])
    launch_clk = [l for l in arr_sec.splitlines() if 'out_clk[' in l][0]
    data_arr = float(re.search(r'Data Arrival Time\s*;\s*([-\d.]+)', t).group(1))
    latch = float(re.search(r';\s*([-\d.]+)\s*;\s*[-\d.]+\s*;[^\n]*latch edge time', req_sec).group(1))
    clkpin = [l for l in req_sec.splitlines() if re.search(r'g_ch\[%d\]\.u_cap\|q%d\|clk' % (i, k), l)][0]
    tsu = [l for l in req_sec.splitlines() if 'uTsu' in l][0]
    route = data_arr - tot(launch_clk)          # input delay 0: pin to register
    tsu_incr = float(tsu.split(';')[2]); samp = (tot(clkpin) - latch) - route + tsu_incr; res.setdefault('_tsu', {})[(corner, i, k)] = tsu_incr
    res[corner][(i, k)] = (route, samp)
for corner in [c for c in res if c != '_tsu']:
    print('==', corner, ' (offset of each phase sampling instant from phase 0, ps; route = pin to register, ns)')
    for i in range(4):
        b = res[corner][(i, 0)][1]
        print('  tin[%d]' % i + ''.join('  ph%d %+5.0f (route %.3f)' % (k, (res[corner][(i, k)][1] - b) * 1000, res[corner][(i, k)][0]) for k in range(4)))
