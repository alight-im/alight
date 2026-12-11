import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitFuzzingTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  func testMutationIsDeterministicAndBounded() {
    var first = DeviceKitFuzzMutator(seed: 0x5150)
    var second = DeviceKitFuzzMutator(seed: 0x5150)
    let seed = Array(0..<64).map(UInt8.init)
    let mate = Array(repeating: UInt8(0xa5), count: 64)
    for _ in 0..<128 {
      let a = first.mutate(seed, mate: mate, maximumBytes: 96)
      let b = second.mutate(seed, mate: mate, maximumBytes: 96)
      XCTAssertEqual(a, b)
      XCTAssertFalse(a.isEmpty)
      XCTAssertLessThanOrEqual(a.count, 96)
    }

    // An empty seed can still grow into nonempty coverage-producing input;
    // mutation is a behavioral fuzz input generator, not a no-op pass over
    // an empty corpus.
    var empty = DeviceKitFuzzMutator(seed: 1)
    XCTAssertFalse(empty.mutate([], mate: [], maximumBytes: 8).isEmpty)
  }

  func testCampaignCollectsCoverageAndAdmitsInterestingInputs() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 7, iterations: 64, maximumInputBytes: 64,
      maximumCorpusEntries: 32, operationBudget: 16)!
    let result = runDeviceKitFuzzCampaign(configuration: configuration, seeds: [[1, 2, 3]]) {
      input, budget in
      guard budget.consume() else { return .incomplete }
      return .completed(coverage: input.isEmpty ? [] : [UInt64(input[0] & 3)])
    }
    XCTAssertNil(result.failure)
    XCTAssertEqual(result.executions, 64)
    XCTAssertGreaterThan(result.coverageEdges, 0)
    XCTAssertGreaterThanOrEqual(result.corpusEntries, 1)
  }

  func testTargetMustConsumeWork() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 1, iterations: 1)!
    let result = runDeviceKitFuzzCampaign(configuration: configuration, seeds: [[1]]) { _, _ in
      .completed(coverage: [])
    }
    XCTAssertEqual(result.failure?.violation, .targetDidNotConsumeBudget)
    XCTAssertEqual(result.failure?.iteration, 0)
  }

  func testExhaustedTargetIsAHangAndInputIsPreserved() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 1, iterations: 1, operationBudget: 2)!
    let result = runDeviceKitFuzzCampaign(configuration: configuration, seeds: [[9]]) { _, budget in
      _ = budget.consume()
      _ = budget.consume()
      _ = budget.consume()
      return .incomplete
    }
    XCTAssertEqual(result.failure?.violation, .hang)
    XCTAssertNotNil(result.failure?.input)
  }

  func testSeedsExecuteExactlyBeforeMutation() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 3, iterations: 4, maximumInputBytes: 16)!
    let result = runDeviceKitFuzzCampaign(configuration: configuration, seeds: [[9], [8]]) {
      input, budget in
      guard budget.consume() else { return .incomplete }
      return input == [8] ? .violation(.invariant(42)) : .completed(coverage: [])
    }
    XCTAssertEqual(result.failure?.iteration, 1)
    XCTAssertEqual(result.failure?.input, [8])
    XCTAssertEqual(result.failure?.violation, .invariant(42))
  }

  func testSeedPopulationDoesNotExceedCorpusBound() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 4, iterations: 3,
      maximumInputBytes: 16, maximumCorpusEntries: 2)!
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration, seeds: [[1], [2], [3]]
    ) { input, budget in
      guard budget.consume() else { return .incomplete }
      return .completed(coverage: input.map(UInt64.init))
    }
    XCTAssertNil(result.failure)
    XCTAssertEqual(result.executions, 3)
    XCTAssertLessThanOrEqual(result.corpusEntries, 2)
  }

  func testCampaignIsExactlyReproducible() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 99, iterations: 32, maximumInputBytes: 32)!
    func run() -> DeviceKitFuzzCampaignResult {
      runDeviceKitFuzzCampaign(configuration: configuration, seeds: [[0, 1]]) { input, budget in
        guard budget.consume() else { return .incomplete }
        if input.count > 25 { return .violation(.invariant(1)) }
        return .completed(coverage: [UInt64(input.count)])
      }
    }
    XCTAssertEqual(run(), run())
  }

  /// Corpus scale shape: mutation chooses one input and one mate directly,
  /// so a full corpus must not make each fuzz iteration scan every retained
  /// input. The allowance is generous for shared-machine noise but far below
  /// the eightfold growth a per-entry scan would show between these bounds.
  func testCampaignCorpusBenchmarkAtCorpusLimit() {
    func seeds(_ count: Int) -> [[UInt8]] {
      (0..<count).map { [UInt8($0), 1, 2, 3, 4, 5, 6, 7] }
    }
    func measure(_ count: Int, iterations: Int) -> UInt64 {
      let configuration = DeviceKitFuzzConfiguration(
        side: .deviceResponses, seed: 0xbeef, iterations: iterations,
        maximumInputBytes: 64, maximumCorpusEntries: count, operationBudget: 2)!
      let start = Self.nanoseconds()
      let result = runDeviceKitFuzzCampaign(configuration: configuration, seeds: seeds(count)) {
        input, budget in
        guard budget.consume() else { return .incomplete }
        return .completed(coverage: input.isEmpty ? [] : [UInt64(input[0])])
      }
      let end = Self.nanoseconds()
      XCTAssertNil(result.failure)
      XCTAssertEqual(result.executions, iterations)
      return end - start
    }

    let iterations = 2_048
    let small = measure(16, iterations: iterations)
    let large = measure(128, iterations: iterations)
    print("DeviceKit fuzz corpus benchmark: \(small) ns small, \(large) ns large for \(iterations) iterations")
    XCTAssertLessThanOrEqual(
      large, small * 3 + 2_000_000,
      "fuzz iteration cost grew toward a full-corpus scan at 128 entries")
  }

  private func writeUInt32(_ value: UInt32, at offset: Int, bytes: inout [UInt8]) {
    bytes[offset] = UInt8(truncatingIfNeeded: value)
    bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
    bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }

  private func corpusDecodeError(_ bytes: [UInt8]) -> DeviceKitFuzzCorpusDecodeError? {
    guard case .failure(let error) = DeviceKitFuzzCorpus.decode(bytes) else { return nil }
    return error
  }

  func testPersistentCorpusRoundTripIsByteExactAndCanonical() {
    var corpus = DeviceKitFuzzCorpus(
      side: .deviceResponses, maximumInputBytes: 32, maximumEntries: 4)!
    XCTAssertTrue(corpus.admit(input: [3, 1, 4]))
    XCTAssertTrue(corpus.admit(input: [0]))
    XCTAssertEqual(corpus.inputs, [[3, 1, 4], [0]])

    let encoded = corpus.encode()
    XCTAssertEqual(Array(encoded.prefix(4)), [0x44, 0x4b, 0x46, 0x43])
    guard case .success(let decoded) = DeviceKitFuzzCorpus.decode(encoded) else {
      return XCTFail("a corpus emitted by the encoder did not decode")
    }
    XCTAssertEqual(decoded, corpus)
    XCTAssertEqual(decoded.encode(), encoded)
  }

  func testPersistentCorpusEncodingUsesExactStableLayout() {
    var corpus = DeviceKitFuzzCorpus(
      side: .deviceResponses, maximumInputBytes: 32, maximumEntries: 4)!
    XCTAssertTrue(corpus.admit(input: [7]))
    let expected: [UInt8] = [
      0x44, 0x4b, 0x46, 0x43,  // DKFC
      1, 0, 0, 0,  // version
      2, 0, 0, 0,  // deviceResponses
      32, 0, 0, 0,  // maximum input bytes
      4, 0, 0, 0,  // maximum entries
      1, 0, 0, 0,  // entry count
      0, 0, 0, 0, 0, 0, 0, 0,  // reserved
      1, 0, 0, 0,  // input length
      7,  // input
    ]
    XCTAssertEqual(corpus.encode(), expected)
    guard case .success(let decoded) = DeviceKitFuzzCorpus.decode(expected) else {
      return XCTFail("the stable corpus vector did not decode")
    }
    XCTAssertEqual(decoded, corpus)
  }

  func testPersistentCorpusDecodeRejectsMalformedBytesExactly() {
    var corpus = DeviceKitFuzzCorpus(
      side: .deviceResponses, maximumInputBytes: 32, maximumEntries: 1)!
    XCTAssertTrue(corpus.admit(input: [7]))
    let valid = corpus.encode()

    XCTAssertEqual(corpusDecodeError(Array(valid.prefix(31))), .truncatedHeader)
    var bytes = valid
    bytes[0] = 0
    XCTAssertEqual(corpusDecodeError(bytes), .badMagic)

    bytes = valid
    writeUInt32(2, at: 4, bytes: &bytes)
    XCTAssertEqual(corpusDecodeError(bytes), .unsupportedVersion(2))

    bytes = valid
    bytes[24] = 1
    XCTAssertEqual(corpusDecodeError(bytes), .reservedNonzero)

    bytes = valid
    writeUInt32(2, at: 20, bytes: &bytes)
    XCTAssertEqual(corpusDecodeError(bytes), .entryCountExceedsCapacity)

    bytes = valid
    writeUInt32(0, at: 32, bytes: &bytes)
    XCTAssertEqual(corpusDecodeError(bytes), .emptyInput(0))

    bytes = valid
    writeUInt32(33, at: 32, bytes: &bytes)
    XCTAssertEqual(corpusDecodeError(bytes), .oversizedInput(0))

    XCTAssertEqual(corpusDecodeError(Array(valid.dropLast())), .truncatedEntry(0))
    XCTAssertEqual(corpusDecodeError(valid + [0]), .trailingBytes)
  }

  func testPersistentCampaignRefusesMismatchedCorpusShapeBeforeExecution() {
    var corpus = DeviceKitFuzzCorpus(
      side: .familyProtocolMessages, maximumInputBytes: 32, maximumEntries: 4)!
    XCTAssertTrue(corpus.admit(input: [1]))
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 1, iterations: 1,
      maximumInputBytes: 32, maximumCorpusEntries: 4)!
    var executed = false
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration, seeds: [], corpus: &corpus
    ) { _, budget in
      executed = true
      _ = budget.consume()
      return .completed(coverage: [])
    }
    XCTAssertNil(result)
    XCTAssertFalse(executed)
  }

  func testPersistentCorpusRecomputesCoverageBeforeMutation() {
    var corpus = DeviceKitFuzzCorpus(
      side: .deviceResponses, maximumInputBytes: 32, maximumEntries: 4)!
    XCTAssertTrue(corpus.admit(input: [9, 8, 7]))
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 11, iterations: 2,
      maximumInputBytes: 32, maximumCorpusEntries: 4)!
    var seen: [[UInt8]] = []
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration, seeds: [], corpus: &corpus
    ) { input, budget in
      seen.append(input)
      guard budget.consume() else { return .incomplete }
      return .completed(coverage: [77])
    }
    XCTAssertNil(result?.failure)
    XCTAssertEqual(seen[0], [9, 8, 7])
    XCTAssertEqual(result?.coverageEdges, 1)
    XCTAssertEqual(result?.corpusEntries, 1)
    XCTAssertEqual(corpus.inputs.count, 1)
  }

  func testPersistentCorpusInputsExecuteBeforeMutation() {
    let retained: [UInt8] = [250, 251, 252]
    var corpus = DeviceKitFuzzCorpus(
      side: .deviceResponses, maximumInputBytes: 32, maximumEntries: 4)!
    XCTAssertTrue(corpus.admit(input: retained))
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 5, iterations: 2,
      maximumInputBytes: 32, maximumCorpusEntries: 4)!
    var seen: [[UInt8]] = []
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration, seeds: [], corpus: &corpus
    ) { input, budget in
      seen.append(input)
      guard budget.consume() else { return .incomplete }
      return .completed(coverage: [])
    }
    XCTAssertNil(result?.failure)
    XCTAssertEqual(seen.count, 2)
    XCTAssertEqual(seen[0], retained)
    var mutator = DeviceKitFuzzMutator(seed: configuration.seed)
    let expected = mutator.mutate(retained, mate: retained, maximumBytes: 32)
    XCTAssertEqual(seen[1], expected)
    XCTAssertNotEqual(seen[1], retained)
  }

  func testPersistentEmptyCorpusUsesSyntheticSeedOnce() {
    var corpus = DeviceKitFuzzCorpus(
      side: .deviceResponses, maximumInputBytes: 16, maximumEntries: 4)!
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 13, iterations: 1,
      maximumInputBytes: 16, maximumCorpusEntries: 4)!
    var seen: [[UInt8]] = []
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration, seeds: [], corpus: &corpus
    ) { input, budget in
      seen.append(input)
      guard budget.consume() else { return .incomplete }
      return .completed(coverage: [])
    }
    XCTAssertNil(result?.failure)
    XCTAssertEqual(seen, [[0]])
    XCTAssertEqual(corpus.inputs, [[0]])
    XCTAssertEqual(result?.corpusEntries, 1)
  }

  func testPersistentCampaignAppendsNewSeedsAfterExistingInputs() {
    var corpus = DeviceKitFuzzCorpus(
      side: .deviceResponses, maximumInputBytes: 16, maximumEntries: 4)!
    XCTAssertTrue(corpus.admit(input: [9]))
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 7, iterations: 3,
      maximumInputBytes: 16, maximumCorpusEntries: 4)!
    var seen: [[UInt8]] = []
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration, seeds: [[1], [2]], corpus: &corpus
    ) { input, budget in
      seen.append(input)
      guard budget.consume() else { return .incomplete }
      return .completed(coverage: [UInt64(input[0])])
    }
    XCTAssertNil(result?.failure)
    XCTAssertEqual(seen, [[9], [1], [2]])
    XCTAssertEqual(corpus.inputs, [[9], [1], [2]])
    XCTAssertEqual(result?.coverageEdges, 3)
  }

  func testPersistentCorpusRoundTripReplaysDeterministically() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 99, iterations: 24,
      maximumInputBytes: 32, maximumCorpusEntries: 16)!
    func target(_ input: [UInt8], _ budget: inout DeviceKitFuzzBudget) -> DeviceKitFuzzOutcome {
      guard budget.consume() else { return .incomplete }
      return .completed(coverage: [UInt64(input.count), UInt64(input[0] % 5)])
    }

    var first = DeviceKitFuzzCorpus(configuration: configuration)
    let initial = runDeviceKitFuzzCampaign(
      configuration: configuration, seeds: [[1, 2]], corpus: &first, execute: target)
    XCTAssertNil(initial?.failure)
    let encoded = first.encode()
    guard case .success(let decoded) = DeviceKitFuzzCorpus.decode(encoded) else {
      return XCTFail("the persisted first-pass corpus did not decode")
    }

    var left = decoded
    var right = decoded
    let leftResult = runDeviceKitFuzzCampaign(
      configuration: configuration, seeds: [], corpus: &left, execute: target)
    let rightResult = runDeviceKitFuzzCampaign(
      configuration: configuration, seeds: [], corpus: &right, execute: target)
    XCTAssertEqual(leftResult, rightResult)
    XCTAssertEqual(left, right)
    XCTAssertEqual(left.encode(), right.encode())
  }
}
