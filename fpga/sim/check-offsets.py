"""Compare Lean's byte offsets with driver macros and ts.sv word selects.

Check the current RTL coding forms explicitly. Fail if a new decoder form
needs review. The replay adapter uses a header emitted from the same layout.
"""
from pathlib import Path
import re
import subprocess
import sys

root = Path(__file__).resolve().parents[2]
driver = root / 'kernel/driver'
def source(file):
    return re.sub(r'//[^\n]*|/\*.*?\*/', '', (root / 'fpga/src' / file).read_text(), flags=re.S)


rtl = source('ts_raw.sv')
port = source('ts.sv')
layout = [line.split() for line in Path(sys.argv[1]).read_text().splitlines()]
if not layout:
    sys.exit('Missing Lean register map')

# Compile the actual macro definitions, including all MISSED(k) expansions.
definitions = {}
for file in ['mctc_main.c', 'mctc_event.h']:
    for line in (driver / file).read_text().splitlines():
        m = re.match(r'#define\s+MCTC_(\w+)\b', line)
        if m:
            definitions[m[1]] = line

names = re.findall(r"\bR_(\w+)\s*=\s*6'h([\da-fA-F]+)", rtl)
indices = {name: int(value, 16) for name, value in names}
if len(indices) != len(names):
    sys.exit('Duplicate RTL register definition')
for name, value in re.findall(r"\bR_(\w+)\s*=\s*6'h([\da-fA-F]+)", port):
    if indices.setdefault(name, int(value, 16)) != int(value, 16):
        sys.exit(f'Conflicting calibration port offset {name}')
reply = re.search(r'case\s*\(reply\)(.*?)endcase', port, re.S)
if not reply or not re.search(r'reply\s*<=\s*reg_i', port):
    sys.exit('Unknown calibration reply selector')
decode = re.search(r'case\s*\(reg_i\)(.*?)endcase', rtl, re.S)
if not decode or not re.search(r'reg_i\s*=\s*avs_address\[7:2\]', rtl):
    sys.exit('Unknown RTL register decode')
cases = re.findall(r'\bR_(\w+)\s*:', decode[1])
port_cases = re.findall(r'\bR_(\w+)\s*:', reply[1])
overrides = {'EVT', 'CAL', 'CAL_COUNT', 'INFO', 'VERSION'}
if set(cases) & set(port_cases) != overrides:
    sys.exit('Review overridden raw register replies')
cases.extend(n for n in port_cases if n not in overrides)
writes = set(re.findall(r'avs_write\s*&&\s*reg_i\s*==\s*R_(\w+)', rtl + port))
for signal, name in [('rd_evt', 'EVT'), ('rd_now', 'NOW_LO')]:
    if not re.search(rf'{signal}\s*=\s*avs_read\s*&&\s*reg_i\s*==\s*R_{name}\s*;', rtl):
        sys.exit(f'Unexpected {signal} side effect decode')
if not re.search(r"reg_i\s*==\s*R_MISSED\s*\+\s*6'\(k\)\)\s*rdata\s*=\s*missed_w\[k\]", decode[1]):
    sys.exit('Unexpected MISSED bank decode')

expected, readable, writable = set(), set(), set()
macros, checks, header = {}, [], []
for name, offset, mode in layout:
    c = name.replace('TARGET_', 'PEROUT_T_').replace('WIDTH_', 'PEROUT_W_')
    sv = name.replace('TARGET_', 'PT_').replace('WIDTH_', 'PW_')
    index = 0
    if name.startswith('MISSED'):
        index = int(name[6:])
        sv = c = 'MISSED'
    elif 'R' in mode:
        readable.add(sv)
    if 'W' in mode:
        writable.add(sv)
    expected.add(sv)
    if sv not in indices or 4 * (indices[sv] + index) != int(offset):
        sys.exit(f'RTL offset mismatch for {name}, expected byte {offset}')
    if c not in definitions:
        sys.exit(f'Missing MCTC_{c}')
    macros[c] = definitions[c]
    expr = f'MCTC_{c}' + (f'({index})' if c == 'MISSED' else '')
    checks.append(f'_Static_assert({expr} == {offset}, "{name} offset");')
    header.append(f'constexpr unsigned REG_{name} = {offset};')

for kind, got, want in [('definitions', set(indices), expected),
                        ('read cases', set(cases), readable), ('write selects', writes, writable)]:
    if got != want:
        sys.exit(f'RTL {kind} mismatch: {sorted(got ^ want)}')
if len(cases) != len(readable):
    sys.exit('Duplicate RTL read case')
subprocess.run(['cc', '-std=c11', '-Werror', '-x', 'c', '-fsyntax-only', '-'],
               input='\n'.join([*macros.values(), *checks, '']), text=True, check=True)
Path(sys.argv[2]).write_text('\n'.join(header) + '\n')
print(f'{len(layout)} Lean offsets match C and RTL')
