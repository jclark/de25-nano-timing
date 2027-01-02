#!/usr/bin/env python3
"""Routing experiment only. Never load or package any output."""
from pathlib import Path
import os
import re
import subprocess
import sys
import tempfile
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from prepare import prepare, replace, root
from routes import check_routes


def experiment(project):
    prepare(project, uuid.uuid4().hex)
    src = project / "src"
    top = src / "top.v"
    text = top.read_text()
    for before, after in [
            ("input [7:0] pps", "input ref10, input [7:0] pps"),
            ("[8:0] lanes = {sense,pps}", "[9:0] lanes = {sense,ref10,pps}"),
            ("tick [9]", "tick [10]"), ("[8:0] hit", "[9:0] hit"),
            ("bin [9]", "bin [10]"), ("k<9", "k<10"), (".NCH(9)", ".NCH(10)"),
            (".tin(9'b0)", ".tin(10'b0)")]:
        text = replace(text, before, after)
    top.write_text(text)
    endpoint = src / "dock_endpoint.sv"
    endpoint.write_text(replace(endpoint.read_text(), ".BINS(14)", ".BINS(14), .PRESCALE(256)"))
    pins = src / "Pins.cst"
    pins.write_text(replace(pins.read_text(), 'IO_LOC "skew_pad" W21;',
                            'IO_LOC "skew_pad" A15;\nIO_LOC "ref10" E19;\n'
                            'IO_PORT "ref10" IO_TYPE=LVCMOS33 PULL_MODE=DOWN DRIVE=OFF BANK_VCCIO=3.3;'))
    tcl = project / "build.tcl"
    tcl.write_text(replace(tcl.read_text(), "run all", "run pnr"))


def report(project):
    pnr = project / "impl/pnr"
    tr = (pnr / "pcie_dma_demo.tr").read_text()
    pins = (pnr / "pcie_dma_demo.rpt.txt").read_text()
    for name, pad, direction in [("ref10", "E19", "in"), ("pout", "C18", "out"),
                                 ("skew_pad", "A15", "io")]:
        if not re.search(rf"^{name} +[|].*? {pad}/2 +[|] Y +[|] {direction} +[|].*LVCMOS33", pins, re.M):
            raise ValueError(name)
    for analysis in ("Setup Paths", "Hold Paths", "Recovery Paths",
                     "Removal Paths", "Minimum Pulse Width"):
        table = tr.split(analysis + " Table\n")[-1].split("\n\n")[0]
        worst = min(map(float, re.findall(r"^ +\d+ +(-?\d+\.\d+) +", table, re.M)))
        print(analysis, worst, "ns")
        if worst < 0:
            raise ValueError("timing")
    check_routes(project, tr, sampled_reference=True)


if __name__ == "__main__":
    if len(sys.argv) == 2:
        report(Path(sys.argv[1]))
        sys.exit(0)
    work = root / "build/tang-mega/138c"
    work.mkdir(parents=True, exist_ok=True)
    project = Path(tempfile.mkdtemp(dir=work, prefix="fit-input.")) / "project"
    print(project, flush=True)
    experiment(project)
    with (project / "build.log").open("w") as log:
        subprocess.run([os.environ["GOWIN"], "gw_sh", "build.tcl"], cwd=project,
                       stdout=log, stderr=subprocess.STDOUT, check=True)
    report(project)
