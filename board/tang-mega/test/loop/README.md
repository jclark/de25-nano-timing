# J9 loopback diagnostic

This 138C SRAM fixture uses a private PCIe register map in place of the
PHC. It has no driver, DMA or interrupts. Keep the [placement probes](../oversample/README.md)
off the board. Only the separate loop project has explicit output pins.

## Wiring

Use Dock 31005 with J9 pin 5 (R18, output) jumpered to pin 7 (P16,
OSIDES64 input). Leave other PMOD signals free. J13 pin 38 (E19) accepts
3.3 V CMOS 10 MHz with ground on pin 12. J13 pin 40 (C18, output)
can remain jumpered to pin 16 (B20, feedback). Verify both the boot
and running images against the wiring before any change.

Run `bash sim.sh` and `../oversample/sim.sh` using the
[board build environment](../../README.md#building-the-image).
Use `bash fit.sh` and check the reported project, build ID and SHA-256
with `python3 -B verify.py PROJECT`. Follow the board's
[volatile load procedure](../../README.md#installation-and-recovery)
for the verified file. Leave flash alone.

## Capture

Compile `read.c` with `cc -O2 -Wall -Wextra -o capture read.c`. Use
the idle, unbound PCI function directory with memory decoding enabled
and bus mastering disabled. Run `/path/to/capture IMAGE_ID MODE BURSTS > raw`
with exclusive access. Restore the original PCI enable count and COMMAND
after the reader exits. Mode 0 drives low, mode 1 forwards pin 38 to J9
without retiming, and modes 2 and 3 generate local 1 µs pulses at 1 kHz
and 1 Hz on both outputs. This pulse generator is independent of the
production PHC scheduler. Ignore transitions during mode changes.
The reader returns to mode 0 on normal exit. If interrupted, run mode 0
with zero bursts to turn off the source.

BAR0 reads at 0 and 0x110–0x11c identify OSA6 and the build. At 4 the
low two bits select the mode, bit 2 requests a burst and bits 8 and 9
report startup and completion. Hold the mode steady before asserting
request. Hold request until readout finishes and wait for completion
to clear after lowering request. Offset 8 addresses a 64-bit word.
Read 12 then 16 for the two halves. Reading the upper half advances
the pointer. Offsets 20 and 24 count J13 reference and feedback rises.

Each burst holds 2048 consecutive 10 ns words, earliest sample in bit
zero. Pulse captures start eight word clocks ahead of the counter wrap.
Use `python3 analyze.py raw` with slow square waves. It groups transitions
up to 32 samples apart and estimates one edge per odd group by preserving
the high count. The nominal 156.25 ps average spacing does not account
for differential bin widths or out-of-order samples. The grouped index
is a diagnostic estimate. Measuring accuracy requires calibration and
independent timing evidence.
