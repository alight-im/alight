import Foundation
import TarwinArchHostedMachine
import TarwinSecurity
import XCTest

@testable import TarwinSecurityHosted

/// The cost of a protected-data operation does not depend on how many
/// records the tables hold (Tarwin.md section 25.2; repository performance
/// rule). Each figure is the best of several repetitions, so another
/// process's time slice does not fail the comparison.
final class ProtectedDataBenchmarks: XCTestCase {
  private func identity(_ n: UInt64) -> CodeSigningIdentity { CodeSigningIdentity(n, 2, 3, 4) }

  private func best(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
    var best = UInt64.max
    for _ in 0..<repetitions {
      let start = DispatchTime.now().uptimeNanoseconds
      body()
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    return best
  }

  /// Nanoseconds for `operations` image lifetimes and entitlement reads in
  /// tables that already hold `live` images and processes.
  private func cost(live: Int, operations: Int) throws -> (stores: UInt64, reads: UInt64) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let layout = try XCTUnwrap(
      ResourceRightsDirectoryLayout(slotCount: 8, kindCount: 4, maximumRights: 0xff))
    let data = try XCTUnwrap(
      HostedProtectedData(
        machine: machine, imageCapacity: live + 1, processCapacity: live + 1, resources: layout))
    var result: (stores: UInt64, reads: UInt64) = (0, 0)
    machine.run(cpu: 0) {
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
              source: .verifiedImage, identity: fresh, canonicalByteCount: 0x4000, train: 26)
          else { return XCTFail("table full") }
          _ = data.markExecutable(image)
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

  func testOperationCostDoesNotGrowWithTheTables() throws {
    let operations = 300
    // The first run pays for the host's first mappings; it is not measured.
    _ = try cost(live: 16, operations: operations)
    let small = try cost(live: 16, operations: operations)
    let large = try cost(live: 20_000, operations: operations)
    print(
      "protected data, \(operations) image lifetimes: \(small.stores) ns beside 16 records,",
      "\(large.stores) ns beside 20000;",
      "\(operations * 128) reads: \(small.reads) ns and \(large.reads) ns")
    // A table 1,250 times larger: a scan would cost hundreds of times
    // more. Eight times allows for cache and host mapping effects.
    XCTAssertLessThan(large.stores, small.stores * 8 + 1_000_000)
    XCTAssertLessThan(large.reads, small.reads * 8 + 1_000_000)
  }
}
