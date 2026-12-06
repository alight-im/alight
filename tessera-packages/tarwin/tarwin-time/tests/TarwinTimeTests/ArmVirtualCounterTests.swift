import TarwinTime
import XCTest

final class ArmVirtualCounterTests: XCTestCase {
  func testProofAcceptsOnlyExactZeroOnTheNamedCPU() {
    var reads = 0
    let proof = proveArmVirtualCounterZeroOffset(
      cpu: 7, currentCPU: { 7 }, readOffset: { reads += 1; return 0 })
    guard case .success(let epoch) = proof else { return XCTFail("zero offset refused") }
    XCTAssertEqual(epoch.cpu, 7)
    XCTAssertEqual(reads, 1)

    XCTAssertEqual(
      proveArmVirtualCounterZeroOffset(cpu: 7, currentCPU: { 6 }, readOffset: { 0 }),
      .failure(.wrongCPU(expected: 7, actual: 6)))
    XCTAssertEqual(
      proveArmVirtualCounterZeroOffset(cpu: 7, currentCPU: { nil }, readOffset: { 0 }),
      .failure(.cpuUnavailable))
    XCTAssertEqual(
      proveArmVirtualCounterZeroOffset(cpu: 7, currentCPU: { 7 }, readOffset: { nil }),
      .failure(.offsetUnavailable))
    XCTAssertEqual(
      proveArmVirtualCounterZeroOffset(cpu: 7, currentCPU: { 7 }, readOffset: { 4 }),
      .failure(.nonzeroOffset(4)))
  }

  func testEstablishZeroesOnceAndRequiresExactReadback() {
    var offset = UInt64(99)
    var writes = 0
    var reads = 0
    let established = establishArmVirtualCounterZeroOffset(
      cpu: 3, currentCPU: { 3 },
      readOffset: { reads += 1; return offset },
      writeZeroOffset: { writes += 1; offset = 0; return true })
    guard case .success(let epoch) = established else {
      return XCTFail("successful zeroing was not proven")
    }
    XCTAssertEqual(epoch.cpu, 3)
    XCTAssertEqual(writes, 1)
    XCTAssertEqual(reads, 2)

    writes = 0
    reads = 0
    offset = 0
    let alreadyZero = establishArmVirtualCounterZeroOffset(
      cpu: 3, currentCPU: { 3 },
      readOffset: { reads += 1; return offset },
      writeZeroOffset: { writes += 1; return true })
    guard case .success = alreadyZero else { return XCTFail("zero boot state refused") }
    XCTAssertEqual(writes, 0)
    XCTAssertEqual(reads, 1)
  }

  func testEstablishNeverManufacturesAProofFromFailedOrUnprovenZeroing() {
    var writeRan = false
    XCTAssertEqual(
      establishArmVirtualCounterZeroOffset(
        cpu: 2, currentCPU: { 2 }, readOffset: { 8 },
        writeZeroOffset: { writeRan = true; return false }),
      .failure(.zeroingRefused))
    XCTAssertTrue(writeRan)

    var offset = UInt64(8)
    XCTAssertEqual(
      establishArmVirtualCounterZeroOffset(
        cpu: 2, currentCPU: { 2 }, readOffset: { offset },
        writeZeroOffset: { offset = 4; return true }),
      .failure(.zeroingUnproven(4)))

    var readsAfterWrite = 0
    XCTAssertEqual(
      establishArmVirtualCounterZeroOffset(
        cpu: 2, currentCPU: { 2 },
        readOffset: {
          readsAfterWrite += 1
          return readsAfterWrite == 1 ? UInt64(8) : nil
        },
        writeZeroOffset: { true }),
      .failure(.zeroingUnproven(nil)))
  }

  /// Proof composition is fixed register evidence: one identity check and at
  /// most two offset reads around one privileged write. Run it at a large
  /// physical CPU count so hidden scans or allocations enter CI's baseline.
  func testProofCompositionBenchmarkAtMachineScale() {
    var failures = 0
    measure {
      failures = 0
      for cpu in UInt64(0)..<4_096 {
        if case .failure = proveArmVirtualCounterZeroOffset(
          cpu: cpu, currentCPU: { cpu }, readOffset: { 0 })
        {
          failures += 1
        }
      }
    }
    XCTAssertEqual(failures, 0)
  }
}
