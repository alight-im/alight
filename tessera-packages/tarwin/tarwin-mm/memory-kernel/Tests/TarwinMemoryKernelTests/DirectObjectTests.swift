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
    _ host: Host, _ object: MemoryObjectHandle, offset: Int = 0, count: Int,
    cpu: Int = 0
  ) -> [UInt8]? {
    var output = [UInt8](repeating: 0, count: count)
    let done = output.withUnsafeMutableBytes { buffer in
      KernelMemorySpace<HostLock>.readObject(
        UnsafePointer(host.memory), object: object, offset: offset, into: buffer,
        machine: host.machine(cpu: cpu))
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
  private func compressResidentObject(
    _ host: Host, _ object: MemoryObjectHandle, page: Int = 0
  ) -> Bool {
    for _ in 0..<8 where backing(host, object, page: page) == .resident {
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
    return backing(host, object, page: page) == .compressed
  }

  private func clone(_ host: Host, _ object: MemoryObjectHandle) -> MemoryObjectHandle? {
    KernelMemorySpace<HostLock>.cloneObject(
      UnsafePointer(host.memory), object: object, machine: host.machine()) ?? nil
  }

  private func seal(_ host: Host, _ object: MemoryObjectHandle) -> Bool? {
    KernelMemorySpace<HostLock>.sealObject(
      UnsafePointer(host.memory), object: object, machine: host.machine())
  }

  private func sharedSlice(
    _ host: Host, _ object: MemoryObjectHandle, offset: UInt64, length: UInt64
  ) -> MemoryObjectHandle? {
    KernelMemorySpace<HostLock>.sliceObjectShared(
      UnsafePointer(host.memory), object: object, offset: offset, length: length) ?? nil
  }

  private func copySlice(
    _ host: Host, _ object: MemoryObjectHandle, offset: UInt64, length: UInt64
  ) -> MemoryObjectHandle? {
    KernelMemorySpace<HostLock>.sliceObjectCopyOnWrite(
      UnsafePointer(host.memory), object: object, offset: offset, length: length,
      machine: host.machine()) ?? nil
  }

  private func resize(_ host: Host, _ object: MemoryObjectHandle, size: UInt64) -> Bool? {
    KernelMemorySpace<HostLock>.resizeObject(
      UnsafePointer(host.memory), object: object, size: size)
  }

  private func lockObject(_ host: Host, _ object: MemoryObjectHandle) -> Bool?? {
    KernelMemorySpace<HostLock>.lockObject(UnsafePointer(host.memory), object: object)
  }

  private func unlockObject(_ host: Host, _ object: MemoryObjectHandle) -> Bool? {
    KernelMemorySpace<HostLock>.unlockObject(UnsafePointer(host.memory), object: object)
  }

  private func reclaimOnce(_ host: Host) -> ReclaimMechanism? {
    host.memory.pointee.reclaimStep(
      device: .laptop, coldThreshold: .max, translations: host.translations,
      invalidateDevice: { device, pasid, base, size in
        host.machine().invalidateDeviceTranslations(
          device: device, pasid: pasid, base: base, size: size)
      })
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

  /// The object information snapshot is one serialized answer: geometry,
  /// kind, seal, volatile state and physical base never pair fields from
  /// different memory operations, a resize moves the exact page count with
  /// the object, the purgeable lifecycle moves the volatile bit with lock
  /// and unlock, and destruction makes the handle stale rather than
  /// answering recycled state.
  func testObjectInfoIsOneExactSnapshotAcrossTheLifecycle() {
    let host = Host()
    guard let object = create(host, pages: 2) else {
      return XCTFail("composition object creation refused")
    }
    guard let initial = host.memory.pointee.objectInfo(object) else {
      return XCTFail("live object information refused")
    }
    XCTAssertEqual(initial.kind, .anonymous)
    XCTAssertEqual(initial.pages, 2)
    XCTAssertEqual(initial.cachePolicy, .writeBack)
    XCTAssertFalse(initial.sealed)
    XCTAssertFalse(initial.volatile)
    XCTAssertEqual(initial.physicalBase, 0)

    XCTAssertEqual(resize(host, object, size: Host.pageSize * 3), true)
    guard let grown = host.memory.pointee.objectInfo(object) else {
      return XCTFail("resized object information refused")
    }
    XCTAssertEqual(grown.pages, 3)
    XCTAssertEqual(grown.kind, initial.kind)
    XCTAssertEqual(grown.cachePolicy, initial.cachePolicy)

    // Seal refuses backing that does not exist, so every page is resident
    // before the seal edge is exercised.
    for page: UInt64 in 0..<3 {
      XCTAssertEqual(write(host, object, offset: Int(page * Host.pageSize), bytes: [0x5a]), true)
    }
    XCTAssertEqual(seal(host, object), true)
    XCTAssertEqual(host.memory.pointee.objectInfo(object)?.sealed, true)

    XCTAssertEqual(destroy(host, object), true)
    XCTAssertNil(host.memory.pointee.objectInfo(object), "a stale handle still answered")
  }

  /// The volatile bit of the snapshot is the object's present reclamation
  /// class exactly: discardable creation enters it volatile, locking takes
  /// the object out, and unlocking returns it.
  func testObjectInfoTracksThePurgeableLifecycleExactly() {
    let host = Host()
    guard
      let object = KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .anonymous, pages: 1, discardable: true) ?? nil
    else { return XCTFail("discardable object creation refused") }
    XCTAssertEqual(host.memory.pointee.objectInfo(object)?.volatile, true)

    guard let locked = lockObject(host, object) else {
      return XCTFail("lock refused a nonvolatile answer")
    }
    XCTAssertEqual(locked, true)
    XCTAssertEqual(host.memory.pointee.objectInfo(object)?.volatile, false)

    XCTAssertEqual(unlockObject(host, object), true)
    XCTAssertEqual(host.memory.pointee.objectInfo(object)?.volatile, true)
    XCTAssertEqual(destroy(host, object), true)
  }

  /// A physical object's snapshot names the exact physical base the
  /// composition described at creation, so device ownership never has to
  /// reach beside the memory owner for the geometry it was created with.
  func testObjectInfoAnswersPhysicalGeometryExactly() {
    let host = Host(deviceFrames: 1)
    guard
      let object = KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .physical, pages: 1,
        physicalBase: 31 * Host.pageSize, physicalUse: .mmioRange) ?? nil
    else { return XCTFail("physical object creation refused") }
    guard let info = host.memory.pointee.objectInfo(object) else {
      return XCTFail("physical object information refused")
    }
    XCTAssertEqual(info.kind, .physical)
    XCTAssertEqual(info.pages, 1)
    XCTAssertEqual(info.physicalBase, 31 * Host.pageSize)
    XCTAssertEqual(destroy(host, object), true)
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

  /// Restoration through a composition read is first touch by the processor
  /// executing that read. The original allocation can belong to another node;
  /// compression releases it, and the restoring read chooses the node its own
  /// machine CPU maps to rather than resurrecting the old placement.
  func testReadObjectRestoresCompressedBackingInTheCurrentProcessorsMemoryNode() {
    let host = Host(
      objects: 1, pages: 32, pagesPerObject: 1, compressedSlots: 4,
      twoMemoryNodes: true)
    guard let object = create(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    let input = [UInt8](repeating: 0x63, count: 128)
    XCTAssertEqual(write(host, object, bytes: input), true)
    XCTAssertTrue(
      compressResidentObject(host, object), "reclamation exhausted before compressing the object")

    XCTAssertEqual(read(host, object, count: 128, cpu: 7), input)

    guard case .frame(let frame)? = host.composition.pointee.objects.translationFrame(
      object, page: 0)?.location
    else {
      return XCTFail("the composition read did not restore a frame")
    }
    XCTAssertEqual(host.composition.pointee.objects.frameMemoryNode(frame), 1)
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

  /// A shared slice is a window, not a snapshot: writes through either
  /// object are visible through both, and the parent cannot roll back while
  /// the window's alias ownership exists.
  func testSharedSliceAliasesParentAndPinsItsLifetime() {
    let host = Host()
    guard let parent = create(host, pages: 2) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual(
      write(host, parent, offset: Int(Host.pageSize), bytes: [UInt8](repeating: 0x31, count: 64)),
      true)
    guard let window = sharedSlice(
      host, parent, offset: Host.pageSize, length: Host.pageSize)
    else { return XCTFail("shared slice creation refused") }

    XCTAssertEqual(
      write(host, window, bytes: [UInt8](repeating: 0x32, count: 64)), true)
    XCTAssertEqual(
      read(host, parent, offset: Int(Host.pageSize), count: 64), [UInt8](repeating: 0x32, count: 64))
    XCTAssertEqual(
      write(host, parent, offset: Int(Host.pageSize), bytes: [UInt8](repeating: 0x33, count: 64)),
      true)
    XCTAssertEqual(read(host, window, count: 64), [UInt8](repeating: 0x33, count: 64))

    XCTAssertEqual(destroy(host, parent), false, "the live window must pin the parent's object storage")
    XCTAssertEqual(destroy(host, window), true)
    XCTAssertEqual(destroy(host, parent), true)
  }

  /// A copy-on-write slice snapshots exactly its window. The separating
  /// parent write inside the window leaves the child's original bytes,
  /// while parent memory outside the window is not part of the child at all.
  func testCopyOnWriteSliceSnapshotsExactlyItsWindow() {
    let host = Host()
    guard let parent = create(host, pages: 2) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual(write(host, parent, bytes: [UInt8](repeating: 0x41, count: 64)), true)
    XCTAssertEqual(
      write(host, parent, offset: Int(Host.pageSize), bytes: [UInt8](repeating: 0x42, count: 64)),
      true)
    guard let child = copySlice(host, parent, offset: Host.pageSize, length: Host.pageSize)
    else { return XCTFail("copy-on-write slice creation refused") }

    XCTAssertEqual(
      write(host, parent, offset: Int(Host.pageSize), bytes: [UInt8](repeating: 0x43, count: 64)),
      true)
    XCTAssertEqual(
      read(host, parent, offset: Int(Host.pageSize), count: 64), [UInt8](repeating: 0x43, count: 64))
    XCTAssertEqual(read(host, child, count: 64), [UInt8](repeating: 0x42, count: 64))
    XCTAssertNil(read(host, child, offset: Int(Host.pageSize), count: 1))
    XCTAssertEqual(destroy(host, child), true)
    XCTAssertEqual(destroy(host, parent), true)
  }

  /// Ranged snapshotting is backing-transparent exactly as the full-object
  /// clone is: a compressed parent page is retained for the child, not
  /// dangling after the parent's rollback destruction.
  func testCopyOnWriteSliceRetainsCompressedBacking() {
    let host = Host(compressedSlots: 2)
    guard let parent = create(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    let input = [UInt8](repeating: 0x54, count: 128)
    XCTAssertEqual(write(host, parent, bytes: input), true)
    XCTAssertTrue(compressResidentObject(host, parent))
    guard let child = copySlice(host, parent, offset: 0, length: Host.pageSize)
    else { return XCTFail("copy-on-write slice creation refused") }
    XCTAssertEqual(destroy(host, parent), true)
    XCTAssertEqual(read(host, child, count: 128), input)
    XCTAssertEqual(destroy(host, child), true)
  }

  /// Only the slice window's write authority is withdrawn. Here the first
  /// page remains writable through its original leaf while the second
  /// page's leaf loses write authority before the snapshot exists.
  func testCopyOnWriteSliceRevokesOnlyItsWindow() {
    let host = Host()
    var client = Client(host)
    guard let parent = create(host, pages: 2) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual(
      write(host, parent, offset: Int(Host.pageSize), bytes: [UInt8](repeating: 0x55, count: 32)),
      true)
    XCTAssertEqual(map(host, &client, parent, pages: 2, at: base), base)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertEqual(host.fault(client.process, base + Host.pageSize, .write), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.writable, true)
    XCTAssertEqual(host.translation(client.process, base + Host.pageSize)?.writable, true)

    guard let child = copySlice(host, parent, offset: Host.pageSize, length: Host.pageSize)
    else { return XCTFail("copy-on-write slice creation refused") }
    XCTAssertEqual(host.translation(client.process, base)?.writable, true)
    XCTAssertNotEqual(host.translation(client.process, base + Host.pageSize)?.writable, true)
    XCTAssertEqual(read(host, child, count: 32), [UInt8](repeating: 0x55, count: 32))
    XCTAssertEqual(destroy(host, child), true)
  }

  /// A device refusal during the exact write withdrawal creates no slice.
  /// When the device later answers, the same operation succeeds; backing
  /// ownership never changed in between.
  func testCopyOnWriteSliceRefusesWhenWriteRevocationIsRefused() {
    let host = Host()
    var client = Client(host)
    guard let parent = create(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual(write(host, parent, bytes: [UInt8](repeating: 0x56, count: 32)), true)
    XCTAssertEqual(map(host, &client, parent, pages: 1, at: base), base)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    guard let name = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    XCTAssertNotNil(host.memory.pointee.bindDeviceMemory(device: 9, pasid: 3, ofAddressSpace: name))

    host.deviceInvalidationFails = true
    XCTAssertNil(copySlice(host, parent, offset: 0, length: Host.pageSize))
    host.deviceInvalidationFails = false
    XCTAssertNotNil(copySlice(host, parent, offset: 0, length: Host.pageSize))
    XCTAssertEqual(read(host, parent, count: 32), [UInt8](repeating: 0x56, count: 32))
  }

  /// Physical memory can be windowed because the window aliases the same
  /// device frames, but it cannot be copy-on-write snapshotted: the snapshot
  /// owner never took the device-range ownership.
  func testPhysicalObjectSharesButDoesNotSnapshot() {
    let host = Host(deviceFrames: 1)
    guard
      let parent = KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .physical, pages: 1,
        physicalBase: 31 * Host.pageSize, physicalUse: .mmioRange) ?? nil
    else { return XCTFail("physical object creation refused") }
    XCTAssertNil(copySlice(host, parent, offset: 0, length: Host.pageSize))
    guard let window = sharedSlice(host, parent, offset: 0, length: Host.pageSize)
    else { return XCTFail("physical shared slice creation refused") }
    XCTAssertEqual(destroy(host, parent), false)
    XCTAssertEqual(destroy(host, window), true)
    XCTAssertEqual(destroy(host, parent), true)
  }

  /// Growth preserves the existing bytes and extends the object with
  /// demand-zero memory; truncation drops the tail rather than letting stale
  /// bytes reappear when the object grows again.
  func testResizeGrowthAndTruncationHaveExactBytes() {
    let host = Host()
    guard let object = create(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    let input = [UInt8](repeating: 0x6e, count: 96)
    XCTAssertEqual(write(host, object, bytes: input), true)
    XCTAssertEqual(resize(host, object, size: 3 * Host.pageSize), true)
    XCTAssertEqual(read(host, object, count: 96), input)
    XCTAssertEqual(
      read(host, object, offset: Int(2 * Host.pageSize), count: 64),
      [UInt8](repeating: 0, count: 64))

    XCTAssertEqual(
      write(host, object, offset: Int(Host.pageSize), bytes: [UInt8](repeating: 0x6f, count: 64)),
      true)
    XCTAssertEqual(resize(host, object, size: Host.pageSize), true)
    XCTAssertNil(read(host, object, offset: Int(Host.pageSize), count: 1))
    XCTAssertEqual(resize(host, object, size: 0), true)
    XCTAssertNil(read(host, object, count: 1))
    XCTAssertEqual(resize(host, object, size: 3 * Host.pageSize), true)
    XCTAssertEqual(
      read(host, object, count: 64), [UInt8](repeating: 0, count: 64))
    XCTAssertEqual(
      read(host, object, offset: Int(Host.pageSize), count: 64),
      [UInt8](repeating: 0, count: 64),
      "truncated backing must not reappear after regrowth")
    XCTAssertEqual(destroy(host, object), true)
  }

  /// Truncation is backing-transparent in the dropping direction too: a
  /// compressed tail is discarded exactly once, so regrowth is demand-zero
  /// rather than restoration of the compressed bytes.
  func testResizeTruncationDropsCompressedBacking() {
    let host = Host(compressedSlots: 2)
    guard let object = create(host, pages: 2) else {
      return XCTFail("object creation refused")
    }
    let input = [UInt8](repeating: 0x5a, count: 128)
    XCTAssertEqual(
      write(host, object, offset: Int(Host.pageSize), bytes: input), true)
    XCTAssertTrue(compressResidentObject(host, object, page: 1))

    XCTAssertEqual(resize(host, object, size: Host.pageSize), true)
    XCTAssertEqual(resize(host, object, size: 2 * Host.pageSize), true)
    XCTAssertEqual(
      read(host, object, offset: Int(Host.pageSize), count: 128),
      [UInt8](repeating: 0, count: 128))
    XCTAssertEqual(destroy(host, object), true)
  }

  /// A shared window is shape ownership of the parent's entries. Cutting
  /// through it refuses before backing changes; after the window is
  /// destroyed the same truncation is exact.
  func testResizeRefusesToCutThroughSharedSlice() {
    let host = Host()
    guard let parent = create(host, pages: 3) else {
      return XCTFail("object creation refused")
    }
    guard let window = sharedSlice(host, parent, offset: 2 * Host.pageSize, length: Host.pageSize)
    else { return XCTFail("shared slice creation refused") }
    XCTAssertEqual(resize(host, parent, size: 2 * Host.pageSize), false)
    XCTAssertEqual(resize(host, parent, size: 3 * Host.pageSize), true)
    XCTAssertEqual(destroy(host, window), true)
    XCTAssertEqual(resize(host, parent, size: 2 * Host.pageSize), true)
    XCTAssertEqual(destroy(host, parent), true)
  }

  /// The mapping owner blocks truncation of exactly the mapped tail. A
  /// mapping confined to the surviving prefix does not make the object
  /// immutable: the memory owner can still drop the unmapped tail while the
  /// prefix remains mapped and readable.
  func testResizeTruncatesOnlyOutsideLiveMappings() {
    let host = Host()
    var client = Client(host)
    guard let object = create(host, pages: 2) else {
      return XCTFail("object creation refused")
    }
    let input = [UInt8](repeating: 0x71, count: 64)
    XCTAssertEqual(write(host, object, bytes: input), true)
    XCTAssertEqual(map(host, &client, object, pages: 1, at: base), base)
    XCTAssertEqual(resize(host, object, size: Host.pageSize), true)
    XCTAssertEqual(read(host, object, count: 64), input)

    guard let whole = create(host, pages: 2) else {
      return XCTFail("second object creation refused")
    }
    XCTAssertEqual(map(host, &client, whole, pages: 2, at: base + 4 * Host.pageSize),
      base + 4 * Host.pageSize)
    XCTAssertEqual(resize(host, whole, size: Host.pageSize), false)
  }

  /// Resize geometry and shape ownership are Memory.resize's own: a byte
  /// size outside the page quantum or representable object geometry, a
  /// physical object and a sealed object all refuse before mutation.
  func testResizeRefusesMalformedAndImmutableShapes() {
    let host = Host(deviceFrames: 1)
    guard let object = create(host, pages: 2) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual(resize(host, object, size: Host.pageSize + 1), false)
    XCTAssertEqual(resize(host, object, size: UInt64.max - (Host.pageSize - 1)), false)
    XCTAssertEqual(resize(host, object, size: 2 * Host.pageSize), true)
    XCTAssertEqual(seal(host, object), true)
    XCTAssertEqual(resize(host, object, size: Host.pageSize), false)
    XCTAssertEqual(destroy(host, object), true)

    guard
      let physical = KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .physical, pages: 1,
        physicalBase: 31 * Host.pageSize, physicalUse: .mmioRange) ?? nil
    else { return XCTFail("physical object creation refused") }
    XCTAssertEqual(resize(host, physical, size: 2 * Host.pageSize), false)
    XCTAssertEqual(destroy(host, physical), true)
  }

  /// Process-visible Memory objects belong to the caller-backed resize and
  /// purge operations. The composition-owned path must not become a second,
  /// rightless interface to them even when it can recover their object
  /// identity internally.
  func testResizeAndPurgeControlRefuseCallerBoundObjects() {
    let host = Host()
    var client = Client(host)
    let made = client.create(pages: 1)
    XCTAssertEqual(made.status, 0)
    var object: MemoryObjectHandle? = nil
    _ = client.calls.withObject(named: made.first, need: 0) { header in
      object = host.memory.pointee.memory.object(forKoid: header.pointee.koid)
    }
    guard let bound = object else { return XCTFail("the created object has no memory object") }
    XCTAssertEqual(resize(host, bound, size: 2 * Host.pageSize), false)
    XCTAssertNil(lockObject(host, bound) ?? nil)
    XCTAssertEqual(unlockObject(host, bound), false)
  }

  /// Discardable creation makes the object volatile before the first backing
  /// page exists; the write's materialization joins the volatile reclamation
  /// class, pressure can purge it, and the locking edge reports the loss
  /// exactly.
  func testDiscardableCreationPurgesAndReportsLoss() {
    let host = Host()
    guard
      let object = KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .anonymous, pages: 1, discardable: true) ?? nil
    else { return XCTFail("discardable object creation refused") }
    XCTAssertEqual(write(host, object, bytes: [UInt8](repeating: 0x77, count: 128)), true)

    XCTAssertEqual(reclaimOnce(host), .purgeVolatile)
    XCTAssertEqual(read(host, object, count: 128), [UInt8](repeating: 0, count: 128))
    XCTAssertEqual(lockObject(host, object) ?? nil, false)
    XCTAssertEqual(destroy(host, object), true)
  }

  /// Locking is genuine exclusion from the purge rung, not merely a flag:
  /// memory written before the lock survives pressure, and explicitly
  /// unlocking returns the same object to volatile reclamation.
  func testLockSurvivesPressureUntilUnlock() {
    let host = Host()
    guard
      let object = KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .anonymous, pages: 1, discardable: true) ?? nil
    else { return XCTFail("discardable object creation refused") }
    let input = [UInt8](repeating: 0x78, count: 128)
    XCTAssertEqual(write(host, object, bytes: input), true)
    XCTAssertEqual(lockObject(host, object) ?? nil, true)

    _ = reclaimOnce(host)
    XCTAssertEqual(read(host, object, count: 128), input)
    XCTAssertEqual(unlockObject(host, object), true)
    XCTAssertEqual(reclaimOnce(host), .purgeVolatile)
    XCTAssertEqual(read(host, object, count: 128), [UInt8](repeating: 0, count: 128))
    XCTAssertEqual(lockObject(host, object) ?? nil, false)
    XCTAssertEqual(destroy(host, object), true)
  }

  /// Purgeable creation follows the object space's backing kinds: code and
  /// physical memory are not volatile anonymous data, and refusal consumes
  /// no object slot.
  func testDiscardableCreationRefusesIneligibleKinds() {
    let host = Host(objects: 1, deviceFrames: 1)
    XCTAssertNil(
      KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .code, pages: 1, discardable: true) ?? nil)
    XCTAssertNil(
      KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .physical, pages: 1,
        physicalBase: 31 * Host.pageSize, physicalUse: .mmioRange,
        discardable: true) ?? nil)
    XCTAssertNotNil(create(host, pages: 1), "the refused creations consumed the only object slot")
  }

  /// Slice geometry is Memory.slice's own: nonzero whole-page memory inside
  /// the parent. Refusals consume no object slot, so a valid window can
  /// still be made in the same fixed object storage.
  func testSlicesRefuseMalformedAndOutOfRangeWindows() {
    let host = Host(objects: 3, pages: 4, pagesPerObject: 2)
    guard let parent = create(host, pages: 2) else {
      return XCTFail("object creation refused")
    }
    XCTAssertNil(sharedSlice(host, parent, offset: 0, length: 0))
    XCTAssertNil(copySlice(host, parent, offset: 0, length: 0))
    XCTAssertNil(sharedSlice(host, parent, offset: 1, length: Host.pageSize))
    XCTAssertNil(copySlice(host, parent, offset: 1, length: Host.pageSize))
    XCTAssertNil(sharedSlice(host, parent, offset: Host.pageSize, length: Host.pageSize * 2))
    XCTAssertNil(copySlice(host, parent, offset: Host.pageSize, length: Host.pageSize * 2))
    XCTAssertNotNil(sharedSlice(host, parent, offset: Host.pageSize, length: Host.pageSize))
    XCTAssertNotNil(copySlice(host, parent, offset: 0, length: Host.pageSize))
  }

}
