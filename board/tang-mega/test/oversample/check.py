"""Check the probe's fitted pads and clock paths, including all SDF corners."""
import re
import sys
from pathlib import Path


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check_parameters(netlist, fine, half, base):
    top = netlist.split("module probe (")[1].split("endmodule")[0]
    params = dict(re.findall(r'defparam pll\.(\w+)="?([^";]+)"?;', top))
    expected = dict(FCLKIN="50", IDIV_SEL="1", FBDIV_SEL="1", MDIV_SEL="16",
                    LPF_CAP="2'b10", CLKFB_SEL="INTERNAL")
    for i in range(4):
        expected[f"CLKOUT{i}_EN"] = "TRUE"
        expected[f"ODIV{i}_SEL"] = "2"
        for field, value in (("COARSE", i // 2), ("FINE", 4 * (i % 2))):
            key = f"CLKOUT{i}_PE_{field}"
            require(params.get(key, "0") == str(value), key)
    for key, value in expected.items():
        require(params.get(key) == value, key)
    require('defparam divider.DIV_MODE="4";' in top, "divider")
    for width, mask, taps in ((32, half, [0, 25]), (64, fine, [0, 12, 25, 37])):
        lanes = re.findall(rf"OSIDES{width} dut \((.*?)endmodule", netlist, re.S)
        require(len(lanes) == mask.bit_count(), f"OSIDES{width} count")
        for lane in lanes:
            delays = re.findall(r"defparam dut\.C_STATIC_DLY_(\d+)=(\d+);", lane)
            require({int(i): int(d) for i, d in delays} == dict(enumerate(taps)),
                    f"OSIDES{width} delay taps")
    if base:
        original = netlist.split("module dock_clock (")[1].split("endmodule")[0]
        for setting in ('pll.FCLKIN="50"', 'pll.FBDIV_SEL=1', 'pll.IDIV_SEL=1',
                        'pll.MDIV_SEL=14', 'pll.ODIV0_SEL=1', 'divider.DIV_MODE="7"'):
            require(f"defparam {setting};" in original, setting)


def check(project):
    pnr = project / "impl/pnr"
    report = (pnr / "project.rpt.txt").read_text()
    timing = (pnr / "project.tr").read_text()
    sdf = (pnr / "project.sdf").read_text().replace("\\", "")
    require("(TIMESCALE 1 ns)" in sdf, "SDF units")
    nets = {dst: (src, delay) for src, dst, delay in re.findall(
        r"\(INTERCONNECT (\S+) (\S+) \(([^)]+)\)", sdf)}
    cells = dict(re.findall(r'\(INSTANCE (\S+)\)\n(.*?)\n  \)', sdf, re.S))
    kinds = {inst: kind for kind, inst in re.findall(
        r'\(CELLTYPE "(\w+)"\)\s+\(INSTANCE (\S+)\)', sdf)}

    def ps(value):
        low, typ, high = value.split(":")
        return tuple(round(float(x) * 1000) for x in (low, typ, high))

    def wire(dst, src):
        actual, delay = nets[dst]
        require(actual == src, f"{dst} driven by {actual}, expected {src}")
        return ps(delay)

    pads = re.findall(r'IO_LOC "pin\[\d+\]" (\w+);', (project / "probe.cst").read_text())
    cfg = (project / "config.vh").read_text()
    fine, half, base = (int(re.search(name + r" \d+'b([01]+)", cfg)[1], 2)
                        for name in ("FINE", "HALF", "BASE"))
    require(len(pads) == int(re.search(r"LANES (\d+)", cfg)[1]), "input count")
    check_parameters((project / "impl/gwsynthesis/project.vg").read_text(), fine, half, base)
    for i, edge in enumerate(("0.000", "0.625", "1.250", "1.875")):
        require(re.search(rf" f{90*i}\s+Generated\s+2\.500\s+400\.000MHz\s+{re.escape(edge)}\s+.*pll/CLKOUT{i}\b",
                          timing), f"phase {i}")
    require(re.search(r" wordclk\s+Generated\s+10\.000\s+100\.000MHz\s+.*divider/CLKOUT", timing),
            "word clock")
    wire("pll/CLKIN", "clk50_ibuf/O")
    wire("divider/RESETN", "pll/LOCK")
    divider = wire("divider/HCLKIN", "pll/CLKOUT0")
    print("Fast clock routes in ps (min/typ/max), divider", divider)
    matched = True
    originals = []
    if base:
        require(re.search(r" fast\s+Generated\s+1\.429\s+700\.000MHz\s+.*baseline/pll/CLKOUT0",
                          timing), "700 MHz clock")
        require(re.search(r" baseclk\s+Generated\s+10\.000\s+100\.000MHz\s+.*baseline/divider/CLKOUT",
                          timing), "700 MHz path word clock")
        wire("baseline/pll/CLKIN", "clk50_ibuf/O")
        base_divider = wire("baseline/divider/HCLKIN", "baseline/pll/CLKOUT0")
        print("700 MHz divider", base_divider)
    for i, pad in enumerate(pads):
        require(re.search(rf"^pin\[{i}\]\s+\|[^|]+\|\s+{pad}/\d+\s+\|\s+Y\s+\|\s+in\b",
                          report, re.M), f"pad {pad}")
        bit = 1 << i
        if fine & bit:
            group, kind = "oversample", "OSIDES64"
        elif half & bit:
            group, kind = "oversample32", "OSIDES32"
        elif base & bit:
            group, kind = "original", "IDES14"
        else:
            group, kind = "ordinary", "IDES8"
        path = f"capture[{i}].{group}"
        lane = path + ".sampler"
        prefix = "baseline/" if base & bit else ""
        if (fine | half) & bit:
            lane += "/dut"
            routes = [wire(lane + "/FCLK" + phase, f"pll/CLKOUT{j}")
                      for j, phase in enumerate(("P", "QP", "N", "QN"))]
            for q in range(int(kind[-2:])):
                wire(f"{path}.captured_{q}_s0/D", f"{lane}/Q{q}")
        else:
            routes = [wire(lane + "/FCLK", prefix + "pll/CLKOUT0")]
            if base & bit:
                originals.append(lane)
        require(kinds[lane] == kind, lane)
        wire(lane + "/D", f"pin_{i}_ibuf/O")
        wire(lane + "/PCLK", prefix + "divider/CLKOUT")
        if not prefix:
            inv = nets[lane + "/RESET"][0].removesuffix("/O")
            require(kinds[inv] == "INV", inv)
            wire(inv + "/I", "pll/LOCK")
        print(pad, kind, *routes)
        expected = base_divider if prefix else divider
        if any(delay != expected for delay in routes):
            matched = False

    if originals:
        startup(wire, cells, kinds, nets, originals, ps)

    violations = dict(re.findall(r"Numbers of (Setup|Hold) Violated Endpoints>:(\d+)", timing))
    print("Timing violations", violations)
    require(matched, "unequal fast clock routes to sampler or divider")
    require(violations == {"Setup": "0", "Hold": "0"}, "see project.tr for timing failures")


def startup(wire, cells, kinds, nets, originals, ps):
    # Diagnostic bound for the gated 700 MHz probe. Keep STA failures visible.
    def arc(inst, pins):
        return max(ps(re.search(r"\(IOPATH " + pins + r" \(([^)]+)\)", cells[inst])[1]))

    def inverse(dst, src):
        inv = nets[dst][0].removesuffix("/O")
        require(kinds[inv] == "INV", inv)
        return max(wire(inv + "/I", src)) + arc(inv, "I O") + max(wire(dst, inv + "/O"))

    src = "VCC_cZ/V"
    for i in range(8):
        reg = f"baseline/start/settle_{i}_s0"
        wire(reg + "/CLK", "clk50_ibuf/O")
        wire(reg + "/CE", "VCC_cZ/V")
        wire(reg + "/D", src)
        inverse(reg + "/CLEAR", "baseline/pll/LOCK")
        src = reg + "/Q"
    wire("baseline/pll/ENCLK0", src)
    status = "baseline/start/settle_3_s0"
    lock = status + "/Q"
    last = max(wire("baseline/divider/RESETN", lock))
    for lane in originals:
        last = max(last, inverse(lane + "/RESET", lock))
    last += max(wire(status + "/CLK", "clk50_ibuf/O")) + arc(status, "CLK Q")
    print("Latest 700 MHz reset release in ps", last, "of 80000 before enable")
    require(last < 80000, "reset can overlap fast clock startup")


if __name__ == "__main__":
    try:
        check(Path(sys.argv[1]))
    except ValueError as e:
        sys.exit(str(e))
