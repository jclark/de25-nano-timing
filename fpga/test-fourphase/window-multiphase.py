# place-multiphase: the sampling instants of each channel's samplers for a rising edge at its pin,
# from window-multiphase.tcl's reports, found as window6.py finds them. Per corner: the range of the
# bins (ps), the rms error of a calibrated timestamp from the bins alone, sqrt(sum bin^3 / (12 * 2500)),
# and the channels with samplers out of order. -v: every channel.
# Usage: python3 window-multiphase.py DIR/rptw [-v]
import re, glob, sys, collections
def parse(f, kind):
    t = open(f).read()
    arr, req = t.split('Data Required Path')[0].split('Data Arrival Path')[1], t.split('Data Required Path')[1]
    tot = lambda l: float(l.split(';')[1])
    launch = tot([l for l in arr.splitlines() if 'clock path' in [x.strip() for x in l.split(';')]][0])
    darr = float(re.search(r'Data Arrival Time\s*;\s*([-\d.]+)', t).group(1))
    latch = float(re.search(r';\s*([-\d.]+)\s*;\s*[-\d.]+\s*;[^\n]*latch edge time', req).group(1))
    clk = tot([l for l in req.splitlines() if re.search(r'u_cap_[ab]\|r\d+\[\d+\]\|clk', l)][0])
    row = [l for l in req.splitlines() if (' uTsu ' if kind == 'setup' else ' uTh ') in l][0]
    return darr - launch, clk - latch, float(row.split(';')[2])
res = collections.defaultdict(dict)
for f in glob.glob(sys.argv[1] + '/*_setup.rpt'):
    corner, rest = f.split('/')[-1][:-4].split('__'); ch, k, _ = rest.split('_'); ch, k = int(ch), int(k)
    r, c, s = parse(f, 'setup')
    _, _, h = parse(f.replace('_setup', '_hold'), 'hold')
    res[corner][(ch, k)] = c + (s + h) / 2 - r
N=max(k for v in res.values() for _,k in v)+1; T=2500.; import statistics as st
for corner in sorted(res):
    v=res[corner]; assert len(v)==16*N; S=[]; Q=[]; bad=0
    for ch in range(16):
        d=[(v[(ch,k)]-v[(ch,0)])*1000 for k in range(N)]
        p=[T/N*k+d[k] for k in range(N)]; bad+= any(p[k+1]<=p[k] for k in range(N-1)) or p[0]+T<=p[-1]
        t=sorted(x%T for x in p); s=[t[(k+1)%N]-t[k]+(T if k==N-1 else 0) for k in range(N)]
        q=(sum(x**3 for x in s)/(12*T))**.5; S+=s; Q.append(q)
        if '-v' in sys.argv: print('  ch%-2d off'%ch,' '.join('%+5.0f'%x for x in d),' bins',' '.join('%4.0f'%x for x in s),' rms %3.0f'%q)
    print('%-22s bins %4.0f-%4.0f  rms median %3.0f worst %3.0f  out-of-order channels %d'%(corner,min(S),max(S),st.median(Q),max(Q),bad))
