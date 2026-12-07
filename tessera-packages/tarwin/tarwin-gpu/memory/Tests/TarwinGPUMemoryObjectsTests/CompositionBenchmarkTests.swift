import Foundation
import TarwinGPU
import TarwinGPUMemoryObjects
import TarwinMM
import TarwinObject
import XCTest

/// Exact composition validation answers from indexed object state. Adding
/// thousands of unrelated Memory objects must not turn publication into a
/// scan of memory-object history (Tarwin §22.7 rule 6 and the repository's
/// performance rule).
final class CompositionBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measure(population: Int) -> Double {
    var result = Double.infinity
    gpuMemoryAccounting { client, driver, tree in
      guard case .installed(let name) = driver.install(client.header, rights: 0) else {
        XCTFail()
        return
      }
      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      let allocationBytes = UInt64(2 * testPageBytes)
      var allocation = GpuAllocation(id: 91, bytes: allocationBytes, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: noRetire))
      let harness = GpuMemoryObjectsHarness(
        objects: population + 2, frames: 64, objectPages: 3)
      // Populate the composition with unrelated live bindings. Validation of
      // the target object must look up exactly its koid, never walk these.
      for index in 0..<population {
        let object = harness.memory.objects.create(kind: .anonymous, pages: 1)!
        XCTAssertTrue(
          harness.memory.bind(
            koid: UInt64(0x1000_0000 + index), object: object, options: 0))
      }
      let (memoryObject, memory) = harness.anonymous(pages: 3)
      defer { harness.releaseHeader(memory) }
      let buffer = harness.header(TarwinKind.dmaBuffer)
      let domain = harness.header(TarwinKind.iommuDomain)
      defer {
        harness.releaseHeader(buffer)
        harness.releaseHeader(domain)
      }
      guard let facts = GpuSystemMemoryMappingFacts(
        mapping: 77, buffer: buffer.pointee.koid, memory: memory.pointee.koid,
        domain: domain.pointee.koid, device: 55,
        offset: UInt64(testPageBytes), bytes: allocationBytes,
        ioAddress: 0x80_0000, access: .both),
        let access = GpuTranslationAccess(read: true, write: true, execute: false)
      else {
        XCTFail()
        return
      }
      let rounds = 2000
      var best = UInt64.max
      var checksum: UInt64 = 0
      for _ in 0..<10 {
        let start = Self.nanoseconds()
        for _ in 0..<rounds {
          guard case .valid(let proof) = GpuSystemMemoryComposition.validate(
            allocation: allocation, memoryObject: memoryObject, memory: memory,
            buffer: buffer, domain: domain, facts: facts,
            expectedDevice: 55, slotEpoch: 9,
            requiredAccess: access, composition: harness.memory)
          else {
            XCTFail("standing composition refused")
            return
          }
          checksum &+= proof.memoryBytes
        }
        best = min(best, Self.nanoseconds() - start)
      }
      XCTAssertNotEqual(checksum, 0)
      result = Double(best) / Double(rounds)
    }
    return result
  }

  func testValidationCostDoesNotScanUnrelatedMemoryObjects() {
    let few = measure(population: 16)
    let many = measure(population: 4096)
    print("system DMA composition validation: \(few) ns beside 16 objects, \(many) ns beside 4096")
    XCTAssertLessThan(many, few * 3 + 200)
  }
}
