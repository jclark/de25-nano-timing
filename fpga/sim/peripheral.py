"""Extract the generated lightweight path, from HPS AXI to both AXI-Lite ports."""
from pathlib import Path
import re

system = Path('fabric_subsys/synth/fabric_subsys.v').read_text()
video = Path('src/hdlcd_regs.sv').exists()


def instance(name):
    match = re.search(r'^\s*\w+\s+' + name + r' \(.*?^\s*\);', system, re.M | re.S)
    if not match:
        raise ValueError(f'Missing {name} in fabric_subsys')
    return match[0]


names = ['u_lwhps2fpga_bridge', 'mm_interconnect_1', 'u_peripherals_mm_bridge',
         'mm_interconnect_0', 'u_ts_bridge']
if video:
    names.append('u_hdlcd_bridge')
    print('`define HDLCD')
paths = [instance(n) for n in names]
paths.append(system[system.index('altera_reset_controller #('):system.rindex('endmodule')])
logic = re.sub(r'//.*', '', '\n'.join(paths))
print('''`timescale 1ns/1ps
module tb;
bit clk, clk_f, reset_n, stopped, hit;
bit [63:0] stamp;
wire irq, pout;
wire u_system_clock_out_clk_clk = clk;
wire u_system_reset_out_reset_reset = !reset_n;
''')
# Unused peripherals are never addressed. Their return signals stay low.
for width, name in re.findall(r'\bwire\s*(\[\d+:0\])?\s*(\w+)\s*;', system):
    if name.startswith('u_system_'):
        continue
    if '(' + name + ')' in logic or '(~' + name + ')' in logic:
        print(f'wire {width} {name};')

ports = {}
for width, name in re.findall(r'\bwire\s*(\[\d+:0\])?\s*((?:lwhps2fpga_bridge|ts_csr|hdlcd_csr)_\w+)\b', system):
    ports[name] = width
for name, width in ports.items():
    print(f'logic {width} {name.replace("lwhps2fpga_bridge_", "cpu_")};')
print(logic.replace('(lwhps2fpga_bridge_', '(cpu_'))


def connect(device, width):
    bridge = instance(f'u_{device}_bridge')
    prefix = device + '_csr_'
    expected = dict(awaddr=width, araddr=width, awprot=3, arprot=3,
                    wdata=32, rdata=32, wstrb=4, bresp=2, rresp=2)
    for channel in ('aw', 'w', 'b', 'ar', 'r'):
        expected[channel + 'valid'] = expected[channel + 'ready'] = 1
    wiring = {'aclk': 'u_system_clock_out_clk_clk', 'aresetn': '~u_system_reset_out_reset_reset'}
    for pin, bits in expected.items():
        name = prefix + pin
        if ports[name] != (f'[{bits-1}:0]' if bits > 1 else ''):
            raise ValueError(f'wrong generated width for {name}')
        wiring['m0_' + pin] = name
        if not pin.endswith('prot'):
            print(f'    .s_axi_{pin}({name}),')
    for pin, net in wiring.items():
        if not re.search(r'\.' + pin + r'\s*\(' + net + r'\)', bridge):
            raise ValueError(f'expected {device} bridge {pin} connected to {net}')


print('axi_target dut (')
connect('ts', 8)
print('    .clk, .clk_f, .reset_n, .hit, .stamp, .irq, .pout);')
if video:
    print('''
wire [9:0] address;
wire read, write, readdatavalid;
wire [31:0] readdata, writedata;
wire [3:0] byteenable;
bit video_reset_n;
wire video_irq;
bit [3:0] events;
axi_lite_regs video_port (''')
    connect('hdlcd', 10)
    print('''    .clk, .reset_n(video_reset_n), .address, .read, .write, .byteenable,
    .writedata, .readdata, .readdatavalid);
hdlcd_regs video (.clk, .reset_n(video_reset_n), .address, .read, .write, .byteenable,
    .writedata, .readdata, .readdatavalid, .events, .irq(video_irq),
    .enable(), .fb_base(), .line_length(), .line_count(), .line_pitch(),
    .horizontal(), .vertical(), .polarity());''')
print('`include "peripheral.svh"\nendmodule')

# As in the HDLCD cosimulation, the generated synchronous FIFO uses a single-clock dual-port RAM
# with a registered read address. Model just that primitive.
fifo = next(Path("fabric_subsys").glob("altera_avalon_sc_fifo*/synth/*.v")).read_text()
params, ports = fifo.split("altera_syncram # (")[1].split("altera_syncram_component (")


def pin_names(text):
    return re.findall(r"^\s*\.(\w+)\s*\(", text, re.M)


types = {"q_b": "output logic [width_b-1:0]", "q_a": "output logic [width_a-1:0]",
         "data_a": "input [width_a-1:0]", "data_b": "input [width_b-1:0]",
         "address_a": "input [widthad_a-1:0]", "address_b": "input [widthad_b-1:0]",
         "eccstatus": "output logic", "eccencparity": "input [7:0]"}
print("module altera_syncram #(" + ",".join("parameter " + n + "=1" for n in pin_names(params)) + ") (")
print(",".join(types.get(n, "input") + " " + n for n in pin_names(ports.split(");")[0])) + ");")
print("""
logic [width_a-1:0] mem [0:numwords_a-1];
always @(posedge clock0) begin
    if (wren_a) mem[address_a] <= data_a;
    q_b <= mem[address_b];
end
endmodule
""")
