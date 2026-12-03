import FuzzCore
import Testing

/// A target with a planted defect: inputs whose first two bytes are 0xde 0xad
/// violate its property. The engine must find it from an innocent seed.
private enum Planted: FuzzTarget {
  static let name = "planted"
  static let surface = "test"
  static let failureVocabulary = ["planted-defect"]
  static let maximumInputBytes = 8
  static func seeds() -> [[UInt8]] { [[0, 0, 0, 0]] }
  static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: input.isEmpty ? "empty" : "bytes")
    if let first = input.first {
      result.edge("first:\(first >> 4)")
      if first == 0xde { result.edge("first-matched") }
    }
    if input.count >= 2, input[0] == 0xde {
      result.edge("second:\(input[1] >> 4)")
      if input[1] == 0xad { result.fail("planted-defect") }
    }
    return result
  }
}

private enum Sound: FuzzTarget {
  static let name = "sound"
  static let surface = "test"
  static let failureVocabulary: [String] = []
  static let maximumInputBytes = 16
  static func seeds() -> [[UInt8]] { [[1, 2, 3]] }
  static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "ok")
    result.edge("length:\(input.count)")
    return result
  }
}

@Test func coverageGuidanceFindsAPlantedDefectAndRetainsItsInput() {
  var engine = FuzzEngine<Planted>(seed: 7)
  engine.run(iterations: 200_000)
  #expect(engine.counterexamples > 0)
  #expect(engine.failures == ["planted-defect"])
  #expect(!engine.healthy)
  let retained = engine.counterexampleInputs
  #expect(!retained.isEmpty && retained.count <= FuzzEngine<Planted>.retainedCounterexamples)
  for input in retained {
    #expect(Planted.evaluate(input).failures == ["planted-defect"])
  }
}

@Test func aRunIsAPureFunctionOfItsSeed() {
  var first = FuzzEngine<Planted>(seed: 99)
  var second = FuzzEngine<Planted>(seed: 99)
  first.run(iterations: 5_000)
  second.run(iterations: 5_000)
  #expect(first.corpus == second.corpus)
  #expect(first.knownEdges == second.knownEdges)
  #expect(first.counterexamples == second.counterexamples)
}

@Test func theCorpusGrowsOnlyWithNewBehaviorAndInputsStayBounded() {
  var engine = FuzzEngine<Sound>(seed: 3)
  engine.run(iterations: 20_000)
  #expect(engine.healthy)
  // One corpus entry per distinct behavior class, however long the run.
  #expect(engine.corpusEntryCount <= engine.coverageEdgeCount)
  #expect(engine.corpus.allSatisfy { $0.count <= Sound.maximumInputBytes })
  #expect(engine.knownEdges.contains("length:0"))
  #expect(engine.knownEdges.contains("length:\(Sound.maximumInputBytes)"))
}

@Test func everyMutationIsTotalOnEmptyAndFullInputs() {
  var random = FuzzRandom(seed: 1)
  for mutation in FuzzMutation.allCases {
    for start in [[UInt8](), [0xff], [UInt8](repeating: 0xaa, count: 32)] {
      for _ in 0..<200 {
        var bytes = start
        mutate(&bytes, mutation, other: [1, 2, 3], limit: 32, random: &random)
        #expect(bytes.count <= 32)
      }
    }
  }
}

@Test func anUndeclaredFailureNameIsItselfReported() {
  enum Sloppy: FuzzTarget {
    static let name = "sloppy"
    static let surface = "test"
    static let failureVocabulary = ["declared"]
    static let maximumInputBytes = 4
    static func seeds() -> [[UInt8]] { [[0]] }
    static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
      FuzzEvaluation(outcome: "x", failures: ["typo"])
    }
  }
  let engine = FuzzEngine<Sloppy>(seed: 0)
  #expect(engine.failures.contains("undeclared-failure"))
}

@Test func theHealthPrefixReportsACounterexampleAsUnhealthyAndRoundTripsHex() {
  var engine = FuzzEngine<Planted>(seed: 7)
  engine.run(iterations: 200_000)
  let text = engine.healthPrefix(
    collection: "c", arch: "x64", build: "b", run: "r", active: false)
  let rows = text.split(separator: "\n").map { $0.split(separator: "\t").map(String.init) }
  #expect(rows.first?.first == "tarwin-fuzz-health")
  #expect(rows.last == ["end", "tarwin-fuzz-health"])
  let failures = rows.first { $0.first == "failures" }
  #expect(failures == ["failures", "planted-defect"])
  let count = rows.first { $0.first == "counterexamples" }.flatMap { Int($0[1]) }
  #expect(count == engine.counterexamples)
  for mutation in FuzzMutation.allCases {
    #expect(rows.contains(["mutation", mutation.rawValue, "enabled"]))
  }
  for input in engine.counterexampleInputs {
    #expect(fuzzBytes(hex: fuzzHex(input)) == input)
  }
  #expect(fuzzBytes(hex: "0g") == nil)
  #expect(fuzzBytes(hex: "abc") == nil)
}

@Test func theReaderIsTotalPastTheEnd() {
  var reader = FuzzBytes([1, 2, 3])
  #expect(reader.u16() == 0x0201)
  #expect(reader.u64() == 3)
  #expect(reader.exhausted && reader.remaining == 0)
  #expect(reader.take(4).isEmpty && reader.u8() == 0)
}

/// A common defect and one that shows only after many inputs showed the
/// common one.
private enum Layered: FuzzTarget {
  static let name = "layered"
  static let surface = "test"
  static let failureVocabulary = ["common-defect", "rare-defect"]
  static let maximumInputBytes = 16
  static func seeds() -> [[UInt8]] { [[0, 0, 0, 0]] }
  static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "ok")
    result.edge("length:\(input.count)")
    if input.first.map({ $0 & 1 != 0 }) == true { result.fail("common-defect") }
    if input.count >= 3, input[1] == 0x5a { result.fail("rare-defect") }
    return result
  }
}

@Test func everyFailureARunReportsHasAnInputThatReplaysIt() {
  var engine = FuzzEngine<Layered>(seed: 3)
  engine.run(iterations: 400_000)
  #expect(engine.failures == ["common-defect", "rare-defect"])
  #expect(engine.counterexamples > engine.counterexampleInputs.count)
  var replayed: Set<String> = []
  for input in engine.counterexampleInputs { replayed.formUnion(Layered.evaluate(input).failures) }
  #expect(replayed == engine.failures)
}
