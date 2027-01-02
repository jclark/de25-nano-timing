# Tang Mega 138K NEO Dock

The goal is one production FPGA image for the 138C module on the NEO
Dock, a Linux PHC that appears at boot and a guided calibration procedure
that works on a stock Raspberry Pi kernel. Use the DE25-Nano's MCTC
functions as the baseline.
Look for better precision, more usable channels and simpler calibration
before fixing the pinout and the register interface.

## Merge sequence

Keep `tang-mega` as a working prototype for comparison. Start both
refactoring branches from the same current `main`. Each must build, pass
its own tests and be useful if the other takes longer. Merge them in either
order. Production hardware and PCIe work can start on the driver branch's
tip while calibration is being refactored. Integrate both refactors before
adding the Dock to the calibration program and review the final production
diff against the merged base.

| Branch and PR | Scope | Evidence for review |
|---|---|---|
| `mctc-driver-refactor` | Separate the common clock and platform attachment, including module packaging and verification | Existing platform behaviour, capture and user interfaces preserved |
| `mctc-calibration-refactor` | Separate board descriptions, drawings, measurement sources and event readers in `calibrate/` | Existing workflow and files preserved, a second simulated layout exercises the abstractions |
| `tang-mega-138k` | PCIe support, Gowin hardware, Tang calibration, installation and board documentation | One reproducible image, both event readers and the hardware checks below |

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

### Measurement backends

1. **Fractional PTP.** Extract the generic reader in the calibration
   refactor. Request fractional external timestamps through the PTP core.
   Combine whole nanoseconds and the signed residual in integer Q32 units.
   Discover the selected PHC's parent instead of assuming a platform path.
2. **PCI sysfs.** Add the second reader with PCI support. On a stock kernel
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
Rebinding starts a new PHC epoch and restores default bin tables before
automatic calibration. Check the active tables, restore any required
saved tables and apply skew through the bound driver's sysfs attributes.
Verify readback before resuming clients.

Define a common time scale for each run. Account for rate adjustment,
active bin tables and skew already applied by the driver. Raw FIFO
readings precede software skew correction. Compare both readers on known
vectors for unequal bin widths, signed residuals, wrap and nonzero skew.
Require agreement within the conversion rounding bound. Use independent
measurements on hardware to check the resulting corrections.

## NEO Dock and FPGA modules

The 138K and 60K modules plug into the same NEO Dock. Describe the Dock
once, including its drawing, connector positions, pin numbers and shared
nets. Use one MCTC register interface, PCI driver, calibration UI and
pair of event readers. Keep the same user wiring wherever possible.

The FPGA functions available on a given net can differ. For example,
the candidate direct PLL inputs are J13 pin 38 (E19) on the 138K and
pin 26 (D14) on the 60K. Check D14 against the reset wiring before use.
Map functions to Dock pins using the fitted module and running image.
Use discovered capabilities for channel counts, clock rate and bin tables.
Keep FPGA part, pin constraints, PLL and clock gating in the hardware
target. Each target needs its own fit and physical qualification. Keep
calibration data specific to the physical board, image and signal path.
Qualify the 138K first. A future 60K port should add only the differences.

## Hardware investigations

Resolve these questions before committing to a production layout. Compare
against the 700 MHz IDES14 design with a 100 MHz counter and 14 bins.
Its 714 ps nominal spacing describes the sampler. Measure the error in
an actual time difference separately.

| Question | Experiment and decision |
|---|---|
| Input capacity | Keep all eight J9 inputs. Fit a second bank on J8 and check camera and J14 conflicts, clock reach, grounding and simultaneous capture. Aim for at least 16 usable inputs and assess further expansion with reference, calibration and PEROUT pins reserved. |
| Precision | Compare faster legal IDES14 rates, calibrated parallel delay paths and fine interpolation of the original input edge. Check whether the pin can feed both paths. Require coverage over the full tick, unambiguous boundary handling and stable calibration after reset. Account for any non-integer counter frequency in time conversion. |
| Output timing | Measure PEROUT quantisation on the 10 ns grid. Evaluate a serial output stage for finer edge placement. Check pulse width, cancellation and startup at every phase. |
| Bin calibration | Establish whether a known asynchronous source can exercise each real input sampler with the pad remaining input-only. Test safe internal paths first. If a jumper or external distribution is needed, automate acquisition and validation and document the remaining difference from unattended calibration. |
| Skew calibration | Route a dedicated calibration output and capture the same edge on an internal channel. Compare a divided independent oscillator with other available asynchronous sources. Check phase coverage, bias and drift across repeated starts. Keep PEROUT available. |
| References | Investigate locking to a conventional 10 MHz input within PLL limits, including conditioning if necessary. Check loss of the original source even if a multiplier free-runs. Evaluate additional references and timestamp each independently of the selected counter source. |

Rank designs using independent runs at varied relative delays. Compare
fixed bias, worst pair RMS, tails, drift, missed events and sustainable
rate on the same stimulus. Include the widest bin and jitter over
temperature. Adopt demonstrated improvements and record the trade-offs.
For each shortfall against the baseline, give the evidence, alternatives
and remaining work before claiming parity.

## Production integration

1. **Device contract.** Allocate separate channel numbers for PPS inputs,
   divided references and the internal calibration copy. Make the last
   channel internal and use it for the skew source. Use
   [MCTC 0.3](../doc/interface.md) for the skew source. Remove the
   prototype PCI check that accepts only 0.2. Reconcile the live identity,
   supported versions and capabilities across hardware, proofs, driver,
   installer and calibration software.
2. **Clock control.** Start on the onboard oscillator. Use `clock` and
   `ref_rate` at probe, with presence measurement, lock qualification,
   bounded fallback and an independent PCIe register clock. Preserve the
   distinction between fitted oscillators and removable references.
   A 24-bit divider cannot take 50 MHz down to 1 Hz directly. Resolve
   the reference measurement rate and divider range together. Recheck
   sampler alignment after every switch. Invalidate time on loss of lock.
3. **Sampling and calibration.** Integrate the chosen sampler, both
   polarities, missed-event accounting, periodic output and calibration
   in one build. Restore automatic bin measurement at probe and on
   request. Preserve defaults, atomic replacement, readback and skew
   across recalibration. Verify that unrelated channels continue during
   calibration. Provide the Dock drawing, jumper guidance and correction
   save, restore and readback on both kernel types.
4. **PCIe and Linux.** Establish a legitimate, distinguishable PCI
   identity for automatic binding. Exclude the demo, diagnostics and
   fixtures. Validate the BAR and both signatures before MMIO writes.
   Implement MSI mask, posted-write flush and rearm across early ACK,
   bounded service, faults and removal. Keep 6.18 compatibility isolated
   and check it against 7.4. Support PHC adjustments, cycle reads where
   available and bracketed system offsets. Advertise precise
   cross-timestamps only with a working capture provider.
5. **Installation.** Package the checked image, manifest, driver and
   calibration program. Make the running build identifiable after boot.
   Test DKMS installation, upgrade, removal, automatic binding and stable
   device naming. Restore matching calibration before consumers start.
   Provide a persistent boot and recovery procedure. Check pin directions
   through configuration, reset and recovery. Exclude images that drive
   timestamp inputs from both normal and recovery boot paths.

## Merge criteria

Model new behaviour in Lean before implementing it. Update the RTL
comparisons, formal properties, simulations, C checks and replay alongside
each change. Run the applicable checks and correctness review before board
tests. Review the combined verification coverage again at the final tip.

- **Refactors.** Compare with `main` independently. Exercise the existing
  driver contracts and calibration tests, including old calibration files.
  Verify the combined result before testing the complete system.
- **Hardware and driver.** Replace the prototype's fixed eight-channel
  description and ten-step delivery bound in the Lean model. Derive the
  bound from the production channel count. Check reported capabilities
  and bin widths against the fitted design. Exercise the real bridge before and
  after synthesis, stopped counters, malformed accesses, concurrent edges,
  FIFO saturation, MSI races and removal. Check a clean fit, pin directions,
  clocks, reset release and crossings. Identify paths outside vendor timing
  coverage and test their assumptions on hardware.
- **Installation and recovery.** Boot from power off and reboot with and
  without an external reference. Exercise loss and return of the reference,
  repeated binding, interrupted calibration and restoration of service.
  Verify time and rate adjustment, offsets and PEROUT under load on the
  installed system.
- **Physical measurements.** Use an independent split signal on the
  production inputs, interchange cables, check all pairs and both edges,
  and measure PEROUT externally. Train and validate on separate data.
  Repeat after cold start and relock. Test fixtures with empty headers
  cannot establish external accuracy.
- **Review material.** Publish build, wiring, installation, calibration,
  recovery and verification instructions with the implementation. Keep
  run logs and machine details outside the repository. Summarise measured
  performance, outstanding limitations and reproducible checks in the PR.
