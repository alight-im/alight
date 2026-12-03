import Synchronization
import TarwinIPC

/// Mutation populations required by the ring continuous-fuzz contract.
public enum RingFuzzMutation: String, CaseIterable, Sendable {
  case ringGeometries = "ring-geometries"
  case cursors = "cursors"
  case operationRecords = "operation-records"
  case completionCapacity = "completion-capacity"

  var byteRange: ClosedRange<Int> {
    switch self {
    case .ringGeometries: return 16...31
    case .cursors: return 32...63
    case .operationRecords: return 64...95
    case .completionCapacity: return 96...111
    }
  }
}

/// Fixed-size ring fuzz input. The first sixteen bytes choose structural
/// branches; each mutation population owns a disjoint byte range after them.
public struct RingFuzzInput: Hashable, Sendable {
  public static let byteCount = 128
  public var bytes: [UInt8]

  public init(bytes: [UInt8]) {
    precondition(bytes.count == Self.byteCount)
    self.bytes = bytes
  }

  public static var zero: Self { Self(bytes: [UInt8](repeating: 0, count: byteCount)) }

  func word(_ index: Int) -> UInt64 {
    precondition(index >= 0 && index < Self.byteCount / 8)
    var value: UInt64 = 0
    for byte in 0..<8 { value |= UInt64(bytes[index * 8 + byte]) << UInt64(byte * 8) }
    return value
  }
}

public enum RingFuzzOutcome: String, Equatable, Sendable {
  case geometryDeferred
  case geometryRejected
  case attachRejected
  case invalidPeerRejected
  case transferred
  case waited
}

public struct RingFuzzEvaluation: Equatable, Sendable {
  public let outcome: RingFuzzOutcome
  public let operations: Int
  public let capacityRejections: Int
  public let coverageEdges: Set<String>
  public let failures: Set<String>
  public let counterexample: Bool
}

private struct DecodedRingCase {
  let completion: Bool
  let count: UInt32
  let stride: UInt32
  let headerMode: Int
  let corruptionMode: Int
  let corruptionAt: Int
  let cursorEntropy: UInt64
  let operations: Int
  let prefillExtra: Int
  let capacityMode: Int
  let budget: UInt32
  let wrongSideFirst: Bool
  let seed: UInt64
}

private func control(_ input: RingFuzzInput, _ base: Int, _ mixer: Int) -> UInt8 {
  input.bytes[base] ^ input.bytes[mixer]
}

private func foldedBytes(_ input: RingFuzzInput, _ range: ClosedRange<Int>) -> UInt64 {
  var value: UInt64 = 0
  for index in range {
    value = value &* 131 &+ UInt64(input.bytes[index])
  }
  return value
}

private func decode(_ input: RingFuzzInput) -> DecodedRingCase {
  let geometryNoise = foldedBytes(input, 20...31)
  let completionNoise = foldedBytes(input, 98...111)
  let countSelector = Int((UInt64(control(input, 1, 16)) + (geometryNoise & 0xff)) % 12)
  let count: UInt32
  switch countSelector {
  case 0: count = 0
  case 1: count = 1
  case 2: count = 63
  case 3: count = 64
  case 4: count = 65
  case 5: count = 96
  case 6: count = 128
  case 7: count = 256
  case 8: count = 512
  case 9: count = 65_535
  case 10: count = 65_536
  default: count = 65_537
  }
  let strideSelector = Int((UInt64(control(input, 2, 17)) + ((geometryNoise >> 8) & 0xff)) % 5)
  let stride: UInt32 = strideSelector == 0 ? 32 : strideSelector == 1 ? 256 : strideSelector == 2 ? 128 : 64
  return DecodedRingCase(
    completion: control(input, 0, 18) & 1 != 0,
    count: count,
    stride: stride,
    headerMode: Int((UInt64(control(input, 3, 19)) + ((geometryNoise >> 16) & 0xff)) % 8),
    corruptionMode: Int(control(input, 4, 32) % 7),
    corruptionAt: Int(control(input, 5, 33) % 96),
    cursorEntropy: input.word(4) ^ input.word(5) ^ input.word(6) ^ input.word(7),
    operations: 4 + Int(control(input, 6, 64) % 76),
    prefillExtra: Int(control(input, 7, 65) % 5),
    capacityMode: Int((UInt64(control(input, 8, 96)) + (completionNoise & 0xff)) % 5),
    budget: UInt32(1 + Int((UInt64(control(input, 9, 97)) + ((completionNoise >> 8) & 0xff)) % 8)),
    wrongSideFirst: control(input, 10, 66) & 1 != 0,
    seed: input.word(8) ^ input.word(9) ^ input.word(10) ^ input.word(11))
}

private func ringWordCount(count: UInt32, stride: UInt32) -> Int {
  (Int(RingFormat.records) + 2 * Int(count) * Int(stride)) / 4
}

private func cursorCell(completion: Bool, producer: Bool) -> Int {
  let byteOffset: UInt64
  switch (completion, producer) {
  case (false, true): byteOffset = RingFormat.requestProducer
  case (false, false): byteOffset = RingFormat.requestConsumer
  case (true, true): byteOffset = RingFormat.completionProducer
  case (true, false): byteOffset = RingFormat.completionConsumer
  }
  return Int(byteOffset) / 4
}

private func writeCursor(
  cells: UnsafeMutableBufferPointer<Atomic<UInt32>>, completion: Bool, producer: Bool,
  value: UInt32
) {
  cells[cursorCell(completion: completion, producer: producer)].store(
    value, ordering: .sequentiallyConsistent)
}

private func mutateHeader(
  cells: UnsafeMutableBufferPointer<Atomic<UInt32>>, mode: Int, completion: Bool
) {
  switch mode {
  case 1: cells[0].store(0, ordering: .relaxed)
  case 2: cells[1].store(2, ordering: .relaxed)
  case 3: cells[1].store(1 | (1 << 16), ordering: .relaxed)
  case 4: writeCursor(cells: cells, completion: completion, producer: true, value: 1)
  case 5: writeCursor(cells: cells, completion: completion, producer: false, value: 1)
  case 6: cells[2].store(0, ordering: .relaxed)
  case 7: cells[3].store(4, ordering: .relaxed)
  default: break
  }
}

private struct RingScenarioResult {
  var outcome = RingFuzzOutcome.transferred
  var operations = 0
  var capacityRejections = 0
  var edges: Set<String> = []
  var failures: Set<String> = []
  var counterexample = false
}

private func withFuzzRing<T>(
  count: UInt32, stride: UInt32,
  _ body: (RingMapping?, UnsafeMutableBufferPointer<Atomic<UInt32>>?) -> T
) -> T {
  // Endpoint semantics are independent of the power-of-two scale. Cap the
  // per-iteration backing store; boundary sizes remain geometric input cases
  // and have dedicated exact-limit tests rather than making continuous fuzz
  // allocate eight MiB for most mutations.
  let backedCount = count <= 512 ? count : 64
  let backedStride = stride == 128 ? 128 : 64
  let bytes = Int(RingFormat.records) + 2 * Int(backedCount) * Int(backedStride)
  let raw = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 4096)
  let mapping = RingMapping(
    initializing: UnsafeMutableRawBufferPointer(start: raw, count: bytes),
    count: count, stride: stride)
  guard let mapping else {
    raw.deallocate()
    return body(nil, nil)
  }
  let wordCount = ringWordCount(count: count, stride: stride)
  let cells = UnsafeMutableBufferPointer<Atomic<UInt32>>(
    start: raw.bindMemory(to: Atomic<UInt32>.self, capacity: wordCount), count: wordCount)
  defer {
    cells.deinitialize()
    raw.deallocate()
  }
  return body(mapping, cells)
}

private func evaluateEndpointRing(_ decoded: DecodedRingCase) -> RingScenarioResult {
  var result = RingScenarioResult()
  let geometry = RingGeometry(count: decoded.count, stride: decoded.stride)
  result.edges.insert(geometry.valid() ? "geometry.valid" : "geometry.invalid")
  result.edges.insert("geometry.count.\(decoded.count)")
  result.edges.insert("geometry.stride.\(decoded.stride)")
  // A port's two rings carry 64-byte records only (section 10.5 rule 1). The
  // 128-byte entry size of A.4 belongs to other ring protocols, so the port
  // ring's initializer has to refuse it like any other geometry it cannot
  // serve.
  let portRing = geometry.valid() && decoded.stride == 64
  if geometry.valid() && !portRing { result.edges.insert("geometry.not-a-port-ring") }
  guard decoded.count <= 512 else {
    result.outcome = portRing ? .geometryDeferred : .geometryRejected
    result.edges.insert(portRing ? "geometry.scale-deferred" : "geometry.invalid-rejected")
    return result
  }

  return withFuzzRing(count: decoded.count, stride: decoded.stride) { mapping, cells in
    guard let mapping, let cells else {
      result.outcome = .geometryRejected
      result.edges.insert("mapping.rejected")
      if portRing { result.counterexample = true }
      return result
    }
    result.edges.insert("mapping.initialized")
    mutateHeader(cells: cells, mode: decoded.headerMode, completion: decoded.completion)
    let headerShouldAttach = decoded.headerMode == 0
    var producer = mapping.endpoint(completion: decoded.completion, producer: true)
    var consumer = mapping.endpoint(completion: decoded.completion, producer: false)
    if producer == nil || consumer == nil {
      result.outcome = .attachRejected
      result.edges.insert("attach.rejected")
      if headerShouldAttach && portRing { result.counterexample = true }
      return result
    }
    result.edges.insert("attach.accepted")
    if !headerShouldAttach || !portRing {
      result.counterexample = true
      return result
    }

    if decoded.wrongSideFirst {
      var record = RingRecord()
      if case .wrongSide = producer!.pop(into: &record) {
        result.edges.insert("role.producer-pop-rejected")
      } else { result.counterexample = true }
      if case .wrongSide = consumer!.push(record) {
        result.edges.insert("role.consumer-push-rejected")
      } else { result.counterexample = true }
    }

    var expected: [UInt32] = []
    var nextValue = decoded.seed & 0xffff_ffff == 0 ? 1 : UInt32(truncatingIfNeeded: decoded.seed)
    let total = min(decoded.operations + Int(decoded.count) + decoded.prefillExtra, 160)
    var corrupted = false
    var sawInvalid = false
    var invalidObservedByProducer = false
    var sawWait = false
    var transferred = 0

    func makeRecord() -> RingRecord {
      var record = RingRecord()
      nextValue = nextValue &* 1_664_525 &+ 1_013_904_223
      record.words[0] = nextValue
      record.words[1] = ~nextValue
      let last = Int(decoded.stride / 4) - 1
      if last >= 0 { record.words[last] = nextValue ^ 0x52c1_a977 }
      return record
    }
    func check(_ record: RingRecord) -> Bool {
      guard let first = expected.first else { return false }
      let last = Int(decoded.stride / 4) - 1
      return record.words[0] == first && record.words[1] == ~first
        && (last < 0 || record.words[last] == (first ^ 0x52c1_a977))
    }

    for step in 0..<total {
      let preferPush = step < Int(decoded.count) + decoded.prefillExtra
        || ((decoded.seed + UInt64(step)) & 1 == 0 && expected.count <= Int(decoded.count) / 2)
      let injectionStep = decoded.corruptionAt % max(1, total)
      if !corrupted && decoded.corruptionMode != 0 && step == injectionStep {
        corrupted = true
        // Corrupt exactly the cursor the next operation must inspect.
        // Indices are free-running and wrap (A.4), so no absolute value is
        // out of range by itself: what a peer may not do is move its cursor
        // backwards or more than a ring's worth from where the two sides
        // stand. Displace the cursor by a distance strictly between one
        // ring and a whole lap short of one ring, which is invalid wherever
        // the cursors are, including across the wrap.
        let victimProducer = !preferPush
        let at = cursorCell(completion: decoded.completion, producer: victimProducer)
        let current = cells[at].load(ordering: .sequentiallyConsistent)
        let span = (UInt64(1) << 32) - 2 * UInt64(decoded.count) - 1
        let distance = UInt64(decoded.count) + 1 + decoded.cursorEntropy % span
        cells[at].store(
          current &+ UInt32(truncatingIfNeeded: distance), ordering: .sequentiallyConsistent)
        result.edges.insert("cursor.hostile-write")
      }

      if preferPush {
        let record = makeRecord()
        switch producer!.push(record) {
        case .transferred(let notify):
          expected.append(record.words[0])
          transferred += 1
          result.edges.insert(notify ? "notify.peer-idle" : "notify.not-needed")
        case .wait:
          sawWait = true
          result.edges.insert("operation.producer-wait-capacity")
        case .invalidPeer:
          sawInvalid = true
          invalidObservedByProducer = true
          result.edges.insert("cursor.invalid-producer")
          if !corrupted { result.counterexample = true }
        default:
          // An endpoint used from its own side answers nothing else.
          result.counterexample = true
        }
      } else {
        var record = RingRecord()
        switch consumer!.pop(into: &record) {
        case .transferred(let notify):
          transferred += 1
          result.edges.insert(notify ? "notify.consumer-idle" : "notify.consumer-not-needed")
          if !check(record) {
            result.failures.insert("lost-duplicated-or-misordered-completion")
            result.counterexample = true
          } else {
            expected.removeFirst()
          }
        case .wait:
          sawWait = true
          result.edges.insert(expected.isEmpty ? "operation.consumer-wait-empty" : "operation.consumer-wait-corrupt")
          if !expected.isEmpty && !corrupted { result.counterexample = true }
        case .invalidPeer:
          sawInvalid = true
          invalidObservedByProducer = false
          result.edges.insert("cursor.invalid-consumer")
          if !corrupted { result.counterexample = true }
        default:
          // An endpoint used from its own side answers nothing else.
          result.counterexample = true
        }
      }
      if sawInvalid { break }
    }
    result.operations = transferred
    if sawInvalid {
      // A fail-closed cursor violation is permanent. Reusing the endpoint
      // after repairing shared memory must never resurrect the ring.
      writeCursor(cells: cells, completion: decoded.completion, producer: true, value: 0)
      writeCursor(cells: cells, completion: decoded.completion, producer: false, value: 0)
      var record = RingRecord()
      let again: RingStep
      if invalidObservedByProducer {
        again = producer!.push(record)
      } else {
        again = consumer!.pop(into: &record)
      }
      if again == .invalidPeer {
        result.edges.insert("cursor.invalid-latched")
      } else {
        result.counterexample = true
      }
      result.outcome = .invalidPeerRejected
    } else {
      result.outcome = sawWait ? .waited : .transferred
    }
    return result
  }
}

private func evaluateCompletionCapacity(_ decoded: DecodedRingCase) -> RingScenarioResult {
  var result = RingScenarioResult()
  guard !decoded.completion, decoded.stride == 64, decoded.count == 64, decoded.headerMode == 0,
    decoded.corruptionMode == 0
  else {
    result.edges.insert("completion-capacity.not-selected")
    return result
  }
  return withFuzzRing(count: 64, stride: 64) { mapping, cells in
    guard let mapping, cells != nil else {
      result.counterexample = true
      return result
    }
    guard var user = mapping.endpoint(completion: false, producer: true),
      var kernel = PortSubmissions(fresh: mapping.storage)
    else {
      result.counterexample = true
      return result
    }
    var values: [UInt32] = []
    for index in 0..<4 {
      var record = RingRecord()
      record.words[0] = UInt32(0x6300 + index)
      record.words[15] = ~record.words[0]
      values.append(record.words[0])
      guard case .transferred = user.push(record) else {
        result.counterexample = true
        return result
      }
    }
    var captureCalls = 0
    var captured: [UInt32] = []
    let first = kernel.drain(budget: decoded.budget) { record in
      captureCalls += 1
      captured.append(record.words[0])
      switch decoded.capacityMode {
      case 0: return true
      case 1: return captureCalls != 1
      case 2: return false
      case 3: return captureCalls & 1 == 0
      default: return captureCalls > 2
      }
    }
    if first.stop == .capacity {
      result.capacityRejections += 1
      result.edges.insert("completion-capacity.hit")
    } else {
      result.edges.insert("completion-capacity.not-hit")
    }
    if first.count == 0, captured.count == 1, captured[0] != values[0] {
      result.failures.insert("lost-duplicated-or-misordered-completion")
      result.counterexample = true
    }

    var secondCaptured: [UInt32] = []
    let second = kernel.drain(budget: 8) { record in
      secondCaptured.append(record.words[0])
      return true
    }
    result.operations = Int(first.count + second.count)
    // A capture-side capacity refusal is backpressure, never acknowledgement.
    // The first record must be redelivered exactly once ahead of its successors.
    if decoded.capacityMode != 0 {
      if secondCaptured.first != values[0] || Set(secondCaptured).count != secondCaptured.count {
        result.failures.insert("lost-duplicated-or-misordered-completion")
        result.counterexample = true
      }
    }
    if second.count == 0 && !secondCaptured.isEmpty {
      result.counterexample = true
    }
    result.edges.insert("completion-capacity.stop.\(second.stop)")
    result.outcome = first.stop == .capacity ? .waited : .transferred
    return result
  }
}

/// Execute one input against the production ring endpoint and submission
/// drain implementation. The host model deliberately shares hostile memory
/// with the implementation; running this same evaluator in architecture
/// guests remains required for acceptance.
public func evaluateRingFuzzInput(_ input: RingFuzzInput) -> RingFuzzEvaluation {
  let decoded = decode(input)
  var endpoint = evaluateEndpointRing(decoded)
  let capacity = evaluateCompletionCapacity(decoded)
  endpoint.operations += capacity.operations
  endpoint.capacityRejections += capacity.capacityRejections
  endpoint.edges.formUnion(capacity.edges)
  endpoint.failures.formUnion(capacity.failures)
  endpoint.counterexample = endpoint.counterexample || capacity.counterexample
  return RingFuzzEvaluation(
    outcome: endpoint.outcome, operations: endpoint.operations,
    capacityRejections: endpoint.capacityRejections, coverageEdges: endpoint.edges,
    failures: endpoint.failures, counterexample: endpoint.counterexample)
}

private struct XorShift64 {
  var state: UInt64
  init(seed: UInt64) { state = seed == 0 ? 0x9e37_79b9_7f4a_7c15 : seed }
  mutating func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
}

/// Coverage-guided continuous ring fuzzer. Corpus membership is earned only
/// by an input exposing a new protocol edge; every iteration mutates exactly
/// one of the four contract populations.
public struct RingFuzzEngine {
  public private(set) var corpus: [RingFuzzInput] = []
  public private(set) var counterexampleInputs: [RingFuzzInput] = []
  public private(set) var knownEdges: Set<String> = []
  public private(set) var failures: Set<String> = []
  public private(set) var executions: Int = 0
  public private(set) var counterexamples: Int = 0
  private var random: XorShift64

  public init(seed: UInt64) {
    random = XorShift64(seed: seed)
    for input in Self.seedCorpus() { execute(input) }
  }

  public var coverageEdgeCount: Int { knownEdges.count }
  public var corpusEntryCount: Int { corpus.count }

  public static func seedCorpus() -> [RingFuzzInput] {
    var seeds: [RingFuzzInput] = []
    for completion in 0..<2 {
      for geometry in 0..<12 {
        for corruption in [0, 1, 2, 3, 6] {
          var bytes = [UInt8](repeating: 0, count: RingFuzzInput.byteCount)
          bytes[0] = UInt8(completion)
          bytes[1] = UInt8(geometry)
          bytes[2] = UInt8((geometry + completion) % 5)
          bytes[4] = UInt8(corruption)
          bytes[5] = UInt8((3 + geometry * 11 + corruption * 7) % 96)
          bytes[6] = UInt8((geometry * 5 + corruption) % 76)
          bytes[8] = UInt8((geometry + corruption) % 5)
          bytes[9] = UInt8((geometry + completion) % 8)
          for index in 12..<RingFuzzInput.byteCount {
            bytes[index] = UInt8((index * 31 + geometry * 7 + corruption * 3 + completion) & 0xff)
          }
          // Keep structural control mixers deterministic while leaving the
          // mutation populations themselves nonzero and varied.
          bytes[16] = 0
          bytes[17] = 0
          bytes[18] = 0
          bytes[19] = 0
          for index in 20...31 { bytes[index] = 0 }
          bytes[32] = 0
          bytes[33] = 0
          bytes[64] = 0
          bytes[65] = 0
          bytes[66] = 0
          bytes[96] = 0
          bytes[97] = 0
          for index in 98...111 { bytes[index] = 0 }
          seeds.append(RingFuzzInput(bytes: bytes))
        }
      }
    }
    return seeds
  }

  private mutating func execute(_ input: RingFuzzInput) {
    executions += 1
    let evaluation = evaluateRingFuzzInput(input)
    if evaluation.counterexample {
      counterexamples += 1
      if counterexampleInputs.count < 64 && !counterexampleInputs.contains(input) {
        counterexampleInputs.append(input)
      }
    }
    failures.formUnion(evaluation.failures)
    let new = evaluation.coverageEdges.subtracting(knownEdges)
    guard !new.isEmpty else { return }
    knownEdges.formUnion(evaluation.coverageEdges)
    corpus.append(input)
    if corpus.count > 1024 { corpus.removeFirst() }
  }

  private mutating func mutate(_ input: RingFuzzInput, _ mutation: RingFuzzMutation) -> RingFuzzInput {
    var bytes = input.bytes
    let range = mutation.byteRange
    let width = range.upperBound - range.lowerBound + 1
    switch random.next() % 5 {
    case 0:
      let at = range.lowerBound + Int(random.next() % UInt64(width))
      bytes[at] ^= UInt8(1) << UInt8(random.next() % 8)
    case 1:
      let at = range.lowerBound + Int(random.next() % UInt64(width))
      let value = UInt8(truncatingIfNeeded: random.next())
      bytes[at] ^= value == 0 ? 1 : value
    case 2:
      let at = range.lowerBound + Int(random.next() % UInt64(width))
      let delta = UInt8(truncatingIfNeeded: 1 + random.next() % 31)
      bytes[at] = random.next() & 1 == 0 ? bytes[at] &+ delta : bytes[at] &- delta
    case 3:
      let count = min(8, width)
      let at = range.lowerBound + Int(random.next() % UInt64(width - count + 1))
      var word = random.next()
      for offset in 0..<count {
        bytes[at + offset] = UInt8(truncatingIfNeeded: word)
        word >>= 8
      }
    default:
      let at = range.lowerBound + Int(random.next() % UInt64(width))
      bytes[at] = random.next() & 1 == 0 ? 0 : .max
    }
    return RingFuzzInput(bytes: bytes)
  }

  public mutating func run(iterations: Int) {
    guard iterations > 0, !corpus.isEmpty else { return }
    for _ in 0..<iterations {
      let baseIndex = Int(random.next() % UInt64(corpus.count))
      let mutation = RingFuzzMutation.allCases[Int(random.next() % UInt64(RingFuzzMutation.allCases.count))]
      execute(mutate(corpus[baseIndex], mutation))
    }
  }

  /// Strict machine-readable health prefix consumed by the conformance
  /// controller. Corpus and counterexample evidence follows the terminator
  /// in the host driver, outside this stable prefix.
  public func healthPrefix(
    collection: String, arch: String, build: String, run: String, active: Bool
  ) -> String {
    var lines = [
      "tarwin-fuzz-health\tv1\t26.11.1",
      "collection\t\(collection)",
      "key\tring.continuous-fuzz",
      "arch\t\(arch)",
      "build\t\(build)",
      "run\t\(run)",
      "method\tcoverage-guided",
      "surface\tport-ring-protocol",
      "inputs\tvalid-and-invalid",
      "coverage-edges\t\(coverageEdgeCount)",
      "corpus-entries\t\(corpusEntryCount)",
      "executions\t\(executions)",
      "counterexamples\t\(counterexamples)",
      "failures\t\(failures.isEmpty ? "none" : failures.sorted().joined(separator: ","))",
      "active\t\(active ? "true" : "false")",
    ]
    for mutation in RingFuzzMutation.allCases {
      lines.append("mutation\t\(mutation.rawValue)\tenabled")
    }
    lines.append("end\ttarwin-fuzz-health")
    return lines.joined(separator: "\n") + "\n"
  }
}
