"""Select compile-only input pads. Observe parity on unassigned outputs."""
import sys
from pathlib import Path

# Dock 31005. Each PMOD uses pins 11,12,9,10,7,8,5,6 in signal order.
j9 = "P19 R19 T21 U21 P16 R17 R18 T18".split()
j13 = "E19 B20 A15".split()
j8 = "Y21 Y22 AB21 AB22 AA20 AA21 AA19 AB20".split()
pins = j9 + j13 + j8
selection, _, side = sys.argv[1].partition(":")
if selection.startswith("j"):
    selection = "-" * (len(j9) + len(j13)) + selection[1:]
if not (1 <= len(selection) <= len(pins) and set(selection) <= set("fhxb-") and set("fh") & set(selection)):
    raise SystemExit("pass one character per channel, f = OSIDES64, h = OSIDES32, b = IDES14, x = IDES8, - = omit")
used = [(pin, kind) for pin, kind in zip(pins, selection) if kind != "-"]
bits = "".join("1" if kind == "f" else "0" for pin, kind in reversed(used))
half = "".join("1" if kind == "h" else "0" for pin, kind in reversed(used))
base = "".join("1" if kind == "b" else "0" for pin, kind in reversed(used))
n = len(used)
with Path("config.vh").open("w") as cfg:
    print(f"`define LANES {n}", file=cfg)
    for name, mask in (("FINE", bits), ("HALF", half), ("BASE", base)):
        print(f"`define {name} {n}'b{mask}", file=cfg)
    if "b" in selection:
        print("`define BASE_CLOCK", file=cfg)
with Path("probe.cst").open("w") as out:
    for i, pin in enumerate(["V22"] + [pin for pin, _ in used]):
        name = "clk50" if i == 0 else f"pin[{i-1}]"
        print(f'IO_LOC "{name}" {pin};', file=out)
        print(f'IO_PORT "{name}" IO_TYPE=LVCMOS33 PULL_MODE=NONE;', file=out)
    if side:
        if side not in ("R0", "R1", "B0", "B1", "B2", "B3"):
            raise SystemExit(f"unexpected PLL site {side}")
        print(f'INS_LOC "pll" PLL_{side[0]}[{side[1]}];', file=out)
        # Bank 4 (both PMODs) and bank 2 (J13) have separate HCLKs.
        bottom = ("BOTTOMSIDE[4]", "PLL_B[2]")
        right = ("RIGHTSIDE[0]", "PLL_R[0]")
        local, other = (right, bottom) if side[0] == "R" else (bottom, right)
        print(f'INS_LOC "divider" {local[0]};', file=out)
        if "b" in selection:
            print(f'INS_LOC "baseline/pll" {other[1]};', file=out)
            print(f'INS_LOC "baseline/divider" {other[0]};', file=out)
