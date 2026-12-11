// Two-sided driver fuzzing infrastructure (DeviceKit.md section 20.4).
// The campaign runner is deterministic and transport-independent: family
// conformance suites interpret bytes as client protocol messages, while
// device simulators interpret them as register values, DMA contents and
// interrupt timing. Process isolation, watchdog recovery, CI scheduling and
// the storage transport remain composition obligations; this engine owns
// input mutation, coverage corpus admission, the corpus's canonical
// persistent encoding, cooperative step budgets and exact failure
// reproduction.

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

/// Exact rejection of a persistent corpus byte string. Decoding is total:
/// malformed or truncated bytes are reported and never become
/// fuzz inputs, and every length is validated against the corpus shape
/// before the corresponding memory is allocated.
public enum DeviceKitFuzzCorpusDecodeError: Equatable, Sendable, Error {
  /// Fewer bytes than the fixed corpus header.
  case truncatedHeader
  /// The four-byte corpus magic is absent.
  case badMagic
  /// The corpus was written by a different format version.
  case unsupportedVersion(UInt32)
  /// The side, input bound or entry bound is outside the campaign bounds.
  case invalidShape
  /// A header field reserved as zero carried another value.
  case reservedNonzero
  /// The declared population exceeds the corpus's own entry capacity.
  case entryCountExceedsCapacity
  /// An entry header or payload is truncated. The value is the entry index.
  case truncatedEntry(Int)
  /// A zero-length input has no work for a target and is never encoded.
  case emptyInput(Int)
  /// An input exceeds the corpus input bound.
  case oversizedInput(Int)
  /// Bytes follow the last declared entry. They cannot be ignored because
  /// accepting them would make two different corpora compare as one.
  case trailingBytes
}

/// A deterministic coverage corpus in mutation order, together with its
/// canonical persistent byte encoding. Persistence stores exactly the corpus
/// inputs, not the coverage edges they exposed: those edges are evidence of
/// the current target build and are recomputed by executing retained inputs
/// when a campaign starts. Persisting adapter-defined edge numbers across a
/// target change could suppress coverage the new build has never observed.
/// The artifact carries no wall-clock data, host paths, process state or
/// adapter-private statistics. A failing input remains the separate
/// byte-exact artifact returned in `DeviceKitFuzzFailure`. The corpus is not
/// a checkpoint: the campaign seed, iteration position and mutation-stream
/// state stay with the invocation, so the deterministic reproduction unit is
/// one complete configuration, seed population and corpus.
///
/// The format is little-endian: magic `DKFC`, version one, the campaign side
/// and both bounds, the entry count and two zero reserved words, then for each
/// entry its input length and exact input bytes. Entry order is semantically
/// significant because deterministic mutation chooses by index; decoding
/// preserves it exactly.
public struct DeviceKitFuzzCorpus: Equatable, Sendable {
  public static let encodingVersion: UInt32 = 1
  public let side: DeviceKitFuzzSide
  public let maximumInputBytes: Int
  public let maximumEntries: Int
  public private(set) var inputs: [[UInt8]]

  public init?(
    side: DeviceKitFuzzSide, maximumInputBytes: Int, maximumEntries: Int,
    inputs: [[UInt8]] = []
  ) {
    guard maximumInputBytes > 0, maximumInputBytes <= 65_536,
      maximumEntries > 0, maximumEntries <= 4096,
      inputs.count <= maximumEntries
    else { return nil }
    for input in inputs {
      guard !input.isEmpty, input.count <= maximumInputBytes else { return nil }
    }
    self.side = side
    self.maximumInputBytes = maximumInputBytes
    self.maximumEntries = maximumEntries
    self.inputs = inputs
  }

  public init(configuration: DeviceKitFuzzConfiguration) {
    self.side = configuration.side
    self.maximumInputBytes = configuration.maximumInputBytes
    self.maximumEntries = configuration.maximumCorpusEntries
    self.inputs = []
  }

  /// Whether the corpus has exactly the input side and bounds under which a
  /// campaign mutates. A mismatched corpus is never projected or repaired:
  /// doing so would change mutation indices and deny exact reproduction.
  public func matches(configuration: DeviceKitFuzzConfiguration) -> Bool {
    side == configuration.side && maximumInputBytes == configuration.maximumInputBytes
      && maximumEntries == configuration.maximumCorpusEntries
  }

  /// Append one valid input in mutation order. Admission is deliberately not
  /// deduplicated: seed order and duplicate seed evidence are part of the
  /// exact campaign input, while capacity remains the corpus owner's policy.
  @discardableResult
  public mutating func admit(input: [UInt8]) -> Bool {
    guard inputs.count < maximumEntries, !input.isEmpty,
      input.count <= maximumInputBytes
    else { return false }
    inputs.append(input)
    return true
  }

  private static func appendUInt32(_ value: UInt32, to output: inout [UInt8]) {
    output.append(UInt8(truncatingIfNeeded: value))
    output.append(UInt8(truncatingIfNeeded: value >> 8))
    output.append(UInt8(truncatingIfNeeded: value >> 16))
    output.append(UInt8(truncatingIfNeeded: value >> 24))
  }

  private static func uint32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
    UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
      | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
  }

  /// Encode the exact corpus. The result is deterministic for equal corpora
  /// and carries no host-local data.
  public func encode() -> [UInt8] {
    var output: [UInt8] = []
    output.append(contentsOf: [0x44, 0x4b, 0x46, 0x43])  // DKFC
    Self.appendUInt32(Self.encodingVersion, to: &output)
    Self.appendUInt32(UInt32(side.rawValue), to: &output)
    Self.appendUInt32(UInt32(maximumInputBytes), to: &output)
    Self.appendUInt32(UInt32(maximumEntries), to: &output)
    Self.appendUInt32(UInt32(inputs.count), to: &output)
    Self.appendUInt32(0, to: &output)
    Self.appendUInt32(0, to: &output)
    for input in inputs {
      Self.appendUInt32(UInt32(input.count), to: &output)
      output.append(contentsOf: input)
    }
    return output
  }

  /// Decode one exact corpus byte string. The shape bounds are part of the
  /// encoding, so a decoder does not need to trust a caller-supplied length
  /// before allocating. Trailing bytes are rejected rather than normalized
  /// because normalization would destroy byte-exact provenance of the corpus
  /// artifact.
  public static func decode(_ bytes: [UInt8]) -> Result<DeviceKitFuzzCorpus, DeviceKitFuzzCorpusDecodeError> {
    guard bytes.count >= 32 else { return .failure(.truncatedHeader) }
    guard bytes[0] == 0x44, bytes[1] == 0x4b, bytes[2] == 0x46, bytes[3] == 0x43
    else { return .failure(.badMagic) }
    let version = uint32(bytes, at: 4)
    guard version == encodingVersion else { return .failure(.unsupportedVersion(version)) }
    guard let side = DeviceKitFuzzSide(rawValue: UInt8(truncatingIfNeeded: uint32(bytes, at: 8))),
      uint32(bytes, at: 8) == UInt32(side.rawValue)
    else { return .failure(.invalidShape) }
    let inputBound = Int(uint32(bytes, at: 12))
    let entryBound = Int(uint32(bytes, at: 16))
    let entryCount = Int(uint32(bytes, at: 20))
    guard inputBound > 0, inputBound <= 65_536, entryBound > 0, entryBound <= 4096
    else { return .failure(.invalidShape) }
    guard uint32(bytes, at: 24) == 0, uint32(bytes, at: 28) == 0
    else { return .failure(.reservedNonzero) }
    guard entryCount <= entryBound else { return .failure(.entryCountExceedsCapacity) }

    var inputs: [[UInt8]] = []
    inputs.reserveCapacity(entryCount)
    var offset = 32
    for entryIndex in 0..<entryCount {
      guard bytes.count - offset >= 4 else { return .failure(.truncatedEntry(entryIndex)) }
      let inputLength = Int(uint32(bytes, at: offset))
      offset += 4
      guard inputLength != 0 else { return .failure(.emptyInput(entryIndex)) }
      guard inputLength <= inputBound else { return .failure(.oversizedInput(entryIndex)) }
      guard inputLength <= bytes.count - offset else { return .failure(.truncatedEntry(entryIndex)) }
      inputs.append(Array(bytes[offset..<(offset + inputLength)]))
      offset += inputLength
    }
    guard offset == bytes.count else { return .failure(.trailingBytes) }
    guard let corpus = DeviceKitFuzzCorpus(
      side: side, maximumInputBytes: inputBound, maximumEntries: entryBound, inputs: inputs)
    else { return .failure(.invalidShape) }
    return .success(corpus)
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
/// corpus, so later mutations explore the behavior they exposed; a violating
/// input is returned byte-for-byte and is never minimized or repaired by the
/// engine.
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
  var corpus = DeviceKitFuzzCorpus(configuration: configuration)
  return runDeviceKitFuzzCampaignUsingCorpus(
    configuration: configuration, seeds: seeds, corpus: &corpus, execute: execute)
}

/// Run one campaign against a persistent corpus. The corpus must exactly
/// match the configuration's side and bounds; a mismatch returns nil before
/// any target execution because projecting or trimming it would change the
/// mutation indices that reproduction depends on. Existing inputs execute
/// exactly once in retained order before the new seeds, recomputing coverage
/// against the current target build. New valid seeds then execute exactly
/// once before generated mutations and are appended after the existing inputs
/// while capacity remains. The in-out corpus is updated even when a failure
/// stops the campaign early; the failing input itself remains the separate
/// exact failure artifact and is not force-admitted.
///
/// With no valid seeds, a nonempty corpus executes its retained inputs before
/// mutating. An empty corpus receives and executes the same one-byte
/// synthetic seed as the nonpersistent runner, preserving the engine's
/// no-empty-mutation invariant.
@discardableResult
public func runDeviceKitFuzzCampaign(
  configuration: DeviceKitFuzzConfiguration,
  seeds: [[UInt8]],
  corpus: inout DeviceKitFuzzCorpus,
  execute: ([UInt8], inout DeviceKitFuzzBudget) -> DeviceKitFuzzOutcome
) -> DeviceKitFuzzCampaignResult? {
  guard corpus.matches(configuration: configuration) else { return nil }
  return runDeviceKitFuzzCampaignUsingCorpus(
    configuration: configuration, seeds: seeds, corpus: &corpus, execute: execute)
}

private func runDeviceKitFuzzCampaignUsingCorpus(
  configuration: DeviceKitFuzzConfiguration,
  seeds: [[UInt8]],
  corpus: inout DeviceKitFuzzCorpus,
  execute: ([UInt8], inout DeviceKitFuzzBudget) -> DeviceKitFuzzOutcome
) -> DeviceKitFuzzCampaignResult {
  let validSeeds = seeds.filter { !$0.isEmpty && $0.count <= configuration.maximumInputBytes }
  let persistedInputs = corpus.inputs

  // Seeds enter mutation evidence before execution, exactly as the original
  // ephemeral corpus did. A failure therefore still reports the same corpus
  // population as an uninterrupted campaign that admitted those seeds.
  let seedCapacity = max(0, configuration.maximumCorpusEntries - corpus.inputs.count)
  for seed in validSeeds.prefix(seedCapacity) { corpus.admit(input: seed) }
  var insertedSyntheticSeed = false
  if corpus.inputs.isEmpty {
    if corpus.admit(input: [0]) { insertedSyntheticSeed = true }
  }

  var coverage = Set<UInt64>()
  var chooser = DeviceKitFuzzRandom(seed: configuration.seed ^ 0x4465_7669_6365_4b69)
  var mutator = DeviceKitFuzzMutator(seed: configuration.seed)

  let initialSeeds: [[UInt8]]
  if !validSeeds.isEmpty {
    initialSeeds = persistedInputs + validSeeds
  } else if insertedSyntheticSeed {
    // Empty and oversized-only seed populations both reduce to the synthetic
    // seed, matching the ephemeral runner exactly.
    initialSeeds = [[0]]
  } else {
    initialSeeds = persistedInputs
  }

  for iteration in 0..<configuration.iterations {
    // Corpus inputs and seeds themselves are evidence: run each exactly once
    // before generated mutations so a seed-only crash cannot be hidden by
    // mutation order.
    let input: [UInt8]
    if iteration < initialSeeds.count {
      input = initialSeeds[iteration]
    } else {
      let baseIndex = chooser.below(corpus.inputs.count)
      let mateIndex = chooser.below(corpus.inputs.count)
      input = mutator.mutate(
        corpus.inputs[baseIndex], mate: corpus.inputs[mateIndex],
        maximumBytes: configuration.maximumInputBytes)
    }
    var budget = DeviceKitFuzzBudget(operations: configuration.operationBudget)
    let outcome = execute(input, &budget)
    switch outcome {
    case .completed(let edges):
      if budget.consumed == 0 {
        return DeviceKitFuzzCampaignResult(
          executions: iteration + 1, corpusEntries: corpus.inputs.count,
          coverageEdges: coverage.count,
          failure: DeviceKitFuzzFailure(
            iteration: iteration, input: input, violation: .targetDidNotConsumeBudget))
      }
      var newCoverage = false
      for edge in edges where coverage.insert(edge).inserted { newCoverage = true }
      if iteration >= initialSeeds.count, newCoverage {
        corpus.admit(input: input)
      }
    case .incomplete:
      return DeviceKitFuzzCampaignResult(
        executions: iteration + 1, corpusEntries: corpus.inputs.count,
        coverageEdges: coverage.count,
        failure: DeviceKitFuzzFailure(iteration: iteration, input: input, violation: .hang))
    case .violation(let violation):
      return DeviceKitFuzzCampaignResult(
        executions: iteration + 1, corpusEntries: corpus.inputs.count,
        coverageEdges: coverage.count,
        failure: DeviceKitFuzzFailure(iteration: iteration, input: input, violation: violation))
    }
  }
  return DeviceKitFuzzCampaignResult(
    executions: configuration.iterations, corpusEntries: corpus.inputs.count,
    coverageEdges: coverage.count, failure: nil)
}
