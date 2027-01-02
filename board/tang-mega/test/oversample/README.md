# Tang Mega 138K oversampling probe

**Compile and simulate only. Never program these images.** The fitter
assigns arbitrary output pins for the parity signals that keep the
samplers in the design. There is no PCIe endpoint or MCTC core.
See the [regular](../../README.md#wiring) and
[mixed](../../osides/README.md#wiring) MCTC wiring guides.

## Input sockets

On Dock 31005, with PCIe contacts down and switches on the right, J9
(PMOD0) is the left socket and J8 (PMOD1) is the right socket.
J8 shares the camera signals. J14 duplicates these nets. Each sampler
uses one external signal pin. These are Sipeed schematic pin numbers.

| Socket | Signal pins in selector order | FPGA pads in the same order | OSIDES64 candidates |
|---|---|---|---|
| J9 | 11 12 9 10 7 8 5 6 | P19 R19 T21 U21 P16 R17 R18 T18 | 11, 9, 7 |
| J8 | 11 12 9 10 7 8 5 6 | Y21 Y22 AB21 AB22 AA20 AA21 AA19 AB20 | 11, 7, 5 |
| J13 | 38 16 14 | E19 B20 A15 | 16 |

The mixed MCTC image uses OSIDES64 on J8 pins 5 and 7 and J9 pins
7 and 9. The remaining positions on the four-SMA boards use IDES8.
J9 pins 11 and 9 compete for OSIDES64 I/O logic.
OSIDES32 is placeable on every listed pad individually. Use one
signal per pair for four OSIDES32 channels on a socket. The even
PMOD pins have zero reported clock delays in the SDF, so the route
check rejects them. **J13 pin 14 is an output on the regular MCTC image.**

Both PMODs are in bank 4. The four 400 MHz phases occupy all four
fast clock lines in that bank. A separate 700 MHz IDES14 clock
therefore conflicts with oversampling on either socket. J13 is in
bank 2 and can use a separate PLL and divider. Mixed designs also
need a way to align the two word clocks.

## Sample spacing

The 50 MHz input drives an 800 MHz VCO. Four 400 MHz phases spaced
625 ps apart feed the samplers. The divider produces 100 MHz words.
OSIDES32 uses delay codes 0 and 25 for nominal 312.5 ps spacing.
OSIDES64 uses 0, 12, 25 and 37 for alternating 150 and 162.5 ps
intervals. These calculations use the typical 12.5 ps delay step in
Gowin DS1239, table 2-3. See UG304 sections 4.2.13 and 4.2.14 for
the oversampling primitives and SUG1018 section 2.9 for divider sites.

The nominal grid gives no bound on timestamp accuracy. An asynchronous
source and a board-safe capture design are needed to measure bin widths,
missing codes, jitter and alignment across resets. The probe releases
the oversampling lanes directly from PLL lock. It does not establish
repeatable startup or verify a maximum clock rate.

## Verification

Use the [Gowin environment](../../README.md#verification), Lean and
Icarus Verilog. Run from this directory.

```sh
./sim.sh
./matrix.sh x-f-f-x jx-x-f-f x-f-f-x----x-x-f-f:B2
./fit.sh --------hfh:R0
```

The simulator checks both edge directions in each interval, including
word boundaries, against stimuli from Grid.lean. It uses the original
GW5A sampler models. For the separate clock test Icarus drops the
sensitivity lists of constant PLL phase selectors. A temporary library
copy re-evaluates those selectors on CLKIN.

A selector covers J9, then J13, then J8. A leading `j` starts at J8.
Use `f` for OSIDES64, `h` for OSIDES32, `x` for IDES8 at 400 MHz,
`b` for IDES14 at 700 MHz and `-` to skip a pin. Trailing omissions
are optional. Append `:B2` for a local bank 4 PLL and divider or
`:R0` for bank 2. This places the optional 700 MHz pair on the other
bank. The selector `x-f-f-x----x-x-f-f:B2` checks all eight PMOD
positions used by the mixed image. The probe numbers lanes in selector
order. The full PCIe build checks MCTC channel order and the mixed
image’s J13 pins.

Each build prints its directory. The checker compares the pad map,
sampler types, clock nets, fitted delay estimates at all three corners
and timing summaries. It requires equal fast clock route delays to
each sampler and its divider. A placement can succeed while this check
fails. Inspect `build.log` for warnings including generic routing of
the 50 MHz reference. Mixed probes report reset recovery violations
against a free-running 700 MHz clock. The checker also bounds reset
release against the four 50 MHz cycles before clock enable and leaves
the timing violations visible. The matrix exits unsuccessfully if any
case fails.
