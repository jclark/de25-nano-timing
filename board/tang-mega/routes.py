"""Routed clock, skew and sampling checks at each correlated SDF corner."""
import re

# Channel order follows the four SMA positions on J8, then J9, then J13.
OSIDES_SAMPLES = (64, 64, 8, 8, 8, 64, 64, 8, 14, 14, 14)


def check_routes(project, report, osides=False):
    lanes = 11
    vg = (project / 'impl/gwsynthesis/pcie_dma_demo.vg').read_text()
    sdf = (project / 'impl/pnr/pcie_dma_demo.sdf').read_text().replace('\\', '')
    if '(TIMESCALE 1 ns)' not in sdf:
        raise ValueError('SDF units')
    if re.findall(r"defparam pll\.LPF_CAP=([^;]+);", vg) != ["2'b10"]:
        raise ValueError('sampling PLL loop filter')
    params = dict(re.findall(r'defparam pll\.(\w+)="?([0-9]+)"?;', vg))
    for key, n in dict(IDIV_SEL=1, FBDIV_SEL=1, FCLKIN=50,
                       MDIV_SEL=16 if osides else 14,
                       ODIV0_SEL=2 if osides else 1).items():
        if int(params[key]) != n:
            raise ValueError(key)
    if osides:
        for attr, value in dict(IDIV_SEL='1', FBDIV_SEL='1', FCLKIN='"50"',
                                MDIV_SEL='14', ODIV0_SEL='1', LPF_CAP="2'b10").items():
            if f'defparam pll14.{attr}={value};' not in vg:
                raise ValueError('reference PLL ' + attr)
        for i, code in enumerate((0, 12, 25, 37)):
            if vg.count(f'defparam cell_in.C_STATIC_DLY_{i}={code};') != 4:
                raise ValueError('OSIDES tap')
            if int(params[f'ODIV{i}_SEL']) != 2 or any(
                int(params.get(f'CLKOUT{i}_PE_{part}', 0)) != value
                for part, value in [('COARSE', i // 2), ('FINE', 4 * (i % 2))]):
                raise ValueError('PLL quadrature')
    nets = {dst: (src, delay) for src, dst, delay in re.findall(
        r'\(INTERCONNECT (\S+) (\S+) \(([^)]+)\)', sdf)}
    cells = dict(re.findall(r'\(INSTANCE (\S+)\)\n(.*?)\n  \)', sdf, re.S))

    def ps(value):
        return round(1000 * float(value.split(':')[corner]))

    def wire(dst, src):
        actual, value = nets[dst]
        if actual != src:
            raise ValueError(f'{dst} driven by {actual}, expected {src}')
        return ps(value)

    def arc(inst, pins):
        return ps(re.search(r'\(IOPATH ' + pins + r' \(([^)]+)\)', cells[inst])[1])

    pll = 'clocks/pll/CLKOUT'
    fast = pll + '0'
    count = 'clocks/divider/CLKOUT'
    core = 'endpoint/core/u_raw/'
    output = core + 'u_perout/'

    def crossing(dst, src):
        sender = nets[dst+'/D'][0].removesuffix('/Q')
        if not re.fullmatch(re.escape(src) + r'_s\d+', sender):
            raise ValueError(f'{dst} driven by {sender}')
        return (wire(sender+'/CLK', count) + arc(sender, 'CLK Q') +
                wire(dst+'/D', sender+'/Q') - wire(dst+'/CLK', 'uut_div2/CLKOUT'))

    # Trace the held buses to their first registers in the other domain.
    # Include tCQ and setup, and charge all launch insertion without a
    # credit for the receiving clock. A two-stage toggle gives 20 ns.
    # The target comparison pipeline needs an earlier stable target.
    fanout = {}
    for dst, (src, _) in nets.items():
        fanout.setdefault(src, []).append(dst)

    def paths(src, receiver, expected):
        for dst in fanout.get(src, []):
            inst, pin = dst.rsplit('/', 1)
            if inst+'/CLK' in nets:
                if nets[inst+'/CLK'][0] == receiver:
                    if expected and dst != expected:
                        raise ValueError(f'{dst} instead of {expected}')
                    setup = re.findall(r'\(SETUPHOLD \(\w+ ' + pin +
                                       r'\) \(\w+ CLK\) \(([^)]+)\)', cells[inst])
                    if not setup:
                        raise ValueError('missing setup ' + dst)
                    yield wire(dst, src) + max(map(ps, setup))
                continue
            for to in re.findall(r'\(IOPATH ' + pin + r' (\w+) ', cells[inst]):
                for tail in paths(inst+'/'+to, receiver, expected):
                    yield wire(dst, src) + arc(inst, pin+' '+to) + tail

    def held(pattern, size, to_counter=False):
        names = [name for name in cells if re.fullmatch(core+pattern+r'_s\d+', name)
                 and name+'/Q' in fanout]
        if len(names) != size:
            raise ValueError(f'{pattern}: {len(names)} sources, expected {size}')
        a, b = ('uut_div2/CLKOUT', count) if to_counter else (count, 'uut_div2/CLKOUT')
        worst = 0
        destinations = set()
        for name in names:
            expected = None
            if match := re.fullmatch(core+r'div_s\[([89])\]_(\d+)_s\d+', name):
                ch, bit = match.groups()
                expected = core+f'u_capture/pre_f_pre_f_RAMREG_{ch}_G[{bit}]_s0/D'
                if int(bit) >= 24 or expected in destinations:
                    raise ValueError('duplicate or invalid divider bit ' + name)
                destinations.add(expected)
            delay = max(paths(name+'/Q', b, expected), default=None)
            if delay is None:
                raise ValueError('missing crossing ' + name)
            worst = max(worst, wire(name+'/CLK', a) + arc(name, 'CLK Q') + delay)
        return worst

    word14 = 'clocks/divider14/CLKOUT'
    fast14 = 'clocks/pll14/CLKOUT0'

    def fine(i):
        return osides and OSIDES_SAMPLES[i] == 64

    def sampler(i):
        group = ('reference_input.' if i >= 8 else 'fine.' if fine(i) else 'standard.') if osides else ''
        return f'ch[{i}].{group}sampler/'

    if osides:
        for i, n in enumerate(OSIDES_SAMPLES):
            kind = {64: 'OSIDES64', 8: 'IDES8', 14: 'IDES14'}[n]
            if f'(CELLTYPE "{kind}")\n   (INSTANCE {sampler(i)}cell_in)' not in sdf:
                raise ValueError(f'expected {kind} on channel {i}')

    def payload():
        # IDES8 fixes three low bits. In the 14-to-64 midpoint map
        # bits 0 and 3 coincide, so synthesis shares their register.
        width = 70 if osides else 68
        prefix = core + 'u_capture/'
        expected = {f'edg_f_{i}' for i in range(lanes)}
        for i in range(lanes):
            omit = () if not osides or fine(i) else (64,) if i >= 8 else (64, 65, 66)
            expected.update(f'ts_f[{i}]_{bit}' for bit in range(width) if bit not in omit)
        pattern = r'(ts_f\[\d+\]_\d+|edg_f_\d+)'
        actual = {m[1] for src in fanout if (m := re.fullmatch(prefix + pattern + r'_s\d+/Q', src))}
        if actual != expected:
            raise ValueError(f'wrong payload bits: {actual ^ expected}')
        return held('u_capture/' + pattern, len(expected))

    def startup():
        def inverse(dst, src):
            inv = nets[dst][0].removesuffix('/O')
            if '(CELLTYPE "INV")\n   (INSTANCE ' + inv + ')' not in sdf:
                raise ValueError('missing lock inversion')
            delay = wire(inv+'/I', src) + arc(inv, 'I O')
            return delay + wire(dst, inv+'/O')

        source = 'VCC_cZ/V'
        for i in range(8):
            reg = f'clocks/start/settle_{i}_s0'
            wire(reg+'/CLK', 'uut_div2/CLKOUT')
            wire(reg+'/CE', 'VCC_cZ/V')
            wire(reg+'/D', source)
            if osides:
                gate = nets[reg+'/CLEAR'][0].removesuffix('/F')
                name = gate.split('/')[-1]
                start = vg.split('module ts_serial_start (', 1)[1].split('endmodule', 1)[0]
                if f"defparam {name}.INIT=4'h7;" not in start:
                    raise ValueError('joint PLL lock')
                wire(reg+'/CLEAR', gate+'/F')
                wire(gate+'/I0', 'clocks/pll/LOCK')
                wire(gate+'/I1', 'clocks/pll14/LOCK')
            else:
                inverse(reg+'/CLEAR', 'clocks/pll/LOCK')
            source = reg+'/Q'
        status = 'clocks/start/settle_3_s0'
        lock = status+'/Q'
        wire(core+'lock_m_0_s0/D', lock)
        for j in range(4 if osides else 1):
            wire(f'clocks/pll/ENCLK{j}', source)
        last = wire('clocks/divider/RESETN', lock)
        if osides:
            wire('clocks/pll14/CLKIN', 'sys_clk_p_ibuf/O')
            wire('clocks/pll14/ENCLK0', source)
            last = max(last, wire('clocks/divider14/RESETN', lock))
            for reg in ['started', *[f'{r}_{i}' for r in ('put', 'get', 'sync') for i in range(3)]]:
                last = max(last, inverse('transfer/'+reg+'_s0/CLEAR', lock))
        for i in range(lanes):
            lane = sampler(i) + 'cell_in'
            last = max(last, inverse(lane+'/RESET', lock))
        # Charge all launch insertion and tCQ against the four periods
        # between release and enable. Take no credit for enable delay.
        last += wire(status+'/CLK', 'uut_div2/CLKOUT') + arc(status, 'CLK Q')
        print('last sampler or divider reset release (ps)', last)
        if last >= 40000:
            raise ValueError('reset can overlap FCLK startup')

    def transfer():
        # Only a startup flag passes through fabric between the two clocks.
        # Check the actual dual-clock RAM ports and both address counters.
        start = 'transfer/started_s0'
        wire(start+'/D', 'VCC_cZ/V')
        delay = wire(start+'/CLK', word14) + arc(start, 'CLK Q')
        first = 'transfer/sync_0_s0/D'
        if delay + max(paths(start+'/Q', count, first)) >= 10000:
            raise ValueError('late buffer startup flag')
        src = start+'/Q'
        for i in range(3):
            sync = f'transfer/sync_{i}_s0'
            wire(sync+'/CLK', count)
            wire(sync+'/D', src)
            src = sync+'/Q'
        # The fitter splits each 32-bit SDPB into two 16-bit blocks.
        # Only three blocks carry data. The upper 22 bits are unused.
        for bank in range(3):
            prefix = 'gowin_add_SDPB_' if bank == 1 else ''
            ram = f'transfer/{prefix}data14_data14_0_{bank//2}_s/'
            wire(ram+'OCE', 'VCC_cZ/V')
            wire(ram+'RESET', 'GND_cZ/G')
            for port, pointer, clk in [('A', 'put', word14), ('B', 'get', count)]:
                wire(ram+'CLK'+port, clk)
                wire(ram+'CE'+port, 'VCC_cZ/V')
                for bit in range(8, 14):
                    wire(ram+f'AD{port}[{bit}]', 'GND_cZ/G')
                for i in range(3):
                    reg = f'transfer/{pointer}_{i}_s0'
                    wire(reg+'/CLK', clk)
                    wire(reg+'/CE', src if port == 'B' else 'VCC_cZ/V')
                    wire(ram+f'AD{port}[{i+5}]', reg+'/Q')
            for i in range(min(16, 42-16*bank)):
                lane, bit = divmod(bank*16+i, 14)
                wire(ram+f'DI[{i}]', sampler(8+lane)+f'cell_in/Q{bit}')
                sinks = fanout.get(ram+f'DO[{i}]')
                if not sinks or any(not dst.startswith(sampler(8+lane)) for dst in sinks):
                    raise ValueError('unused or misrouted reference bit')

    for corner in range(3):
        wire('clocks/pll/CLKIN', 'sys_clk_p_ibuf/O')
        startup()
        if osides:
            transfer()
        for bit in range(64):
            node = core + f'cnt_f_{bit}_s0'
            if osides and bit == 0 and node+'/CLK' not in nets:
                # (count - 3)[0] and (count + 1)[0] toggle together.
                # Synthesis can share the low bit with a fine lane tag.
                dst = core + 'u_snapshot/now_f_0_s0/D'
                node = nets[dst][0].removesuffix('/Q')
                if node not in {sampler(i)+'align/tag_0_s0' for i in range(8) if fine(i)}:
                    raise ValueError('counter bit zero')
                wire(dst,node+'/Q')
            wire(node+'/CLK', count)
        data = payload()
        snapshot = held(r"u_snapshot/now_f_\d+", 64)
        idle = held(r"u_capture/disabled_f_\d+", lanes)
        divider = held(r"div_s\[[89]\]_\d+", 48, True)
        print("ps, divider", divider)
        if divider >= 20000:
            raise ValueError("divider crossing")
        target = held(r"u_perout/pt_s_\d+", 64, True)
        end = held(r"u_perout/pf_s_\d+", 64, True)
        print("ps, payload/snapshot/idle/target/end", data, snapshot, idle, target, end)
        if max(data, snapshot, idle, end) >= 20000 or target >= 10000:
            raise ValueError("held data delay")
        skew = 0
        for ch in range(lanes):
            cap = core + 'u_capture/'
            arrivals = [crossing(cap+f'miss_m1[{ch}]_{bit}_s0', cap+f'gray_f[{ch}]_{bit}')
                        for bit in range(4)]
            skew = max(skew, max(arrivals)-min(arrivals))
            cell = sampler(ch) + 'cell_in/'
            route = wire('clocks/divider/HCLKIN', fast)
            if fine(ch):
                if route != (3,4,5)[corner]:
                    raise ValueError('non-local divider')
                for j, phase in enumerate(('P','QP','N','QN')):
                    if wire(cell+'FCLK'+phase, pll+str(j)) != route:
                        raise ValueError('unmatched fine clock')
                for j in range(64):
                    wire(sampler(ch)+f'align/b_{j}_s0/D', cell+f'Q{j}')
            elif osides and ch < 8:
                if wire(cell+'FCLK', fast) != route:
                    raise ValueError('unmatched standard clock')
                for j in range(8):
                    wire(sampler(ch)+f'b_{j}_s0/D', cell+f'Q{j}')
            elif osides:
                if wire(cell+'FCLK', fast14) != wire('clocks/divider14/HCLKIN', fast14):
                    raise ValueError('unmatched reference clock')
            else:
                wire(cell+'FCLK', fast)
            wire(cell+'PCLK', word14 if osides and ch >= 8 else count)
            wire(cell+'D', f'pps_{ch}_ibuf/O' if ch < 8 else
                 f'osc_{ch-8}_ibuf/O' if ch < lanes-1 else 'skew_io/O')
        wire('skew_io/OEN', 'GND_cZ/G')
        source = 'skew_source/'
        # The SDF uses the routed GTR pin name for FABRIC_CMU_CK_REF_O.
        ref = 'u_pcie_ctrl/gtr12_quad_inst0/P0_WR_DQ5_TS[0]'
        level = nets['skew_io/I'][0].removesuffix('/Q')
        if not re.fullmatch(source + r'level_s\d+', level):
            raise ValueError('wrong source for skew output')
        wire('skew_io/I', level+'/Q')
        wire(level+'/CLK', ref)
        for chain in ['release_n', 'fixed_sync']:
            first, second = [source + chain + f'_{k}_s0' for k in range(2)]
            wire(first+'/CLK', ref)
            wire(second+'/CLK', ref)
            wire(second+'/D', first+'/Q')
        crossing(output+'plv_m1_s0', output+'plv_f')
        if not nets['pout_obuf/I'][0].startswith(output+'pout_r_'):
            raise ValueError('merged output')
        notice = abs(crossing(output+'pfr_m1_s0', output+'pfire_f') -
                     crossing(output+'pack_m1_s0', output+'parm_f'))
        print('corner', corner, 'ps, Gray skew', skew, 'PEROUT skew', notice,
              lanes, 'OSIDES64/IDES8/IDES14 routes' if osides else 'IDES14 routes')
        if skew >= 10000 or notice >= 5000:
            raise ValueError('routed sampling or CDC margin')
