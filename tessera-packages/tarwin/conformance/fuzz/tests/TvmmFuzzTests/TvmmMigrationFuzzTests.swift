import FuzzCore
import Testing
@testable import TvmmFuzz

@Test func seedMigrationsAreJudgedAtBothEnds() {
  let engine = FuzzEngine<TvmmMigrationFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record(
      "counterexample \(fuzzHex(input)) -> \(TvmmMigrationFuzz.evaluate(input).failures.sorted())")
  }
  // Both streams finished over every transport; frames refused for each
  // thing the wire and the receivers forbid; envelopes that are forged,
  // transplanted, cut short; sources that complete, fail and are refused.
  for edge in [
    "end:memory:true:state:true", "memory:run:true:true", "memory:run:true:false",
    "memory:run:false:false", "memory:finish:true:true", "memory:finish:false:false",
    "memory-wire:sound", "memory-wire:short", "memory-wire:trailing", "memory-wire:magic",
    "memory-wire:version", "memory-wire:reserved", "memory-wire:page-shift",
    "memory-wire:last-sequence", "memory-wire:empty-run", "memory-wire:run-over-limit",
    "memory-wire:length-differs", "memory-wire:kind", "memory-wire:finish-carries",
    "memory-envelope:sound", "memory-envelope:tag", "memory-envelope:stream",
    "memory-envelope:direction", "memory-envelope:transplanted", "memory-envelope:inner",
    "memory-envelope:short", "memory-envelope:true:true", "memory-envelope:true:false",
    "memory-envelope:false:false",
    "state:1:true:true", "state:1:true:false", "state:1:false:false", "state:2:true:true",
    "state:2:false:false", "state:3:true:true", "state:3:true:false", "state:3:false:false",
    "state-wire:sound", "state-wire:short", "state-wire:trailing", "state-wire:cpu-index",
    "state-wire:device-index", "state-wire:empty-cpu", "state-wire:payload-over-limit",
    "state-wire:finish-carries", "state-wire:reserved", "state-wire:kind",
    "state-envelope:sound", "state-envelope:tag", "state-envelope:stream",
    "state-envelope:transplanted", "state-envelope:true:true",
    "source:dirty:sound:true:3", "source:dirty:sound:true:0", "source:dirty:sound:false:1",
    "source:dirty:unsound:false:0", "source:whole:sound:true:2", "source:whole:sound:false:1",
    "source:whole:sound:false:0", "source:state:true:3", "source:state:false:0",
    "source:state:false:1", "bitmap:unsound", "bitmap:runs:1", "bitmap:runs:3",
    "seal:1:1", "seal:2:1", "seal:1:2", "seal:2:2", "budget",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
}

@Test func hostilePeersNeverMoveTheDestinationOffTheStream() {
  var engine = FuzzEngine<TvmmMigrationFuzz>(seed: 0x6d69_6772)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 1_500)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3) {
    Issue.record(
      "counterexample \(fuzzHex(input)) -> \(TvmmMigrationFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
}

/// The harness's own digest and tag against the worked examples of the
/// texts they come from, so that a tag it calls sound is one.
@Test func referenceTagsAgreeWithThePublishedExamples() {
  // FIPS 180-4 examples "abc" and the 448-bit message; RFC 4231 cases 2, 6.
  #expect(
    fuzzHex(ReferenceSHA256.hash(Array("abc".utf8)))
      == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  #expect(
    fuzzHex(
      ReferenceSHA256.hash(
        Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)))
      == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
  #expect(
    fuzzHex(
      referenceHMAC(key: Array("Jefe".utf8), [Array("what do ya want ".utf8), Array("for nothing?".utf8)]))
      == "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
  #expect(
    fuzzHex(
      referenceHMAC(
        key: [UInt8](repeating: 0xaa, count: 131),
        [Array("Test Using Larger Than Block-Size Key - Hash Key First".utf8)]))
      == "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54")
}
