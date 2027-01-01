import TsSpec
import Lean

/- Run on every invocation, including when Lake reuses TsSpec.olean. -/
open Lean in
run_cmd do
  let modules := (← getEnv).header.moduleNames
  let mut count : Nat := 0
  for path in ← System.FilePath.walkDir "TsSpec" do
    if path.extension != some "lean" then continue
    let name := ((path.withExtension "").components.foldl Name.str .anonymous)
    unless modules.contains name do
      throwError "{path} is outside the TsSpec import graph"
    count := count + 1
  logInfo m!"lean: {count} specification modules imported"
