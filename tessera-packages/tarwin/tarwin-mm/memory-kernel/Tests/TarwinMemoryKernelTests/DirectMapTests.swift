import Foundation
import TarwinABI
import TarwinMM
import TarwinMemoryKernel
import TarwinObject
import TarwinSyscall
import XCTest

/// `KernelMemorySpace.mapObject` is the composition's own map path: the
/// loader placing an image segment into the process it is building and
/// process operations installing part of an address space outside the
/// Memory calls. These tests hold it to `Memory.map`'s exact contract —
/// validation before any edit, placement entropy, object-ownership
/// accounting, authority ceilings — because a composition that inserted
/// into `UserAddressSpace` directly would leak the object, place the
/// mapping predictably and lose the destruction the unmap paths rely on.
final class DirectMapTests: XCTestCase {
  private let base: UInt64 = 0x800_0060_0000

  /// Create a composition-owned anonymous object of `pages` pages, exactly
  /// as a kernel subsystem building an image does.
  private func createObject(_ host: Host, pages: Int) -> MemoryObjectHandle? {
    KernelMemorySpace<HostLock>.createObject(
      UnsafePointer(host.memory), kind: .anonymous, pages: pages) ?? nil
  }

  /// Reserve the fixed extent first when one is given: a fixed mapping is
  /// valid only inside a reservation, exactly as for a Memory caller. A
  /// repeated reserve over the same extent fails and is ignored — the first
  /// reservation still covers it.
  private func map(
    _ host: Host, _ client: inout Client, _ object: MemoryObjectHandle,
    pages: UInt64, protection: UInt64 = Client.readWrite,
    rights: UInt64 = TarwinRights.read | TarwinRights.write,
    at address: UInt64? = nil
  ) -> UInt64? {
    guard let map = client.process.pointee.initialMap else { return nil }
    if let address {
      _ = host.memory.pointee.reserveRange(
        base: address, size: pages * Host.pageSize, in: map)
    }
    let placed: UInt64?? = KernelMemorySpace<HostLock>.mapObject(
      UnsafePointer(host.memory),
      object: object, offset: 0, size: pages * Host.pageSize,
      protection: protection, rights: rights, at: address, in: map, machine: host.machine())
    // The tests never run on an unsleepable thread, so the outer nil would
    // be a fixture failure exactly like a refusal.
    return placed ?? nil
  }

  func testMapObjectPlacesAtTheFixedAddressAndFaultsIn() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("the composition refused a one-page object")
    }

    guard let placed = map(host, &client, object, pages: 1, at: base) else {
      return XCTFail("the caller may not sleep")
    }
    XCTAssertEqual(placed, base)

    // The mapping is live: a write fault publishes the translation, and the
    // address resolves again without a fault once published.
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertNotNil(host.translation(client.process, base))
  }

  func testMapObjectWithoutAnAddressIsDrawnInsideTheOrdinaryRegion() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("the composition refused a one-page object")
    }

    guard let drawn = map(host, &client, object, pages: 1) else {
      return XCTFail("the drawn placement was refused")
    }
    XCTAssertNotEqual(drawn, 0)
    XCTAssertEqual(host.fault(client.process, drawn, .write), .resume)
  }

  /// A nonzero dynamic hint is the lowest byte the object mapping accepts,
  /// exactly as Memory.map and the composition file map answer it: placement
  /// rounds upward to a page and uses the first ordinary-region gap at or
  /// after that floor rather than treating the hint as an exact address.
  func testDynamicMapHintRoundsToFirstPageAtOrAfterFloor() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1),
      let name = client.process.pointee.initialMap
    else { return XCTFail("fixture creation refused") }
    let hint = ordinaryMappingRegionBase + 8 * Host.pageSize + 17
    let floorPage = ordinaryMappingRegionBase + 9 * Host.pageSize

    let placed: UInt64?? = KernelMemorySpace<HostLock>.mapObject(
      UnsafePointer(host.memory), object: object, offset: 0, size: Host.pageSize,
      protection: Client.readWrite, rights: TarwinRights.read | TarwinRights.write,
      hint: hint, in: name, machine: host.machine())
    XCTAssertEqual((placed ?? nil), floorPage)
    XCTAssertEqual(host.fault(client.process, floorPage, .write), .resume)
  }

  func testAnOccupiedFixedAddressIsRefusedAndTheObjectStaysOwned() {
    let host = Host()
    var client = Client(host)
    guard let first = createObject(host, pages: 1), let second = createObject(host, pages: 1)
    else { return XCTFail("object creation refused") }
    XCTAssertEqual((map(host, &client, first, pages: 1, at: base) ?? nil), base)

    // The occupied address refuses; failure consumed nothing, so the same
    // object maps at another address afterwards.
    XCTAssertEqual((map(host, &client, second, pages: 1, at: base) ?? nil), nil)
    XCTAssertEqual((map(host, &client, second, pages: 1, at: base + 4096) ?? nil), base + 4096)
  }

  func testWriteExecuteIsRefusedAndTheObjectStaysOwned() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    let writeExecute = MemoryCallConstants.protectionWrite | MemoryCallConstants.protectionExecute

    XCTAssertEqual((map(host, &client, object, pages: 1, protection: writeExecute, at: base) ?? nil), nil)

    // Nothing was consumed: the object still maps with a legal protection.
    XCTAssertEqual((map(host, &client, object, pages: 1, at: base) ?? nil), base)
  }

  func testARangeOutsideTheObjectIsRefused() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual((map(host, &client, object, pages: 2, at: base) ?? nil), nil)
    XCTAssertEqual((map(host, &client, object, pages: 1, at: base) ?? nil), base)
  }

  func testUnmapDestroysTheObjectTheCompositionMapOwned() {
    let host = Host(objects: 1, pages: 4, pagesPerObject: 4)
    var client = Client(host)
    guard let object = createObject(host, pages: 4) else {
      return XCTFail("object creation refused")
    }
    guard let name = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    XCTAssertEqual((map(host, &client, object, pages: 4, at: base) ?? nil), base)
    // The internal ownership record took the object: it is not a leak
    // candidate, and object creation is exhausted exactly once.
    XCTAssertNotEqual(client.create(pages: 4).status, 0)

    XCTAssertEqual(
      KernelMemorySpace<HostLock>.unmapRange(
        UnsafePointer(host.memory), base: base, size: 4 * Host.pageSize, in: name,
        machine: host.machine()),
      true)
    host.tick()

    // The unmap destroyed the object its last mapping held: the object slot
    // and its pages are back.
    XCTAssertEqual(host.memory.pointee.objectCount, 0)
    XCTAssertEqual(client.create(pages: 4).status, 0)
  }

  func testProtectionChangesAreCeilingedByTheMappingRights() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    guard let name = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    // Mapped read-only with read authority alone: no later protection change
    // may raise the range to write, exactly as a Memory mapping of a
    // read-only handle.
    XCTAssertEqual(
      (map(host, &client, object, pages: 1, protection: Client.read,
        rights: TarwinRights.read, at: base) ?? nil),
      base)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.protectRange(
        UnsafePointer(host.memory),
        base: base, size: Host.pageSize, protection: Client.readWrite, in: name,
        machine: host.machine()),
      false)
    // A read protection it already carried is admitted.
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.protectRange(
        UnsafePointer(host.memory),
        base: base, size: Host.pageSize, protection: Client.read, in: name,
        machine: host.machine()),
      true)
  }

  func testWritableAuthorityAdmitsTheLaterWriteProtection() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    guard let name = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    // The loader's shape: copy in with write authority under a read-only
    // protection, then raise the protection within the rights the mapping
    // was installed with.
    XCTAssertEqual(
      (map(host, &client, object, pages: 1, protection: Client.read,
        rights: TarwinRights.read | TarwinRights.write, at: base) ?? nil),
      base)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.protectRange(
        UnsafePointer(host.memory),
        base: base, size: Host.pageSize, protection: Client.readWrite, in: name,
        machine: host.machine()),
      true)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
  }

  /// The composition map carries Memory.map's advisory large-page preference
  /// into the same mapping record query reports. It is an option bit, not a
  /// second backing or permission contract: the same page still faults in
  /// under the mapping's ordinary protection.
  func testHugePagesPreferenceIsRecordedForQuery() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1),
      let name = client.process.pointee.initialMap
    else { return XCTFail("fixture creation refused") }
    XCTAssertEqual(host.memory.pointee.reserveRange(base: base, size: Host.pageSize, in: name), true)

    let placed: UInt64?? = KernelMemorySpace<HostLock>.mapObject(
      UnsafePointer(host.memory), object: object, offset: 0, size: Host.pageSize,
      protection: Client.readWrite, rights: TarwinRights.read | TarwinRights.write,
      hugePages: true, at: base, in: name, machine: host.machine())
    XCTAssertEqual((placed ?? nil), base)

    guard case .mapping(let query)? =
      host.memory.pointee.queryRange(at: base + 13, in: name) ?? nil
    else { return XCTFail("the huge-page mapping was not queryable") }
    XCTAssertEqual(
      query.options,
      UInt32(MemoryCallConstants.mapFixed | MemoryCallConstants.mapHugePages))
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
  }

  func testValidationRefusals() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    guard let name = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    // An empty range and a dead address-space name are refusals; neither
    // consumes the object.
    XCTAssertEqual(
      (KernelMemorySpace<HostLock>.mapObject(
        UnsafePointer(host.memory),
        object: object, offset: 0, size: 0,
        protection: Client.readWrite, rights: TarwinRights.read | TarwinRights.write,
        at: base, in: name, machine: host.machine()) ?? nil),
      nil)
    XCTAssertEqual(
      (KernelMemorySpace<HostLock>.mapObject(
        UnsafePointer(host.memory),
        object: object, offset: 0, size: Host.pageSize,
        protection: Client.readWrite, rights: TarwinRights.read | TarwinRights.write,
        at: base, in: 0, machine: host.machine()) ?? nil),
      nil)
    XCTAssertEqual((map(host, &client, object, pages: 1, at: base) ?? nil), base)
  }
}
