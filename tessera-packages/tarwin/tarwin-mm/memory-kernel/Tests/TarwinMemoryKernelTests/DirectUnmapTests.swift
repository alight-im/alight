import Foundation
import TarwinABI
import TarwinMM
import TarwinMemoryKernel
import TarwinObject
import TarwinSyscall
import XCTest

/// `KernelMemorySpace.unmapRange` is the composition's own unmap path: the
/// loader and process operations that release part of an address space
/// outside the Memory calls. These tests hold it to `Memory.unmap`'s exact
/// contract — revocation before metadata, footprint and ownership
/// accounting, object destruction — because a composition that unmapped
/// through `UserAddressSpace` directly would lose all three.
final class DirectUnmapTests: XCTestCase {
  private let base: UInt64 = 0x800_0040_0000

  private func unmap(
    _ host: Host, _ client: Client, _ base: UInt64, pages: UInt64
  ) -> Bool? {
    guard let map = client.process.pointee.initialMap else { return nil }
    return KernelMemorySpace<HostLock>.unmapRange(UnsafePointer(host.memory), 
      base: base, size: pages * Host.pageSize, in: map, machine: host.machine())
  }

  private func footprint(_ host: Host, _ client: Client) -> UInt64? {
    guard let map = client.process.pointee.initialMap else { return nil }
    let bytes: UInt64?? = host.memory.pointee.serialized {
      host.memory.pointee.footprintBytes(ofAddressSpace: map)
    }
    return bytes ?? nil
  }

  func testUnmapRemovesTheTranslationAndTheFootprint() {
    let host = Host()
    var client = Client(host)
    let made = client.create(pages: 1).first
    XCTAssertEqual(client.map(made, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertNotNil(host.translation(client.process, base))
    guard let resident = footprint(host, client), resident != 0 else {
      return XCTFail("a faulted-in mapping charges no footprint")
    }

    XCTAssertEqual(unmap(host, client, base, pages: 1), true)

    // The translation is gone with the mapping, and the stored footprint no
    // longer charges the page to the process (it may additionally drop the
    // table memory the removal emptied).
    XCTAssertNil(host.translation(client.process, base))
    guard let after = footprint(host, client) else {
      return XCTFail("the address space is gone")
    }
    XCTAssertLessThanOrEqual(after, resident - Host.pageSize)
    // The mapping metadata is gone with it: a later access is not mapped.
    switch host.fault(client.process, base, .read) {
    case .exception(let failure):
      XCTAssertEqual(failure.kind, .pageNotMapped)
    default:
      XCTFail("an unmapped address resolved")
    }
  }

  func testUnmapReleasesTheReservationSoTheAddressIsMappedAgain() {
    let host = Host()
    var client = Client(host)
    let made = client.create(pages: 1).first
    XCTAssertEqual(client.map(made, pages: 1, at: base).status, 0)
    XCTAssertEqual(unmap(host, client, base, pages: 1), true)
    // The reservation went with the mapping: the exact address is free.
    XCTAssertEqual(client.map(made, pages: 1, at: base).first, base)
  }

  func testUnmappingTheMiddleKeepsTheEdges() {
    let host = Host()
    var client = Client(host)
    let made = client.create(pages: 4).first
    XCTAssertEqual(client.map(made, pages: 4, at: base).status, 0)
    for page in 0..<UInt64(4) {
      XCTAssertEqual(host.fault(client.process, base + page * 4096, .write), .resume)
    }

    XCTAssertEqual(unmap(host, client, base + 4096, pages: 2), true)

    // The edges keep their translations and their backing; the middle is
    // unmapped in the index and in the tables.
    XCTAssertNotNil(host.translation(client.process, base))
    XCTAssertNotNil(host.translation(client.process, base + 3 * 4096))
    XCTAssertNil(host.translation(client.process, base + 4096))
    XCTAssertNil(host.translation(client.process, base + 2 * 4096))
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    switch host.fault(client.process, base + 4096, .read) {
    case .exception(let failure):
      XCTAssertEqual(failure.kind, .pageNotMapped)
    default:
      XCTFail("the unmapped middle resolved")
    }
  }

  func testUnmapDestroysTheObjectItsLastMappingHeld() {
    let host = Host(objects: 1, pages: 4, pagesPerObject: 4)
    var client = Client(host)
    let made = client.create(pages: 4).first
    XCTAssertEqual(client.map(made, pages: 4, at: base).status, 0)
    // The mapping is the object's only owner once the handle is closed.
    client.close(made)
    host.tick()
    XCTAssertNotEqual(client.create(pages: 4).status, 0)

    XCTAssertEqual(unmap(host, client, base, pages: 4), true)
    host.tick()

    // Destruction ran inside the unmap's serialization: the dead object's
    // header settles once nothing maps it, and the object slot and pages are
    // back without waiting for another Memory call's cleanup.
    XCTAssertEqual(host.memory.pointee.objectCount, 0)
    XCTAssertEqual(client.create(pages: 4).status, 0)
  }

  /// Compress the one page of `client`'s mapping at `base` through the
  /// memory space's own reclaim step.
  private func compressResident(_ host: Host, _ client: Client) -> Bool {
    for _ in 0..<8 where host.translation(client.process, base) != nil {
      guard
        let step = host.memory.pointee.reclaimStep(
          device: .laptop, coldThreshold: .max, translations: host.translations,
          invalidateDevice: { device, pasid, base, size in
            host.machine().invalidateDeviceTranslations(
              device: device, pasid: pasid, base: base, size: size)
          }),
        step != .exhausted
      else { return false }
    }
    return host.translation(client.process, base) == nil
  }

  func testUnmapDestructionReleasesCompressedBacking() {
    // Four compressed slots, one object at a time: if destroying the object
    // whose last mapping the unmap released did not free its compressed
    // storage, the pool would be exhausted before the sixth round.
    let host = Host(objects: 1, pages: 4, pagesPerObject: 1, compressedSlots: 4)
    var client = Client(host)
    guard let map = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    for _ in 0..<6 {
      let made = client.create(pages: 1).first
      XCTAssertNotEqual(made, 0)
      XCTAssertEqual(client.write(made, [9]), 0)
      XCTAssertEqual(client.map(made, pages: 1, at: base).status, 0)
      XCTAssertEqual(host.fault(client.process, base, .write), .resume)
      XCTAssertTrue(compressResident(host, client), "compressed storage leaked into this round")
      client.close(made)
      host.tick()

      XCTAssertEqual(
        KernelMemorySpace<HostLock>.unmapRange(UnsafePointer(host.memory), 
          base: base, size: Host.pageSize, in: map, machine: host.machine()),
        true)
      host.tick()
    }
    XCTAssertEqual(host.memory.pointee.objectCount, 0)
  }

  func testUnmapInvalidatesBoundDeviceTranslations() {
    let host = Host()
    var client = Client(host)
    guard let map = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    let made = client.create(pages: 1).first
    XCTAssertEqual(client.map(made, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertNotNil(
      host.memory.pointee.bindDeviceMemory(device: 9, pasid: 4, ofAddressSpace: map))
    let before = host.deviceInvalidationCount()

    XCTAssertEqual(unmap(host, client, base, pages: 1), true)

    XCTAssertEqual(host.deviceInvalidationCount(), before + 1)
  }

  func testARefusedDeviceInvalidationChangesNothing() {
    let host = Host()
    var client = Client(host)
    guard let map = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    let made = client.create(pages: 1).first
    XCTAssertEqual(client.map(made, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertNotNil(
      host.memory.pointee.bindDeviceMemory(device: 9, pasid: 4, ofAddressSpace: map))
    host.deviceInvalidationFails = true

    XCTAssertEqual(unmap(host, client, base, pages: 1), false)

    // The metadata never changed: the mapping still resolves. Withdrawn
    // translations cost a fault, not the mapping.
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    host.deviceInvalidationFails = false
  }

  func testValidationRefusals() {
    let host = Host()
    var client = Client(host)
    guard let map = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    let made = client.create(pages: 1).first
    XCTAssertEqual(client.map(made, pages: 1, at: base).status, 0)

    // Empty, misaligned and overflowing ranges change nothing.
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.unmapRange(UnsafePointer(host.memory), base: base, size: 0, in: map, machine: host.machine()),
      false)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.unmapRange(UnsafePointer(host.memory), base: base + 1, size: 4096, in: map, machine: host.machine()),
      false)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.unmapRange(UnsafePointer(host.memory), base: base, size: 4097, in: map, machine: host.machine()),
      false)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.unmapRange(UnsafePointer(host.memory), 
        base: UInt64.max - 4095, size: 8192, in: map, machine: host.machine()),
      false)
    // A name no live address space carries is refused, and so is nothing.
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.unmapRange(UnsafePointer(host.memory), base: base, size: 4096, in: 0, machine: host.machine()),
      false)
    // The mapping survived every refusal.
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
  }

  func testUnmappingWhatIsNotMappedSucceeds() {
    let host = Host()
    let client = Client(host)
    // Nothing was ever mapped at the range: vacuous success, as
    // `Memory.unmap` answers over holes inside a valid range.
    XCTAssertEqual(unmap(host, client, base, pages: 2), true)
  }

  func testUnmapOfAnEndedProcessIsRefused() {
    let host = Host()
    var client = Client(host)
    guard let map = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    let made = client.create(pages: 1).first
    XCTAssertEqual(client.map(made, pages: 1, at: base).status, 0)
    client.exit()
    host.tick()
    // Teardown owns the dying space; direct unmapping must not race it.
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.unmapRange(UnsafePointer(host.memory), base: base, size: 4096, in: map, machine: host.machine()),
      false)
  }
}
