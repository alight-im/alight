import XCTest
@testable import TarwinDeviceKit

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitRemovalFuzzingTests: XCTestCase {
  private func record() -> [UInt8] {
    [UInt8](repeating: 0, count: 112)
  }

  private func run(
    _ input: [UInt8], operations: UInt64 = 256
  ) -> DeviceKitFuzzOutcome {
    var budget = DeviceKitFuzzBudget(operations: operations)
    return executeDeviceKitRemovalFuzzInput(input, budget: &budget)
  }

  private func makeRemovalRecord() -> [UInt8] {
    var input = record()
    // One orderly root script: prepare the root, then stop it. Root identity
    // is boundary evidence but is not needed by the serialized script itself.
    input[1] = 1

    var base = 16
    input[base] = 0  // start the serialized machine and independent batch

    base = 16 + 1 * 10
    input[base] = 2  // complete the exact first serialized preparation
    input[base + 4] = 0

    base = 16 + 2 * 10
    input[base] = 2  // exact stop completion with a bounded driver failure
    input[base + 4] = 4
    input[base + 5] = 3

    base = 16 + 3 * 10
    input[base] = 4  // exact batch completion of the independent preparation
    input[base + 4] = 1

    base = 16 + 4 * 10
    input[base] = 4  // exact batch completion of the stop reaches the barrier
    input[base + 4] = 0

    base = 16 + 5 * 10
    input[base] = 1  // retry after completion is an empty inventory

    base = 16 + 6 * 10
    input[base] = 6  // all-ones completion evidence is hostile but ordinary

    base = 16 + 7 * 10
    input[base] = 5  // repeated batch start remains an idempotent inventory
    return input
  }

  func testSerializedAndBatchRemovalScriptsCompleteTogether() {
    guard case .completed(let coverage) = run(makeRemovalRecord()) else {
      return XCTFail("an exact removal execution script did not complete")
    }
    XCTAssertFalse(coverage.isEmpty)
  }

  func testOverlappingSubtreesAreRejectedAsOrdinaryInput() {
    var input = makeRemovalRecord()
    input[0] = 0x40  // force a second subtree population
    input[4] = 1  // give it the first plan's root
    guard case .completed = run(input) else {
      return XCTFail("overlapping removal evidence became a target failure")
    }
  }

  func testForeignAndStaleGenerationsAreOrdinaryInput() {
    var input = makeRemovalRecord()
    input[16 + 1 * 10 + 3] = 1  // stale single completion generation
    input[16 + 3 * 10 + 3] = 4  // all-ones batch completion generation
    guard case .completed = run(input) else {
      return XCTFail("foreign removal generations became a target failure")
    }
  }

  func testLongDriverFailureTextIsBoundedHostileInput() {
    var input = makeRemovalRecord()
    input[16 + 2 * 10 + 5] = 5  // text beyond the removal failure bound
    guard case .completed = run(input) else {
      return XCTFail("oversized driver failure text became a target failure")
    }
  }

  func testEmptyIndependentBatchCompletesImmediately() {
    var input = record()
    input[0] = 0x20  // no removal plans at all
    guard case .completed = run(input) else {
      return XCTFail("an empty removal batch became a target failure")
    }
  }

  func testForeignEvidenceIsDeterministic() {
    var input = makeRemovalRecord()
    input[16 + 6 * 10 + 3] = 7
    XCTAssertEqual(run(input), run(input))
  }

  func testScriptsHonorTheCooperativeBudget() {
    XCTAssertEqual(run(makeRemovalRecord(), operations: 1), .incomplete)
  }

  func testCampaignExecutesTheRemovalAdapter() {
    var overlapping = makeRemovalRecord()
    overlapping[0] = 0x40
    overlapping[4] = 1
    var empty = record()
    empty[0] = 0x20
    var foreign = makeRemovalRecord()
    foreign[16 + 6 * 10 + 3] = 7
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0x8e10a1, iterations: 96,
      maximumInputBytes: 128, maximumCorpusEntries: 64, operationBudget: 192)!
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [record(), makeRemovalRecord(), overlapping, empty, foreign],
      execute: executeDeviceKitRemovalFuzzInput)
    XCTAssertNil(result.failure)
    XCTAssertEqual(result.executions, 96)
    XCTAssertGreaterThan(result.coverageEdges, 0)
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func measure(records: Int) -> UInt64 {
    var input: [UInt8] = []
    for index in 0..<records {
      input.append(contentsOf: index == 0 ? makeRemovalRecord() : record())
    }
    var best = UInt64.max
    for _ in 0..<6 {
      let start = Self.nanoseconds()
      guard case .completed = run(input, operations: UInt64(records * 40)) else {
        XCTFail("removal benchmark script did not complete")
        break
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return best
  }

  /// Records, scripts and concurrent subtrees are bounded, so execution cost
  /// follows scripted events rather than campaign history or retained state.
  func testExecutionBenchmarkScalesWithScriptOperationsNotHistory() {
    let small = measure(records: 8)
    let large = measure(records: 64)
    print("Removal fuzz oracle benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 12 + 5_000_000,
      "removal fuzz oracle cost grew faster than linear script execution")
  }
}
