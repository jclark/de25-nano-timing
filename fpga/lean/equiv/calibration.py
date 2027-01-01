"""Compare the public port and calibration datapath at child boundaries."""
from fabric import boundary

port = dict(
    top='ts', params='--keep-hierarchy -G NCH=2 -G FIFO_AW=1 -G HAS_PEROUT=1 -G NREF=4 -G PRESCALE=3',
    inputs=dict(avs_address='i.addr', avs_write='i.wr', rst_s_n='i.resetN',
                avs_writedata='i.data', avs_byteenable='i.bytes'),
    outputs=dict(avs_readdata='result s i', skew_mode='0#2'),
    registers=dict(reply='s.reply', described='s.described', histogram='s.histogram', status='s.flags'),
    unfold='step, command, rawWrite, rawData, result, requested, write, sel, Registers.EVT, '
           'Registers.CAL, Registers.CAL_COUNT, Registers.CAL_LO, Registers.CAL_HI, Registers.CAL_NAME0, '
           'Registers.CAL_NAME1, Registers.CAL_NAME2, Registers.CAL_NAME3, Registers.CHSEL, '
           'Registers.CLKSEL, Registers.ENABLE, Registers.FALLING')


def compact(module, name, positions):
    """Constant bits must be the same as in the Lean reconstruction at every use."""
    net = module['netnames'][name]
    if [i for i, b in enumerate(net['bits']) if isinstance(b, int)] != positions:
        raise ValueError(f'unexpected variable bits in {name}')
    net['bits'] = [net['bits'][i] for i in positions]


def port_boundary(module, inputs, outputs, skew):
    compact(module, 'status', [0, 1, 2, 3, 4, 9, 10])
    raw = module['cells']['u_raw']
    # Require direct passthrough for all remaining pins, including sampler
    # events, clock control and the bus strobes for the registered reply.
    for name in set(module['ports']) - set(inputs) - set(outputs) - {'clk_s', 'clk_f'}:
        pin = module['ports'].pop(name)
        if raw['connections'].pop(name) != pin['bits'] or raw['port_directions'][name] != pin['direction']:
            raise ValueError(f'wrong raw passthrough for {name}')
    if skew:
        boundary(module, inputs, outputs, {
            'g_skew.u_skew': ('ts_skew', dict(
                healthy='i.ready && !i.fault', idle='i.idle.getLsbD 1', busy='i.busy || i.counting',
                wr='write i Registers.SKEW && i.bytes.getLsbD 0', data="i.data.extractLsb' 0 2",
                mode='i.mode', readback='i.readback'))
        })
    boundary(module, inputs, outputs, {
        'u_raw': ('ts_raw', dict(avs_address='i.addr', avs_write='rawWrite i', avs_writedata='rawData i',
                                avs_byteenable='i.bytes', avs_readdata='i.raw', chsel='i.ch',
                                calbin='i.index', idle='i.idle', evt='i.evt', cal_busy='i.counting',
                                skew_fault='i.fault', cal_done='i.measured', cal_count='i.counts', ready='i.ready')),
        'u_centers': ('ts_centers', dict(
            ready='i.ready', command='command i', requested='requested i',
            idle='(i.idle &&& (1#2 <<< requested i)) != 0', counting='i.counting',
            measured='i.measured', counts='i.counts', chsel='i.ch', calbin='i.index',
            data='i.data', select_ch='write i Registers.CHSEL && i.bytes.getLsbD 0',
            wr_lo='write i Registers.CAL_LO && i.bytes == 15',
            wr_hi='write i Registers.CAL_HI && i.bytes == 15',
            pop='sel i Registers.EVT', event_ch="i.evt.extractLsb' 16 5", event_bin="i.evt.extractLsb' 0 2",
            accept='i.accept', busy='i.busy', done='i.done', channel='i.channel',
            fraction='i.fraction', value='i.value'))
    })


centers = dict(
    top='ts_centers', params='--keep-hierarchy -G NCH=2 -G BINS=4',
    clocks={'clk_s': 'e.sys'},
    inputs=dict(rst_s_n='i.resetN', idle='i.idle', ready='i.ready', counting='i.counting',
                measured='i.measured', command='i.command', requested='i.requested',
                counts='i.counts', select_ch='i.selectCh', wr_lo='i.wrLo', wr_hi='i.wrHi',
                data='i.data', chsel='i.ch', calbin='i.index', pop='i.pop',
                event_ch='i.eventCh', event_bin='i.eventBin'),
    outputs=dict(busy='i.busy', done='i.done', accept='i.accept', channel='i.channel',
                 fraction='fraction s', value='value s'),
    registers=dict(k='s.k', total='s.total', cumulative='s.cumulative', manual='s.manual',
                   midpoint='s.midpoint', center='s.center', have_lo='s.haveLo', have_hi='s.haveHi',
                   stored='s.stored', nominal='s.nominal', use_ram='s.useRam', in_range='s.inRange',
                   **{f'{field}[{j}]': f's.{field} {j}' for field in ('ram', 'lo', 'hi')
                      for j in range(16 if field == 'ram' else 4)}),
    unfold='step, complete, enough, valid, candidate, numerator, denominator, period, '
           'lookup, reader, pick, slot, entry, lane, index, rom, nominal, read, value, fraction')


def centers_boundary(module, inputs, outputs):
    compact(module, 'nominal', [14, 15, 45, 46, 47, 48, 49])
    boundary(module, inputs, outputs, {
        'banks': ('ts_banks', dict(active='i.active', custom='i.custom', channel='i.channel',
                                  publish='i.publish', restore='i.restore')),
        'divide': ('ts_divide', dict(bits='i.quotient', busy='i.dividing',
                                    start='i.phase == 4 || i.phase == 7',
                                    numerator='numerator s i', denominator='denominator s i')),
        'control': ('ts_cal_control', dict(
            ready='i.ready', idle='i.idle', command='i.command', requested='i.requested',
            complete='complete s i', counting='i.counting', measured='i.measured',
            enough='enough s', valid='valid s i', dividing='i.dividing', last='s.k == 3',
            phase='i.phase', automatic_mode='i.auto', done='i.done', channel='i.channel',
            busy='i.busy', accept='i.accept', publish='i.publish', restore='i.restore'))
    })
