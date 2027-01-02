"""Routed clock, skew and sampling checks at each correlated SDF corner."""
import re


def check_routes(project, report, *, ref10=False, sampled_reference=False):
    lanes = 10 if sampled_reference else 9
    vg = (project / 'impl/gwsynthesis/pcie_dma_demo.vg').read_text()
    sdf = (project / 'impl/pnr/pcie_dma_demo.sdf').read_text().replace('\\', '')
    if '(TIMESCALE 1 ns)' not in sdf:
        raise ValueError('SDF units')
    params = dict(re.findall(r'defparam pll\.(\w+)="?([0-9]+)"?;', vg))
    for key, n in dict(IDIV_SEL=1, FBDIV_SEL=1, FCLKIN=20 if ref10 else 50,
                       MDIV_SEL=35 if ref10 else 14,
                       ODIV0_SEL=1).items():
        if int(params[key]) != n:
            raise ValueError(key)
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

    def paths(src, receiver):
        for dst in fanout.get(src, []):
            inst, pin = dst.rsplit('/', 1)
            if inst+'/CLK' in nets:
                if nets[inst+'/CLK'][0] == receiver:
                    setup = re.findall(r'\(SETUPHOLD \(\w+ ' + pin +
                                       r'\) \(\w+ CLK\) \(([^)]+)\)', cells[inst])
                    if not setup:
                        raise ValueError('missing setup ' + dst)
                    yield wire(dst, src) + max(map(ps, setup))
                continue
            for to in re.findall(r'\(IOPATH ' + pin + r' (\w+) ', cells[inst]):
                for tail in paths(inst+'/'+to, receiver):
                    yield wire(dst, src) + arc(inst, pin+' '+to) + tail

    def held(pattern, size, to_counter=False):
        names = [name for name in cells if re.fullmatch(core+pattern+r'_s\d+', name)
                 and name+'/Q' in fanout]
        if len(names) != size:
            raise ValueError(f'{pattern}: {len(names)} sources, expected {size}')
        a, b = ('uut_div2/CLKOUT', count) if to_counter else (count, 'uut_div2/CLKOUT')
        worst = 0
        for name in names:
            delay = max(paths(name+'/Q', b), default=None)
            if delay is None:
                raise ValueError('missing crossing ' + name)
            worst = max(worst, wire(name+'/CLK', a) + arc(name, 'CLK Q') + delay)
        return worst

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
            inverse(reg+'/CLEAR', 'clocks/pll/LOCK')
            source = reg+'/Q'
        status = 'clocks/start/settle_3_s0'
        lock = status+'/Q'
        wire(core+'lock_m_0_s0/D', lock)
        wire('clocks/pll/ENCLK0', source)
        last = wire('clocks/divider/RESETN', lock)
        for i in range(lanes):
            lane = f'ch[{i}].sampler/cell_in'
            last = max(last, inverse(lane+'/RESET', lock))
        # Charge all launch insertion and tCQ against the four periods
        # between release and enable. Take no credit for enable delay.
        last += wire(status+'/CLK', 'uut_div2/CLKOUT') + arc(status, 'CLK Q')
        print('last sampler or divider reset release (ps)', last)
        if last >= 40000:
            raise ValueError('reset can overlap FCLK startup')

    def doubler():
        if "defparam doubled_Z_s.INIT=4'h6;" not in vg:
            raise ValueError("missing XOR")
        direct = "ref10_ibuf/O"
        lut = "doubler/doubled_Z_s"
        reg = [f"doubler/delay_{i}_s0" for i in range(3)]
        for i, stage in enumerate(reg):
            wire(stage+"/CLK", "uut_div2/CLKOUT")
            wire(stage+"/CE", "VCC_cZ/V")
            wire(stage+"/CLEAR", "GND_cZ/G")
            wire(stage+"/D", reg[i-1]+"/Q" if i else direct)
        wire("clocks/pll/CLKIN", lut+"/F")
        # Start and end use the same LUT output net. The first sampling
        # edge can fall anywhere within one system period of the input.
        adjust = (wire(reg[0]+"/D", direct) - wire(lut+"/I0", direct)
                  + wire(reg[2]+"/CLK", "uut_div2/CLKOUT")
                  - wire(reg[0]+"/CLK", "uut_div2/CLKOUT")
                  + arc(reg[2], "CLK Q") + wire(lut+"/I1", reg[2]+"/Q")
                  + arc(lut, "I1 F") - arc(lut, "I0 F"))
        print("estimated high time ps", 20000+adjust, 30000+adjust)
        if abs(adjust) > 4000:
            raise ValueError("insufficient duty margin")

    for corner in range(3):
        if ref10:
            doubler()
        startup()
        for bit in range(64):
            wire(core + f'cnt_f_{bit}_s0/CLK', count)
        payload = held(r"u_capture/(ts_f\[\d\]_\d+|edg_f_\d)", lanes*69)
        snapshot = held(r"u_snapshot/now_f_\d+", 64)
        idle = held(r"u_capture/disabled_f_\d", lanes)
        target = held(r"u_perout/pt_s_\d+", 64, True)
        end = held(r"u_perout/pf_s_\d+", 64, True)
        print("ps, payload/snapshot/idle/target/end", payload, snapshot, idle, target, end)
        if max(payload, snapshot, idle, end) >= 20000 or target >= 10000:
            raise ValueError("held data delay")
        skew = 0
        for ch in range(lanes):
            cap = core + 'u_capture/'
            arrivals = [crossing(cap+f'miss_m1[{ch}]_{bit}_s0', cap+f'gray_f[{ch}]_{bit}')
                        for bit in range(4)]
            skew = max(skew, max(arrivals)-min(arrivals))
            cell = f'ch[{ch}].sampler/cell_in/'
            wire('clocks/divider/HCLKIN', fast)
            wire(cell+'FCLK', fast)
            wire(cell+'PCLK', count)
            wire(cell+'D', f'pps_{ch}_ibuf/O' if ch < 8 else
                 'ref10_ibuf/O' if ch < lanes-1 else 'skew_io/O')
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
              lanes, 'IDES14 routes')
        if skew >= 10000 or notice >= 5000:
            raise ValueError('routed sampling or CDC margin')
