"""Generate a private SRAM diagnostic from the verified board integration."""
from pathlib import Path
import shutil
import sys
import uuid

here = Path(__file__).resolve().parent
dock = here.parents[1]
probe = here.parent / 'oversample'
sys.path.insert(0, str(dock))
from prepare import prepare, replace


def generate(out, ident):
    prepare(out, ident)
    src = out / 'src'
    top = src / 'top.v'
    text = replace(top.read_text(), 'input [1:0] osc, input [7:0] pps, output pout, inout skew_pad',
                   'input ref10, input feedback, input return_in, output send, output pout')
    text = replace(text, (dock / 'endpoint.vh').read_text().replace('@BUILD_ID@', ident),
                   (here / 'endpoint.vh').read_text().replace('@BUILD_ID@', ident) + '\n')
    top.write_text(text)
    cst = src / 'Pins.cst'
    text = cst.read_text()
    pads = dict(ref10='E19', feedback='B20', return_in='P16', send='R18', pout='C18')
    lines = []
    for name, pad in pads.items():
        style = 'DRIVE=8 PULL_MODE=NONE' if name in ('send', 'pout') else 'DRIVE=OFF PULL_MODE=DOWN'
        lines += [f'IO_LOC "{name}" {pad};', f'IO_PORT "{name}" IO_TYPE=LVCMOS33 {style} BANK_VCCIO=3.3;']
    cst.write_text(text[:text.index('IO_LOC "pps[0]"')] + '\n'.join(lines) + '\n' +
                   text[text.index('GROUP arb ='):])
    endpoint = src / 'dock_endpoint.sv'
    text = endpoint.read_text()
    text = text[:text.index('    input wire clk, rst,')] + """    input wire clk, rst, wordclk, locked, ref10, feedback,
    input wire [63:0] samples,
    output wire send, pulse,
""" + text[text.index('    input wire [12:0] busdev'):]
    endpoint.write_text(text[:text.index('    ts_msi notify')] + """    assign int_req = 0;
    assign int_status = 0;
    assign armed = 0;
    assign stall = 0;
    loop_regs regs (.clk, .rst, .wordclk, .locked, .samples, .ref10, .feedback,
        .send, .pulse, .rd(core_read), .wr(core_write), .addr(addr[7:0]),
        .value, .reply(core_reply), .data(core_data));
endmodule
""")
    text = (probe / 'probe.sv').read_text()
    clocks = text[text.index('    PLL #'):text.index('`ifdef BASE_CLOCK')]
    clocks = replace(clocks, '.LOCK(locked)', '.LOCK(raw_lock)')
    for i in range(4):
        clocks = replace(clocks, f".ENCLK{i}(1'b1)", f".ENCLK{i}(run)")
    lane = text[text.index('module lane('):text.index('module lane32(')]
    (src / 'clock.sv').write_text("""module measurement(input wire clk50, clk, pin, output wire wordclk, locked,
                   output wire [63:0] samples);
    wire p, qp, n, qn, raw_lock, run;
    ts_serial_start gate_start (.clk, .raw_lock, .locked, .run);
""" + clocks + """    lane sampler (.pin, .p, .qp, .n, .qn, .wordclk, .reset(!locked), .samples);
endmodule
""" + lane)
    shutil.copyfile(here / 'capture.sv', src / 'ides14.sv')
    sdc = src / 'pcie_dma_demo.sdc'
    clocks = (probe / 'probe.sdc').read_text().replace('clk50', 'sys_clk_p')
    clocks = clocks.replace('{pll/', '{capture/pll/').replace('{divider/', '{capture/divider/')
    sdc.write_text(sdc.read_text().split('create_clock -name clk50')[0] + clocks +
                   'set_clock_groups -asynchronous -group [get_clocks {div_clk}] '
                   '-group [get_clocks {f0 f90 f180 f270 wordclk}]\n')


if __name__ == '__main__':
    generate(Path(sys.argv[1]), uuid.uuid4().hex)
