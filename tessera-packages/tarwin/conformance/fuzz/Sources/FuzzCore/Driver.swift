/// Type-erased handle on one target, so a command line can pick by name.
public struct FuzzDriver {
  public let name: String
  public let surface: String
  /// Evaluate one input and return its outcome and violated properties.
  public let replay: ([UInt8]) -> FuzzEvaluation
  /// Run `iterations` mutations from `seed` and return the session.
  public let run: (_ seed: UInt64, _ iterations: Int) -> FuzzSession

  public init<Target: FuzzTarget>(_ target: Target.Type) {
    name = Target.name
    surface = Target.surface
    replay = { input in
      Target.evaluate(
        input.count > Target.maximumInputBytes ? Array(input[..<Target.maximumInputBytes]) : input)
    }
    run = { seed, iterations in
      var engine = FuzzEngine<Target>(seed: seed)
      engine.run(iterations: iterations)
      return FuzzSession(
        target: Target.name, surface: Target.surface, healthy: engine.healthy,
        executions: engine.executions, coverageEdges: engine.coverageEdgeCount,
        corpus: engine.corpus, counterexampleCount: engine.counterexamples,
        counterexamples: engine.counterexampleInputs, failures: engine.failures.sorted())
    }
  }
}

/// The result of one bounded run of one target.
public struct FuzzSession: Sendable {
  public let target: String
  public let surface: String
  public let healthy: Bool
  public let executions: Int
  public let coverageEdges: Int
  public let corpus: [[UInt8]]
  public let counterexampleCount: Int
  public let counterexamples: [[UInt8]]
  public let failures: [String]

  /// Health prefix followed by the replayable corpus and counterexamples.
  public func capture(
    collection: String, arch: String, build: String, run: String, active: Bool
  ) -> String {
    var text = fuzzHealthPrefix(
      target: target, surface: surface, coverageEdges: coverageEdges,
      corpusEntries: corpus.count, executions: executions, counterexamples: counterexampleCount,
      failures: failures, collection: collection, arch: arch, build: build, run: run,
      active: active)
    for (index, input) in corpus.enumerated() { text += "corpus\t\(index)\t\(fuzzHex(input))\n" }
    for (index, input) in counterexamples.enumerated() {
      text += "counterexample\t\(index)\t\(fuzzHex(input))\n"
    }
    return text
  }
}
