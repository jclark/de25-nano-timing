"""Check one transition and all output bits of each elaborated module."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys

from netlist import Netlist
from integrated import integrated, bindings, public, public_bindings
from fabric import boundary, children, fabric
from axi import axi, wiring
from calibration import port, port_boundary, centers, centers_boundary

lean = Path(__file__).resolve().parents[1]
work = lean.parents[1] / 'build/verify/rtl'
work.mkdir(exist_ok=True, parents=True)
os.chdir(lean)
os.environ['PATH'] = str(Path.home() / '.elan/bin') + ':' + os.environ['PATH']

jobs = {'Axi': axi, 'Fabric': fabric}
jobs['PcieRx'] = dict(
    top='ts_pcie_rx', clocks={'clk': 'e.sys'},
    inputs={k: 'i.' + k for k in ('reset', 'ready', 'sop', 'eop', 'lanes', 'err', 'bar', 'rx')},
    registers=dict(full='s.full', store='s.store', data='s.data', requester='s.requester',
                   word_index='s.word', tc='s.tc', attr='s.attr'),
    outputs=dict(blocked='blocked s i', valid='valid s i', packet='packet s'),
    unfold='step, accept, lanes, wide, store, load, decode, offset, addr, payload, blocked, valid, packet')
jobs['PcieRegs'] = dict(
    top='ts_pcie_regs', clocks={'clk': 'e.sys'},
    inputs={k: 'i.' + k for k in ('reset', 'rd', 'wr', 'stall', 'armed', 'busy', 'reply',
                                   'addr', 'bytes', 'data', 'image')},
    registers=dict(extra='s.extra', selector='s.selector', status='s.status'),
    outputs=dict(core_read='read i', core_write='write i', msi_write='control i',
                 valid='valid s i', result='result s i'),
    unfold='step, core, read, write, control, select, valid, result')
jobs['Msi'] = dict(
    top='ts_msi', clocks={'clk': 'e.sys'},
    inputs={k: 'i.' + k for k in ('reset', 'wr', 'arm', 'irq', 'ack')},
    registers={k: 's.' + k for k in ('armed', 'busy', 'req')},
    outputs={k: 's.' + k for k in ('armed', 'busy', 'req')}, unfold='step, send')
jobs['DoubleEdge'] = dict(
    top='dock_double', clocks={'clk': 'e.sys'},
    inputs=dict(pin='i.pin'), registers=dict(delay='s.delay'),
    outputs=dict(doubled='pulse s i'), unfold='step, pulse')
jobs['SerialStart'] = dict(
    top='ts_serial_start', clocks={'clk': 'e.sys'},
    inputs=dict(raw_lock='i.rawLock'), registers=dict(settle='s.settle'),
    outputs=dict(locked='qualified s', run='gate s'), unfold='step, qualified, gate')
jobs['IdesAlign'] = dict(
    top='ts_ides_align', clocks={'clk_f': 'e.fast'},
    inputs=dict(locked='i.locked', q='i.q', cnt_f='i.cnt',
                decoded_hit='i.hit', decoded_ambiguous='i.ambiguous'),
    registers=dict(filled='s.filled', tail_bits='s.tailBits'),
    outputs=dict(valid='valid s', hit='hit s i', ambiguous='ambiguous s i',
                 samples='(align s i).bits', tag='(align s i).tick'),
    unfold='step, align, valid, hit, ambiguous')
jobs['Serial'] = dict(top='ts_serdes_decode')
jobs['Skew'] = dict(
    top='ts_skew', clocks={'clk_s': 'e.sys'},
    inputs=dict(rst_s_n='i.resetN', healthy='i.healthy', idle='i.idle', busy='i.busy',
                wr='i.write', data='i.data'),
    registers=dict(mode='s.mode', readback='s.reply'),
    outputs=dict(mode='s.mode', readback='s.reply'), unfold='step')
jobs['SkewDiv'] = dict(
    top='ts_skew_div', clocks={'ring_clk': 'e.fast'},
    inputs=dict(run='i.run', fixed_div='i.fixed', burst='i.burst', ethernet='i.ethernet'),
    registers=dict(release_n='s.releaseN', fixed_sync='s.fixed', count='s.count',
                   lfsr='s.random', level='s.level'),
    outputs=dict(power='power i', level='s.level', sample='sample s i'),
    unfold='step, advance, reload, power, sample')
jobs['ManualFabric'] = dict(
    fabric, params=fabric['params'] + ' -G AUTO_CAL=0',
    outputs=dict(fabric['outputs'], sample_data='i.pins'),
    unfold='step, addr, lock, busy, lostNow, control, clear, write, resync, mask, ' +
           ', '.join(('Fabric.' + word if '.' not in word else word)
                     for word in fabric['unfold'].split(', ') if word != 'sampleData'))
jobs['Port'] = port
jobs['ManualPort'] = dict(port, params=port['params'] + ' -G AUTO_CAL=0',
                          unfold=port['unfold'] + ', Port.step, Port.command, Port.result, Port.rawData, '
                          'Port.requested, Port.write, Port.sel')
jobs['SkewPort'] = dict(port, params=port['params'] + ' -G HAS_SKEW=1',
                        outputs=dict(avs_readdata='result s i', skew_mode='i.mode'),
                        unfold=port['unfold'] + ', active, Port.step, Port.command, Port.result, '
                        'Port.requested, Port.rawData, Port.write, Port.sel, Skew.info, Skew.version, '
                        'Registers.INFO, Registers.VERSION, Registers.SKEW')
jobs['Centers'] = centers
jobs['Divide'] = dict(
    top='ts_divide', clocks={'clk_s': 'e.sys'},
    inputs=dict(rst_s_n='i.resetN', start='i.start', numerator='i.numerator', denominator='i.denominator'),
    registers=dict(bits='s.bits', rem='s.rem', divisor='s.divisor', remaining='s.left'),
    outputs=dict(busy='busy s', bits='s.bits'), unfold='step, busy, digit, trial')
jobs['Banks'] = dict(
    top='ts_banks', clocks={'clk_s': 'e.sys'},
    inputs=dict(rst_s_n='i.resetN', publish='i.publish', restore='i.restore', channel='i.channel'),
    registers=dict(active='s.active', custom='s.custom'),
    outputs=dict(active='s.active', custom='s.custom'), unfold='step, mask')
jobs['CalControl'] = dict(
    top='ts_cal_control', clocks={'clk_s': 'e.sys'},
    inputs=dict(rst_s_n='i.resetN', ready='i.ready', idle='i.idle', command='i.command',
                requested='i.channel', complete='i.complete', counting='i.counting', measured='i.measured',
                enough='i.enough', valid='i.valid', dividing='i.dividing', last='i.last'),
    registers=dict(phase='s.phase', automatic_mode='s.auto', done='s.done', channel='s.channel'),
    outputs=dict(phase='s.phase', automatic_mode='s.auto', done='s.done', channel='s.channel',
                 busy='busy s', accept='accept s i', publish='publish s i', restore='restore s i'),
    unfold='step, busy, accept, publish, restore, advance')

jobs['Snapshot'] = dict(
    top='ts_snapshot',
    inputs=dict(rst_s_n='i.resetN', clk_busy='i.switching', clear='i.clear',
                rd_now='i.read', tick='i.tick'),
    registers=dict(snap_req_s='s.request', snap_m1='s.toFast.first', snap_f='s.toFast.last',
                   now_f='s.sample', snap_ack_f='s.ack', snap_ack_m1='s.toSys.first',
                   snap_ack_s='s.toSys.last', snap_busy='s.busy', now_w='s.elapsed',
                   now_s='s.high', now_bad='s.failed'),
    outputs=dict(avs_waitrequest='stall s i', now_bad='s.failed', now_hi='s.high',
                 now_lo='low s'),
    unfold='step, Sync.push, expired, done, stall, low')


jobs['Ring'] = dict(
    top='ts_fifo', params='-G NCH=2 -G FIFO_AW=1', clocks={'clk_s': 'e.sys'},
    inputs=dict(rst_s_n='i.resetN', clear='i.clear', clk_busy='i.busy', resync='i.resync',
                rd_evt='i.pop', req_s='i.request', edg_f='i.falling', miss='i.miss', ts_f='i.payload'),
    registers={'fifo_mem[0]': 's.left', 'fifo_mem[1]': 's.right', 'wp': 's.wp',
               'rp': 's.rp', 'ack_s': 's.ack', 'first': 's.first', 'missed': 's.missed',
               'evt_ts': 's.latch'},
    outputs=dict(ack_s='s.ack', missed='s.missed', level='level s', empty='empty s',
                 evt='header s', evt_ts='s.latch'),
    unfold='step, count, store, incoming, put, winner, head, empty, level, header, pending')

jobs['Capture'] = dict(
    top='ts_capture', params='-G PRE=1',
    inputs=dict(rst_s_n='i.resetN', en_s='i.rising', fall_s='i.falling', ack_s='i.ack',
                hit='i.hit', falling='i.fall', div_s='i.divisor', tick='i.tick', bin='i.bin'),
    registers={
        'en_m1': 's.rising.first', 'en_f': 's.rising.last', 'fall_m1': 's.falling.first',
        'fall_f': 's.falling.last', 'ack_m1': 's.ack.first', 'ack_f': 's.ack.last',
        'req_f': 's.request', 'req_m1': 's.wireReq.first', 'req_s': 's.wireReq.last',
        'ts_f': 's.data', 'edg_f': 's.edge', 'pre_f[0]': 's.remaining',
        'miss_f[0]': 's.misses', 'gray_f[0]': 's.encoded', 'prev_s[0]': 's.previous',
        'miss_m1[0]': 's.counts.first', 'miss_m2[0]': 's.counts.last', 'ping_s': 's.ping',
        'ping_m1': 's.outward.first', 'ping_f': 's.outward.last', 'pong_f': 's.pong',
        'pong_m1': 's.inward.first', 'pong_s': 's.inward.last', 'disabled_f': 's.disabled',
        'seen_s': 's.seen', 'idle_s': 's.idle'},
    outputs=dict(ts_f='s.data', edg_f='s.edge', req_s='s.wireReq.last',
                 idle='idle s i', miss='delta s'),
    unfold='step, Sync.push, idle, off, matching, selected, free, binary, gray, delta')

jobs['Calibration'] = dict(
    top='ts_cal', params='-G NCH=2',
    inputs=dict(rst_s_n='i.resetN', clk_busy='i.switching', locked='i.locked', start='i.start',
                cal_wch='i.channel', idle='i.idle', hit='i.hit', falling='i.falling', bin='i.bin'),
    registers={
        'cal_busy': 's.busy', 'cal_done': 's.done', 'cal_ch': 's.channel', 'cal_time': 's.age',
        'cal_mask': 's.mask', 'cal_mux_s': 's.mux', 'cal_run_s': 's.run', 'cal_gate_s': 's.gate',
        'cal_sel_m1': 's.selectFast.first', 'cal_sel_f': 's.selectFast.last',
        'cal_gate_m1': 's.gateFast.first', 'cal_gate_f': 's.gateFast.last',
        'cal_ack_f': 's.ack', 'cal_ack_m1': 's.ackSys.first', 'cal_ack_s': 's.ackSys.last',
        'cal_inc': 's.increment', 'cal_count': 's.packed',
        **{f'cal_hit[{k}]': f's.hit {k}' for k in range(4)},
        **{f'cal_count_f[{k}]': f's.live {k}' for k in range(4)}},
    outputs=dict(cal_mask='s.mask', cal_mux_s='s.mux', cal_run_s='s.run', cal_busy='s.busy',
                 cal_done='s.done', cal_ch='s.channel', cal_count='s.packed'),
    unfold='step, Sync.push, accept, abort, finish, one, State.packed')

jobs['Periodic'] = dict(
    top='ts_perout', params='-G HAS_PEROUT=1',
    inputs=dict(rst_s_n='i.resetN', pll_locked='i.pll', locked='i.locked',
                clk_busy='i.switching', wr_ctrl='i.ctrl', wr_pt_lo='i.targetLo',
                wr_pt_hi='i.targetHi', wr_pw_lo='i.widthLo', wr_pw_hi='i.widthHi',
                avs_writedata='i.value', en_mask='i.mask'),
    registers=dict(pt_s='s.target', pw_s='s.width', pf_s='s.finish', parm_p='s.arm',
                   pen_s='s.enable', parm_s='s.request', parm_m1='s.toFast.first',
                   parm_f='s.toFast.last', pen_m1='s.enabled.first', pen_f='s.enabled.last',
                   pack_m1='s.ack.first', pack_m2='s.ack.last', pack_s='s.back.first',
                   pack_d='s.back.last', pfire_f='s.started', pfr_m1='s.startSys.first',
                   pfr_s='s.startSys.last', pfr_d='s.seen', pcount='s.count', pfired='s.fired',
                   ppend='s.pend', pie='s.ie', cnt_p='s.ahead', eqr='s.riseEq', eqf='s.fallEq',
                   rise_hit='s.riseHit', fall_hit='s.fallHit', pdone_f='s.consumed',
                   pf_f='s.deadline', pout_r='s.pin', plv_f='s.copy',
                   plv_m1='s.level.first', plv_s='s.level.last'),
    outputs=dict(pt_s='s.target', pw_s='s.width', status='status s',
                 pending='s.ie && s.pend', pout='s.pin'),
    unfold='step, Sync.push, fire, reported, idle, program, lanes, status')

jobs['Reference'] = dict(
    top='tsclk', clocks={'clk50': ('e.fall', 'e.rise')},
    inputs=dict(rst_n='i.resetN', ref_in='i.pins', ts_locked='i.locked', ts_sel='i.selection',
                ts_req='i.request'),
    registers={'rs': 's.release', 'd5': 's.divider', 'r10p': 's.high', 'r10n': 's.delayed',
               'm1': 's.pins.first', 'm2': 's.pins.last', 'm3': 's.previous', 'gate': 's.gate',
               'gates': 's.gates', 'ok1': 's.good', 'ref_ok': 's.present',
               'tl': 's.lock', 'rq': 's.requests', 'ts_st': 's.phase', 'ts_t': 's.age',
               'ts_to': 's.timeout', 'ts_want': 's.want', 'ts_mux': 's.mux',
               'ts_had': 's.had', 'ts_pll_rst': 's.reset', 'ts_done': 's.done',
               'ts_fail': 's.failed', 'ts_lost': 's.lost',
               **{f'cnt[{k}]': f's.count {k}' for k in range(4)}},
    outputs=dict(ref_ok='s.present', ref_valid='measured s', ts_ref='pin s i',
                 ts_pll_rst='s.reset', ts_done='s.done', ts_cur='s.mux',
                 ts_fail='s.failed', ts_lost='s.lost'),
    unfold='step, Sync.push, inWindow, goodMask, pick, measured, pin, boot, idle, hold, changeMux, acquire, settle')

# Compare the production sampler and the smaller instance used by Joined.
def sampler(n):
    return dict(
        top='ts_multiphase', params=f'-G PHASES={n}',
        clocks={'clk_s': [(f'e.sample {k+n//2}', f'e.sample {k}') for k in range(n//2)],
                'clk_f': ('e.fall', 'e.align'), 'clk_f90': ('e.fall90', 'e.rise90')},
        inputs=dict(sample_in='i.sample', cnt_f='i.counter'),
        registers={
            **{f'{net}[{k}]': f's.{field} {k}'
               for net, field in [('g_a.u_cap_a.r', 'a'), ('v1[0]', 'v1'), ('v2[0]', 'v2')]
               for k in range(n)},
            **{f'g_align[{k}].g_hop[{j}].r': f's.stage {k} {j}' for k in range(n) for j in range(4)},
            'prev': 's.last', 'bin': 's.bin',
            **{f'history[{k}]': f's.history {k}' for k in range(7)}},
        outputs=dict(hit='hit s', falling='s.last', tick='tick s', bin='s.bin'),
        unfold='step, Clock.atQuarter, locate, count, hit, tick, Nat.reduceSub, Nat.reduceDiv')


BOARD_PHASES = 12
jobs['Sampler'] = sampler(BOARD_PHASES)
jobs['SamplerReduced'] = sampler(4)
jobs["Integrated"] = integrated
jobs["Public"] = public


def check(name, top, inputs, registers, outputs, unfold, params='', clocks=None):
    if clocks is None:
        clocks = {'clk_s': 'e.sys', 'clk_f': 'e.fast'}
    net = work / (name + '.json')
    extra = ''
    if name == 'Centers':
        extra = '../src/ts_divide.sv ../src/ts_banks.sv ../src/ts_cal_control.sv'
    if name in ('Port', 'ManualPort', 'SkewPort', 'Public'):
        extra = ' '.join(str(p) for p in Path('../src').glob('ts_*.sv'))
    if name in ('Fabric', 'ManualFabric', 'Integrated'):
        extra = ' '.join(f'../src/{kind}.sv' for kind, _ in children.values())
    flatten = 'flatten -noscopeinfo;' if name == 'Public' else ''
    source_dir = '../../board/tang-mega/test' if top == 'dock_double' else '../src'
    command = (f'read_slang --top {top} {params} {source_dir}/{top}.sv {extra}; '
               f'proc; opt -full; memory_map; opt -full; pmuxtree; bmuxmap; dffunmap; opt_clean; {flatten} '
               f'write_json "{net}"')
    subprocess.run(['yosys', '-q', '-m', 'slang', '-p', command], check=True)
    module = json.loads(net.read_text())['modules'][top]
    inputs, outputs = inputs.copy(), outputs.copy()
    if name == 'Centers':
        centers_boundary(module, inputs, outputs)
    if name in ('Port', 'ManualPort', 'SkewPort'):
        port_boundary(module, inputs, outputs, name == 'SkewPort')
    if name == 'Fabric':
        boundary(module, inputs, outputs)
    elif name == 'ManualFabric':
        kind, mapping = children['u_cal']
        boundary(module, inputs, outputs, dict(children, u_cal=(kind, dict(mapping, start='false'))))
    elif name == 'Integrated':
        registers, unfold = bindings(module, jobs)
    elif name == 'Public':
        registers, unfold = public_bindings(module, jobs)
    model, state, init = name, 'State', 'initial'
    if name == 'ManualFabric':
        init += ', Fabric.initial'
    if top == 'ts_multiphase':
        # Give each bit of the unpacked arrays its own name for the scalar model.
        n = 2 * len(clocks['clk_s'])
        for net in ('g_a.u_cap_a.r', 'v1[0]', 'v2[0]'):
            # Only r has an ascending unpacked dimension [0:n-1].
            bits = module['netnames'][net]['bits']
            for k, b in enumerate(reversed(bits) if net.endswith('.r') else bits):
                module['netnames'][f'{net}[{k}]'] = dict(bits=[b], attributes={})
        model = 'Sampler'
        state = f'State {n} {(n-1).bit_length()}'
        init += ', cleared'
    for direction, mapped in [('input', inputs | clocks), ('output', outputs)]:
        ports = {k for k, v in module['ports'].items() if v['direction'] == direction}
        if ports != set(mapped):
            sys.exit(f'{name}: {direction} port mismatch {ports ^ set(mapped)}')
    rtl = Netlist(module, inputs, registers, clocks, state, keep_lets=model == 'Sampler')
    proofs = [f'import TsSpec.Micro.{model}', f'namespace TsSpec.Micro.{model}',
              'set_option maxRecDepth 4096', 'set_option maxHeartbeats 2000000',
              'set_option linter.unusedVariables false', 'set_option linter.unusedSimpArgs false']
    if name == 'Public':
        init += ', Integrated.initial, Integrated.shared, Capture.initial, Calibration.initial, Fabric.initial, Periodic.initial, Ring.initial, Snapshot.initial'
    if name == 'Integrated':
        init += (', shared, Capture.initial, Calibration.initial, Fabric.initial, '
                 'Periodic.initial, Ring.initial, Snapshot.initial')
    proofs.append(rtl.initial(registers, init))
    for key, value in registers.items():
        proofs.append(rtl.proof(key, value.replace('s.', '(step s e i).', 1), unfold))
    for key, value in outputs.items():
        proofs.append(rtl.proof(key, value, unfold, output=True))
    proofs.append(f'end TsSpec.Micro.{model}')
    source = work / (name + '.lean')
    source.write_text('\n'.join(proofs) + '\n')
    result = subprocess.run(['lake', 'env', 'lean', '-DwarningAsError=true', source])
    if result.returncode:
        sys.exit(f'{top}: Lean rejected {source}')
    print(f'{top}: {len(rtl.next)} state bits, {len(outputs)} outputs match (including initial state)', flush=True)


def inventory():
    # Some tops have both a reduced and a composed or production comparison.
    required = {
        'ts': {'Port', 'ManualPort', 'SkewPort', 'Public'}, 'ts_raw': {'Fabric', 'ManualFabric', 'Integrated'},
        'ts_pcie_rx': {'PcieRx'}, 'ts_pcie_regs': {'PcieRegs'},
        'ts_msi': {'Msi'},
        'ts_serial_start': {'SerialStart'}, 'ts_ides_align': {'IdesAlign'},
        'ts_serdes_decode': {'Serial'},
        'ts_multiphase': {'Sampler', 'SamplerReduced'}, 'tsclk': {'Reference'},
        'ts_axi_lite_regs': {'Axi'}, 'ts_centers': {'Centers'}, 'ts_banks': {'Banks'},
        'ts_divide': {'Divide'}, 'ts_cal': {'Calibration'}, 'ts_cal_control': {'CalControl'},
        'ts_capture': {'Capture'}, 'ts_fifo': {'Ring'}, 'ts_snapshot': {'Snapshot'},
        'ts_perout': {'Periodic'}, 'ts_skew': {'Skew'}, 'ts_skew_div': {'SkewDiv'},
    }
    sources = {p.stem for p in (lean.parent / 'src').glob('*.sv')}
    if required.keys() != sources:
        sys.exit(f'review RTL comparison coverage: {sorted(required.keys() ^ sources)}')
    required['dock_double'] = {'DoubleEdge'}
    actual = {}
    for name, job in jobs.items():
        actual.setdefault(job['top'], set()).add(name)
    if actual != required:
        changed = [k for k in actual.keys() | required.keys() if actual.get(k) != required.get(k)]
        sys.exit(f'check comparison jobs for {sorted(changed)}')
    for name, phases in [('Sampler', 12), ('SamplerReduced', 4)]:
        if jobs[name]['params'] != f'-G PHASES={phases}':
            sys.exit(f'{name}: expected {phases} phases')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('modules', nargs='*', metavar='MODULE',
                        help='default is all of ' + ', '.join(jobs))
    parser.add_argument('--list', action='store_true', help='check and show comparison jobs only')
    args = parser.parse_args()
    inventory()
    names = args.modules
    for name in names:
        if name not in jobs:
            parser.error(f'unknown module {name!r}, choose from {", ".join(jobs)}')
    for name in names or jobs:
        if args.list:
            print(name, jobs[name]['top'], jobs[name].get('params', ''))
            continue
        if name == 'Serial':
            subprocess.run([lean.parent / 'sim/run-serial.sh'], check=True)
            continue
        check(name, **jobs[name])
        if name == 'Axi':
            wiring(work, BOARD_PHASES)


if __name__ == '__main__':
    main()
