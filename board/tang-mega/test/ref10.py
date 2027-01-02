#!/usr/bin/env python3
"""Volatile bench trial only. Requires a 10 MHz CMOS square wave on E19."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile
import uuid

here = Path(__file__).resolve().parent
sys.path.insert(0, str(here.parent))
from prepare import prepare, replace, root


def trial(out, image_id):
    prepare(out, image_id)
    src = out / "src"
    shutil.copyfile(here / "dock_double.sv", src / "dock_double.sv")

    def change(path, *pairs):
        text = path.read_text()
        for old, new in pairs:
            text = replace(text, old, new)
        path.write_text(text)

    change(out / "pcie_dma_demo.gprj", ('<File path="src/clock.sv"',
           '<File path="src/dock_double.sv" type="file.verilog" enable="1"/>\n'
           '        <File path="src/clock.sv"'))
    change(src / "top.v", ("input [7:0] pps", "input ref10, input [7:0] pps"),
           ("    dock_clock clocks (", """    wire doubled;
    dock_double doubler (.clk(tlp_clk), .pin(ref10), .doubled(doubled));
    dock_clock clocks ("""), (".reference(sys_clk_p)", ".reference(doubled)"))
    change(src / "clock.sv", ('FCLKIN("50")', 'FCLKIN("20")'), ("MDIV_SEL(14)", "MDIV_SEL(35)"),
           ("50 MHz input", "20 MHz input"))
    with (src / "Pins.cst").open("a") as f:
        f.write('IO_LOC "ref10" E19;\n'
                'IO_PORT "ref10" IO_TYPE=LVCMOS33 PULL_MODE=DOWN DRIVE=OFF BANK_VCCIO=3.3;\n')
    change(src / "pcie_dma_demo.sdc",
           ("create_generated_clock -name fast -source [get_ports {sys_clk_p}] -multiply_by 14",
            "create_clock -name doubled -period 50 [get_pins {clocks/pll/CLKIN}]\n"
            "create_generated_clock -name fast -source [get_pins {clocks/pll/CLKIN}] -multiply_by 35"))


if __name__ == "__main__":
    from check import check
    if len(sys.argv) == 2:
        check(Path(sys.argv[1]), bench=trial)
        sys.exit(0)
    work = root / "build/tang-mega/138c"
    work.mkdir(parents=True, exist_ok=True)
    project = Path(tempfile.mkdtemp(dir=work, prefix="trial10.")) / "project"
    print(project, flush=True)
    trial(project, uuid.uuid4().hex)
    with (project / "build.log").open("w") as log:
        subprocess.run([os.environ["GOWIN"], "gw_sh", "build.tcl"], cwd=project,
                       stdout=log, stderr=subprocess.STDOUT, check=True)
    check(project, bench=trial)
