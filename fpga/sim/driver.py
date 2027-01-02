"""Compile the production driver paths against scripted Lean MMIO traces."""
from pathlib import Path
import re
import subprocess
import sys

here = Path(__file__).resolve().parent
driver = here.parents[1] / 'kernel/driver'
source = (driver / 'mctc_main.c').read_text()
rows = Path(sys.argv[1]).resolve()
work = rows.parent

# Check all poll sites.
with rows.open() as f:
    expected = list(map(int, f.readline().split()))
offsets = {name: int(addr) for name, addr, _ in
           (line.split() for line in (work / 'layout').read_text().splitlines())}
sites = re.split(r'\breadl_poll_timeout(?:_atomic)?\(', source)[1:]
calls = []
for site in sites:
    match = re.match(r'mctc->base \+ MCTC_(\w+),[^;]*?,\s*([0-9]+)\)\s*[);]', site)
    if not match:
        sys.exit(f'Unknown driver poll syntax: {site[:100]}')
    calls.extend([offsets[match[1]], int(match[2])])
if calls != expected:
    sys.exit(f'Polling registers or timeouts differ from Lean: {calls} vs {expected}')

parts = re.findall(r'^#define MCTC_(?:SKEW|ENABLE|FALLING|IDLE|UNCERTAIN|MISSED|NOW_LO|NOW_HI|CLKSEL|CAL\w*|MAX_VALUES|PEROUT(?:_\w+)?)\b.*', source, re.M)
for name in ('read', 'write', 'write_edges', 'select_source', 'release_source', 'channels_off', 'mark_bad', 'failed',
             'now', 'enable', 'check_missed', 'rearm', 'irq', 'time', 'cyc2ns', 'reanchor', 'ns2cyc',
             'pout_disarm', 'pout_edge', 'ns2cnt', 'pout_arm', 'pout_program', 'pout_off',
             'pout_stop', 'pout_step_begin', 'pout_changed', 'pout_service', 'pout_irq',
             'adjfine', 'adjtime', 'settime64', 'wait_idle', 'switch', 'apply'):
    if name == 'time':
        parts.append('#undef mctc_time\n#undef dev_warn_ratelimited\n#define dev_warn_ratelimited(...) ((void)0)')
    matches = re.findall(r'^static \w+ mctc_' + name + r'\([^;]*?\n\{.*?^\}', source, re.M | re.S)
    if len(matches) != 1:
        sys.exit(f'Cannot extract mctc_{name}')
    parts.extend(matches)
(work / 'production.inc').write_text('\n'.join(parts) + '\n')
subprocess.run(['cc', '-Wall', '-Wextra', '-Werror', '-Wno-unused-parameter',
                '-I', driver, '-I', work, here / 'driver.c', '-o', work / 'driver'], check=True)
subprocess.run([work / 'driver'], input=rows.read_text().split('\n', 1)[1], text=True, check=True)
