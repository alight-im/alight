import FuzzCore
import Testing
import TvmmFuzz

/// Defects of the virtual TPM and its window the harness has found and
/// their owner has not fixed (README, open findings).
private let knownTpmFindings: Set<String> = [
  "startup-without-reset", "pcr-read-beyond-digest-list", "random-beyond-digest",
  "unwritten-index-read", "nv-buffer-limit-exceeded", "fifo-command-bytes-lost",
  "fifo-aborted-bytes-kept",
]

@Test func seedGuestsAreAnsweredAsTheTpmLibrarySays() {
  let engine = FuzzEngine<TvmmTpmFuzz>(seed: 1)
  let unknown = engine.failures.subtracting(knownTpmFindings)
  #expect(unknown.isEmpty, "\(unknown.sorted())")
  // The boot chain's commands performed; commands refused before startup,
  // for their header, their parameters, their authorization, the PCR or
  // index they name, the lock on it, the range they ask for and the
  // entropy the host did not have; commands outside the profile.
  for edge in [
    "startup:done", "self-test:done", "extend:done", "pcr-read:done", "pcr-read:many:done",
    "random:done", "random:none:done", "capability:0:done", "capability:2:done",
    "capability:5:done", "capability:6:done", "nv-public:done", "nv-read:done",
    "nv-write:done", "nv-increment:done", "shutdown:done",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
  for refusal in [
    "before-startup", "header", "startup:malformed", "startup:resume", "shutdown:malformed",
    "self-test:malformed", "extend:malformed", "extend:no-pcr", "extend:locality",
    "extend:password", "extend:nothing", "extend:digests", "pcr-read:malformed",
    "pcr-read:nothing", "pcr-read:selection", "random:malformed", "random:no-entropy",
    "capability:other", "capability:malformed", "nv-public:malformed", "nv-public:no-index",
    "nv-read:malformed", "nv-read:no-index", "nv-read:unauthorized", "nv-read:locked",
    "nv-read:range", "nv-read:nothing", "nv-write:malformed", "nv-write:no-index",
    "nv-write:unauthorized", "nv-write:counter", "nv-write:locked", "nv-write:range",
    "nv-write:part", "nv-write:nothing", "nv-increment:malformed", "nv-increment:no-index",
    "nv-increment:unauthorized", "nv-increment:ordinary", "unsupported",
  ] {
    #expect(
      engine.knownEdges.contains { $0.hasPrefix("\(refusal):refused:") }, "\(refusal)")
  }
}

@Test func seedGuestsGetThroughTheWindowWhatTheTpmAnswered() {
  let engine = FuzzEngine<TvmmTpmFuzz>(seed: 2)
  // Commands executed and their responses read whole and in part;
  // commands and responses abandoned; GO on what is not a command; the
  // locality given up mid-command; the transport detached.
  for edge in [
    "mode:window", "window:executed", "window:read", "window:read-all", "window:go-ignored",
    "window:aborted-reception", "window:aborted-completion", "window:relinquished-busy",
    "window:detached",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func hostileGuestsNeverMoveTheTpmOffWhatTheLibraryAllows() {
  var engine = FuzzEngine<TvmmTpmFuzz>(seed: 0x7470_6d32)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 6_000)
  let unknown = engine.failures.subtracting(knownTpmFindings)
  #expect(unknown.isEmpty, "\(unknown.sorted())")
  for input in engine.counterexampleInputs {
    let failures = TvmmTpmFuzz.evaluate(input).failures.subtracting(knownTpmFindings)
    if !failures.isEmpty {
      Issue.record("counterexample \(fuzzHex(input)) -> \(failures.sorted())")
      break
    }
  }
  #expect(engine.corpusEntryCount > seeded)
  withKnownIssue("a TPM restarted by its guest, answers beyond its stated limits, lost commands") {
    #expect(engine.failures.isDisjoint(with: knownTpmFindings))
  }
}
