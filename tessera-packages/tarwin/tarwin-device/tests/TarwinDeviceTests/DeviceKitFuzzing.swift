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
}
