import FuzzCore
import Testing
import TvmmFuzz

/// Failures the package under test is known to have; see "Open findings"
/// in the README. Everything else must hold.
private let known: Set<String> = [
  "advertised-write-size-refused", "advertised-read-size-refused",
]

@Test func seedGuestsAreJudgedFromInitToTheWindow() {
  let engine = FuzzEngine<TvmmFsFuzz>(seed: 1)
  #expect(engine.failures.subtracting(known).isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "bring-up:true:false", "bring-up:true:true", "frame:init:complete", "frame:init:wait",
    "frame:version:complete", "frame:request:complete", "frame:request:wait",
    "frame:request:invalid", "frame:destroy:complete", "frame:one-way-2:complete",
    "frame:one-way-36:complete", "frame:one-way-42:complete", "frame:one-way-2:wait",
    "frame:one-way-36:invalid", "frame:malformed-length:invalid", "frame:malformed-queue:invalid",
    "frame:malformed-no-session:invalid", "frame:malformed-one-way-shape:invalid",
    "frame:setup:complete", "frame:setup:wait", "frame:remove:complete",
    "frame:mapping-unsupported:complete", "frame:mapping-invalid-range:complete",
    "frame:mapping-invalid-overlap:complete", "window-read:mapped", "window-read:unmapped",
    "window-write:mapped", "window-write:read-only", "window-write:unmapped", "limit:write",
    "limit:read",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func hostileGuestsNeverMoveTheDeviceOffItsFramesAndMappings() {
  var engine = FuzzEngine<TvmmFsFuzz>(seed: 0x7476_6673)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 6_000)
  let failures = engine.failures.subtracting(known)
  #expect(failures.isEmpty, "\(failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3)
  where !TvmmFsFuzz.evaluate(input).failures.subtracting(known).isEmpty {
    Issue.record("counterexample \(fuzzHex(input)) -> \(TvmmFsFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
  withKnownIssue("open findings in tvmm") {
    #expect(engine.failures.isDisjoint(with: known))
  }
}
