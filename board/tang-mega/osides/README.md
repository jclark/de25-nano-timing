# OSIDES64 on the 138K NEO Dock

Build with `--osides` for four fine PMOD inputs, four standard PMOD
inputs and three IDES14 lanes on J13. They share one 100 MHz PHC,
the MCTC FIFO and the Linux PCI driver. The onboard oscillator clocks
the PHC. The two 10 MHz inputs measure external sources.

## Wiring

Check the running, replacement and boot images before wiring the Dock.
The previous loopback image **drives J9 pin 5**. Remove its jumper
before using either pin as an independent input. The regular 14-bin
image has a [different pinout](../README.md#wiring). Use 3.3 V CMOS
signals with a common ground. Leave the camera disconnected and J14
empty. Both share PMOD signals.

With PCIe contacts down and DIP switches on the right, J9 is the
left socket near LAN and J8 is the right socket near HDMI. The
numbers run in the same direction on both sockets. Odd pins are
farther from the PCB.

| PMOD pin | J8 channel | J8 pad | J9 channel | J9 pad | Sampler | Nominal spacing |
|---|---|---|---|---|---|---|
| 11 | 0 | Y21 | 4 | P19 | OSIDES64 | 156.25 ps |
| 7 | 1 | AA20 | 5 | P16 | OSIDES64 | 156.25 ps |
| 5 | 2 | AA19 | 6 | R18 | IDES8 | 1.25 ns |
| 6 | 3 | AB20 | 7 | T18 | IDES8 | 1.25 ns |

On J13, start at the bottom right corner and count left along the row
nearest PCIe. Leave pin 10 free. **Pin 11 opposite ground is 5 V.**

```text
LAN end            J9                          J8             HDMI end
             11   9   7   5   3   1      11   9   7   5   3   1   far
             12  10   8   6   4   2      12  10   8   6   4   2   near PCB
                              G  3V3                      G  3V3
                         (both rows)                 (both rows)

J13                                  11    9    7    5    3    1   DIP end
                                     12   10    8    6    4    2
                                    GND    -    B    A   CAL  OUT
                              PCIe contacts
```

| J13 pin | Pad | Function |
|---|---|---|
| 2 | E13 | PEROUT on the 10 ns grid |
| 4 | C14 | Calibration output with internal feedback to channel 10 |
| 6 | C13 | 10 MHz A to channel 8 |
| 8 | A13 | 10 MHz B to channel 9 |
| 12 | — | Ground |

For PMOD loopback, connect **J13 pin 2 to J8 pin 7**. Connect the
10 MHz square wave to J13 pin 6 and its ground to pin 12. For
`measure.py --loopback`, move the jumper from J8 pin 7 to J13 pin 8
and disconnect source B first. Each oscillator channel counts rising
edges independently. Divide by 10,000,000 for 1 PPS or 10,000 for
1 kHz. The first pulse has arbitrary phase relative to GPS PPS.

## Sampling

The PLL supplies four phases at 400 MHz. Each OSIDES64 uses one input
pin and four delay settings of 0, 12, 25 and 37 taps. The 64 samples
per tick give a nominal mean spacing of 156.25 ps. A majority vote
across three adjacent samples removes an isolated one-bit reversal,
including at word boundaries. The shared decoder rejects windows
that still contain multiple transitions.

The IDES8 inputs use the first 400 MHz phase on both edges. A second
PLL derives 700 MHz from the same 50 MHz oscillator for the three
IDES14 lanes. Both dividers produce 100 MHz. An eight-word buffer
transfers all three lanes together. A synchronized flag starts the
reader once, then both pointers advance every tick. Loss of either
lock resets both banks and invalidates the measurement interval. The
phase between banks can change on restart. A constant offset cancels
in a drift measurement and in relative PMOD skew.

The driver exposes 64 correction entries per lane. IDES8 uses entries
4, 12, …, 60. IDES14 uses 2, 6, 11, 16, 20, 25, 29, 34, 38, 43, 48,
52, 57 and 61. With the default table, rounding to these entries adds
at most 78.125 ps to the midpoint error. These spacings describe
sampling resolution. Measuring accuracy requires an independent signal.

For [guided calibration](../README.md#guided-calibration) use
`./mctc-skew --dry-run tang-mega-osides` to preview the wiring.
Disconnect both oscillators and the loopback. Keep one jumper end on
**J13 pin 4** and move the other between the eight PMOD inputs.
The program uses the active manifest and table lengths to select
the wiring and excludes unused entries from phase coverage.

## Verification

From the repository root with the [build environment](../README.md#building-the-image)
set up, run the following commands.

```sh
board/tang-mega/osides/sim.sh
board/tang-mega/sim/pcie.sh
board/tang-mega/build.sh --osides
python3 -B board/tang-mega/check.py PROJECT --osides
board/tang-mega/package.sh PROJECT --osides
```

The sampler bench checks the vendor model, both polarities, word
alignment, double edges, one-bit reversals and restart against the
Lean model and generated vectors. The bank test exercises each input
separately, then simultaneous PMOD edges and two 10 MHz signals.
The PCIe bench exercises the
64-entry table and the last bin through the digital sampler interface.
Check each fit independently before a volatile load.

Use the [Linux attachment](../README.md#linux-attachment) with the
matching build ID. Pass `--osides` after the build ID to
`test/run.sh` on the idle, unbound card. For the PMOD jumper and a
10 MHz input on J13 pin 6, run on an idle, bound PHC as root.

```sh
for hz in 1 10 100 1000; do
    python3 measure.py "$BDF" --seconds 5 --pmod-hz "$hz" --a 1000
done
```

For unrounded events on a whole-nanosecond kernel, use a separate
directory containing `loop_ticks.py`, the verified image's `build-id`,
the compiled `test/bar.c` as `bar` and `calibrate/bar.c` compiled with
`cc -shared -fPIC -O2 -o mctc-bar.so bar.c`. Run the reader from the
unbound PCI device directory with exclusive access, memory decoding
enabled and bus mastering disabled. Restore COMMAND on exit. The reader
schedules individual pulses and compares both edges to their targets.

Loopback measures repeatability at one phase. Changing the period
by one counter tick changes the sequence of tick numbers while keeping
the same phase within each tick. For differential accuracy, split an
independent signal into two fine inputs and vary the relative delay.
