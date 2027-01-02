"""Translate the unsigned Yosys cells used by the cycle checks to Lean.

A wire is a list of bits in increasing significance. Group adjacent bits
from one source back into slices to keep the proof obligations small.
Reject unmapped bits, unsupported cells and unknown values.
"""


def bit(test):
    return f'(BitVec.ofBool ({test}))'


def literal(value, width):
    return f'{value}#{width}'


def expr(cell, wire):
    op = cell['type'][1:]
    ports = cell['connections']
    width = len(ports['Y'])
    for key in ('A_SIGNED', 'B_SIGNED'):
        if int(cell['parameters'].get(key, '0'), 2):
            raise ValueError(f'signed {op}')
    def arg(name, size=None):
        bits = ports[name]
        value = wire(bits)
        if size and len(bits) != size:
            return f'(({value}).setWidth {size})'
        return value
    if op == 'mux':
        return f"if {arg('S')} == 1#1 then {arg('B')} else {arg('A')}"
    if op == 'bwmux':
        return f"({arg('A')} &&& ~~~{arg('S')}) ||| ({arg('B')} &&& {arg('S')})"
    if op == 'demux':
        if len(ports['A']) != 1:
            raise ValueError('wide demux')
        return f"{arg('A', width)} <<< {arg('S')}"
    a = arg('A')
    size = len(ports['A'])
    if op == 'not':
        return f"~~~{arg('A', width)}"
    if op == 'logic_not':
        return bit(f'{a} == 0#{size}')
    if op in ('reduce_bool', 'reduce_or'):
        return bit(f'{a} != 0#{size}')
    if op == 'reduce_and':
        return bit(f'{a} == {literal(2**size-1, size)}')
    if op == 'reduce_xor':
        return ' ^^^ '.join(f"({a}.extractLsb' {i} 1)" for i in range(size))
    if op == 'shl':
        return f"{arg('A', width)} <<< {arg('B')}"
    if op in ('logic_or', 'logic_and'):
        test = '||' if op == 'logic_or' else '&&'
        return bit(f"({a} != 0#{size}) {test} ({arg('B')} != 0#{len(ports['B'])})")
    cmp = {'lt': '<', 'le': '≤', 'ge': '≥', 'gt': '>', 'eq': '=', 'ne': '≠'}
    if op in cmp:
        n = max(size, len(ports['B']))
        return bit(f"decide ({arg('A', n)} {cmp[op]} {arg('B', n)})")
    binary = {'or': '|||', 'and': '&&&', 'xor': '^^^', 'add': '+', 'sub': '-', 'mul': '*'}
    if op in binary:
        return f"{arg('A', width)} {binary[op]} {arg('B', width)}"
    raise ValueError(f'unsupported cell {op}')


class Netlist:
    def __init__(self, module, inputs, registers, clocks, state_type="State", keep_lets=False):
        self.module = module
        self.state_type = state_type
        # Expanding the shared partial sums of the sampler is exponential.
        self.simp_config = 'failIfUnchanged := false' + (', zeta := false' if keep_lets else '')
        self.sources = {}
        self.drivers = {}
        self.next = {}
        self.clock = {}
        self.edge_type = 'Clock' if 'clk50' in clocks or 'clk_f90' in clocks else 'Edges'
        for name, edge in clocks.items():
            port = module['ports'][name]['bits']
            edges = edge if isinstance(edge, list) else [edge]
            for b, strobe in zip(port, edges, strict=True):
                if not isinstance(b, int) or b in self.clock:
                    raise ValueError(f'invalid clock port {name}')
                self.clock[b] = strobe
        for name, value in inputs.items():
            self.bind(module['ports'][name]['bits'], value)
        for name, value in registers.items():
            self.bind(module['netnames'][name]['bits'], value)
        for cell in module['cells'].values():
            c = cell['connections']
            if cell['type'] in ('$dff', '$adff'):
                for i, q in enumerate(c['Q']):
                    if q in self.next:
                        raise ValueError(f'duplicate register driver on bit {q}')
                    self.next[q] = (cell, i)
            elif cell['type'] == '$check' and c['A'] == ['1']:
                continue  # Constant parameter assertions.
            elif 'Y' in c:
                for i, y in enumerate(c['Y']):
                    if y in self.drivers or y in self.sources:
                        raise ValueError(f'duplicate driver on bit {y}')
                    self.drivers[y] = (cell, i)
            else:
                raise ValueError(f"unsupported {cell['type']}")
        mapped = {b for name in registers for b in module['netnames'][name]['bits']}
        if set(self.next) != mapped:
            raise ValueError(f'unmapped state bits {set(self.next) ^ mapped}')

    def initial(self, registers, definitions):
        # An init attribute can live on a different name for the same wire.
        init = {}
        for net in self.module['netnames'].values():
            attr = net['attributes'].get('init')
            if attr is None:
                continue
            for b, v in zip(net['bits'], reversed(attr), strict=True):
                if v != 'x' and (b not in self.next or init.setdefault(b, v) != v):
                    raise ValueError(f'invalid init on bit {b}')
        terms = []
        for name, field in registers.items():
            bits = self.module['netnames'][name]['bits']
            values = ''.join(init.get(b, 'x') for b in reversed(bits))
            if set(values) == {'x'}:
                continue
            # Reject partially specified words until modelled explicitly.
            if len(bits) == 1:
                rhs = ('false', 'true')[int(values)]
            else:
                rhs = literal(int(values, 2), len(bits))
            terms.append(f'{field} = {rhs}')
        predicate = ' ∧\n    '.join(terms) or 'True'
        return (f'theorem power_up (s : {self.state_type}) : initial s ↔\n    {predicate} := by\n'
                f'  simp only [{definitions}]\n  all_goals bv_decide\n')

    def bind(self, bits, value):
        if len(bits) == 1:
            value = bit(value)
        else:
            value = f'({value})'
        for i, b in enumerate(bits):
            if not isinstance(b, int) or b in self.sources:
                raise ValueError(f'aliased input or register {b}')
            self.sources[b] = (value, i, len(bits))

    def source(self, b):
        if b in self.sources:
            return self.sources[b]
        if b in ('0', '1'):
            return (b+'#1', 0, 1)
        if b not in self.drivers:
            raise ValueError(f'unknown or undriven bit {b}')
        cell, i = self.drivers[b]
        key = id(cell)
        if key not in self.cache:
            value = expr(cell, self.wire)
            label = f'v{len(self.cache)}'
            self.cache[key] = label
            self.lines.append(f"  let {label} : BitVec {len(cell['connections']['Y'])} := {value}")
        return (self.cache[key], i, len(cell['connections']['Y']))

    def wire(self, bits):
        if all(x in ('0', '1') for x in bits):
            return literal(int(''.join(reversed(bits)), 2), len(bits))
        parts = []
        at = 0
        while at < len(bits):
            value, base, size = self.source(bits[at])
            n = 1
            while at+n < len(bits) and self.source(bits[at+n]) == (value, base+n, size):
                n += 1
            parts.append(value if n == size else f"({value}.extractLsb' {base} {n})")
            at += n
        return parts[0] if len(parts) == 1 else '(' + ' ++ '.join(reversed(parts)) + ')'

    def transition(self, bits):
        parts = []
        at = 0
        while at < len(bits):
            cell, index = self.next[bits[at]]
            c, p = cell['connections'], cell['parameters']
            n = 1
            while at+n < len(bits) and index+n < len(c['Q']) and bits[at+n] == c['Q'][index+n]:
                n += 1
            part = slice(index, index+n)
            tick = self.clock[c['CLK'][0]]
            polarity = int(p['CLK_POLARITY'], 2)
            if isinstance(tick, tuple):
                tick = tick[polarity]
            elif not polarity:
                raise ValueError(f'unexpected negative edge on clock bit {c["CLK"][0]}')
            value = f"if {tick} then {self.wire(c['D'][part])} else {self.wire(c['Q'][part])}"
            if cell['type'] == '$adff':
                reset = literal((int(p['ARST_VALUE'], 2) >> index) % (1 << n), n)
                value = f"if {self.wire(c['ARST'])} == {p['ARST_POLARITY'][-1]}#1 then {reset} else {value}"
            parts.append('(' + value + ')')
            at += n
        return '(' + ' ++ '.join(reversed(parts)) + ')'

    def proof(self, name, spec, unfold, output=False, byte=None):
        self.lines, self.cache = [], {}
        if output:
            bits = self.module['ports'][name]['bits']
            actual = self.wire(bits)
        else:
            bits = self.module['netnames'][name]['bits']
            # Split the large read mux into four disjoint proof obligations.
            if name in ('avs_readdata', 'u_raw.avs_readdata') and byte is None:
                if len(bits) != 32:
                    raise ValueError('expected a 32-bit bus')
                return '\n'.join(self.proof(name, spec, unfold, byte=j) for j in range(4))
            if byte is not None:
                bits = bits[8*byte:8*byte+8]
                spec = f"({spec}).extractLsb' {8*byte} 8"
                name += f'_{byte}'
            actual = self.transition(bits)
        if len(bits) == 1:
            spec = bit(spec)
        title = ('out_' if output else 'next_') + name.replace('.', '_').replace('[', '_').replace(']', '')
        cut = ''
        if ('avs_address' in self.module['ports'] or 'event_bin' in self.module['ports']) and not output:
            steps = 'step'
            if 'System.step' in unfold:
                subject = '(rawIn s i).active' if 'Engine.step' in unfold else 'i.active'
                cut = f'  cases active : {subject} <;>\n'
                steps += ', active, System.step, Fabric.step, Ring.step'
                steps += ', Integrated.step, Integrated.command' if 'Engine.step' in unfold else ', command'
            elif 'Fabric.step' in unfold:
                steps += ', Fabric.step'
            cut += ('  cases edge : e.sys <;> simp only [edge, Bool.false_eq_true, '
                   f'ite_false, ite_true, {steps}]\n')
        target = ' at active ⊢' if cut and 'Engine.step' in unfold else ''
        return '\n'.join([f'theorem {title} (s : {self.state_type}) (e : {self.edge_type}) (i : Input) :',
                          *self.lines, f'  {actual} = {spec} := by',
                          f'{cut}  all_goals simp (config := {{{self.simp_config}, maxSteps := 2000000}}) '
                          f'(disch := decide) only [{unfold}, apply_ite Sync.first, apply_ite Sync.last]{target}',
                          f'  all_goals simp (config := {{{self.simp_config}}}) only [← Bool.cond_eq_ite]',
                          '  all_goals bv_decide\n'])
