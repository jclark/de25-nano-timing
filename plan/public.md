# Making the repository public

Publish the working four-phase MCTC with its [register interface](../interface.md),
portable Linux driver and a worked example of verification across the
hardware and software boundary. Preserve the existing history.

## Before publication

- Check the factored core and driver together on a board, including
  [reset and recovery](../TODO.md#register-interface).
- Demonstrate [fractional external timestamps](subnanosecond.md#fractional-external-timestamps)
  with the patched kernel and a userspace application. This is the use
  case for proposing fractional timestamp support upstream.
- Review the [event example](archive/external-timestamps.md#two-events)
  alongside the [proofs and implementation checks](../build.md#comparing-implementations).
  Make clear what each check establishes and what it assumes.
- Review the [README](../README.md), wiring, installation and build guides
  from the perspective of someone starting with a bare board. Explain
  both uses, as a PTP hardware clock and as a time interval counter.
- Check every file and the whole history for private details.

Skew characterisation, faster samplers, further proofs, a second FPGA
implementation and upstream submission can follow publication.
