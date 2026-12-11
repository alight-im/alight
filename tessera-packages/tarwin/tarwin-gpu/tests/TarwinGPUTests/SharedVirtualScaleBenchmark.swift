import TarwinGPU
import TarwinObject
import XCTest

/// Admitting a range into a shared-virtual space and resolving a command
/// address against it must not cost more in proportion to the ranges the
/// space already holds.
final class GpuSharedVirtualScaleBenchmarkTests: XCTestCase {
  private func cycleNanoseconds(populated: Int, rounds: Int) -> Double? {
    var result: Double?
    // The job ceiling also carries the fixed kernel memory of the job and
    // member records themselves; one page keeps the benchmark measuring GPU
    // bytes rather than object-registry occupancy.
    accounting(footprint: UInt64(populated + 2) * 0x1000) { client, driver, tree, _, _, _ in
      let page = UInt64(0x1000), base = UInt64(0x1_0000_0000)
      let total = UInt64(populated + 1) * page
      guard case .installed(let name) = driver.install(client.header, rights: 0x200),
        let geometry = GpuAddressSpaceGeometry(base: base, bytes: total, pageBytes: page),
        let read = GpuTranslationAccess(read: true, write: false, execute: false)
      else { return XCTFail("setup rejected") }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
      var allocation = GpuAllocation(id: 31, bytes: total, backing: .system)!
      guard
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: { _ in })
      else { return XCTFail("charge rejected") }
      let memory = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      memory.initialize(
        to: ObjectHeader(
          source: KoidSource(), ownerJob: 0, kind: TarwinKind.memory, maximumRights: 0x300)!)
      let storage = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(
        capacity: populated + 1)
      storage.initialize(repeating: GpuTranslationRecord())
      defer {
        storage.deinitialize()
        storage.deallocate()
        _ = memory.pointee.release()
        memory.deinitialize(count: 1)
        memory.deallocate()
      }
      guard
        var space = GpuAddressSpace(
          process: client.member, context: 44, device: 55, slotEpoch: 9,
          kind: .sharedVirtual(pasid: 7), geometry: geometry, storage: storage),
        let mapping = GpuProcessMappingFacts(
          process: client.member, memory: memory.pointee.koid, address: base, offset: 0,
          bytes: total, read: true, write: false)
      else { return XCTFail("space rejected") }
      for index in 0..<populated {
        guard
          space.mapShared(
            allocation: allocation, memory: memory, memoryBytes: total, mapping: mapping,
            allocationOffset: UInt64(index) * page, bytes: page, access: read) != nil
        else { return XCTFail("populate rejected") }
      }
      let last = UInt64(populated) * page
      var hits = 0
      let clock = ContinuousClock()
      let elapsed = clock.measure {
        for round in 0..<rounds {
          if space.mapShared(
            allocation: allocation, memory: memory, memoryBytes: total, mapping: mapping,
            allocationOffset: last, bytes: page, access: read) != nil
          {
            hits += 1
          }
          let probe = populated == 0 ? last : UInt64(round % populated) * page
          if space.resolve(gpuAddress: base + probe, bytes: page, access: read) != nil { hits += 1 }
          if space.unmap(gpuAddress: base + last, bytes: page, invalidate: { _ in true }) {
            hits += 1
          }
        }
      }
      XCTAssertEqual(hits, rounds * 3)
      let parts = elapsed.components
      result =
        (Double(parts.seconds) * 1e9 + Double(parts.attoseconds) / 1e9) / Double(rounds)
    }
    return result
  }

  func testAdmitResolveCostGrowsFarSlowerThanAdmittedRanges() {
    _ = cycleNanoseconds(populated: 16, rounds: 2_000)
    guard let small = cycleNanoseconds(populated: 16, rounds: 20_000),
      let large = cycleNanoseconds(populated: 16_384, rounds: 20_000)
    else { return XCTFail("benchmark did not run") }
    print("shared-virtual admit+resolve+unmap: \(small) ns at 16 ranges, \(large) ns at 16384")
    // 1024 times the ranges; a linear scan would cost hundreds of times more.
    XCTAssertLessThan(large, small * 12)
  }
}
