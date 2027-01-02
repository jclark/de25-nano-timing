#!/usr/bin/env python3
"""Prepare an isolated 138C project from a supplied Sipeed Gen2 example."""
from pathlib import Path
import os
import uuid
import shutil
import subprocess
import sys

here = Path(__file__).resolve().parent
root = here.parents[1]
pins = 'P19 R19 T21 U21 P16 R17 R18 T18'.split()
osides_pins = 'AA19 AA20 AB21 Y21 R18 P16 T21 P19'.split()


def replace(text, old, new):
    if text.count(old) != 1:
        raise ValueError('unexpected vendor source at ' + old)
    return text.replace(old, new)


def prepare(out, image_id, osides=False):
    vendor = Path(os.environ['SIPEED_138K']).resolve()
    shutil.copytree(vendor / 'pcie_gen2(5G)', out)
    (out / 'build-id').write_text(image_id + '\n')
    src = out / 'src'
    subprocess.run([sys.executable, vendor / 'tools/csr_rom.py', 'src/serdes/serdes.csr',
                    '--check', 'src/include/serdes_reinit_rom.vh'], cwd=out, check=True)
    # One private development ID in both the configuration-time and
    # late-reference initialization sequences. Never edit the vendor tree.
    serdes = src / 'serdes'
    for ipc in [serdes / 'serdes.ipc', serdes / 'pcie_controller/pcie_controller.ipc']:
        ipc.write_text(replace(ipc.read_text(), 'Device_ID=1100', 'Device_ID=4D43'))
    for csr in [serdes / 'serdes.csr', serdes / 'pcie_controller/temp/pcie/pcie_configure.csr']:
        csr.write_text(replace(csr.read_text(), '0xb000c8,0x110022C2', '0xb000c8,0x4D4322C2'))
    rom = src / 'include/serdes_reinit_rom.vh'
    with rom.open('w') as dest:
        subprocess.run([sys.executable, vendor / 'tools/csr_rom.py', 'src/serdes/serdes.csr'],
                       stdout=dest, cwd=out, check=True)
    with (src / 'bridge.v').open('w') as dest:
        subprocess.run([os.environ['LITEX_PYTHON'], here / 'bridge.py'], stdout=dest, check=True)
    top = src / 'top.v'
    text = top.read_text()
    ports = 'input [1:0] osc, input [7:0] pps, output pout, inout skew_pad'
    profile = here / 'osides' if osides else here
    endpoint = (profile / 'endpoint.vh').read_text()
    endpoint = replace(endpoint, '@BUILD_ID@', image_id)
    text = replace(text, 'output [3:0]    led', ports)
    text = text[:text.index('//leds')] + text[text.index('/****************** PCIE IP TLP'):]
    head = text[:text.index('    wire [15:0]         tl_cfg_devctrl')]
    tail = text[text.index('    wire [7:0] nc_rx_err;'):]
    tail = replace(tail, "rx_wait_i         (1'b0", 'rx_wait_i         (tl_rx_wait')
    top.write_text(head + replace(tail, '    SerDes_Top', endpoint + '\n    SerDes_Top'))
    cst = src / 'Pins.cst'
    original = cst.read_text()
    lines = [line for line in original.splitlines() if '"led[' not in line]
    mapping = {f'pps[{n}]': pin for n, pin in enumerate(osides_pins if osides else pins)}
    if osides:
        lines += ['INS_LOC "clocks/pll" PLL_B[2];', 'INS_LOC "clocks/divider" BOTTOMSIDE[4];',
                  'INS_LOC "clocks/pll14" PLL_R[0];', 'INS_LOC "clocks/divider14" RIGHTSIDE[0];']
    mapping['pout'] = 'E13' if osides else 'C18'
    mapping['osc[0]'] = 'C13' if osides else 'E19'
    mapping['osc[1]'] = 'A13' if osides else 'B20'
    mapping['skew_pad'] = 'C14' if osides else 'A15'
    for name, pin in mapping.items():
        drive = '8' if name in ('pout', 'skew_pad') else 'OFF'
        pull = 'DOWN' if name.startswith('osc[') or (osides and name.startswith('pps[')) else 'NONE'
        lines += [f'IO_LOC "{name}" {pin};',
                  f'IO_PORT "{name}" IO_TYPE=LVCMOS33 PULL_MODE={pull} DRIVE={drive} BANK_VCCIO=3.3;']
    # Keep the combinational UPAR ready path to and from the hard block short.
    region = 'R[28:39]C[102:115]'
    lines += ['GROUP arb = { "u_pcie_ctrl/upar_arbiter_wrap_SerDes_Top_inst/u_upar_arbiter/*" };',
              f'GRP_LOC arb {region};']
    cst.write_text('\n'.join(lines) + '\n')
    constraints = [
        'create_clock -name serdes_refclk -period 10 [get_pins {u_pcie_ctrl/gtr12_quad_inst0/FABRIC_CMU_CK_REF_O}]',
        'set_false_path -from [get_regs {u_serdes_reinit/div_3_s0}] -to [get_regs {u_serdes_reinit/s_0_s0}]',
        'create_clock -name clk50 -period 20 [get_ports {sys_clk_p}]',
        'create_generated_clock -name fast -source [get_ports {sys_clk_p}] '
        '-multiply_by 14 [get_pins {clocks/pll/CLKOUT0}]',
        'create_generated_clock -name f0 -source [get_pins {clocks/pll/CLKOUT0}] '
        '-divide_by 7 [get_pins {clocks/divider/CLKOUT}]',
        'set_clock_groups -asynchronous -group [get_clocks {div_clk}] '
        '-group [get_clocks {f0 fast}]']
    if osides:
        constraints = constraints[:3] + [
            'create_generated_clock -name phase%d -source [get_ports {sys_clk_p}] '
            '-multiply_by 8 -phase %d [get_pins {clocks/pll/CLKOUT%d}]' % (i,90*i,i)
            for i in range(4)] + [
            'create_generated_clock -name f0 -source [get_pins {clocks/pll/CLKOUT0}] '
            '-divide_by 4 [get_pins {clocks/divider/CLKOUT}]',
            'create_generated_clock -name fast14 -source [get_ports {sys_clk_p}] '
            '-multiply_by 14 [get_pins {clocks/pll14/CLKOUT0}]',
            'create_generated_clock -name word14 -source [get_pins {clocks/pll14/CLKOUT0}] '
            '-divide_by 7 [get_pins {clocks/divider14/CLKOUT}]',
            'set_clock_groups -asynchronous -group [get_clocks {div_clk}] '
            '-group [get_clocks {f0 phase0 phase1 phase2 phase3}] '
            '-group [get_clocks {word14 fast14}]']
    with (src / 'pcie_dma_demo.sdc').open('a') as f:
        f.write('\n' + '\n'.join(constraints) + '\n')
    project = out / 'pcie_dma_demo.gprj'
    p = replace(project.read_text(), 'name="GW5AST-138B"', 'name="GW5AST-138C"')
    p = replace(p, 'gw5ast138b-011', 'gw5ast138c-007')
    p = replace(p, 'arb/arbiter_encryption.v', 'bridge.v')
    rtl = root / 'fpga/src'
    files = [profile / 'clock.sv', here / 'dock_endpoint.sv', rtl / 'ts.sv',
             *sorted(rtl.glob('ts_*.sv')), profile / ('sampler.sv' if osides else 'ides14.sv')]
    entries = []
    for path in files:
        shutil.copyfile(path, src / path.name)
        entries.append(f'<File path="src/{path.name}" type="file.verilog" enable="1"/>')
    project.write_text(replace(p, '<File path="src/pcie/tlp_encryption.v" type="file.verilog" enable="1"/>',
                               '\n        '.join(entries)))
    (out / 'build.tcl').write_text(f"""open_project pcie_dma_demo.gprj
set_csr src/serdes/serdes.csr
set_option -verilog_std sysv2017
set_option -gen_sdf 1
set_option -place_option {2 if osides else 1}
set_option -maxfan 64
run all
""")


if __name__ == '__main__':
    if sys.argv[2:] not in ([], ['--osides']):
        sys.exit("usage: prepare.py PROJECT [--osides]")
    prepare(Path(sys.argv[1]), uuid.uuid4().hex, bool(sys.argv[2:]))
