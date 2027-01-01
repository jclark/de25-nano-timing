---
name: mctc-verification-review
description: Review how de25-nano-timing verifies the functional correctness of its FPGA timestamping clock and Linux PTP driver, including the mctc-review skill. Use for an occasional project-wide assessment of coverage, assumptions and priorities for improving verification. For routine change review use mctc-review.
---

# MCTC verification review

The scope is functional correctness. Can a clock user rely on the reported
timestamps, pulse timing, errors and recovery behaviour? Check how the
proofs, implementation comparisons, tests and manual reviews support those
claims. Cybersecurity assessment is outside the scope of this review.

Inspect the process read-only. Read code, proofs, harnesses, documentation
and Git history. Do not run tests, builds, simulations, proof tools,
generators or board commands. For each defect, explain which
checks could miss it and why.

## Coverage

Start from the promises to a clock user in `README.md`, `doc/how-it-works.md`,
`doc/install.md`, `doc/interface.md`, `doc/sampler.md` and the binding. Include failure
and recovery. Build a compact map of claims to evidence across the project.
Include sampling and event delivery, loss accounting, references and clock
failure, calibration and skew, PHC and cycle arithmetic, cross-timestamps,
periodic output, probe, concurrency and teardown. Derive any additional
claims from the current tree.

For each area identify the production endpoints, strongest applicable
guarantee, conditions, remaining manual check and residual risk. Distinguish
proof of a model, comparison with an implementation, bounded exploration,
selected traces, physical measurements and external contracts. Record where
a claim has no owner. Use `PLAN.md`, `plan/` and `TODO.md` to distinguish
planned work from evidence in place.

Trace high-impact or weakly supported claims end to end. Include a path
that appears well covered. Use the coverage descriptions in `doc/build.md`,
`fpga/lean/{driver,microarchitecture}.md` and `kernel/verify/README.md`
as indexes. Inspect actual definitions, jobs and entry points.

- **Specification and proofs.** Compare user-visible requirements with
  theorem conclusions. Check for vacuous hypotheses, missing error cases,
  hidden premises in structures, circular dependence and incompatible
  assumptions between proofs. Trace safety separately from progress.
  Identify who supplies clock, ordering, lifetime and service bounds.
- **Production correspondence.** Follow a claim from C through MMIO and
  the RTL and back. Inspect the handwritten contracts and substitutions
  in `kernel/verify/`, replay, `fpga/lean/equiv/` and formal harnesses.
  Check which production dimensions, compile options and states survive.
  Look for a shared mistake in the implementation and its expected results.
- **Platform and physical evidence.** Check the boundary between
  `board/de25-nano/ext/`, Tcl, constraints, post-fit checks, board checks and
  `fpga/lean/altera/hps-assumptions.md`. Identify new dependencies, outdated premises and
  observations being treated as guarantees. Send precise manual questions
  to a separate TRM review. Keep vendor research outside this audit.
- **Routine coverage.** Compare `AGENTS.md` and the documented commands
  with what the build, proof and verification scripts actually select and
  reject. Could a new file, parameter, path or warning bypass a check?
  Distinguish a check being available from evidence it is required or used.

## Manual review and priorities

Read [the change review](../mctc-review/SKILL.md) as part of the process.
Use recent substantive changes or historical fixes to assess its scope.
For a representative error, mentally follow the review from the diff
without assuming the reviewer knows the fix. Would it reach the unchanged
counterpart, challenge the premise and obtain evidence independent of the
automated checks? Look for omissions, repeated work and instructions too
broad for frequent use. Account for failures spanning multiple changes.

For each important gap, describe a plausible wrong implementation or
execution and identify exactly which checks and review steps could accept
it and why. Look for contrary evidence before ranking it. Label hypothetical
escapes separately from demonstrated defects.

Report the coverage map concisely, with the deepest inspections and any
limits clear. Rank improvements by consequence, likelihood of escape and
cost. Cite the relevant sources. For each priority give the smallest
effective change, where it belongs, how often it should happen and a
concrete error it would catch. Prefer a durable automated check for a
repeatable comparison. Reserve scarce review time for judgement. Say
which existing work each proposal can reuse or retire.
