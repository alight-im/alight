import Foundation
import TarwinDevice
import TarwinGPU
import TarwinGPUMemory
import TarwinMM
import XCTest

/// Binding a process's page tables to a device, admitting a range from the
/// process's mapping, answering a device page request and retiring the
/// space may not cost more when the device's domain and the memory manager
/// hold a thousand other bindings and the process a thousand other
/// mappings (Tarwin §22.1 rule 3, §13.12; nothing walks them).
final class SharedVirtualSpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one open + map + page request + retire beside
  /// `population` other bindings and mappings: the fastest of equal
  /// batches, so a preemption on the shared host does not count.
  private func measure(population: Int) -> Double {
    var result = Double.infinity
    withChargedClient { client, _, allocation in
      let host = SharedHost(
        objects: population + 2, mappings: population + 2, bindings: population + 2,
        pasids: population + 2)
      let (object, header) = host.object()
      XCTAssertNotNil(host.map(object, at: 0))
      for other in 0..<population {
        let (standing, _) = host.object()
        guard host.map(standing, at: 8 * (other + 1)) != nil,
          (try? host.domain.pointee.bind(process: UInt64(1_000_000 + other)) { pasid in
            host.table.pointee.bind(
              device: sharedGroup, pasid: pasid, process: UInt64(1_000_000 + other)) != nil
          }.get()) != nil
        else { return XCTFail("the standing binding was refused") }
      }
      let storage = host.records()
      let rounds = 500
      var best = UInt64.max
      for _ in 0..<12 {
        let start = Self.nanoseconds()
        for _ in 0..<rounds {
          // Records a retired space held are made pristine for the next.
          storage.update(repeating: GpuTranslationRecord())
          guard var space = try? host.open(client, storage: storage),
            space.map(
              allocation: allocation, memory: header, address: sharedBase, allocationOffset: 0,
              bytes: UInt64(pageBytes),
              access: GpuTranslationAccess(read: true, write: true, execute: false)!,
              userSpace: host.user.pointee, memory: host.memory.memory) != nil,
            host.service(pasid: space.pasid, page: 0, .deviceWrite) != nil,
            host.retire(&space)
          else { return XCTFail("a round was refused") }
        }
        best = min(best, Self.nanoseconds() - start)
        host.iommu.steps.removeAll(keepingCapacity: true)
      }
      result = Double(best) / Double(rounds)
    }
    return result
  }

  func testASpaceCostsTheSameBesideAThousandBindings() {
    let few = measure(population: 8)
    let many = measure(population: 1000)
    print("shared-virtual open + map + page request + retire: \(few) ns beside 8, \(many) ns beside 1000")
    XCTAssertLessThan(many, few * 3 + 500)
  }
}
