import Foundation
import TarwinSecurity
import XCTest

@testable import TarwinSecurityKernel

/// The cost of a protected-data operation does not depend on how many
/// records the tables hold or how many CPUs the machine has (Tarwin.md
/// section 25.2; repository performance rule). Each figure is the best of
/// several repetitions, so another process's time slice does not fail the
/// comparison.
final class KernelProtectedDataBenchmarks: XCTestCase {
  private func best(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
    var best = UInt64.max
    for _ in 0..<repetitions {
      let start = DispatchTime.now().uptimeNanoseconds
      body()
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    return best
  }

  /// Nanoseconds for `operations` image and process lifetimes, and for the
  /// reads, in tables that already hold `live` images and processes.
  private func cost(
    live: Int, cpus: Int, operations: Int
  ) throws -> (stores: UInt64, reads: UInt64) {
    let fixture = try XCTUnwrap(Fixture(cpus: cpus, images: live + 1, processes: live + 1))
    let data = fixture.data
    var result: (stores: UInt64, reads: UInt64) = (0, 0)
    fixture.port.run(cpu: cpus - 1) {
      var last: (image: CodeSigningReference, slot: UInt32, owner: UInt64)?
      for n in 1...UInt64(live) {
        guard
          case .named(let image) = data.nameImage(
            source: .verifiedImage, identity: identity(n), canonicalByteCount: 0x4000, train: 26),
          data.markExecutable(image) == .written,
          case .installed(let slot) = data.installEntitlements(
            owner: n, signed: KernelEntitlements(mask: 0xff), jobCeiling: ~0)
        else { return XCTFail("fill stopped at \(n)") }
        last = (image, slot, n)
      }
      guard let last else { return }
      let fresh = identity(UInt64(live) + 1)
      result.stores = best(5) {
        for _ in 0..<operations {
          guard
            case .named(let image) = data.nameImage(
              source: .verifiedImage, identity: fresh, canonicalByteCount: 0x4000, train: 26),
            case .installed(let slot) = data.installEntitlements(
              owner: UInt64(live) + 1, signed: KernelEntitlements(mask: 0xff), jobCeiling: ~0)
          else { return XCTFail("table full") }
          _ = data.markExecutable(image)
          _ = data.removeEntitlements(slot: slot, owner: UInt64(live) + 1)
          _ = data.unload(image)
        }
      }
      result.reads = best(5) {
        var granted = 0
        for _ in 0..<(operations * 64) {
          if data.permitsExecution(last.image, identity: identity(last.owner)) { granted += 1 }
          if data.granted(.hypervisor, slot: last.slot, owner: last.owner) { granted += 1 }
        }
        XCTAssertEqual(granted, operations * 128)
      }
    }
    return result
  }

  func testOperationCostDoesNotGrowWithTheTablesOrTheMachine() throws {
    let operations = 2_000
    _ = try cost(live: 16, cpus: 1, operations: operations)
    let small = try cost(live: 16, cpus: 1, operations: operations)
    let large = try cost(live: 200_000, cpus: 512, operations: operations)
    print(
      "kernel protected data, \(operations) image and process lifetimes:",
      "\(small.stores) ns beside 16 records on 1 CPU,",
      "\(large.stores) ns beside 200000 on 512;",
      "\(operations * 128) reads: \(small.reads) ns and \(large.reads) ns")
    // Tables 12,500 times larger: a scan would cost thousands of times
    // more. Eight times allows for cache effects.
    XCTAssertLessThan(large.stores, small.stores * 8 + 1_000_000)
    XCTAssertLessThan(large.reads, small.reads * 8 + 1_000_000)
  }
}
