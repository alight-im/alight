import Foundation
import TarwinABI
import TarwinMM
import TarwinMemoryKernel
import TarwinObject
import TarwinSyscall
import XCTest

/// The composition-owned object lifecycle: creation, backing-transparent
/// read, copy-on-write clone, seal and exact rollback destruction. These
/// tests exist because the loader and process operations own no Memory
/// handles: if they used the object space directly, snapshotting and sealing
/// could change write authority while a processor or device still carried a
/// writable translation, and rollback could destroy backing a mapping still
/// named.
final class DirectObjectTests: XCTestCase {
  private let base: UInt64 = 0x800_00a0_0000

  private func create(
    _ host: Host, kind: MemoryObjectKind = .anonymous, pages: Int
  ) -> MemoryObjectHandle? {
    KernelMemorySpace<HostLock>.createObject(
      UnsafePointer(host.memory), kind: kind, pages: pages) ?? nil
  }

  private func destroy(_ host: Host, _ object: MemoryObjectHandle) -> Bool? {
    KernelMemorySpace<HostLock>.destroyObject(UnsafePointer(host.memory), object: object)
  }

  private func read(
    _ host: Host, _ object: MemoryObjectHandle, offset: Int = 0, count: Int
  ) -> [UInt8]? {
    var output = [UInt8](repeating: 0, count: count)
    let done = output.withUnsafeMutableBytes { buffer in
      KernelMemorySpace<HostLock>.readObject(
        UnsafePointer(host.memory), object: object, offset: offset, into: buffer)
    }
    guard done == true else { return nil }
    return output
  }

  private func write(
    _ host: Host, _ object: MemoryObjectHandle, offset: Int = 0, bytes: [UInt8]
  ) -> Bool? {
    bytes.withUnsafeBytes { input in
      KernelMemorySpace<HostLock>.writeObject(
        UnsafePointer(host.memory), object: object, offset: offset, from: input,
        machine: host.machine())
    }
  }

  private func backing(_ host: Host, _ object: MemoryObjectHandle, page: Int = 0) -> FaultBacking? {
    let backing: FaultBacking?? = host.memory.pointee.serialized {
      host.composition.pointee.objects.faultBacking(object, page: page)
    }
    return backing ?? nil
  }

  /// Compress one resident composition-owned page through the memory owner's
  /// real reclamation path. The loop is bounded by reclamation evidence, not
  /// by a guessed aging count.
  private func compressResidentObject(_ host: Host, _ object: MemoryObjectHandle) -> Bool {
    for _ in 0..<8 where backing(host, object) == .resident {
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
    return backing(host, object) == .compressed
  }

  private func clone(_ host: Host, _ object: MemoryObjectHandle) -> MemoryObjectHandle? {
    KernelMemorySpace<HostLock>.cloneObject(
      UnsafePointer(host.memory), object: object, machine: host.machine()) ?? nil
  }

  private func seal(_ host: Host, _ object: MemoryObjectHandle) -> Bool? {
    KernelMemorySpace<HostLock>.sealObject(
      UnsafePointer(host.memory), object: object, machine: host.machine())
  }

  private func map(
    _ host: Host, _ client: inout Client, _ object: MemoryObjectHandle,
    pages: UInt64, protection: UInt64 = Client.readWrite,
    rights: UInt64 = TarwinRights.read | TarwinRights.write,
    guardBelow: UInt64 = 0, guardAbove: UInt64 = 0, noCommit: Bool = false,
    at address: UInt64
  ) -> UInt64? {
    guard let map = client.process.pointee.initialMap else { return nil }
    let guardedSize = pages * Host.pageSize + guardBelow + guardAbove
    _ = host.memory.pointee.reserveRange(
      base: address - guardBelow, size: guardedSize, in: map)
    return KernelMemorySpace<HostLock>.mapObject(
      UnsafePointer(host.memory),
      object: object, offset: 0, size: pages * Host.pageSize,
      protection: protection, rights: rights,
      guardBelow: guardBelow, guardAbove: guardAbove, noCommit: noCommit,
      at: address, in: map, machine: host.machine()) ?? nil
  }

  /// Creation is exact ownership: object storage is consumed while the
  /// composition owns the object, destruction rolls it back without a Memory
  /// handle, and the slot can then be used again.
  func testCreateWriteReadAndDestroyObject() {
    let host = Host(objects: 1, pages: 4, pagesPerObject: 4)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.objectPageSize(UnsafePointer(host.memory)), Int(Host.pageSize))
    guard let object = create(host, pages: 1) else {
      return XCTFail("composition object creation refused")
    }
    XCTAssertNil(create(host, pages: 1), "the one object slot must be occupied")

    let input = [UInt8](repeating: 0x6d, count: 96)
    XCTAssertEqual(write(host, object, bytes: input), true)
    XCTAssertEqual(read(host, object, count: 96), input)
    XCTAssertEqual(destroy(host, object), true)

    XCTAssertNotNil(create(host, pages: 1), "destruction did not return the object slot")
  }

  /// Compression is not a second memory interface for composition code:
  /// after reclamation moves the page into compressed backing, the same
  /// lifecycle read restores it and returns exactly the bytes written.
  func testReadObjectRestoresCompressedBacking() {
    let host = Host(objects: 1, pages: 2, pagesPerObject: 1, compressedSlots: 4)
    guard let object = create(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    let input = [UInt8](repeating: 0x37, count: 128)
    XCTAssertEqual(write(host, object, bytes: input), true)

    XCTAssertTrue(
      compressResidentObject(host, object), "reclamation exhausted before compressing the object")
    XCTAssertEqual(read(host, object, count: 128), input)
  }

  /// Rollback destruction is backing-aware: compressed storage leaves with
  /// the object, so repeated compressed lifecycles do not exhaust the fixed
  /// pool. Two slots and four rounds fail by the third round if destruction
  /// only drops the object entry.
  func testDestroyReleasesCompressedBacking() {
    let host = Host(objects: 1, pages: 2, pagesPerObject: 1, compressedSlots: 2)
    for _ in 0..<4 {
      guard let object = create(host, pages: 1) else {
        return XCTFail("object creation refused")
      }
      XCTAssertEqual(write(host, object, bytes: [UInt8](repeating: 0x49, count: 128)), true)
      XCTAssertTrue(compressResidentObject(host, object), "compressed storage leaked")
      XCTAssertEqual(destroy(host, object), true)
    }
  }

  /// A clone shares backing copy-on-write. The separating write keeps the
  /// clone's original bytes while the parent carries its replacement.
  func testCloneSharesCopyOnWriteBacking() {
    let host = Host()
    guard let parent = create(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    let original = [UInt8](repeating: 0x41, count: 128)
    XCTAssertEqual(write(host, parent, bytes: original), true)
    guard let clone = clone(host, parent) else {
      return XCTFail("composition clone refused")
    }

    let replacement = [UInt8](repeating: 0x42, count: 128)
    XCTAssertEqual(write(host, parent, bytes: replacement), true)
    XCTAssertEqual(read(host, parent, count: 128), replacement)
    XCTAssertEqual(read(host, clone, count: 128), original)
  }

  /// A clone of compressed backing owns a retained compressed block, not a
  /// dangling reference to its parent: the parent can roll back while the
  /// snapshot still reads exactly the bytes it was cloned from.
  func testCloneRetainsCompressedBackingAfterParentDestruction() {
    let host = Host(compressedSlots: 2)
    guard let parent = create(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    let input = [UInt8](repeating: 0x53, count: 128)
    XCTAssertEqual(write(host, parent, bytes: input), true)
    XCTAssertTrue(compressResidentObject(host, parent))
    guard let clone = clone(host, parent) else {
      return XCTFail("composition clone refused")
    }
    XCTAssertEqual(destroy(host, parent), true)
    XCTAssertEqual(read(host, clone, count: 128), input)
    XCTAssertEqual(destroy(host, clone), true)
  }

  /// Clone is not merely object-entry copying: the same cross-processor and
  /// cross-device writable-translation revocation that a Memory snapshot
  /// needs runs first. A device refusal therefore creates no snapshot.
  func testCloneRefusesWhenWriteRevocationIsRefused() {
    let host = Host()
    var client = Client(host)
    guard let object = create(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual(write(host, object, bytes: [UInt8](repeating: 0x51, count: 32)), true)
    XCTAssertEqual(map(host, &client, object, pages: 1, at: base), base)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.writable, true)
    guard let name = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    XCTAssertNotNil(host.memory.pointee.bindDeviceMemory(device: 9, pasid: 3, ofAddressSpace: name))

    host.deviceInvalidationFails = true
    XCTAssertNil(clone(host, object))
    host.deviceInvalidationFails = false
    guard let snapshot = clone(host, object) else {
      return XCTFail("clone refused after the device invalidation became possible")
    }
    // Whether the machine narrowed or removed the old leaf, write authority
    // is gone before the snapshot exists.
    XCTAssertNotEqual(host.translation(client.process, base)?.writable, true)
    XCTAssertEqual(read(host, snapshot, count: 32), [UInt8](repeating: 0x51, count: 32))
  }

  /// Sealing is an authority change, not just a flag: the writable leaf is
  /// withdrawn before the object becomes immutable, and later composition
  /// writes refuse.
  func testSealWithdrawsWritableTranslations() {
    let host = Host()
    var client = Client(host)
    guard let object = create(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual(write(host, object, bytes: [UInt8](repeating: 0x61, count: 32)), true)
    XCTAssertEqual(map(host, &client, object, pages: 1, at: base), base)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.writable, true)

    XCTAssertEqual(seal(host, object), true)
    XCTAssertNotEqual(host.translation(client.process, base)?.writable, true)
    XCTAssertEqual(write(host, object, bytes: [UInt8](repeating: 0x62, count: 32)), false)
    XCTAssertEqual(read(host, object, count: 32), [UInt8](repeating: 0x61, count: 32))
  }

  /// The loader's exact code edge: an unsealed code object cannot map
  /// execute; after the composition seal it can, and the published leaf is
  /// executable but not writable.
  func testSealedCodeObjectMapsExecute() {
    let host = Host()
    var client = Client(host)
    guard let object = create(host, kind: .code, pages: 1) else {
      return XCTFail("code object creation refused")
    }
    XCTAssertEqual(write(host, object, bytes: [UInt8](repeating: 0x90, count: 16)), true)
    let execute = MemoryCallConstants.protectionRead | MemoryCallConstants.protectionExecute
    let executeRights = TarwinRights.read | TarwinRights.execute

    XCTAssertNil(
      map(host, &client, object, pages: 1, protection: execute,
        rights: executeRights, at: base),
      "unsealed code must not become executable")
    XCTAssertEqual(seal(host, object), true)
    XCTAssertEqual(
      map(host, &client, object, pages: 1, protection: execute,
        rights: executeRights, at: base),
      base)
    XCTAssertEqual(host.fault(client.process, base, .execute), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.executable, true)
    XCTAssertNotEqual(host.translation(client.process, base)?.writable, true)
  }

  /// Object kinds whose ownership this path does not carry refuse before
  /// object storage is touched, as does a physical object without the exact
  /// range and use that make it physical.
  func testCreateRefusesUnsupportedOwnershipShapes() {
    let host = Host()
    XCTAssertNil(create(host, kind: .file, pages: 1))
    XCTAssertNil(create(host, kind: .clone, pages: 1))
    XCTAssertNil(create(host, kind: .shared, pages: 1))
    XCTAssertNil(create(host, kind: .empty, pages: 1))
    XCTAssertNil(
      KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .physical, pages: 1) ?? nil)
  }

  /// A physical object is exactly the caller-described device range. It is
  /// created already resident, needs no population, and rolls back to the
  /// same reusable ownership edge as anonymous backing.
  func testCreateAndDestroyPhysicalObject() {
    let host = Host(deviceFrames: 1)
    // As in the device cache-policy fixture, the object space indexes
    // physical memory by frame number, so frame 31 is the device range.
    guard
      let object = KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .physical, pages: 1,
        physicalBase: 31 * Host.pageSize, physicalUse: .mmioRange) ?? nil
    else { return XCTFail("physical object creation refused") }
    XCTAssertEqual(destroy(host, object), true)
    XCTAssertNotNil(
      KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .physical, pages: 1,
        physicalBase: 31 * Host.pageSize, physicalUse: .mmioRange) ?? nil,
      "physical destruction did not release the frame reference")
  }

  /// Destruction is rollback only while ownership is exclusive. A Memory
  /// caller's binding is ownership outside the composition's private edge,
  /// even before the object is mapped.
  func testDestroyRefusesACallerBoundObject() {
    let host = Host()
    var client = Client(host)
    let made = client.create(pages: 1)
    XCTAssertEqual(made.status, 0)
    var object: MemoryObjectHandle? = nil
    _ = client.calls.withObject(named: made.first, need: 0) { header in
      object = host.memory.pointee.memory.object(forKoid: header.pointee.koid)
    }
    guard let bound = object else { return XCTFail("the created object has no memory object") }
    XCTAssertEqual(destroy(host, bound), false)
  }

  /// A refused map never takes the object's ownership: fixed placement
  /// outside a reservation fails before the internal record is added, so
  /// ordinary rollback destruction still succeeds.
  func testRefusedMapLeavesDestroyableOwnership() {
    let host = Host()
    var client = Client(host)
    guard let object = create(host, pages: 1), let map = client.process.pointee.initialMap
    else { return XCTFail("fixture creation refused") }
    let placed: UInt64?? = KernelMemorySpace<HostLock>.mapObject(
      UnsafePointer(host.memory),
      object: object, offset: 0, size: Host.pageSize,
      protection: Client.readWrite, rights: TarwinRights.read | TarwinRights.write,
      at: base, in: map, machine: host.machine())
    XCTAssertNil(placed ?? nil)
    XCTAssertEqual(destroy(host, object), true)
  }

  /// Destruction is rollback only while ownership is exclusive. Once the
  /// composition map path succeeds the mapping-owned record owns the object,
  /// so direct destruction refuses instead of deleting backing underneath a
  /// live mapping.
  func testDestroyRefusesAMappedObject() {
    let host = Host()
    var client = Client(host)
    guard let object = create(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual(map(host, &client, object, pages: 1, at: base), base)
    XCTAssertEqual(destroy(host, object), false)
  }

  /// Guard intervals are part of the exact occupied extent, as the initial
  /// thread stack and thread-control area need: the mapping base faults in,
  /// while both guard edges remain exceptions.
  func testGuardedFixedMapping() {
    let host = Host()
    var client = Client(host)
    guard let object = create(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    let guardBytes = Host.pageSize
    XCTAssertEqual(
      map(host, &client, object, pages: 1,
        guardBelow: guardBytes, guardAbove: guardBytes, at: base),
      base)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    guard case .exception = host.fault(client.process, base - guardBytes, .read) else {
      return XCTFail("the lower guard faulted in")
    }
    guard case .exception = host.fault(client.process, base + Host.pageSize, .read) else {
      return XCTFail("the upper guard faulted in")
    }
  }

  /// The mapping-owned object record carries the composition's NoCommit
  /// state exactly as a Memory mapping inherits it: the backing commitment
  /// path refuses the range before any backing change.
  func testNoCommitMappingRefusesCommitment() {
    let host = Host()
    var client = Client(host)
    guard let object = create(host, pages: 1), let name = client.process.pointee.initialMap
    else { return XCTFail("fixture creation refused") }
    XCTAssertEqual(
      map(host, &client, object, pages: 1, noCommit: true, at: base), base)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.commitRange(
        UnsafePointer(host.memory), base: base, size: Host.pageSize, in: name,
        machine: host.machine()),
      false)
  }
}
