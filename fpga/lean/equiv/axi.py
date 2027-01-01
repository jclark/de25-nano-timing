"""AXI register adapter and the actual 21-channel extension hook."""
import json
from pathlib import Path
import subprocess

axi = dict(
    top='ts_axi_lite_regs', clocks={'clk': 'e.sys'},
    inputs=dict(reset_n='i.resetN', s_axi_awvalid='i.aw', s_axi_awaddr='i.wa',
                s_axi_wvalid='i.w', s_axi_wdata='i.data', s_axi_wstrb='i.lanes',
                s_axi_arvalid='i.ar', s_axi_araddr='i.ra', s_axi_bready='i.bready',
                s_axi_rready='i.rready', waitrequest='i.stall', readdata='i.result',
                readdatavalid='i.valid'),
    registers=dict(have_aw='s.aw', awaddr='s.wa', have_w='s.w', writedata='s.data',
                   byteenable='s.lanes', have_ar='s.ar', araddr='s.ra', held='s.held',
                   reading='s.reading', s_axi_bvalid='s.b', s_axi_rvalid='s.r',
                   s_axi_rdata='s.result'),
    outputs=dict(s_axi_awready='awready s i.toHost', s_axi_wready='wready s i.toHost',
                 s_axi_arready='arready s i.toHost', s_axi_bvalid='s.b', s_axi_bresp='0#2',
                 s_axi_rvalid='s.r', s_axi_rresp='0#2', s_axi_rdata='s.result',
                 address='address s', read='i.resetN && read s', write='i.resetN && write s',
                 byteenable='s.lanes', writedata='s.data'),
    unfold='step, awready, wready, arready, read, write, address')


def wiring(work, phases):
    # Check the wiring at the boundaries of the vendor subsystem and oscillator.
    wrapper = work / 'hook.sv'
    uart = ',\n'.join(f'output wire uart{n}_serial_sout, uart{n}_serial_sout_oe, '
                       f'uart{n}_modem_out1_n, uart{n}_modem_out2_n, '
                       f'uart{n}_irq_irq, uart{n}_modem_rts_n, uart{n}_modem_dtr_n, '
                       f'input wire uart{n}_serial_sin, uart{n}_modem_cts_n, '
                       f'uart{n}_modem_dsr_n, uart{n}_modem_dcd_n, uart{n}_modem_ri_n'
                       for n in range(1, 4))
    clocks = [f'ts_sclk{k}_clk' for k in range(phases // 2)]
    wrapper.write_text(f"""
(* blackbox *) module ts_ring_agilex5 (input wire run, output wire out);
endmodule
(* blackbox *) module baseline (
    input wire clock, ts_ref_clk, ts_pll_reset_reset,
    output wire ts_clk_clk, {', '.join(clocks)}, ts_pll_locked_export,
    output wire [7:0] ts_csr_awaddr, ts_csr_araddr,
    output wire [2:0] ts_csr_awprot, ts_csr_arprot,
    output wire ts_csr_awvalid, ts_csr_wvalid, ts_csr_arvalid, ts_csr_bready, ts_csr_rready,
    output wire [31:0] ts_csr_wdata,
    output wire [3:0] ts_csr_wstrb,
    input wire ts_csr_awready, ts_csr_wready, ts_csr_arready, ts_csr_bvalid, ts_csr_rvalid,
    input wire [1:0] ts_csr_bresp, ts_csr_rresp,
    input wire [31:0] ts_csr_rdata,
    {uart}
);
endmodule
module hook (
    `include "ports.svh"
    input wire sys_clk_100, sys_clk_100_reset_n, jp1_1_10m, jp1_3_10m,
               jp2_1_10m, jp2_3_10m, jp1_6_ptp_pps, jp1_14_ptp_trig,
    output wire hub_cnt_clk, spim0_miso, spim1_miso,
    output wire [63:0] hub_cnt,
    output wire [31:0] fpga2hps_interrupts
);
    `include "logic.svh"
    baseline fabric (
        `include "connections.svh"
        .clock(sys_clk_100)
    );
endmodule
""")
    net = work / 'hook.json'
    sources = ' '.join(str(p) for p in sorted(Path('../src').glob('ts*.sv')))
    cmd = ('read_slang --top hook --keep-hierarchy '
           f'-I../../board/de25-nano/ext {wrapper} {sources}; proc; opt_clean; write_json "{net}"')
    subprocess.run(['yosys', '-q', '-m', 'slang', '-p', cmd], check=True)
    modules = json.loads(net.read_text())['modules']
    top = modules['hook']
    cells = top['cells']

    def pins(instance, kind):
        cell = cells[instance]
        if cell['type'].split('$')[0] != kind:
            raise ValueError(f'wrong module at {instance}')
        return cell['connections']

    adapter = pins('u_ts_axi', axi['top'])
    ts = pins('u_ts', 'ts')
    core = modules[cells['u_ts']['type']]
    source = core['cells']['g_skew.u_skew']
    if (source['type'].split('$')[0] != 'ts_skew' or
            source['connections']['mode'] != core['ports']['skew_mode']['bits']):
        raise ValueError('skew selection must drive both mode bits')
    bridge = pins('fabric', 'baseline')
    if set(adapter) != set(axi['inputs']) | set(axi['outputs']) | set(axi['clocks']):
        raise ValueError('incomplete AXI hook port list')
    used = set()
    for port, bits in adapter.items():
        if port in ('clk', 'reset_n'):
            name = 'sys_clk_100' if port == 'clk' else 'sys_clk_100_reset_n'
            other = top['ports'][name]['bits']
            if other != ts['clk_s' if port == 'clk' else 'rst_s_n']:
                raise ValueError(f'wrong ts {name}')
        elif port.startswith('s_axi_'):
            other = bridge['ts_csr_' + port[6:]]
        else:
            other = ts['avs_' + port]
        if not bits or bits != other or used.intersection(bits) or any(not isinstance(b, int) for b in bits):
            raise ValueError(f'wrong AXI hook wiring at {port}')
        used.update(bits)
    if len(adapter['address']) != 8 or ts['irq'] != top['ports']['fpga2hps_interrupts']['bits'][:1]:
        raise ValueError('wrong local address width or IRQ')
    sampler = pins('u_sampler', 'ts_multiphase')
    if (sampler['clk_f'] != bridge['ts_clk_clk'] or sampler['clk_f'] != ts['clk_f'] or
            sampler['clk_s'] != [bridge[clock][0] for clock in clocks] or
            sampler['clk_f90'] != bridge[clocks[phases // 4]]):
        raise ValueError('wrong sampler clock wiring')
    for port in ('sample_in', 'cnt_f', 'hit', 'falling', 'tick', 'bin'):
        bits = sampler[port]
        if not bits or bits != ts['sample_data' if port == 'sample_in' else port]:
            raise ValueError(f'wrong sampler wiring at {port}')
    if len(sampler['bin']) != 21 * (phases-1).bit_length():
        raise ValueError('wrong sampler payload width')
    def external(name):
        return top['ports'][name]['bits']

    def connect(label, bits, expected):
        if bits != expected or not bits or any(not isinstance(b, int) for b in bits):
            raise ValueError(f'wrong hook wiring at {label}')

    connect('hub_cnt_clk', external('hub_cnt_clk'), ts['clk_f'])
    connect('hub_cnt', external('hub_cnt'), ts['cnt_out'])
    connect('jp2_6_pps', external('jp2_6_pps'), ts.get('pout'))
    # Yosys lists bits least significant first, in channel order.
    refs = [external(f'jp{header}_{pin}_10m')[0] for header in (1, 2) for pin in (1, 3)]
    divider = pins('u_ts_skew_div', 'ts_skew_div')
    connect('jp2_40_skew', external('jp2_40_skew'), divider['level'])
    connect('ethernet', external('jp1_6_ptp_pps'), divider['ethernet'])
    connect('skew_mode', ts['skew_mode'], divider['run'] + divider['fixed_div'])
    connect('burst', ts['cal_run'], divider['burst'])
    connect('ring_clk', ts['cal_in'], divider['ring_clk'])
    connect('tin', ts['tin'], external('jp1_14_ptp_trig') + external('jp1_ts') +
            external('jp2_ts') + refs + divider['sample'])
    ctrl = pins('u_tsclk', 'tsclk')
    connect('clk50', ctrl['clk50'], external('ts_clk50'))
    connect('rst_n', ctrl['rst_n'], external('sys_clk_100_reset_n'))
    connect('ref_in', ctrl['ref_in'], refs)
    connect('ts_ref', ctrl['ts_ref'], bridge['ts_ref_clk'])
    connect('ts_pll_rst', ctrl['ts_pll_rst'], bridge['ts_pll_reset_reset'])
    connect('ts_locked', ctrl['ts_locked'], bridge['ts_pll_locked_export'])
    connect('pll_locked', ts['pll_locked'], ctrl['ts_locked'])
    for name in ('sel', 'req', 'done', 'cur', 'fail', 'lost'):
        connect('clk_' + name, ts['clk_' + name], ctrl['ts_' + name])
    connect('ref_valid', ts['ref_valid'], ctrl['ref_valid'])
    connect('ref_ok', ts['ref_ok'][:4], ctrl['ref_ok'])
    if ts['ref_ok'][4:] != ['0'] * 3:
        raise ValueError('unused reference flags must be zero')

    ring = pins('u_ts_ring', 'ts_ring_agilex5')
    for port, signal in [('run', 'power'), ('out', 'ring_clk')]:
        bits = ring[port]
        if len(bits) != 1 or not isinstance(bits[0], int) or bits != divider[signal] or bits[0] in used:
            raise ValueError(f'wrong calibration source wiring at {port}')
        used.update(bits)
    print('Hook: AXI, clocks, reset, IRQ, sampler, calibration, hub and pin wiring match', flush=True)
