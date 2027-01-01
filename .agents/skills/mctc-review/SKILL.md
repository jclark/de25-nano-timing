---
name: mctc-review
description: Review an MCTC change for correctness problems that could escape automated verification. Check that all affected verification code is current. Trace the affected production paths across driver C, RTL and Lean assumptions using only this repository. Use for a diff, commit, branch or named operation in de25-nano-timing. For a project-wide review of the verification process use mctc-verification-review.
---

# MCTC change review

Review correctness only. Work read-only from this repository's tracked
files, the changes under review and locally available Git history.
Do not fetch anything, follow external links, consult other checkouts or
rely on installed kernel sources, private notes, generated files or build
outputs. Do not run tests, builds, simulations, proof tools, generators
or board commands. Leave style, refactoring and process improvements out.

Use the requested scope. Otherwise inspect staged and unstaged changes against
HEAD and relevant untracked source files. On a clean tree use the latest commit
(against its first parent for a merge). For a branch use the merge base with
the requested base or local main. State the comparison. A named operation
can be reviewed without a diff. Read both ends of each changed interaction,
including unchanged callers and consumers. If a premise changes, trace
each use of the old premise even when the change is confined to prose.
For a branch or release range, check how the changes work together at
the tip. Keep the review to the affected behaviours.

## Verification updates

For every change, check that all affected verification code still matches
the design and exercises the changed behaviour. Start from the diff,
including additions, deletions and changes to verification itself. Search
the whole repository for old and new names, numeric encodings and indirect
dependencies. Follow the behaviour into unchanged files too.

- In `fpga/lean/`, follow the model through theorem statements, assumptions,
  composition, proof audits, exports and RTL mappings in `equiv/`.
- In `fpga/formal/` and `fpga/sim/`, check harness assumptions, assertions,
  covers, parameters, stimulus, scoreboards and replay expectations.
- In `kernel/verify/` and `kernel/test/`, check C contracts, shims, fault
  injection, arithmetic references, function inventories and variants.
- For physical changes, check constraints, `board/de25-nano/check.py` and the timing
  extraction scripts used by `board/de25-nano/build.sh`.

Follow imports, generators and runners to confirm the relevant checks are
still selected and reach the changed path. For each affected check, verify
the update or explain why its existing scope still suffices. Ask whether
reverting the behaviour or breaking a new error path would be detected.
Look for missing checks, stale expectations and weakened assertions even
when the implementation is correct.

## Evidence

For each affected behaviour, state privately what a caller or pin must observe,
including failure. Start from the relevant contract in `doc/interface.md`,
`doc/sampler.md`, `kernel/binding/` or the callback contract in `kernel/verify/README.md`. Derive the production behaviour
independently before using a model as an explanation.

Use `fpga/lean/driver.md`, `fpga/lean/microarchitecture.md` and
`kernel/verify/README.md` to locate the relevant theorem, harness or comparison.
Read its actual statement, inputs, substitutions and assertions. Identify the
first step the evidence leaves to the reviewer. Spend time there. Skip a
covered detail only if the property, premises, implementation mapping and
configuration still apply. A changed checker can weaken a guarantee even
when production code is unchanged.

Follow the applicable paths together for the same operation.

- **Driver and device.** Trace the actual accesses in `kernel/driver/` through
  `fpga/src/ts_axi_lite_regs.sv`, `ts.sv`, `ts_raw.sv` and the owning block.
  At each acceptance compare byte address, strobes, encoded fields, old and
  new state, side effects and response with what C consumes. Distinguish
  issue, acceptance, reply and completion. Try a stall, concurrent device
  update or error at the point where the driver relies on ordering.
- **Model assumptions.** Read the relevant `fpga/lean/TsSpec/` definitions,
  theorem parameters, structure fields and background transitions. Find
  where production establishes each material premise and preserves it until
  use. Check that one result supplies the next result's inputs for the same
  event, epoch and configuration. Try to construct a legal execution excluded
  by the model, or a wrong result still allowed by the conclusion.
- **Implementation details.** For arithmetic, follow units, signedness,
  intermediate widths, rounding and rejection through C and RTL. For shared
  state, follow lock release, IRQ, worker, timeout and teardown paths as
  relevant. For clocked logic, compare reset, simultaneous edges, stopped
  clocks and crossing assumptions with the actual wiring and constraints.
  Check production parameters in `board/de25-nano/ext/logic.svh` against the specific
  instances in `fpga/lean/equiv/` and `fpga/formal/`. Look for a boundary
  case lost in a reduced instance or a stub in `kernel/verify/`.

After a timeout or failure, follow the next user of each shared resource.
Try another channel or callback as well as a retry. Check what remains
busy, what can still complete and who can observe that completion.
For example, a calibration timeout can release the software reservation
while hardware still masks writes. Check both an immediate enable on that
channel and the next channel's use of the same calibration engine during
probe. Trace the actual mask or table change through to the caller's result.

Use `fpga/lean/altera/hps-assumptions.md` for HPS behaviour and the contracts in
`fpga/lean/driver.md` for Linux behaviour. Treat these as premises.
If the change needs a new or stronger external guarantee, state the
missing premise and its effect, then continue the review locally.
Leave comparison with the TRM or upstream source to a separate review.

## Findings

Lead with defects in order of impact. Give file and line references on both
sides, the shortest reachable sequence, required and actual outcomes, and
why the existing check would miss it. Distinguish regressions from pre-existing
issues. Before reporting, try to rule out the sequence using real guards,
ordering and the caller's contract.

Report missing or stale verification updates as findings in their own
right, even if there is no production defect. Cite the changed behaviour,
the affected check or missing case, and a concrete error that could escape.
If none are missing, briefly name the verification paths inspected and
why unchanged checks still apply.

Report unresolved assumptions separately only when they could affect this
change. Identify the missing evidence and consequence. A narrower proof
alone is not a bug. If no defect survives, say so. End with a short account
of the paths and assumptions examined and any material limit on the review.
Keep the report proportional to the change.
