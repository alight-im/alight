// Two-sided driver fuzzing infrastructure (DeviceKit.md section 20.4).
// The campaign runner is deterministic and transport-independent: family
// conformance suites interpret bytes as client protocol messages, while
// device simulators interpret them as register values, DMA contents and
// interrupt timing. Process isolation, watchdog recovery and CI scheduling
// remain composition obligations; this engine owns input mutation, coverage
// corpus admission, cooperative step budgets and exact failure reproduction.

/// Which side of a driver one fuzz input exercises.
public enum DeviceKitFuzzSide: UInt8, Equatable, Sendable {
  /// Bytes are interpreted as family-protocol messages from clients.
  case familyProtocolMessages = 1
  /// Bytes are interpreted as responses of the simulated device.
  case deviceResponses = 2
}

/// The normative failures section 20.4 makes visible, plus the structural
/// failures of a fuzz target that does not cooperate with the campaign. The
/// exact interpretation of an invariant number belongs to the family or
/// device-model adapter; the engine preserves it without formatting strings.
public enum DeviceKitFuzzViolation: Equatable, Sendable {
  /// Data produced for one client was delivered to another. Zero means the
  /// adapter cannot or must not disclose the numeric identity; the failure
  /// is still exact because the input reproduces it.
  case wrongClientDelivery(expected: UInt64, actual: UInt64)
  /// A canary, guard byte or other memory-safety oracle was corrupted.
  case memoryCorruption(canary: UInt64)
  /// Data accepted from a client or device never appeared at its consumer.
  case dataLost(sequence: UInt64)
  /// One accepted datum appeared to its consumer more than once.
  case duplicatedDelivery(sequence: UInt64)
  /// The driver accepted malformed input, broke its queue/lifecycle state,
  /// or violated another target-local exact invariant.
  case invariant(UInt64)
  /// The cooperative operation budget was exhausted before completion. CI
  /// composition also runs the target under DeviceKit's watchdog; this value
  /// is the portable deterministic half of the same failure class.
  case hang
  /// The target claimed completion without consuming even one cooperative
  /// operation, so the campaign has no evidence the input was exercised.
  case targetDidNotConsumeBudget
}

/// The outcome of executing one input once.
public enum DeviceKitFuzzOutcome: Equatable, Sendable {
  /// The input completed. Coverage values are adapter-defined edge or state
  /// identifiers; they must be deterministic for the same input and build.
  case completed(coverage: [UInt64])
  /// The target did not reach completion before its cooperative budget was
  /// exhausted. This is reported as `.hang` by the campaign.
  case incomplete
  case violation(DeviceKitFuzzViolation)
}

/// Cooperative step budget supplied to one target execution. Targets consume
/// operations at queue operations, decoded messages, simulated interrupt
/// steps or other bounded units of work. A target that ignores the budget
/// cannot pass: completion with zero consumption is itself a failure.
public struct DeviceKitFuzzBudget: Equatable, Sendable {
  private var remaining: UInt64
  public private(set) var consumed: UInt64 = 0

  public init(operations: UInt64) {
    remaining = operations
  }

  public var exhausted: Bool { remaining == 0 }

  /// Consume exactly `count` units of work. A false answer means the target
  /// must stop cleanly and report `.incomplete`; it must not continue work.
  public mutating func consume(_ count: UInt64 = 1) -> Bool {
    guard count != 0 else { return true }
    guard remaining >= count else {
      consumed &+= remaining
      remaining = 0
      return false
    }
    remaining -= count
    consumed &+= count
    return true
  }
}

/// Deterministic SplitMix64 stream used by both mutation and corpus choice.
/// The seed is part of the campaign configuration so a failure is reproduced
/// exactly by rerunning the same campaign.
public struct DeviceKitFuzzRandom: Equatable, Sendable {
  private var state: UInt64

  public init(seed: UInt64) { state = seed }

  public mutating func next() -> UInt64 {
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    return z ^ (z >> 31)
  }

  public mutating func below(_ bound: Int) -> Int {
    guard bound > 1 else { return 0 }
    return Int(next() % UInt64(bound))
  }
}

/// Bounded deterministic mutation of one corpus input. Mutation never uses
/// wall-clock or process-global randomness and never exceeds `maximumBytes`.
/// Edge writes use the same values a family peer or device can place on the
/// wire: zero, one, all-ones, sign bit and endian-swapped small integers.
public struct DeviceKitFuzzMutator: Equatable, Sendable {
  private var random: DeviceKitFuzzRandom

  public init(seed: UInt64) {
    random = DeviceKitFuzzRandom(seed: seed)
  }

  private func edgeValue(width: Int, choice: Int) -> UInt64 {
    let bits = width * 8
    let allOnes: UInt64 = bits == 64 ? UInt64.max : (UInt64(1) << UInt64(bits)) - 1
    switch choice % 6 {
    case 0: return 0
    case 1: return 1
    case 2: return allOnes
    case 3: return UInt64(1) << UInt64(bits - 1)
    case 4: return allOnes ^ 1
    default: return UInt64(choice) & allOnes
    }
  }

  public mutating func mutate(
    _ base: [UInt8], mate: [UInt8], maximumBytes: Int
  ) -> [UInt8] {
    guard maximumBytes > 0 else { return [] }
    var output = base
    let rounds = 1 + random.below(4)
    for _ in 0..<rounds {
      let operation = random.below(output.isEmpty ? 2 : 8)
      switch operation {
      case 0:
        // Insert a random byte.
        guard output.count < maximumBytes else { continue }
        let position = random.below(output.count + 1)
        output.insert(UInt8(truncatingIfNeeded: random.next()), at: position)
      case 1:
        // Write a small edge integer at a naturally sized position. Widths
        // are byte, word, dword and qword; unaligned writes are deliberate
        // because wire decoders must not assume attacker alignment.
        let width = [1, 2, 4, 8][random.below(4)]
        guard max(output.count, width) <= maximumBytes else { continue }
        if output.count < width {
          output.append(contentsOf: repeatElement(0, count: width - output.count))
        }
        let position = random.below(output.count - width + 1)
        var value = edgeValue(width: width, choice: random.below(256))
        for index in 0..<width {
          output[position + index] = UInt8(truncatingIfNeeded: value)
          value >>= 8
        }
      case 2:
        // Flip one bit.
        guard !output.isEmpty else { continue }
        let position = random.below(output.count)
        output[position] ^= UInt8(1) << UInt8(random.below(8))
      case 3:
        // Replace one byte.
        guard !output.isEmpty else { continue }
        let position = random.below(output.count)
        output[position] = UInt8(truncatingIfNeeded: random.next())
      case 4:
        // Delete one byte, never below one byte: the engine's no-consumption
        // oracle distinguishes a genuine target failure, so mutation must not
        // manufacture an input with no work at all.
        guard output.count > 1 else { continue }
        output.remove(at: random.below(output.count))
      case 5:
        // Duplicate a slice.
        guard !output.isEmpty, output.count < maximumBytes else { continue }
        let start = random.below(output.count)
        let length = 1 + random.below(min(output.count - start, 32))
        let insertion = random.below(output.count + 1)
        let allowed = min(length, maximumBytes - output.count)
        guard allowed != 0 else { continue }
        output.insert(contentsOf: output[start..<(start + allowed)], at: insertion)
      case 6:
        // Truncate, never below one byte for a nonempty input.
        guard output.count > 1 else { continue }
        output.removeLast(1 + random.below(min(output.count - 1, 32)))
      default:
        // Splice a prefix of the base with a suffix of another corpus input.
        guard !output.isEmpty, !mate.isEmpty else { continue }
        let left = 1 + random.below(output.count)
        let right = random.below(mate.count)
        output = Array(output[..<left]) + Array(mate[right...])
        if output.count > maximumBytes { output.removeSubrange(maximumBytes...) }
      }
    }
    return output
  }
}

public struct DeviceKitFuzzConfiguration: Equatable, Sendable {
  public let side: DeviceKitFuzzSide
  public let seed: UInt64
  public let iterations: Int
  public let maximumInputBytes: Int
  public let maximumCorpusEntries: Int
  public let operationBudget: UInt64

  public init?(
    side: DeviceKitFuzzSide, seed: UInt64, iterations: Int,
    maximumInputBytes: Int = 4096, maximumCorpusEntries: Int = 256,
    operationBudget: UInt64 = 4096
  ) {
    guard iterations > 0, iterations <= 10_000_000,
      maximumInputBytes > 0, maximumInputBytes <= 65_536,
      maximumCorpusEntries > 0, maximumCorpusEntries <= 4096,
      operationBudget > 0
    else { return nil }
    self.side = side
    self.seed = seed
    self.iterations = iterations
    self.maximumInputBytes = maximumInputBytes
    self.maximumCorpusEntries = maximumCorpusEntries
    self.operationBudget = operationBudget
  }
}

public struct DeviceKitFuzzFailure: Equatable, Sendable {
  public let iteration: Int
  public let input: [UInt8]
  public let violation: DeviceKitFuzzViolation

  public init(iteration: Int, input: [UInt8], violation: DeviceKitFuzzViolation) {
    self.iteration = iteration
    self.input = input
    self.violation = violation
  }
}

public struct DeviceKitFuzzCampaignResult: Equatable, Sendable {
  public let executions: Int
  public let corpusEntries: Int
  public let coverageEdges: Int
  public let failure: DeviceKitFuzzFailure?

  public init(
    executions: Int, corpusEntries: Int, coverageEdges: Int,
    failure: DeviceKitFuzzFailure?
  ) {
    self.executions = executions
    self.corpusEntries = corpusEntries
    self.coverageEdges = coverageEdges
    self.failure = failure
  }
}

/// Run one bounded deterministic campaign. `execute` must interpret the
/// input on the configured side, consume budget for the work it performs,
/// and report deterministic coverage edges. Valid seed inputs execute exactly
/// once in their supplied order before generated mutations; when there are
/// more seeds than corpus capacity, all still execute but only the retained
/// prefix becomes mutation evidence. Inputs that reach new coverage enter the
/// corpus, so later mutations explore the behavior
/// they exposed; a violating input is returned byte-for-byte and is never
/// minimized or repaired by the engine.
///
/// The runner deliberately does not time out a synchronous closure by wall
/// clock: CI executes each target in its driver process under the DeviceKit
/// watchdog. The cooperative budget gives deterministic evidence in portable
/// tests, while real process recovery remains the manager/kernel obligation
/// of section 20.4.
public func runDeviceKitFuzzCampaign(
  configuration: DeviceKitFuzzConfiguration,
  seeds: [[UInt8]],
  execute: ([UInt8], inout DeviceKitFuzzBudget) -> DeviceKitFuzzOutcome
) -> DeviceKitFuzzCampaignResult {
  let validSeeds = seeds.filter { !$0.isEmpty && $0.count <= configuration.maximumInputBytes }
  var corpus = Array(validSeeds.prefix(configuration.maximumCorpusEntries))
  if corpus.isEmpty { corpus = [[0]] }
  var coverage = Set<UInt64>()
  var chooser = DeviceKitFuzzRandom(seed: configuration.seed ^ 0x4465_7669_6365_4b69)
  var mutator = DeviceKitFuzzMutator(seed: configuration.seed)

  let initialSeeds = validSeeds.isEmpty ? [[0]] : validSeeds
  for iteration in 0..<configuration.iterations {
    // Seeds themselves are evidence: run each exactly once before generated
    // mutations so a seed-only crash cannot be hidden by mutation order.
    let input: [UInt8]
    if iteration < initialSeeds.count {
      input = initialSeeds[iteration]
    } else {
      let baseIndex = chooser.below(corpus.count)
      let mateIndex = chooser.below(corpus.count)
      input = mutator.mutate(
        corpus[baseIndex], mate: corpus[mateIndex], maximumBytes: configuration.maximumInputBytes)
    }
    var budget = DeviceKitFuzzBudget(operations: configuration.operationBudget)
    let outcome = execute(input, &budget)
    switch outcome {
    case .completed(let edges):
      if budget.consumed == 0 {
        return DeviceKitFuzzCampaignResult(
          executions: iteration + 1, corpusEntries: corpus.count, coverageEdges: coverage.count,
          failure: DeviceKitFuzzFailure(
            iteration: iteration, input: input, violation: .targetDidNotConsumeBudget))
      }
      var newCoverage = false
      for edge in edges where coverage.insert(edge).inserted { newCoverage = true }
      if newCoverage, corpus.count < configuration.maximumCorpusEntries,
        input.count <= configuration.maximumInputBytes
      {
        corpus.append(input)
      }
    case .incomplete:
      return DeviceKitFuzzCampaignResult(
        executions: iteration + 1, corpusEntries: corpus.count, coverageEdges: coverage.count,
        failure: DeviceKitFuzzFailure(iteration: iteration, input: input, violation: .hang))
    case .violation(let violation):
      return DeviceKitFuzzCampaignResult(
        executions: iteration + 1, corpusEntries: corpus.count, coverageEdges: coverage.count,
        failure: DeviceKitFuzzFailure(iteration: iteration, input: input, violation: violation))
    }
  }
  return DeviceKitFuzzCampaignResult(
    executions: configuration.iterations, corpusEntries: corpus.count,
    coverageEdges: coverage.count, failure: nil)
}
