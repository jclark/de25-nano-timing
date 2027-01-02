# OSIDES64 on the 138K NEO Dock

This experimental SRAM image uses four fine inputs and seven standard
inputs. All channels share the same 100 MHz PHC, FIFO, Linux driver and
10 ns PEROUT grid. The onboard oscillator drives the PHC. The two 10 MHz
inputs are for measurement.

## Wiring

**J9 pin 5 is an output.** The regular 14-bin image uses it as an input.
Remove any source from that pin before loading. Check the running, new
and boot images against the [Dock wiring](../README.md#wiring). Use
3.3 V CMOS. Leave the camera disconnected when using J8.

| Channel | Connector and pin | FPGA | Function |
|---|---|---|---|
| 0 | J9.11 | P19 | Fine input |
| 1 | J9.7 | P16 | Fine input |
| 2 | J8.11 | Y21 | Fine input |
| 3 | J8.7 | AA20 | Fine input |
| 4 | J9.6 | T18 | Standard input |
| 5 | J8.5 | AA19 | Standard input |
| 6 | J8.6 | AB20 | Standard input |
| 7 | J13.39 | C19 | Standard input |
| 8 | J13.38 | E19 | Prescaled standard input |
| 9 | J13.16 | B20 | Prescaled standard input |
| 10 | J13.14 | A15 | Skew output with standard feedback |
| — | J13.40 and J9.5 | C18 and R18 | Two copies of PEROUT |

For a single loopback, jumper J9 pin 5 to pin 7. Both are in the
row farther from the PCB. J13 pin 38 can keep its 10 MHz source
and pin 12 its ground. J13 pin 40 can feed pin 16 if no other
source is connected there.

## Sampling

The PLL supplies four phases at 400 MHz. Each OSIDES64 uses one input
pin and four delay settings of 0, 12, 25 and 37 taps. The 64 samples
per tick give a nominal mean spacing of 156.25 ps. A majority vote
across three adjacent samples removes an isolated one-bit reversal,
including at word boundaries. The shared decoder rejects windows
that still contain multiple transitions.

The IDES8 channels use one 400 MHz DDR clock for 1.25 ns spacing.
Each channel exposes a 64-entry table. IDES8 uses only entries
4, 12, …, 60. Their nominal centres are 78.125 ps above the eight
interval midpoints. The regular image has 714 ps spacing on every
channel. The guided calibration package assumes that image's pinout
and rejects this profile. No calibration data is required at startup.

## Verification

From the repository root with the [build environment](../README.md#building-the-image)
set up, run the following commands.

```sh
board/tang-mega/osides/sim.sh
board/tang-mega/sim/pcie.sh
board/tang-mega/build.sh --osides
python3 -B board/tang-mega/check.py PROJECT --osides
```

The sampler bench checks the vendor model, both polarities, word
alignment, double edges, one-bit reversals and restart against the
Lean model and generated vectors. The PCIe bench exercises the
64-entry table and the last bin through the digital sampler interface.
Check each fit independently before a volatile load.

Use the [Linux attachment](../README.md#linux-attachment) with the
matching build ID. Pass `--osides` after the build ID to
`test/run.sh` on the idle, unbound card. For the J9 jumper and a
10 MHz input on J13 pin 38, run on an idle, bound PHC as root.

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
