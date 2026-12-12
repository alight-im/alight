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

  /// Nanoseconds for `operations` gated page-table-entry writes in a
  /// protected translation-table region of `pages` pages. Each write uses the
  /// last page: reaching it must be index arithmetic, never a scan of the
  /// region or of the entries already written.
  private func pageTableWriteCost(pages: Int, operations: Int) throws -> UInt64 {
    let fixture = try XCTUnwrap(Fixture(pageTablePages: pages))
    let data = fixture.data
    var cost: UInt64 = 0
    fixture.port.run(cpu: 0) {
      // The constructor's conservative already-dirty form of an untracked
      // writable user leaf: publication is the last certain write observation.
      let entry = UInt64(0x4000_0000) | 1 | 2 | 4 | 0x60 | (UInt64(1) << 63)
      let word = (pages - 1) * 512 + 3
      cost = best(5) {
        for _ in 0..<operations {
          guard
            data.writeProtectedPageTableEntry(
              word, value: entry, architecture: .x64, depthFromLeaf: 0, space: .user,
              targetRole: { _, _ in .anonymous }) == .written
          else { return XCTFail("page-table write refused") }
        }
      }
    }
    return cost
  }

  /// Nanoseconds for `operations` whole-page clears in a protected
  /// translation-table region of `pages` pages. Each clear uses the last
  /// page: reaching it must be index arithmetic, never a scan of the region.
  private func pageTableClearCost(pages: Int, operations: Int) throws -> UInt64 {
    let fixture = try XCTUnwrap(Fixture(pageTablePages: pages))
    let data = fixture.data
    var cost: UInt64 = 0
    fixture.port.run(cpu: 0) {
      cost = best(5) {
        for _ in 0..<operations {
          guard data.clearProtectedPageTablePage(pages - 1) == .written
          else { return XCTFail("page-table clear refused") }
        }
      }
    }
    return cost
  }

  func testPageTableClearCostDoesNotGrowWithTheRegion() throws {
    let operations = 200
    _ = try pageTableClearCost(pages: 2, operations: operations)
    let small = try pageTableClearCost(pages: 2, operations: operations)
    let large = try pageTableClearCost(pages: 256, operations: operations)
    print(
      "kernel protected page-table clears, \(operations) pages:",
      "\(small) ns in 2 pages, \(large) ns in 256")
    XCTAssertLessThan(large, small * 6 + 1_000_000)
  }

  func testPageTableWriteCostDoesNotGrowWithTheRegion() throws {
    let operations = 1_000
    _ = try pageTableWriteCost(pages: 2, operations: operations)
    let small = try pageTableWriteCost(pages: 2, operations: operations)
    let large = try pageTableWriteCost(pages: 256, operations: operations)
    print(
      "kernel protected page-table writes, \(operations) entries:",
      "\(small) ns in 2 pages, \(large) ns in 256")
    XCTAssertLessThan(large, small * 6 + 1_000_000)
  }

  /// Nanoseconds for `operations` handle-table root lifetimes — install,
  /// one mutation publication, a coherent read and removal — in tables that
  /// already hold `live` processes on a machine of `cpus` CPUs. Reaching
  /// one root must be slot arithmetic, never a scan.
  private func handleRootCost(live: Int, cpus: Int, operations: Int) throws -> UInt64 {
    let fixture = try XCTUnwrap(Fixture(cpus: cpus, images: 1, processes: live + 1))
    let data = fixture.data
    var cost: UInt64 = 0
    fixture.port.run(cpu: cpus - 1) {
      for n in 1...UInt64(live) {
        guard
          case .installed = data.installProcessSecurityState(
            owner: n, signed: KernelEntitlements(mask: 0xff), jobCeiling: ~0,
            handleTable: ProtectedHandleTableRootShape(
              storageBase: 0x1000_0000 + n * 4096, storageByteCount: 64, capacity: 8, salt: 1,
              initialLimit: 8))
        else { return XCTFail("fill stopped at \(n)") }
      }
      let owner = UInt64(live) + 1
      let shape = ProtectedHandleTableRootShape(
        storageBase: 0x1000_0000 + owner * 4096, storageByteCount: 64, capacity: 8, salt: 1,
        initialLimit: 8)
      let occupied = ProtectedHandleTableRootMutation(
        firstFree: 1, liveHead: 0, unused: 7, count: 1, limit: 8)
      let drained = ProtectedHandleTableRootMutation(
        firstFree: 0, liveHead: -1, unused: 8, count: 0, limit: 8)
      cost = best(5) {
        for _ in 0..<operations {
          guard
            case .installed(let slot) = data.installProcessSecurityState(
              owner: owner, signed: KernelEntitlements(mask: 0xff), jobCeiling: ~0,
              handleTable: shape),
            data.updateHandleTableRoot(slot: slot, owner: owner, mutation: occupied) == .written,
            data.handleTableRoot(slot: slot, owner: owner)?.mutation == occupied,
            data.updateHandleTableRoot(slot: slot, owner: owner, mutation: drained) == .written,
            data.removeProcessSecurityState(slot: slot, owner: owner) == .removed
          else { return XCTFail("handle-table root lifetime refused") }
        }
      }
    }
    return cost
  }

  func testHandleRootCostDoesNotGrowWithTheTablesOrTheMachine() throws {
    let operations = 1_000
    _ = try handleRootCost(live: 16, cpus: 1, operations: operations)
    let small = try handleRootCost(live: 16, cpus: 1, operations: operations)
    let large = try handleRootCost(live: 200_000, cpus: 512, operations: operations)
    print(
      "kernel protected handle-table roots, \(operations) lifetimes:",
      "\(small) ns beside 16 records on 1 CPU, \(large) ns beside 200000 on 512")
    XCTAssertLessThan(large, small * 8 + 1_000_000)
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
