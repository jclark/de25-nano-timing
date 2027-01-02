# Tang Mega 138K NEO Dock

Build one production image for the 138C module and a Linux PTP hardware
clock that starts at boot. Start with the functions demonstrated by the
`serial` prototype. Use the DE25-Nano to compare behaviour and document
differences. Choose the input count to suit the Dock and its wiring.

The baseline is a time interval counter. Use the onboard oscillator
for continuous 700 MHz DDR sampling and a common 100 MHz counter.
The PHC uses this local timebase. Treat each external **10 MHz,
3.3 V CMOS square wave** as an independent measurement input.
Expose prescaled rising edges through Linux PTP external timestamps
alongside GPS PPS. External PHC discipline and holdover are separate
future work. Prioritise input measurements over PEROUT, whose main
use is 1 PPS. Continue through the
[hardware options](#hardware-options), [guided skew calibration](#guided-skew-calibration)
and finally [precision](#precision). If a dependency holds up one task,
advance the others and return to it when the dependency clears. Apply
the [merge criteria](#merge-criteria) to the final integrated system.

## Production integration

1. **Linux PCI attachment.** Connect the [PCIe endpoint](../board/tang-mega/README.md)
   to the shared clock driver. For bring-up, verify the loaded image and
   select the PCI address explicitly. The prototype ID is shared and even
   fixtures that drive the inputs can have the same signatures. Validate
   BAR0, both signatures and supported revisions before register writes.
   Model and test MSI masking, posted-write flush and rearming across early
   acknowledgement, bounded service, faults and removal.
2. **Eight-input image.** Use the onboard 50 MHz oscillator to run a
   100 MHz counter and eight input-only J9 lanes at 700 MHz DDR with
   14 bins per tick. Route PEROUT to J13 pin 40. Connect the Gowin controller and
   SerDes to the Gen2 ×1 bridge. Keep the register clock independent of
   the sampler. Check the fit, startup and lane alignment after relock.
3. **10 MHz measurement.** Keep all eight J9 inputs. Add a dedicated
   IDES14 lane on J13 pin 38. Give each oscillator channel a programmable
   prescaler and the same timestamp, bin and skew path as PPS inputs.
   Investigate additional oscillator inputs on accessible pins.
4. **Device capabilities.** Keep default and manually supplied bin tables,
   atomic replacement, readback and software skew correction. Support
   [MCTC 0.2 and 0.3](../doc/interface.md) in the driver. Use 0.2 for
   the image without a skew source. Adapt the simulated 0.3 configuration
   to report the fitted channels and disable automatic calibration in
   CHINFO where the sampler lacks a source. Test both configurations.
5. **System checks.** Exercise both edges on all eight inputs, concurrent
   capture, loss reporting, PHC adjustments, bracketed system offsets,
   cycle reads where available and PEROUT under load. Check Linux 7.4 and
   stock Raspberry Pi 6.18. Isolate compatibility code. Advertise precise
   cross-timestamps only with a working capture provider.
6. **Installation and recovery.** Package the checked image, manifest and
   driver. Identify the running build and restore matching corrections
   before clients start. Test DKMS installation, upgrade, removal and
   recovery. Check pin directions through configuration, reset and
   recovery. Exclude images that drive timestamp inputs from both boot
   and recovery paths.

Pursue a distinct, legitimately assigned PCI identity in parallel. Require
it for automatic binding and the unattended boot checks. Keep explicit
selection available for development while the allocation is open.

## Merge sequence

Keep `tang-mega` as a working prototype for comparison. Start both
refactoring branches from the same current `main`. Each must build, pass
its own tests and be useful if the other takes longer. Merge them in either
order. Production hardware and PCIe work can start on the driver branch's
tip while calibration is being refactored. Review the production diff
against the driver refactor until it lands. Integrate both refactors
before adding the Dock to the calibration program.

| Branch and PR | Scope | Evidence for review |
|---|---|---|
| `mctc-driver-refactor` | Separate the common clock and platform attachment, including module packaging and verification | Existing platform behaviour, capture and user interfaces preserved |
| `mctc-calibration-refactor` | Separate board descriptions, drawings, measurement sources and event readers in `calibrate/` | Existing workflow and files preserved, a second simulated layout exercises the abstractions |
| `tang-mega-138k` | PCIe support, Gowin hardware, Dock calibration, installation and board documentation | One reproducible image, system checks, both event readers and measured performance |

Keep new hardware behaviour, PCI attachment and kernel backports out of
the two refactors. Prototype experiments can proceed independently. Port
the useful changes in reviewable commits with their proofs and tests.
Compare the result with the prototype for omissions. Leave failed fits,
the four-phase Tang sampler and images that drive the input pins out of
the production build. Preserve the shared four-bin decoder tests.

## Linux driver refactor

Keep `ptp_jclark_mctc` as the platform module so existing module options
and reload commands continue to work. Add `ptp_jclark_mctc_core` as its
dependency. The later PCI module will depend on the same core. Pass
per-device options at registration. Avoid global state shared by cards.

- The attachment owns resource discovery, mapping, IRQ number and optional
  capture provider. Keep device tree, Agilex SMTG and its dependencies in
  the platform module. The PCI module will own BARs, vectors and MSI control.
- The core owns register discovery, clock setup, PHC registration, event
  delivery, calibration, IRQ service and shutdown. Request the IRQ after
  registering the PHC. Quiesce work and interrupts before releasing the
  clock, callbacks, mappings or attachment resources.
- Keep optional interrupt masking and rearming separate from optional
  cross-timestamp capture. The former runs under the IRQ lock. A capture
  may sleep and returns a validated device tick and corresponding system
  counter reading. Keep mapping retries and conversion in the core.
  A future PCIe PTM provider can own multiple exchanges and their history.
  Defer PTM itself. Test capture present and absent independently of IRQ type.

Update Kbuild, DKMS, package checks, C function inventories, host shims
and replay together. Exercise module ownership with open PHC descriptors,
probe failure at each acquisition, unbind during service and reload with
existing options. Check the platform alias, sysfs paths and device link.
Leave board RTL, constraints and device tree alone.

## Calibration program refactor

Keep one [calibration program](../calibrate/README.md), one session and
one set of estimators. A board determines the wiring. The running kernel
and device capabilities determine how to read events. A Tang with a
fractional PTP kernel must be able to use the same reader as a platform
device.

| Component | Responsibility |
|---|---|
| Board description | Input list, internal reference, available sources, connector geometry, artwork, landmarks, jumper routes and prompts |
| Device discovery | Match PHC, parent device and image identity. Read channel capabilities, tick period and bin tables. Check them against the board description |
| Source control | Start, verify and release the selected calibration signal. Keep Ethernet PHC details local to that source |
| Event reader | Reserve and release capture, return channel and full-precision time, report faults and losses |
| Session and analysis | Detect the jumper, pair edges, check phase coverage, measure drift, calculate corrections and save results |
| Web UI | Draw the selected board and each move, show available inputs, progress, problems and results |

Extract the existing board first. Remove assumptions about JP1 and JP2,
16 inputs, channel 20, a 2.5 ns tick and the platform device path from
shared Python and JavaScript. Allow board-specific illustrations where
the geometry differs. Keep the CLI, dry run, privilege drop, busy-channel
handling, recovery and existing calibration files working. Test a second
simulated board with different headers, channel numbering and tick rate.
Check the full browser workflow, including rotation, wrong pins, skipped
inputs, retry, cancellation and reload.

## NEO Dock and FPGA modules

The 138K and 60K modules plug into the same NEO Dock. Describe the Dock
once, including its drawing, connector positions, pin numbers and shared
nets. Share the MCTC register interface and PCI driver. Keep the same
user wiring wherever possible.

The FPGA functions available on a given net can differ. Verify sampler
routing and reset wiring for each module.
Map functions to Dock pins using the fitted module and running image.
Use discovered capabilities for channel counts, clock rate and bin tables.
Keep FPGA part, pin constraints, PLL and clock gating in the hardware
target. Each target needs its own fit and physical qualification. Keep
calibration data specific to the physical board, image and signal path.
Qualify the 138K first. A future 60K port should add only the differences.

## Merge criteria

Model new behaviour in Lean before implementing it. Update the RTL
comparisons, formal properties, simulations, C checks and replay alongside
each change. Run the applicable checks and correctness review before board
tests. Review the combined verification coverage again at the final tip.

- **Refactors.** Compare with `main` independently. Exercise the existing
  driver contracts and calibration tests, including old calibration files.
  Check the combined result when the Dock calibration work starts.
- **Hardware and driver.** Keep the delivery bound in the Lean model
  dependent on the channel count. Check reported capabilities and bin
  widths against the fitted design. Exercise the real bridge before and
  after synthesis, stopped counters, malformed accesses, concurrent edges,
  FIFO saturation, MSI races and removal. Check a clean fit, pin directions,
  clocks, reset release and crossings. Identify paths outside vendor timing
  coverage and test their assumptions on hardware.
- **Installation and recovery.** Check cold boot, reboot, automatic
  binding and stable device naming on the onboard clock. Exercise repeated
  binding, interrupted table updates and restoration of service.
  Verify time and rate adjustment, offsets and PEROUT under load on the
  installed system.
- **Physical measurements.** Use an independent split signal on the
  production inputs, interchange cables, check all pairs and both edges,
  and measure PEROUT externally. Train and validate on separate data.
  Repeat after cold start and relock. Test fixtures with empty headers
  cannot establish external accuracy.
- **10 MHz measurement.** Verify rising-edge counts and the original
  edge timestamps at 1 Hz and 1 kHz against known stimulus. Compare
  divided events with simultaneous GPS PPS and, where fitted, a second
  oscillator. Measure phase drift and account for local clock error
  over the interval being compared. Check independent rates, FIFO
  saturation, loss reporting and divider restart. Removing or returning
  a signal must leave the local PHC and other channels running.
- **Review material.** Publish build, wiring, installation, calibration,
  recovery and verification instructions with the implementation. Keep
  run logs and machine details outside the repository. Summarise measured
  performance, outstanding limitations and reproducible checks in the PR.

## Hardware options

Investigate each option after bringing up the eight-input system.
Implement and qualify the improvements that the hardware and wiring
support. Document the evidence and trade-offs for each decision.

- **Input prescalers.** Use the [capture contract](../doc/interface.md#capturing-events)
  and the existing 24-bit divider. With rising edges enabled, keep the
  first edge and every Nth edge thereafter. Use N = 10,000,000 for 1 Hz
  or 10,000 for 1 kHz. Program DIV = N − 1 while idle. The selected
  timestamps share the local counter with all other channels. Their
  phase starts with capture enable and need not align to a GPS second.

  Keep NREF = 0. Use DIVMASK to identify programmable dividers. Extend
  Linux configuration and readback for independent measurement channels
  without requiring REFINFO or clock selection. Preserve the existing
  platform driver's reference behaviour. Check for missed or spurious
  edges before prescaling as well as losses after selection.
- **Automatic bin calibration.** Establish whether an asynchronous source
  can reach each physical IDES14 sampler with its pad remaining input-only.
  The simulated switch alone cannot establish that. If external wiring
  is necessary, document it and require explicit setup. Enable probe-time
  calibration only with an unattended path. Check on-demand measurement,
  uninterrupted capture on other inputs and preservation of software skew.
- **Additional inputs.** Use the fitted connectors on the 31005 Dock.
  J14 is unpopulated and shares signals with J9 and J8. J8 also shares camera
  signals. Count independent, accessible signals with suitable ground
  returns after reserving PEROUT and any reference or calibration pins.
  Expand beyond eight only for a useful wiring arrangement that passes
  routing, clock and simultaneous capture checks. The 16 simulated lanes
  exercise the design at scale and set no minimum for the board.
- **PMOD inputs.** Use pins 5, 7, 9 and 11 in the row farther from
  the PCB on each socket. This lets the Tang Mega 138K and Tang Primer
  25K share one four-SMA daughterboard. The Primer can use five
  OSIDES64 inputs across its three sockets with this pinout.

  | Socket | Pin 5 | Pin 7 | Pin 9 | Pin 11 |
  |---|---|---|---|---|
  | J8 | EXTS 0 · AA19 | EXTS 1 · AA20 | EXTS 2 · AB21 | EXTS 3 · Y21 |
  | J9 | EXTS 4 · R18 | EXTS 5 · P16 | EXTS 6 · T21 | EXTS 7 · P19 |

  Use OSIDES64 on channels 0, 1, 5 and 6 and IDES8 on channels
  2, 3, 4 and 7. Defer carry-chain interpolation.

  For the [mixed image](../board/tang-mega/osides/README.md#wiring),
  verify the channel number with a pulse on each pin. The early
  loopback experiment drove J9 pin 5.
- **J13 timing.** For the eight-input PMOD design, use the first four
  even pins. With PCIe contacts down and switches on the right, start
  at the bottom right corner and count left. Leave pin 10 free.

  | J13 pin | FPGA pad | Function |
  |---|---|---|
  | 2 | E13 | PEROUT |
  | 4 | C14 | Calibration output with channel 10 feedback |
  | 6 | C13 | 10 MHz A, prescaled EXTS 8 |
  | 8 | A13 | 10 MHz B, prescaled EXTS 9 |
  | 12 | — | Ground, opposite 5 V on pin 11 |

  Retain 700 MHz IDES14 sampling for both inputs and the calibration
  feedback. The default 14-bin image retains the old J13 map.
  Check all pin directions against the running and boot images before
  rewiring.

  The divided signal starts at an arbitrary phase relative to GPS PPS.
  A constant offset between the two sampling clocks cancels in a drift
  measurement. Verify that each timestamp uses the correct PHC tick,
  that the offset stays stable during capture and that loss of lock
  breaks the measurement interval. Check the relative delay after
  relock before reusing calibration across banks.

## Guided skew calibration

Qualify a dedicated output on J13 and an internal copy of the same
edge on the last channel. Guide the jumper to the J8 and J9 sockets and
any fitted measurement inputs. Leave J14 out of the jumper path. Use MCTC 0.3
with the skew source advertised. Compare asynchronous sources, check
phase coverage, bias and drift across restarts and keep PEROUT available.
Add the Dock drawing, jumper guidance, correction save, restore and
readback to the shared program. Test both readers before shipping it.

### Measurement backends

1. **Fractional PTP.** Extract the generic reader in the calibration
   refactor. Request fractional external timestamps through the PTP core.
   Combine whole nanoseconds and the signed residual in integer Q32 units.
   Discover the selected PHC's parent instead of assuming a platform path.
2. **PCI sysfs.** Add the second reader for the Dock workflow. On a stock kernel
   use the PCI function's `resource0` to read the MCTC FIFO tick and
   calibrated Q16 fraction. The existing `skew` and `bin_centers` attributes
   configure corrections and supply no event stream. Never estimate
   fractions from rounded PTP events.

Prefer fractional PTP when available. Make PCI access an explicit offline
operation. Establish exclusive ownership before touching BAR0, prevent
automatic rebinding during capture and verify device and image identity
before writing. Use a small native helper for ordered 32-bit access.
Keep MSI masked. Read EVT once, both tick words for a valid event, then
STATUS under the same ownership. Reject faulty or incomplete samples.
Disable both edges and wait for IDLE before releasing the skew source.
Restore the previous binding on exit. Test interruption and recovery.
Rebinding starts a new PHC epoch and can reset bin tables.
Check the active tables, restore any required saved tables and apply
skew through the bound driver's sysfs attributes.
Verify readback before resuming clients.

Define a common time scale for each run. Account for rate adjustment,
active bin tables and skew already applied by the driver. Raw FIFO
readings precede software skew correction. Compare both readers on known
vectors for unequal bin widths, signed residuals, wrap and nonzero skew.
Require agreement within the conversion rounding bound. Use independent
measurements on hardware to check the resulting corrections.

## Precision

Optimise precision last. Use the qualified 700 MHz design as the
baseline. Its 714 ps nominal sample spacing and 10 ns PEROUT grid
describe hardware granularity. Measure actual time differences and
output timing independently.

Compare faster legal IDES14 rates, calibrated parallel delay paths and
fine interpolation of the original edge. Check pin routing, full tick
coverage, boundary handling and calibration after reset. Account for
non-integer counter frequencies in time conversion. Measure 1 PPS output timing, pulse width,
cancellation and startup. Defer finer PEROUT placement until input
measurement is qualified.

Use the same stimulus at varied relative delays and separate calibration
and validation runs. Compare fixed bias, worst pair RMS, tails, drift,
missed events and sustainable rate. Include the widest bin and jitter
over temperature. Record the trade-offs before changing the design.
