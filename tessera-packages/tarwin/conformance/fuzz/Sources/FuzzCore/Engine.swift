/// Deterministic generator (SplitMix64). A fuzz run is a pure function of its
/// seed, so every counterexample is reproducible from the seed or its bytes.
public struct FuzzRandom: Sendable {
  private var state: UInt64
  public init(seed: UInt64) { state = seed }

  public mutating func next() -> UInt64 {
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    return z ^ (z >> 31)
  }

  /// Uniform enough for mutation choice; `bound` must be positive.
  public mutating func below(_ bound: Int) -> Int {
    precondition(bound > 0)
    return Int(next() % UInt64(bound))
  }
}

/// What one execution observed. `edges` are behavior classes the input
/// reached (the coverage signal); `failures` are violated properties from the
/// target's declared vocabulary. A crash is not representable here: it ends
/// the process, which is itself the counterexample.
public struct FuzzEvaluation: Equatable, Sendable {
  public var outcome: String
  public var edges: Set<String>
  public var failures: Set<String>

  public init(outcome: String, edges: Set<String> = [], failures: Set<String> = []) {
    self.outcome = outcome
    self.edges = edges
    self.failures = failures
    self.edges.insert("outcome:" + outcome)
  }

  public mutating func edge(_ name: String) { edges.insert(name) }
  public mutating func fail(_ name: String) { failures.insert(name) }
  /// Record `name` as violated unless `condition` holds.
  public mutating func require(_ condition: Bool, _ name: String) {
    if !condition { failures.insert(name) }
  }
}

/// One kernel input surface under malformed-input test. A target interprets
/// arbitrary bytes, drives only public interfaces of the package under test
/// and judges the result against properties the specification fixes.
public protocol FuzzTarget {
  /// Stable identifier used on the command line and in evidence keys.
  static var name: String { get }
  /// The kernel surface exercised, for the health prefix.
  static var surface: String { get }
  /// Every property name `evaluate` may report as violated.
  static var failureVocabulary: [String] { get }
  /// Inputs are truncated to this many bytes before evaluation.
  static var maximumInputBytes: Int { get }
  /// Well-formed and deliberately malformed starting inputs.
  static func seeds() -> [[UInt8]]
  static func evaluate(_ input: [UInt8]) -> FuzzEvaluation
}

/// The mutation population. Every member is always enabled; the health
/// prefix lists them so a capture names the exact population it ran.
public enum FuzzMutation: String, CaseIterable, Sendable {
  case bitFlip = "bit-flip"
  case byteSet = "byte-set"
  case boundaryInteger = "boundary-integer"
  case arithmetic = "arithmetic"
  case truncate = "truncate"
  case extend = "extend"
  case duplicate = "duplicate-range"
  case zeroRange = "zero-range"
  case splice = "splice"
}

private let boundaryValues: [UInt64] = [
  0, 1, 2, 7, 8, 0x3f, 0x40, 0x7f, 0x80, 0xff, 0x100, 0xfff, 0x1000, 0x3fff, 0x4000, 0x7fff,
  0x8000, 0xffff, 0x1_0000, 0x7fff_ffff, 0x8000_0000, 0xffff_ffff, 0x1_0000_0000,
  0x7fff_ffff_ffff_ffff, 0x8000_0000_0000_0000, 0xffff_ffff_ffff_fff8, 0xffff_ffff_ffff_ffff,
]

/// Apply one mutation in place. Total over every input, including empty.
public func mutate(
  _ bytes: inout [UInt8], _ mutation: FuzzMutation, other: [UInt8], limit: Int,
  random: inout FuzzRandom
) {
  switch mutation {
  case .bitFlip:
    guard !bytes.isEmpty else { return }
    bytes[random.below(bytes.count)] ^= UInt8(1) << UInt8(random.below(8))
  case .byteSet:
    guard !bytes.isEmpty else { return }
    bytes[random.below(bytes.count)] = UInt8(truncatingIfNeeded: random.next())
  case .boundaryInteger:
    let width = [1, 2, 4, 8][random.below(4)]
    guard bytes.count >= width else { return }
    let at = random.below(bytes.count - width + 1)
    let value = boundaryValues[random.below(boundaryValues.count)]
    let big = random.below(4) == 0
    for i in 0..<width {
      let shift = UInt64(8 * (big ? width - 1 - i : i))
      bytes[at + i] = UInt8(truncatingIfNeeded: value >> shift)
    }
  case .arithmetic:
    let width = [1, 2, 4, 8][random.below(4)]
    guard bytes.count >= width else { return }
    let at = random.below(bytes.count - width + 1)
    var value: UInt64 = 0
    for i in 0..<width { value |= UInt64(bytes[at + i]) << UInt64(8 * i) }
    let delta = UInt64(1 + random.below(16))
    value = random.below(2) == 0 ? value &+ delta : value &- delta
    for i in 0..<width { bytes[at + i] = UInt8(truncatingIfNeeded: value >> UInt64(8 * i)) }
  case .truncate:
    guard !bytes.isEmpty else { return }
    bytes.removeSubrange(random.below(bytes.count)...)
  case .extend:
    let room = limit - bytes.count
    guard room > 0 else { return }
    let count = 1 + random.below(min(room, 64))
    let fill = UInt8(truncatingIfNeeded: random.next())
    let patterned = random.below(2) == 0
    for _ in 0..<count {
      bytes.append(patterned ? fill : UInt8(truncatingIfNeeded: random.next()))
    }
  case .duplicate:
    guard bytes.count >= 2 else { return }
    let count = 1 + random.below(min(bytes.count - 1, 64))
    let from = random.below(bytes.count - count + 1)
    let to = random.below(bytes.count - count + 1)
    let copy = Array(bytes[from..<(from + count)])
    for i in 0..<count { bytes[to + i] = copy[i] }
  case .zeroRange:
    guard !bytes.isEmpty else { return }
    let count = 1 + random.below(min(bytes.count, 32))
    let at = random.below(bytes.count - count + 1)
    let fill: UInt8 = random.below(2) == 0 ? 0 : 0xff
    for i in 0..<count { bytes[at + i] = fill }
  case .splice:
    guard !other.isEmpty, !bytes.isEmpty else { return }
    let count = 1 + random.below(min(other.count, bytes.count, 96))
    let from = random.below(other.count - count + 1)
    let to = random.below(bytes.count - count + 1)
    for i in 0..<count { bytes[to + i] = other[from + i] }
  }
  if bytes.count > limit { bytes.removeSubrange(limit...) }
}

/// Coverage-guided mutational engine. An input joins the corpus only when it
/// reaches a behavior class no earlier input reached, so the corpus is
/// bounded by the target's edge vocabulary rather than by run length, and
/// one execution costs the same after a million as after one.
public struct FuzzEngine<Target: FuzzTarget> {
  public private(set) var corpus: [[UInt8]] = []
  public private(set) var counterexampleInputs: [[UInt8]] = []
  public private(set) var knownEdges: Set<String> = []
  public private(set) var failures: Set<String> = []
  public private(set) var executions = 0
  public private(set) var counterexamples = 0
  private var random: FuzzRandom

  /// Counterexamples retained verbatim for replay: this many, and past that
  /// only the first input to show a failure no earlier one showed, so every
  /// failure a run reports can be replayed. Further ones are counted.
  public static var retainedCounterexamples: Int { 16 }

  public init(seed: UInt64) {
    random = FuzzRandom(seed: seed)
    for input in Target.seeds() { execute(input) }
  }

  public var coverageEdgeCount: Int { knownEdges.count }
  public var corpusEntryCount: Int { corpus.count }
  public var healthy: Bool {
    counterexamples == 0 && failures.isEmpty && !corpus.isEmpty && !knownEdges.isEmpty
  }

  @discardableResult
  public mutating func execute(_ raw: [UInt8]) -> FuzzEvaluation {
    let input = raw.count > Target.maximumInputBytes
      ? Array(raw[..<Target.maximumInputBytes]) : raw
    var evaluation = Target.evaluate(input)
    executions += 1
    // Every interpretation must be a pure function of the bytes: a parser
    // whose verdict depends on leftover state is itself a finding. Sampling
    // keeps the check from doubling the cost of a long run.
    if executions & 15 == 1, Target.evaluate(input) != evaluation {
      evaluation.fail("nondeterministic")
    }
    let unknown = evaluation.failures.subtracting(Target.failureVocabulary + ["nondeterministic"])
    if !unknown.isEmpty { evaluation.fail("undeclared-failure") }
    if !evaluation.failures.isEmpty {
      counterexamples += 1
      let first = !evaluation.failures.isSubset(of: failures)
      failures.formUnion(evaluation.failures)
      if first || counterexampleInputs.count < Self.retainedCounterexamples {
        counterexampleInputs.append(input)
      }
    }
    if !evaluation.edges.isSubset(of: knownEdges) {
      knownEdges.formUnion(evaluation.edges)
      corpus.append(input)
    }
    return evaluation
  }

  public mutating func run(iterations: Int) {
    guard !corpus.isEmpty else { return }
    let population = FuzzMutation.allCases
    for _ in 0..<max(0, iterations) {
      var input = corpus[random.below(corpus.count)]
      let other = corpus[random.below(corpus.count)]
      // Stacked mutations reach states one edit cannot (a length field and
      // the bytes it describes changing together).
      for _ in 0..<(1 + random.below(4)) {
        mutate(
          &input, population[random.below(population.count)], other: other,
          limit: Target.maximumInputBytes, random: &random)
      }
      execute(input)
    }
  }

  /// The machine-readable health prefix shared with the other Tarwin fuzzers
  /// (`tarwin-fuzz-health v1`), keyed by this target.
  public func healthPrefix(
    collection: String, arch: String, build: String, run: String, active: Bool
  ) -> String {
    fuzzHealthPrefix(
      target: Target.name, surface: Target.surface, coverageEdges: coverageEdgeCount,
      corpusEntries: corpusEntryCount, executions: executions, counterexamples: counterexamples,
      failures: failures.sorted(), collection: collection, arch: arch, build: build, run: run,
      active: active)
  }
}

public func fuzzHealthPrefix(
  target: String, surface: String, coverageEdges: Int, corpusEntries: Int, executions: Int,
  counterexamples: Int, failures: [String], collection: String, arch: String, build: String,
  run: String, active: Bool
) -> String {
  var lines = [
    "tarwin-fuzz-health\tv1\t26.11.1",
    "collection\t\(collection)",
    "key\t\(target).negative-fuzz",
    "arch\t\(arch)",
    "build\t\(build)",
    "run\t\(run)",
    "method\tcoverage-guided",
    "surface\t\(surface)",
    "inputs\tvalid-and-invalid",
    "coverage-edges\t\(coverageEdges)",
    "corpus-entries\t\(corpusEntries)",
    "executions\t\(executions)",
    "counterexamples\t\(counterexamples)",
    "failures\t\(failures.isEmpty ? "none" : failures.joined(separator: ","))",
    "active\t\(active ? "true" : "false")",
  ]
  for mutation in FuzzMutation.allCases {
    lines.append("mutation\t\(mutation.rawValue)\tenabled")
  }
  lines.append("end\ttarwin-fuzz-health")
  return lines.joined(separator: "\n") + "\n"
}
