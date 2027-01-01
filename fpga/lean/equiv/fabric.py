"""Map the register block's submodule boundary to Fabric.Input."""

fabric = dict(
    top='ts_raw', params='--keep-hierarchy -G NCH=2 -G PRESCALE=3 -G HAS_PEROUT=1 -G FIFO_AW=1 -G NREF=4',
    inputs=dict(rst_s_n='i.resetN', avs_address='i.addr', avs_read='i.rd', avs_write='i.wr',
                avs_writedata='i.value', avs_byteenable='i.bytes', pll_locked='i.pll',
                clk_done='i.done', clk_cur='i.current', clk_fail='i.failure', clk_lost='i.lost',
                ref_ok='i.present', ref_valid='i.measured', tin='i.pins', cal_in='i.calIn', hit='i.hit',
                falling='i.fall', tick='i.ticks', bin='i.bins'),
    registers=dict(cnt_f='s.counter', lock_m='s.locked', cd_m1='s.received.first',
                   cd_m2='s.received.last', cd_s='s.done', cd_d='s.seen',
                   cur_m1='s.current.first', cur_s='s.current.last', fail_m1='s.failure.first',
                   fail_s='s.failure.last', rok_m1='s.present.first', rok_s='s.present.last',
                   cst_m1='s.health.first', cst_s='s.health.last', cur_l='s.active',
                   fail_l='s.failed', clksel='s.selection', creq='s.request', restore='s.restore',
                   reset_seen='s.resetSeen', lost='s.lost', was_locked='s.wasLocked',
                   was_lost='s.wasLost', chsel='s.ch', calbin='s.index', en_s='s.enable',
                   fall_s='s.falling', div_s='s.dividers', irq_en='s.irqEnable', irq='s.irq',
                   avs_readdatavalid='s.valid', avs_readdata='s.result'),
    outputs=dict(skew_fault='s.lost || lostNow s || i.nowBad', idle='i.idle', chsel='s.ch', calbin='s.index', evt='i.evt',
                 cal_busy='i.calBusy', cal_done='i.calDone', ready='lock s && !busy s', cal_count='i.counts',
                 cnt_f='s.counter', cnt_out='s.counter', clk_req='s.request', clk_sel='s.selection',
                 avs_readdata='s.result', avs_readdatavalid='s.valid', avs_waitrequest='i.stall',
                 sample_data='sampleData i.pins i.mux i.calIn', cal_run='i.calRun',
                 pout='i.output', irq='s.irq'),
    unfold='step, sampleData, Sync.push, addr, write, control, clear, busy, resync, lock, lostNow, mask, '
           'status, calCount, divisor, data, merge, setDiv, Registers.ID, Registers.VERSION, Registers.INFO, Registers.FREQ, '
           'Registers.STATUS, Registers.CTRL, Registers.CLEAR, Registers.ENABLE, Registers.INTERNAL, '
           'Registers.NOW_LO, Registers.NOW_HI, Registers.EVT, Registers.EVT_LO, Registers.EVT_HI, '
           'Registers.CLKSEL, Registers.REFOK, Registers.FALLING, Registers.MISSED, Registers.REFINFO, '
           'Registers.REFFREQ, Registers.DIVMASK, Registers.PEROUT, Registers.TARGET_LO, Registers.TARGET_HI, '
           'Registers.WIDTH_LO, Registers.WIDTH_HI, Registers.CHSEL, Registers.CHINFO, Registers.CAL, '
           'Registers.CALBIN, Registers.CAL_COUNT, Registers.DIV, Registers.IDLE, Registers.UNCERTAIN')

children = {
    'u_snapshot': ('ts_snapshot', dict(
        now_bad='i.nowBad', now_lo='i.nowLo', now_hi='i.nowHi', avs_waitrequest='i.stall',
        rd_now='i.rd && addr i Registers.NOW_LO', tick='s.counter', clear='clear i',
        clk_busy='busy s')),
    'u_capture': ('ts_capture', dict(
        idle='i.idle', edg_f='i.edge', miss='i.miss', req_s='i.req', ts_f='i.payload',
        ack_s='i.ack', bin='i.bins', div_s='s.dividers', en_s='s.enable', fall_s='s.falling',
        falling='i.fall', hit='i.hit', tick='i.ticks')),
    'u_fifo': ('ts_fifo', dict(
        ack_s='i.ack', empty='i.empty', level='i.level', evt='i.evt', evt_ts='i.latch',
        missed='i.missed', clear='clear i', clk_busy='busy s', edg_f='i.edge', miss='i.miss',
        rd_evt='i.rd && addr i Registers.EVT', req_s='i.req', resync='resync s', ts_f='i.payload')),
    'u_perout': ('ts_perout', dict(
        pending='i.pend', pout='i.output', pt_s='i.target', pw_s='i.width', status='i.status',
        avs_writedata='i.value', clk_busy='busy s', en_mask='mask i', locked='lock s',
        pll_locked='i.pll', wr_ctrl='control i Registers.PEROUT',
        wr_pt_hi='write i Registers.TARGET_HI', wr_pt_lo='write i Registers.TARGET_LO',
        wr_pw_hi='write i Registers.WIDTH_HI', wr_pw_lo='write i Registers.WIDTH_LO')),
    'u_cal': ('ts_cal', dict(
        cal_busy='i.calBusy', cal_ch='i.calChannel', cal_count='i.counts', cal_done='i.calDone',
        cal_mask='i.mask', cal_mux_s='i.mux', cal_run_s='i.calRun', bin='i.bins',
        cal_wch="i.value.extractLsb' 0 5", clk_busy='busy s', falling='i.fall',
        hit='i.hit', idle='i.idle', locked='lock s',
        start='control i Registers.CAL && i.bytes.getLsbD 1 && i.value.getLsbD 8'))
}


def boundary(module, inputs, outputs, instances=children):
    for instance, (kind, bindings) in instances.items():
        cell = module['cells'].pop(instance)
        if cell['type'].split('$')[0] != kind:
            raise ValueError(f'wrong module at {instance}')
        mapping = dict(bindings, rst_s_n='i.resetN')
        for port, bits in cell['connections'].items():
            if port in ('clk_f', 'clk_s'):
                if module['ports'][port]['bits'] != bits:
                    raise ValueError(f'wrong clock for {instance}.{port}')
                continue
            name = instance + '_' + port
            direction = 'input' if cell['port_directions'][port] == 'output' else 'output'
            module['ports'][name] = dict(direction=direction, bits=bits)
            (inputs if direction == 'input' else outputs)[name] = mapping.pop(port)
        if mapping:
            raise ValueError(f'missing {instance} ports {mapping.keys()}')
