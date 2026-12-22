"""Map the flattened two-channel ts netlist to the composed Lean step."""
from fabric import fabric

integrated = dict(
    top='ts', params=fabric['params'].replace('--keep-hierarchy', ''),
    inputs={**{k: x.replace('i.', 'i.p.') for k, x in fabric['inputs'].items()},
            'rst_s_n': 'i.resetN', 'avs_address': 'i.a.address', 'avs_read': 'i.active && !i.a.wr',
            'avs_write': 'i.active && i.a.wr', 'avs_writedata': 'i.a.value', 'avs_byteenable': '15#4'},
    outputs=dict(cnt_f='s.reg.counter', cnt_out='s.reg.counter', clk_req='s.reg.request',
                 clk_sel='s.reg.selection', avs_readdata='s.reg.result',
                 avs_readdatavalid='s.reg.valid', irq='s.reg.irq', pout='s.pulse.pin',
                 avs_waitrequest='i.active && Snapshot.stall s.snap (System.snapIn s i.a)',
                 sample_data='Fabric.sampleData i.p.pins s.cal.mux i.p.calIn', cal_run='s.cal.run'),
    registers={}, unfold='')

instances = {
    'Fabric': ('', 'reg'), 'Ring': ('u_fifo.', 'fifo'), 'Periodic': ('u_perout.', 'pulse'),
    'Calibration': ('u_cal.', 'cal'), 'Snapshot': ('u_snapshot.', 'snap'),
}


def bindings(module, jobs):
    nets = module['netnames']
    registers = {}
    for job, (prefix, field) in instances.items():
        for name, expr in jobs[job]['registers'].items():
            registers[prefix + name] = expr.replace('s.', f's.{field}.', 1)
    for name, expr in jobs['Capture']['registers'].items():
        key = 'u_capture.' + name
        bits = nets[key]['bits']
        if len(bits) == 1:
            registers[key] = expr.replace('s.', 's.a.', 1)
            continue
        for j, field in enumerate(('a', 'b')):
            if '[0]' in name:
                part = key.replace('[0]', f'[{j}]')
            else:
                # The unpacked ts_f has channel zero in the high half.
                part = f'{key}_{field}'
                k = 1-j if name == 'ts_f' else j
                size = 66 if name == 'ts_f' else 1
                if len(bits) != 2 * size or part in nets:
                    raise ValueError(f'bad capture layout for {key}')
                nets[part] = dict(bits=bits[k*size:(k+1)*size], attributes={})
            registers[part] = expr.replace('s.', f's.{field}.', 1)
    unfold = ['step', 'command', 'noop', 'noop_address', 'shared', 'System.step', 'System.wires', 'System.fifoIn', 'System.idle',
              'System.calIn', 'System.pulseIn', 'System.snapIn', 'System.captureIn', 'System.pair',
              'System.Access.clear', 'System.Access.write', 'System.Access.read', 'System.Access.select']
    for job in [*instances, 'Capture']:
        for term in jobs[job]['unfold'].split(', '):
            unfold.append(term if term.startswith(('Registers.', 'Sync.')) else f'{job}.{term}')
    return registers, ', '.join(dict.fromkeys(unfold))
