import TarwinTime
import XCTest

final class RvSstcCapabilityTests: XCTestCase {
  func testProbeExercisesEveryBitAndRestoresTheInitialCompare() {
    var compare = UInt64(0x5a5a_0000_0000_00aa)
    var writes: [UInt64] = []
    var reads = 0
    let proof = proveRvSstcCapability(
      hart: 9, currentHart: { 9 },
      readCompare: { reads += 1; return compare },
      writeCompare: { value in writes.append(value); compare = value; return true })
    guard case .success(let capability) = proof else {
      return XCTFail("writable comparator refused")
    }
    XCTAssertEqual(capability.hart, 9)
    XCTAssertEqual(writes, [~UInt64(0x5a5a_0000_0000_00aa), 0x5a5a_0000_0000_00aa])
    XCTAssertEqual(reads, 3)
    XCTAssertEqual(compare, 0x5a5a_0000_0000_00aa)
  }

  func testProofNeverCrossesHartsOrManufacturesCapabilityFromUnavailableCSR() {
    var accessed = false
    XCTAssertEqual(
      proveRvSstcCapability(
        hart: 4, currentHart: { nil },
        readCompare: { accessed = true; return 0 }, writeCompare: { _ in true }),
      .failure(.hartUnavailable))
    XCTAssertEqual(
      proveRvSstcCapability(
        hart: 4, currentHart: { 5 },
        readCompare: { accessed = true; return 0 }, writeCompare: { _ in true }),
      .failure(.wrongHart(expected: 4, actual: 5)))
    XCTAssertFalse(accessed)

    XCTAssertEqual(
      proveRvSstcCapability(
        hart: 4, currentHart: { 4 }, readCompare: { nil }, writeCompare: { _ in true }),
      .failure(.compareUnavailable))
    XCTAssertEqual(
      proveRvSstcCapability(
        hart: 4, currentHart: { 4 }, readCompare: { 0 }, writeCompare: { _ in false }),
      .failure(.probeWriteRefused))
  }

  func testExactReadbacksGateTheTokenAndExposeTheObservedWord() {
    var compare = UInt64(0)
    XCTAssertEqual(
      proveRvSstcCapability(
        hart: 2, currentHart: { 2 },
        readCompare: { compare & ~UInt64(1) },
        writeCompare: { value in compare = value; return true }),
      .failure(.probeUnproven(
        expected: UInt64.max, actual: UInt64.max & ~UInt64(1))))

    compare = 1
    var writes = 0
    XCTAssertEqual(
      proveRvSstcCapability(
        hart: 2, currentHart: { 2 },
        readCompare: { compare },
        writeCompare: { value in
          writes += 1
          compare = writes == 2 ? compare ^ 8 : value
          return true
        }),
      .failure(.restoreUnproven(expected: 1, actual: (~UInt64(1)) ^ 8)))

    compare = 1
    writes = 0
    XCTAssertEqual(
      proveRvSstcCapability(
        hart: 2, currentHart: { 2 },
        readCompare: { compare },
        writeCompare: { value in
          writes += 1
          guard writes == 1 else { return false }
          compare = value
          return true
        }),
      .failure(.restoreWriteRefused))

    compare = 1
    var reads = 0
    XCTAssertEqual(
      proveRvSstcCapability(
        hart: 2, currentHart: { 2 },
        readCompare: {
          reads += 1
          return reads == 3 ? nil : compare
        },
        writeCompare: { value in compare = value; return true }),
      .failure(.restoreUnproven(expected: 1, actual: nil)))
  }

  /// Proving Sstc is a fixed two-write/three-read register probe for every
  /// hart, never a scan over harts, extension bits or deadline state.
  func testProofCompositionBenchmarkAtMachineScale() {
    var failures = 0
    measure {
      failures = 0
      for hart in UInt64(0)..<4_096 {
        var compare = hart
        if case .failure = proveRvSstcCapability(
          hart: hart, currentHart: { hart },
          readCompare: { compare },
          writeCompare: { value in compare = value; return true })
        {
          failures += 1
        }
      }
    }
    XCTAssertEqual(failures, 0)
  }
}
