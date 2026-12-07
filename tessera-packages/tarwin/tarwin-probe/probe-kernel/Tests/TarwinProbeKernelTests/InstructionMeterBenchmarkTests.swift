import Foundation
import TarwinProbeKernel
import XCTest

/// Meter arming is necessarily one architecture operation per CPU, while
/// admission evidence is one atomic count comparison. The query must not scan
/// CPU words or unrelated probe state as large CPU populations are represented.
final class InstructionMeterBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private final class MeterAllocation {
    let backing: UnsafeMutableRawBufferPointer
    let object: UnsafeMutablePointer<ProbeInstructionMeters>

    init?(cpus: UInt64) {
      guard let layout = ProbeInstructionMeterStorageLayout(cpus: cpus) else { return nil }
      backing = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
      object = UnsafeMutablePointer<ProbeInstructionMeters>.allocate(capacity: 1)
      guard layout.install(storage: backing, metersAt: object) != nil else { return nil }
    }

    deinit {
      object.deinitialize(count: 1)
      object.deallocate()
      backing.deallocate()
    }
  }

  /// Nanoseconds divided by CPU count for one complete arming pass, and
  /// nanoseconds for one complete admission query. Every timing excludes
  /// allocation and installation.
  private func measure(cpus: UInt64) -> (arm: Double, query: Double) {
    var armBest = UInt64.max
    for _ in 0..<8 {
      guard let allocation = MeterAllocation(cpus: cpus) else {
        XCTFail("meter object must install")
        return (.infinity, .infinity)
      }
      let start = Self.nanoseconds()
      let result = allocation.object.pointee.armAll { _ in true }
      armBest = min(armBest, Self.nanoseconds() - start)
      guard case .armed = result else {
        XCTFail("meter arming refused a successful architecture operation")
        return (.infinity, .infinity)
      }
    }

    guard let allocation = MeterAllocation(cpus: cpus) else {
      XCTFail("meter object must install")
      return (.infinity, .infinity)
    }
    guard case .armed = allocation.object.pointee.armAll({ _ in true }) else {
      XCTFail("meter arming refused a successful architecture operation")
      return (.infinity, .infinity)
    }
    var queryBest = UInt64.max
    var observed = true
    for _ in 0..<8 {
      let start = Self.nanoseconds()
      for _ in 0..<32 {
        observed = allocation.object.pointee.armed(cpus: cpus) && observed
      }
      queryBest = min(queryBest, Self.nanoseconds() - start)
    }
    XCTAssertTrue(observed)
    return (
      Double(armBest) / Double(cpus),
      Double(queryBest) / 32
    )
  }

  func testPerCPUMeterArmingCostIsLinearAndAdmissionQueryCostDoesNotGrowWithPopulation() {
    let small = measure(cpus: 64)
    let large = measure(cpus: 4_096)
    XCTAssertLessThan(large.arm, small.arm * 4 + 500)
    XCTAssertLessThan(large.query, small.query * 4 + 500)
  }
}
