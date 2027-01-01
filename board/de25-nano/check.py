#!/usr/bin/env python3
"""Checks of a compiled timing design, from Quartus's reports: run by build.sh after the
compile, before packaging; a FAIL stops the build.

Usage: board/de25-nano/check.py [--window6 FILE] [--json FILE] [DESIGN]
  DESIGN     the built design (default: build/quartus/.../baseline-a55)
  --window6  the output of test-fourphase/window6.sh for this compile: adds the sampling
             spread per channel and where the samplers were placed
  --json     also write the results there

Prints one line a check, PASS, WARN or FAIL, then the figures behind them; exits 1 if any
check failed. What is checked:
  timing     every clock's setup, hold, recovery, removal and pulse-width slack >= 0
  clocks     this design's clocks exist, at their frequencies and phases
  hdmi       on the HDLCD base, both pixel rates and 27 pin timings at each corner
  warnings   no critical warning in any report; the timing analyser's warnings are known ones
  ignored    no ignored or overridden assignment or constraint of this design's, beyond the
             known ones listed below with the reason they are expected
  sdc        no unexpected Design Assistant clock findings (CLK-*)
  ring       the calibration oscillator is the sole loop, with all its delay cells
  skew_pin   JP2 pin 40 is a 3.3 V output on BV16
  skew       (with --window6) one divider register drives pin 40 and channel 20
  plls       every PLL is at the site known to work on the board (PLL_SITES): a PLL whose
             reference comes from the fabric did not lock at every site
  regions    the samplers' placement regions in assignments.qsf are the fitter's, and (with
             --window6) every sampler is inside its region
  gray       (with --window6) missed-count crossing meets the skew bound at each corner
  fifo       (with --window6) every held event bit arrives before the earliest FIFO write
  now        (with --window6) both snapshot words arrive before NOW_LO can complete
  divider    (with --window6) all four dividers settle before the first enabled hit
  pulse      (with --window6) periodic target and falling time settle before use
  idle       (with --window6) disable samples settle before IDLE uses the acknowledgement
  cal_counts (with --window6) frozen histogram reaches the system side before publication
  notice, clock_result (with --window6) periodic and reference result skew
  synchronizers (with --window6) first-stage slack and per-chain MTBF estimates
  spread     (with --window6) the sampling instants of each channel within SPREAD_WARN ps
"""
import json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
DESIGN = os.path.join(HERE, '../../build/quartus/agilex5-ed-hps-baseline/terasic-de25-nano-devkit/baseline-a55')
sys.path.insert(0, os.path.join(HERE, 'test-fourphase'))
from window6 import PHASES, PERIOD

SPREAD_WARN = 350   # ps, at the worst corner

# This design's clocks: name -> (period ns, rise ns).
CLOCKS = {
    'ts_clk50': (20.0, 0.0),
    'ts_ring': (5.0, 0.0),
    **{'ts_ref%d' % i: (100.0, 0.0) for i in range(1, 5)},
    # Quartus reports rising edges truncated to whole picoseconds.
    **{'u_baseline_top|ts_pll|altera_iopll_inst_outclk%d' % i:
       (PERIOD, (max(i-1, 0) * PERIOD * 1000 // PHASES) / 1000)
       for i in range(1 + PHASES // 2)},
}
# What names this design's logic (in the fitter's ignored assignments), and its constraint
# files (the Design Assistant gives each ignored constraint's file).
OURS = re.compile(r'u_ts_skew_div\||u_ts_ring\||jp2_40_skew|u_ts\||u_ts_axi\||u_ts_bridge\||u_sampler\||u_tsclk|ts_pll|u_uart[123]')
OUR_SDC = set(os.listdir(os.path.join(HERE, 'constraints')))
# Ignored or overridden, and expected: (pattern, why).
KNOWN_IGNORED = [
    (r'Set PLL reference clock input type.*ts_pll_altera_iopll',
     "the IOPLL IP's own default for its reference input; ignored as for the base's PLLs"),
    (r'set_false_path -to \[get_ports \{jp1_gnd\[\*\] jp2_gnd\[\*\]\}\]',
     'the fake grounds are constant outputs: there are no paths to cut'),
    (r'set_clock_groups -asynchronous -group \[get_clocks \{ts_clk50\}\]',
     'ts.sdc: redundant ("fully overridden"): its other exceptions, the false paths into the '
     'pins\' synchronisers, already cut every path between these clocks; kept as a statement '
     'of intent'),
]
# Each PLL's site. A PLL fed from the fabric must be in an edge HVIO block (X1, X121), where its
# reference enters the periphery beside it; in a middle block (X106) Quartus routes the
# reference along another block's I/O wiring and the PLL never locks (NOTES.md). Ours is
# pinned in assignments.qsf; the base's should be pinned by the base.
PLL_SITES = {
    'u_baseline_top|ts_pll|altera_iopll_inst|tennm_ph2_iopll': 'IOPLL_X1_Y3_N346',
    'u_baseline_top|ptp_ref_pll|altera_iopll_inst|tennm_ph2_iopll': 'IOPLL_X121_Y31_N846',
    'u_baseline_top|u_shell_subsys|u_clks_and_rsts|clks_and_rsts|u_sys_pll|iopll_0|tennm_ph2_iopll':
        'IOPLL_X106_Y53_N346',
    'u_baseline_top|hdmi_pll|altera_iopll_inst|tennm_ph2_iopll': 'IOPLL_X121_Y6_N846',
}
# Design Assistant clock-rule findings that are expected: (rule, constraint file, why).
KNOWN_CLK_RULES = [
    ('CLK-30032', 'ts_pll_in.sdc',
     'the PLL\'s reference clock is defined on the output of tsclk\'s mux, not on a port, on '
     'purpose: the PLL IP\'s constraints take it as master only if they find it there'),
]
# HDLCD selects one of two outputs of the same PLL. Each pixel clock
# launches data to its own forwarded pin clock. Design Assistant suggests
# asynchronous groups even though the two modes are logically exclusive.
HDMI_RATES = {148500: 6.734, 74250: 13.468}
HDMI_PAIRS = {rate: (f'u_baseline_top|hdmi_pll|altera_iopll_inst_outclk{i}',
                     f'hdmi_tx_clk_{rate}') for i, rate in enumerate(HDMI_RATES)}
HDMI_GROUP = ' - '.join(' '.join(pair) for pair in HDMI_PAIRS.values())

# The timing analyser's warnings that are expected: (message ID, why).
KNOWN_STA_WARNINGS = {
    '21620': "the Design Assistant's summary; its rules are checked here one by one",
}
# And those expected by their text: (pattern, why).
KNOWN_STA_TEXT = [
    (r'\((332049|332174)\): Ignored \w+ at jtag\.sdc\(',
     "Altera's constraints on the FPGA's JTAG pins, which the base keeps for a derived design "
     "that uses them (a JTAG UART, SignalTap); this design has nothing on those pins"),
]

results, data = [], {}

def check(name, ok, detail, warn=False):
    status = 'PASS' if ok else ('WARN' if warn else 'FAIL')
    results.append({'check': name, 'status': status, 'detail': detail})

def read(path):
    with open(path, errors='replace') as f:
        return f.read()

def table(text, title):
    """Rows of a report panel: lists of cells, without the header row."""
    m = re.search(r'^; ' + re.escape(title) + r' +;\n\+[-+]+\n(.*?)\n\+[-+]+\n(.*?)\n\+[-+]+\n',
                  text, re.M | re.S)
    if not m:
        return None
    return [[c.strip() for c in l.strip().strip(';').split(';')] for l in m.group(2).splitlines()]

def timing(summary, sta):
    """Cross-check the short summary against each analysis panel."""
    sysclk = 'u_baseline_top|u_shell_subsys|u_clks_and_rsts|clks_and_rsts|u_sys_pll|iopll_0_outclk0'
    pll = 'u_baseline_top|ts_pll|altera_iopll_inst_outclk'
    logic = {sysclk, 'ts_clk50', 'ts_ring', pll + '0', pll + str(1 + PHASES // 4)}
    required = {'Setup': logic, 'Hold': logic, 'Recovery': {sysclk, 'ts_ring'},
                'Removal': {sysclk, 'ts_ring'},
                'Minimum Pulse Width': set(CLOCKS) | {sysclk}}
    worst, errors = {}, []
    rows = re.findall(r"^Type  : (.+?) '([^'\n]+)'\nSlack : (-?\d+\.\d+)$", summary, re.M)
    if any(len(re.findall('^' + label, summary, re.M)) != len(rows) for label in ('Type', 'Slack')):
        errors.append('malformed timing summary')
    for kind, clk, slack in rows:
        kind = re.sub(r'^(Slow|Fast) \S+ \S+ Model ', '', kind)
        v = worst.setdefault(clk, {})
        if kind in required and kind in v:
            errors.append(f'duplicate {kind} for {clk}')
        v[kind] = min(v.get(kind, float(slack)), float(slack))
        if float(slack) < 0:
            errors.append(f'{clk} {kind} {slack}')
    for kind, clocks in required.items():
        panel = {}
        for row in table(sta, kind + ' Summary') or []:
            if (len(row) < 4 or not re.fullmatch(r'-?\d+\.\d+', row[1])
                    or row[0] in panel or row[3] != '0'):
                errors.append(f'invalid or failing {kind} row for {row[0]}')
                continue
            panel[row[0]] = float(row[1])
        values = {c: v[kind] for c, v in worst.items() if kind in v}
        for clk in sorted(clocks | panel.keys() | values.keys()):
            if clk not in panel or panel[clk] != values.get(clk):
                errors.append(f'missing or inconsistent {kind} for {clk}')
    data['slack'] = worst
    if errors:
        check('timing', False, ', '.join(errors[:5]))
    else:
        setup = min((v['Setup'], c) for c, v in worst.items() if 'Setup' in v)
        check('timing', True, 'met; worst setup %.3f ns (%s)' % setup)
    return worst

def hdmi(design, clocks):
    """Check the reports produced by the HDLCD base's io.tcl after fitting."""
    pins = {f'hdmi_tx_d[{k}]' for k in range(24)} | {'hdmi_tx_de', 'hdmi_tx_hs', 'hdmi_tx_vs'}
    corners = ('4_slow_fix4_0c', '4_slow_fix4a_0c', '4_slow_fix4_100c', 'MIN_fast_fix4_0c')
    errors, margins = [], {}
    for rate, pair in HDMI_PAIRS.items():
        for name in pair:
            if clocks.get(name) != (HDMI_RATES[rate], 0.0):
                errors.append(f'unexpected or missing clock {name}')
        for kind in ('setup', 'hold'):
            for corner in corners:
                file = f'io_{kind}_{rate}_{corner}.rpt'
                path = os.path.join(design, file)
                rows = (table(read(path), 'Report Timing') or []) if os.path.isfile(path) else []
                if (len(rows) != len(pins) or any(len(r) < 5 for r in rows) or
                        {r[2] for r in rows} != pins or
                        any(tuple(r[3:5]) != pair or float(r[0]) < 0 for r in rows)):
                    errors.append(file)
                else:
                    margins[file] = min(float(r[0]) for r in rows)
    data['hdmi_slack_ns'] = margins
    check('hdmi', not errors, ', '.join(errors) if errors else
          '27 pins at both rates and four corners, minimum slack %.3f ns' % min(margins.values()))


def synchronizers():
    """First stages in the board configuration, including every bit of each bus."""
    names = set()
    for prefix, nodes in [
        ('u_ts|u_raw|', 'cd_m1 fail_m1 lock_m[0]'),
        ('u_ts|u_raw|u_capture|', 'ping_m1 pong_m1'),
        ('u_ts|u_raw|u_snapshot|', 'snap_m1 snap_ack_m1'),
        ('u_ts|u_raw|u_perout|', 'pack_m1 pfr_m1 plv_m1 parm_m1 pen_m1'),
        ('u_ts|u_raw|u_cal|', 'cal_ack_m1 cal_gate_m1'),
        ('u_tsclk|', 'rs[0] rq[0] tl[0]'),
        ('u_ts_skew_div|', 'fixed_sync[0] release_n[0]'),
    ]:
        names.update(prefix + node for node in nodes.split())
    for bus, width in [('u_ts|u_raw|cst_m1', 2), ('u_ts|u_raw|rok_m1', 4), ('u_ts|u_raw|cur_m1', 3),
                       ('u_tsclk|m1', 4), ('u_ts|u_raw|u_cal|cal_sel_m1', 21)]:
        names.update(f'{bus}[{bit}]' for bit in range(width))
    for ch in range(21):
        for signal in ('en', 'fall', 'ack', 'req'):
            names.add(f'u_ts|u_raw|u_capture|{signal}_m1[{ch}]')
        names.update(f'u_ts|u_raw|u_capture|miss_m1[{ch}][{bit}]' for bit in range(4))
    return names

def settling(report):
    expected = synchronizers()
    slack = {}
    for section in report.split('Synchronizer Chain #')[1:]:
        fields = dict(re.findall(r'^; +(.*?) +; (.*?) *;', section, re.M))
        name = fields.get('Synchronization Node')
        if name not in expected:
            continue
        if name in slack or fields.get('Included in Design MTBF') != 'Yes':
            raise ValueError(f'duplicate or excluded chain {name}')
        if fields.get('Worst-Case MTBF (years)') != 'Greater than 1 Billion':
            raise ValueError(f'MTBF below Quartus reporting ceiling for {name}')
        # Total Tmet includes slack *after* stage two. Check the first hop itself.
        value = fields.get(f'Output Slack - Tmet_{name} (ns)', '')
        if not re.fullmatch(r'[0-9]+\.[0-9]+', value) or float(value) <= 0:
            raise ValueError(f'missing or nonpositive first-stage slack for {name}')
        slack[name] = float(value)
    if expected - slack.keys():
        raise ValueError('missing synchronizer ' + min(expected - slack.keys()))
    return slack

def held_paths(text, relationship=PERIOD):
    for line in text.splitlines():
        kind, src, dst, relation, slack = line.split('\t')
        if not re.fullmatch(r'-?\d+\.\d{3}', slack):
            raise ValueError('invalid path slack: ' + line)
        if float(relation) != {'setup': relationship, 'hold': 0}.get(kind):
            raise ValueError('unexpected timing relationship: ' + line)
        yield kind, src, dst, float(slack)

def held_margin(setup, hold, budget_ns, relationship=PERIOD):
    # Remove the assumed setup relationship between unrelated clocks.
    # The zero-relationship hold slack bounds the earliest receiving
    # edge that can see the control signal. The protocol supplies the
    # minimum interval from the data write to its use, before skew.
    # Allow 1 ps per printed slack.
    margin = budget_ns + hold[0] + setup[0] - relationship - 0.002
    return dict(margin_ns=round(margin, 3), setup=setup, hold=hold)

def fifo_margin(text):
    """Minimum time left at the first possible FIFO write, in ns."""
    capture = 'u_ts|u_raw|u_capture|'
    fifo = 'u_ts|u_raw|u_fifo|fifo_mem'
    width = 64 + (PHASES - 1).bit_length()
    bits = {f'ts_f[{ch}][{i}]' for ch in range(21) for i in range(width)}
    bits.update(f'edg_f[{ch}]' for ch in range(21))
    pending = {(src, dest) for src in bits for dest in ('ram', 'bypass')}
    pending.update((f'req_f[{ch}]', capture + f'req_m1[{ch}]') for ch in range(21))
    worst = {}
    for kind, src, dst, slack in held_paths(text):
        if not src.startswith(capture):
            raise ValueError('invalid FIFO source: ' + src)
        # A fitter duplicate can drive the first request stage.
        name = src[len(capture):].removesuffix('~DUPLICATE')
        if kind == 'setup' and dst.startswith(fifo):
            if '_bypass[' in dst:
                dest = 'bypass'
            elif '|ram_block' in dst:
                dest = 'ram'
            else:
                raise ValueError('unknown FIFO destination: ' + dst)
        elif kind == 'hold' and dst.startswith(capture + 'req_m1['):
            dest = dst
        else:
            raise ValueError('unexpected FIFO destination: ' + dst)
        if (name, dest) not in pending:
            raise ValueError(f'unexpected or duplicate FIFO path: {src} to {dst}')
        pending.remove((name, dest))
        if kind not in worst or slack < worst[kind][0]:
            worst[kind] = (slack, src, dst)
    if pending:
        raise ValueError('missing FIFO path %s to %s' % min(pending))
    return held_margin(worst['setup'], worst['hold'], 2 * 10.0)

def worst_paths(text, pending, label, *, duplicated_controls=False, relationship=PERIOD):
    """Require exactly one report per expected pair and keep the worst in each group."""
    worst = {}
    for kind, src, dst, slack in held_paths(text, relationship):
        name = src.removesuffix('~DUPLICATE') if duplicated_controls and kind == 'hold' else src
        group = pending.pop((kind, name, dst), None)
        if group is None:
            raise ValueError(f'unexpected or duplicate {label} path: {src} to {dst}')
        if group not in worst or slack < worst[group][0]:
            worst[group] = (slack, src, dst)
    if pending:
        _, src, dst = min(pending)
        raise ValueError(f'missing {label} path: {src} to {dst}')
    return worst

def now_margins(text):
    """NOW_LO returns the low bits and latches the high bits on the same edge."""
    raw = 'u_ts|u_raw|'
    snap = raw + 'u_snapshot|'
    pending = {('hold', snap + 'snap_ack_f', snap + 'snap_ack_m1'): 'ack'}
    for i in range(32):
        pending['setup', snap + f'now_f[{i}]', raw + f'avs_readdata[{i}]'] = 'lo'
        pending['setup', snap + f'now_f[{i+32}]', snap + f'now_s[{i}]'] = 'hi'
    worst = worst_paths(text, pending, 'NOW')
    return {word: held_margin(worst[word], worst['ack'], 2 * 10.0) for word in ('lo', 'hi')}

def divider_margin(text):
    """DIV is written while idle. Either ENABLE or FALLING can start capture."""
    raw = 'u_ts|u_raw|'
    capture = raw + 'u_capture|'
    pending = {}
    for ch in range(16, 20):
        for bit in range(24):
            index = f'[{ch}][{bit}]'
            pending['setup', raw + 'div_s' + index, capture + 'pre_f' + index] = 'data'
        for signal in ('en', 'fall'):
            pending['hold', raw + f'{signal}_s[{ch}]', capture + f'{signal}_m1[{ch}]'] = 'enable'
    worst = worst_paths(text, pending, 'divider', duplicated_controls=True)
    # Separate writes cost at least one system cycle. After the first
    # synchronizer stage sees the enable, two counter cycles precede use.
    return held_margin(worst['data'], worst['enable'], 10.0 + 2 * PERIOD)

def pulse_margins(text):
    """The first comparator result that can fire starts on the ARM sampling edge."""
    p = 'u_ts|u_raw|u_perout|'
    pending = {('hold', p + 'parm_s', p + 'parm_m1'): 'arm'}
    for i in range(64):
        pending['setup', p + f'pt_s[{i}]', p + f'eqr[{i // 8}]'] = 'target'
        pending['setup', p + f'pf_s[{i}]', p + f'pf_f[{i}]'] = 'fall'
    worst = worst_paths(text, pending, 'pulse')
    # The last target write precedes ARM by at least one system cycle.
    # The sum registers on ARM, parm_s one cycle later. Only fire uses the sum.
    return {'target': held_margin(worst['target'], worst['arm'], 2 * 10.0),
            'fall': held_margin(worst['fall'], worst['arm'], 10.0 + 2 * PERIOD)}

def count_margin(text):
    """A successful burst needs the returned gate to be low at publication."""
    p = 'u_ts|u_raw|u_cal|'
    pending = {('hold', p + 'cal_ack_f', p + 'cal_ack_m1'): 'ack'}
    for k in range(PHASES):
        for i in range(19):
            idx = f'[{k}][{i}]'
            pending['setup', p + 'cal_count_f' + idx, p + 'cal_count' + idx] = 'count'
    worst = worst_paths(text, pending, 'calibration count', duplicated_controls=True)
    return held_margin(worst['count'], worst['ack'], 2 * 10.0)

def idle_margin(text):
    """The counter samples disabled_f on the same edge that returns pong_f."""
    p = 'u_ts|u_raw|u_capture|'
    pending = {('hold', p + 'pong_f', p + 'pong_m1'): 'pong'}
    for ch in range(21):
        pending['setup', p + f'disabled_f[{ch}]', p + f'idle_s[{ch}]'] = 'disabled'
    worst = worst_paths(text, pending, 'idle', duplicated_controls=True)
    return held_margin(worst['disabled'], worst['pong'], 2 * 10.0)

def clksel_margin(text):
    """Reference presence and selection are first used when rq[1] changes."""
    raw = 'u_ts|u_raw|'
    pending = {('hold', raw + 'creq', 'u_tsclk|rq[0]'): 'request'}
    regs = ['done', 'fail', 'had', 'lost', 'pll_rst']
    regs += ['st.T_' + state for state in ('IDLE', 'LOCK', 'MUX', 'RST', 'SETTLE')]
    regs += [f't[{i}]' for i in range(11)] + [f'want[{i}]' for i in range(3)]
    for bit in range(3):
        for reg in regs:
            pending['setup', raw + f'clksel[{bit}]', 'u_tsclk|ts_' + reg] = 'selection'
    worst = worst_paths(text, pending, 'clksel', relationship=10.0)
    return held_margin(worst['selection'], worst['request'], 2 * 20.0, relationship=10.0)

def crossings(design, w6):
    parts = re.split(r'^Gray corner (\S+)$', w6, flags=re.M)
    corners = dict(zip(parts[1::2], parts[2::2]))
    reports = {'Fast_fix4_0C_Model', 'Slow_fix4_100C_Model', 'Slow_fix4_0C_Model',
               'Slow_fix4a_0C_Model'}
    if corners.keys() != reports or len(parts) != 1 + 2*len(reports):
        check('crossings', False, 'missing, duplicate or unknown timing corner')
        return
    destinations = ['jp2_40_skew'] + [f'u_sampler|g_c.u_cap_c|r[{k}][0]' for k in range(PHASES)]
    expected = sorted('ts_ring\tu_ts_skew_div|level\t' + dest for dest in destinations)
    for corner in corners:
        path = os.path.join(design, 'rptw6', f'{corner}_skew.tsv')
        if not os.path.isfile(path) or sorted(read(path).splitlines()) != expected:
            check('skew', False, f'{corner}: check divider routes to pin 40 and channel 20')
            break
    else:
        check('skew', True, f'one divider output to pin 40 and {PHASES} samplers at all corners')
    for name, paths, bound in [('gray', 'gray_f.*miss_m1', '2.400'),
                               ('notice', 'pfire_f.*parm_f.*pfr_m1.*pack_m1', '5.000'),
                               ('clock_result', 'ts_done.*ts_mux.*ts_fail.*cd_m1.*cur_m1.*fail_m1', '5.000')]:
        pattern = (r'Worst-case slack is (-?\d+\.\d+) for "set_max_skew .*' + paths +
                   r'.* ' + re.escape(bound) + ' ')
        slack = {}
        for corner, section in corners.items():
            values = re.findall(pattern, section)
            if len(values) == 1:
                slack[corner] = float(values[0])
        data[name + '_skew_slack_ns'] = slack
        check(name, slack.keys() == reports and min(slack.values()) >= 0,
              'worst slack %.3f ns, %d corners' % (min(slack.values()), len(slack))
              if slack.keys() == reports else 'missing or duplicate skew report')
    for name, measure, scope in [('fifo', fifo_margin, '21 channels'),
                                 ('divider', divider_margin, '4 channels'),
                                 ('cal_counts', count_margin, f'{PHASES} bins'),
                                 ('idle', idle_margin, '21 channels'),
                                 ('clksel', clksel_margin, '3 bits, 24 destinations')]:
        margins = data[name + '_timing'] = {}
        for corner in corners:
            try:
                path = os.path.join(design, 'rptw6', f'{corner}_{name}.tsv')
                margins[corner] = measure(read(path))
            except (ValueError, OSError) as e:
                check(name, False, f'{corner}: {e}')
                break
        else:
            margin, corner = min((v['margin_ns'], c) for c, v in margins.items())
            check(name, margin > 0, f'worst margin {margin:.3f} ns at {corner}, {scope}')
    for name, measure, labels in [('now', now_margins, {'lo': 'NOW_LO', 'hi': 'NOW_HI'}),
                                  ('pulse', pulse_margins, {'target': 'target', 'fall': 'fall'})]:
        margins = data[name + '_timing'] = {}
        for corner in corners:
            try:
                path = os.path.join(design, 'rptw6', f'{corner}_{name}.tsv')
                margins[corner] = measure(read(path))
            except (ValueError, OSError) as e:
                check(name, False, f'{corner}: {e}')
                break
        else:
            worst = {labels[w]: min((v[w]['margin_ns'], c) for c, v in margins.items()) for w in labels}
            check(name, all(m > 0 for m, _ in worst.values()),
                  ', '.join(f'{w} {m:.3f} ns at {c}' for w, (m, c) in worst.items()))
    try:
        hops = {c: settling(read(os.path.join(design, 'rptw6', c + '_chains.rpt'))) for c in corners}
    except (ValueError, OSError) as e:
        check('synchronizers', False, str(e))
        return
    data['first_stage_slack_ns'] = hops
    worst, node = min((v, n) for group in hops.values() for n, v in group.items())
    check('synchronizers', True, '%d chains per corner, MTBF > 1e9 years each at default rates, '
          'minimum first-stage slack %.3f ns (%s)' % (len(synchronizers()), worst, node))


def main(argv):
    design, window6, json_out = DESIGN, None, None
    args = list(argv)
    while args:
        a = args.pop(0)
        if a == '--window6': window6 = args.pop(0)
        elif a == '--json': json_out = args.pop(0)
        elif a.startswith('-'): sys.exit(__doc__)
        else: design = a
    rpt = os.path.join(design, 'output_files/baseline_a55.')
    if not os.path.exists(rpt + 'sta.rpt'):
        sys.exit('check.py: no timing report in %s' % design)

    sta = read(rpt + 'sta.rpt')
    worst = timing(read(rpt + 'sta.summary'), sta)

    # Clocks.
    rows = table(sta, 'Clocks') or []
    have = {r[0]: (float(r[2]), float(r[4])) for r in rows if len(r) > 4}
    bad = ['%s %s' % (c, 'missing' if c not in have else 'period %.3f rise %.3f' % have[c])
           for c, want in CLOCKS.items() if have.get(c) != want]
    check('clocks', not bad, ', '.join(bad) if bad else '%d clocks as expected' % len(CLOCKS))

    hdlcd = os.path.isfile(os.path.join(design, 'src/hdmi_clock.sv'))
    if hdlcd:
        hdmi(design, have)

    # Warnings.
    crit = []
    for f in sorted(os.listdir(os.path.dirname(rpt))):
        if f.endswith('.rpt'):
            crit += ['%s: %s' % (f, l[:150]) for l in read(os.path.join(os.path.dirname(rpt), f)).splitlines()
                     if l.startswith('Critical Warning')]
    new = sorted({l[:150] for l in sta.splitlines() if l.startswith('Warning')
                  and re.match(r'Warning \((\d+)\)', l)
                  and re.match(r'Warning \((\d+)\)', l).group(1) not in KNOWN_STA_WARNINGS
                  and not any(re.search(p, l) for p, _ in KNOWN_STA_TEXT)})
    check('critical-warnings', not crit, '; '.join(crit[:5]) if crit else 'none')
    check('sta-warnings', not new, '; '.join(new[:5]) if new else 'only known ones', warn=True)

    # Ignored assignments (fitter) and ignored or overridden constraints (Design Assistant).
    fitter = [' '.join(r) for r in (table(read(rpt + 'fit.rpt'), 'Ignored Assignments') or [])]
    drc = read(rpt + 'tq.drc.signoff.rpt')
    sdc = table(drc, 'TMC-20025 - Ignored or Overridden Constraints') or []
    ignored = fitter + [' '.join(r) for r in sdc]
    ours = [i for i in fitter if OURS.search(i)] + \
           [' '.join(r) for r in sdc if len(r) > 1 and r[1].split(':')[0] in OUR_SDC]
    known = [i for i in ours if any(re.search(p, i) for p, _ in KNOWN_IGNORED)]
    unknown = [i for i in ours if i not in known]
    data['ignored'] = {'ours_known': known, 'ours_unknown': unknown,
                       'others': [i for i in ignored if i not in ours]}
    check('ignored', not unknown,
          'unexpected: ' + '; '.join(u[:160] for u in unknown) if unknown else
          '%d of this design\'s, all known; %d of the base\'s or Altera\'s' % (len(known), len(ignored) - len(ours)))

    # The Design Assistant's rules: counts; flag unexpected clock findings.
    counts = {m.group(1): int(m.group(2)) for m in
              re.finditer(r'^; ([A-Z]+-\d+) - [^;]*; \w+ +; (\d+) ', drc, re.M)}
    data['design_assistant'] = {k: v for k, v in counts.items() if v}
    bad, known_clk = [], []
    for k, v in counts.items():
        if not (k.startswith('CLK-') and v):
            continue
        rows = [r for t in re.findall(r'^; (%s - [^;]*?) +;$' % k, drc, re.M)
                for r in (table(drc, t) or [])]
        for r in rows or [[k]]:
            if (hdlcd and v == 1 and k == 'CLK-30042' and r[:3] ==
                    ['-logically_exclusive', HDMI_GROUP, '-asynchronous'] and
                    len(r) >= 4 and re.fullmatch(r'hdmi_io\.sdc:\d+', r[3])):
                known_clk.append(f'{k} {HDMI_GROUP}')
            # The divider clock originates at the last LUT of the on-chip ring.
            elif (k == 'CLK-30032' and len(r) >= 3 and
                  r[0] == '[get_pins -compatibility_mode {*u_ts_ring|g_delay*62*.delay_cell|combout}]' and
                  re.fullmatch(r'ts\.sdc:\d+', r[2])):
                known_clk.append(f'{k} {r[0]}')
            elif any(k == rk and any(rf in c for c in r) for rk, rf, _ in KNOWN_CLK_RULES):
                known_clk.append('%s %s' % (k, ' '.join(r)[:80]))
            else:
                bad.append('%s %s' % (k, ' '.join(r)[:120]))
    data['clk_rules_known'] = known_clk
    check('sdc', counts and not bad, '; '.join(bad) if bad else
          ('no clock rule violated' + (' beyond %d known' % len(known_clk) if known_clk else ''))
          if counts else 'no Design Assistant results')

    # The calibration loop is deliberate. Check the actual synthesis result:
    # the gate by itself or a shortened chain would also be a loop.
    synth = read(rpt + 'drc.synthesized.rpt')
    loops = table(synth, 'LNT-30011 - Design Contains Combinational Loops') or []
    ring = {'u_ts_ring|ring_gate'} | {'u_ts_ring|g_delay[%d].delay_cell' % i for i in range(1, 63)}
    ok = len(loops) == 1 and len(loops[0]) >= 3 and set(loops[0][2].split()) == ring
    check('ring', ok, 'gate and 62 delay cells' if ok else
          'expected just the 63-cell calibration loop, found %s' % [r[:2] for r in loops])

    pins = re.findall(r'^jp2_40_skew\s+:\s+(\w+)\s+:\s+(\w+)\s+:\s+([^:]+?)\s+:',
                      read(rpt + 'pin'), re.M)
    check('skew_pin', pins == [('BV16', 'output', '3.3-V LVCMOS')], str(pins))

    # PLL sites, from the fitter's PLL Usage Summary.
    fitr = read(rpt + 'fit.rpt')
    sites = dict(re.findall(r'^; (\S+tennm_ph2_iopll) +; +;\n; +-- IOPLL Location +; (IOPLL_\S+) +;', fitr, re.M))
    data['pll_sites'] = sites
    bad = ['%s at %s, not %s' % (k.split('|')[1], sites.get(k), v) for k, v in PLL_SITES.items()
           if sites.get(k) != v]
    check('plls', sites and not bad, '; '.join(bad) if bad else
          '%d PLLs at their known sites' % len(PLL_SITES) if sites else 'no PLL Usage Summary')

    # Placement regions: assignments.qsf's against the fitter's.
    qsf = read(os.path.join(HERE, 'assignments.qsf'))
    want = {m.group(5): tuple(int(m.group(i)) for i in range(1, 5))
        for m in re.finditer(r'-name PLACE_REGION "X(\d+) Y(\d+) X(\d+) Y(\d+)" -to "([^"]+)"', qsf)}
    fit = {r[0]: tuple(map(int, re.findall(r'\d+', r[1]))) for r in
           (table(read(rpt + 'fit.rpt'), 'Logic Lock Region Constraints') or []) if len(r) > 1}
    bad = ['%s: qsf %s fitter %s' % (k, v, fit.get(k)) for k, v in want.items() if fit.get(k) != v]
    if not want:
        bad = ['no PLACE_REGION in assignments.qsf']

    if window6:
        w6 = read(window6)
        # Where the samplers went: "N FF_Xx_Yy u_cap_a phase p".
        placed = re.findall(r'^\s*\d+ FF_X(\d+)_Y(\d+) (u_cap_[ab]) phase (\d+)', w6, re.M)
        seen = set()
        for x, y, grp, ph in placed:
            region = next((v for k, v in want.items() if k.endswith(grp)), None)
            seen.add((grp, ph))
            if not region or not (region[0] <= int(x) <= region[2] and region[1] <= int(y) <= region[3]):
                bad.append('%s phase %s at X%s Y%s, outside %s' % (grp, ph, x, y, region))
        missing = [(g, str(p)) for g in ('u_cap_a', 'u_cap_b') for p in range(PHASES) if (g, str(p)) not in seen]
        if missing:
            bad.append('no placement found for %s' % missing)
        data['sampler_locations'] = placed
    check('regions', not bad, '; '.join(bad) if bad else
          '%d regions as assigned%s' % (len(want), ', every sampler inside' if window6 else ''))

    if window6:
        crossings(design, w6)

        # The spread per channel: the worst over the corners.
        spread = {}
        for ch, s in re.findall(r'^\s*ch(\d+)\s.*?spread\s+(\d+)', w6, re.M):
            spread[int(ch)] = max(spread.get(int(ch), 0), int(s))
        data['spread_ps'] = spread
        over = ['ch%d %d ps' % (c, s) for c, s in sorted(spread.items()) if s > SPREAD_WARN]
        worst_ch = max(spread, key=spread.get) if spread else None
        check('spread', spread and not over,
              ('over %d ps: ' % SPREAD_WARN + ', '.join(over)) if over else
              'worst %d ps (ch%d), %d channels' % (spread[worst_ch], worst_ch, len(spread))
              if spread else 'no spread table in %s' % window6, warn=bool(spread))

    for r in results:
        print('%-4s  %-17s  %s' % (r['status'], r['check'], r['detail']))
    print('setup and hold slack per clock (ns; worst corner; all analyses in the JSON):')
    for c in sorted((c for c in worst if {'Setup', 'Hold'} & set(worst[c])),
                    key=lambda c: min(worst[c].values())):
        print('  %8.3f  %-60s %s' % (min(worst[c].values()), c[-60:],
                                     ', '.join('%s %.3f' % (k, v) for k, v in sorted(worst[c].items())
                                               if k in ('Setup', 'Hold', 'Recovery', 'Removal'))))
    if data['design_assistant']:
        print('Design Assistant findings (counts; for comparison between builds):',
              ', '.join('%s %d' % kv for kv in sorted(data['design_assistant'].items())))
    if json_out:
        with open(json_out, 'w') as f:
            json.dump({'design': design, 'results': results, **data}, f, indent=1)
    failed = [r['check'] for r in results if r['status'] == 'FAIL']
    if failed:
        print('check.py: FAILED: %s' % ', '.join(failed), file=sys.stderr)
    return 1 if failed else 0

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
