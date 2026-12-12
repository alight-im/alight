import Foundation
import TarwinDevice
import TarwinGPU
import TarwinGPUKernel
import XCTest

/// Backing lookup is a bounded fixed-table probe plus a binary search of one
/// aperture's designations. A large aperture therefore must not reintroduce
/// the linear scan the designation rule forbids (Tarwin §22.3).
final class DoorbellBackingTableBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func pinned<T>(_ values: [T]) -> UnsafeBufferPointer<T> {
    let storage = UnsafeMutableBufferPointer<T>.allocate(capacity: values.count)
    for index in values.indices { storage.initializeElement(at: index, to: values[index]) }
    return UnsafeBufferPointer(storage)
  }

  private func measure(pages: Int) -> Double {
    let storage = UnsafeMutableBufferPointer<GpuDoorbellBackingEntry>.allocate(capacity: 1)
    let table = GpuDoorbellBackingTable(entries: storage)
    let length = UInt64(pages) * registerPage
    let device = function(
      11, group: 7,
      mmio: [
        MmioAperture(
          range: DeviceRange(base: 0x4000_0000, length: length), frameBuffer: false)
      ])
    let machineNode = RegistryNode(id: 11, parentID: 0, device: device)
    let lease = GroupLease(node: 11, group: 7, process: 77, epoch: 3)
    let offsets = pinned((0..<pages).map { UInt64($0) * registerPage })
    let backing = pinned(
      Array(repeating: DoorbellBacking.trapped(loadsFault: true, fetchesFault: true), count: pages))
    XCTAssertTrue(
      table.register(
        lease: lease, node: machineNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: offsets, backing: backing))

    // Stride 251 is coprime with the powers of two used here, so lookups
    // cover the whole aperture rather than one cache-friendly prefix.
    let batches = 8
    let rounds = 1_000
    var fastest = UInt64.max
    var found = 0
    for _ in 0..<batches {
      var at = 0
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        if table.backing(
          lease: lease, node: machineNode, apertureIndex: 0,
          offset: UInt64(at) * registerPage) != nil
        { found += 1 }
        at = (at + 251) % pages
      }
      fastest = min(fastest, Self.nanoseconds() - start)
    }
    XCTAssertEqual(found, batches * rounds)
    return Double(fastest) / Double(rounds)
  }

  func testBackingLookupDoesNotScanALargeAperture() {
    _ = measure(pages: 64)
    let small = measure(pages: 64)
    let large = measure(pages: 4_096)
    print("GpuDoorbellBackingTable lookup: \(small) ns at 64 pages, \(large) ns at 4096 pages")
    XCTAssertLessThan(large, small * 4)
  }
}
