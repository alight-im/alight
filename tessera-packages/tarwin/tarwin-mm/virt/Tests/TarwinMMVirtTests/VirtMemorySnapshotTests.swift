import TarwinMM
import TarwinMMVirt
import XCTest

/// Memory-owner fault snapshot tests (MM-245): the lookup the fault director
/// is planned from must carry exactly what the real object space and address
/// space know in the same serialized instant.
final class VirtMemorySnapshotTests: XCTestCase {
  private struct Harness {
    var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 8)
    var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 16)
    var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 8)
    var memoryIndex = MemoryObjectSpaceIndex()
    var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 8)
    var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 2)
    var addressIndex = UserAddressSpaceIndex()
    let backing = UnsafeMutableRawPointer.allocate(byteCount: 8 * 4096, alignment: 4096)

    func deallocate() { backing.deallocate() }
  }

  /// Dynamic placement floor inside the user region (2^43 to 2^46 on x64).
  private var region: UInt64 { 1 << 43 }

  private func withSpace<R>(
    _ body: (borrowing MemoryObjectSpace, borrowing UserAddressSpace) -> R
  ) -> R? {
    var harness = Harness()
    defer { harness.deallocate() }
    return harness.objectSlots.withUnsafeMutableBufferPointer { objects in
      harness.entrySlots.withUnsafeMutableBufferPointer { entries in
        harness.pageSlots.withUnsafeMutableBufferPointer { pages in
          harness.mappingSlots.withUnsafeMutableBufferPointer { mappings in
            harness.reservationSlots.withUnsafeMutableBufferPointer { reservations in
              let bytes = UnsafeMutableRawBufferPointer(start: harness.backing, count: 8 * 4096)
              guard
                let memory = MemoryObjectSpace(
                  objects: objects, entries: entries, pages: pages, bytes: bytes,
                  index: &harness.memoryIndex, pageCapacity: 2, pageSize: 4096),
                let space = UserAddressSpace(
                  mappings: mappings, reservations: reservations, index: &harness.addressIndex,
                  architecture: .x64, userBits: 47)
              else { return nil }
              return body(memory, space)
            }
          }
        }
      }
    }
  }

  private func mapOne(
    _ memory: borrowing MemoryObjectSpace, _ space: borrowing UserAddressSpace,
    object: MemoryObjectHandle, floor: UInt64, size: UInt64 = 4096,
    protection: MemoryProtection = .readWrite, guardAfter: UInt64 = 0
  ) -> UInt64? {
    space.map(
      space: memory, object: object, objectOffset: 0, size: size,
      fixedBase: nil, dynamicBase: floor, protection: protection,
      writeRight: true, executeRight: false, guardAfter: guardAfter)
  }

  func testUnmappedAddressIsUnmappedAndGuardedAddressIsAGuard() {
    let result: Bool? = withSpace { memory, space in
      guard let object = memory.create(kind: .anonymous, pages: 1),
        let mapped = mapOne(memory, space, object: object, floor: region, guardAfter: 4096)
      else { XCTFail("setup"); return false }
      guard case .unmapped = virtMemoryFaultLookup(
        at: region + 0x4000_0000, in: space, objects: memory)
      else { XCTFail("expected unmapped"); return false }
      // The guard extent begins immediately above the one-page mapping.
      guard case .guardAbove(let base) = virtMemoryFaultLookup(
        at: mapped + 4096, in: space, objects: memory)
      else { XCTFail("expected guard above"); return false }
      XCTAssertEqual(base, mapped)
      return true
    }
    XCTAssertEqual(result, true)
  }

  func testDemandZeroAnonymousMappingSnapshotsExactEvidence() {
    let result: Bool? = withSpace { memory, space in
      guard let object = memory.create(kind: .anonymous, pages: 1),
        let mapped = mapOne(memory, space, object: object, floor: region)
      else { XCTFail("setup"); return false }
      let lookup = virtMemoryFaultLookup(at: mapped, in: space, objects: memory)
      guard case .mapping(let snapshot) = lookup else { XCTFail("expected mapping"); return false }
      XCTAssertEqual(snapshot.backing.kind, .demandZero)
      XCTAssertTrue(snapshot.backing.identity.valid)
      XCTAssertFalse(snapshot.backing.exclusive)
      XCTAssertNil(snapshot.backing.lease)
      XCTAssertTrue(snapshot.readable)
      XCTAssertTrue(snapshot.writable)
      XCTAssertFalse(snapshot.executable)
      XCTAssertEqual(snapshot.base, mapped)
      XCTAssertEqual(snapshot.size, 4096)
      XCTAssertEqual(snapshot.mappingEpoch, space.mappingEpoch)
      XCTAssertNotEqual(snapshot.mappingEpoch, 0)
      return true
    }
    XCTAssertEqual(result, true)
  }

  func testCommittedAnonymousPageIsAnExclusiveResidentFrame() {
    let result: Bool? = withSpace { memory, space in
      guard let object = memory.create(kind: .anonymous, pages: 1),
        memory.commit(object, pageRange: 0..<1),
        let mapped = mapOne(memory, space, object: object, floor: region)
      else { XCTFail("setup"); return false }
      let lookup = virtMemoryFaultLookup(at: mapped, in: space, objects: memory)
      guard case .mapping(let snapshot) = lookup else { XCTFail("expected mapping"); return false }
      XCTAssertEqual(snapshot.backing.kind, .resident)
      XCTAssertTrue(snapshot.backing.exclusive)
      guard snapshot.backing.identity.backing.kind == .residentFrame else {
        XCTFail("expected a resident-frame key")
        return false
      }
      // Fault publication composition needs more than the slot evidence: it
      // must be able to reacquire the same generation of the logical object
      // under the memory lock. A stale generation is reconstruction evidence
      // the owner will reject rather than a resurrection capability.
      let identity = snapshot.backing.identity
      XCTAssertNotEqual(identity.objectGeneration, 0)
      XCTAssertEqual(identity.objectGeneration, object.coordinationGeneration)
      let reacquired = MemoryObjectHandle(
        coordinationObject: identity.object, generation: identity.objectGeneration)
      XCTAssertEqual(reacquired, object)
      XCTAssertNil(MemoryObjectHandle(coordinationObject: 0, generation: identity.objectGeneration))
      return true
    }
    XCTAssertEqual(result, true)
  }

  func testCloneAndParentShareOneCopyOnWriteBackingKey() {
    let result: Bool? = withSpace { memory, space in
      guard let parent = memory.create(kind: .anonymous, pages: 1),
        memory.commit(parent, pageRange: 0..<1),
        let clone = memory.clone(parent),
        let parentBase = mapOne(memory, space, object: parent, floor: region),
        let cloneBase = mapOne(memory, space, object: clone, floor: region + 0x10_0000)
      else { XCTFail("setup"); return false }
      guard
        case .mapping(let parentSnapshot) = virtMemoryFaultLookup(
          at: parentBase, in: space, objects: memory),
        case .mapping(let cloneSnapshot) = virtMemoryFaultLookup(
          at: cloneBase, in: space, objects: memory)
      else { XCTFail("expected mappings"); return false }
      // One frame backs both entries: the coordination keys must be equal,
      // or revocation of the copy-on-write frame could miss an alias.
      XCTAssertEqual(parentSnapshot.backing.kind, .copyOnWrite)
      XCTAssertEqual(cloneSnapshot.backing.kind, .copyOnWrite)
      XCTAssertEqual(parentSnapshot.backing.identity, cloneSnapshot.backing.identity)
      XCTAssertFalse(parentSnapshot.backing.exclusive)
      return true
    }
    XCTAssertEqual(result, true)
  }

  func testMappingEpochAdvancesOnProtectionSplitAndRemoval() {
    let result: Bool? = withSpace { memory, space in
      guard let object = memory.create(kind: .anonymous, pages: 2),
        let mapped = mapOne(memory, space, object: object, floor: region, size: 2 * 4096)
      else { XCTFail("setup"); return false }
      let initial = space.mappingEpoch
      XCTAssertTrue(space.protectRange(base: mapped, size: 4096, protection: .read, space: memory))
      let afterProtect = space.mappingEpoch
      XCTAssertGreaterThan(afterProtect, initial)
      // The protection change answers through the same snapshot path.
      guard case .mapping(let readOnly) = virtMemoryFaultLookup(
        at: mapped, in: space, objects: memory)
      else { XCTFail("expected mapping"); return false }
      XCTAssertFalse(readOnly.writable)
      XCTAssertEqual(readOnly.mappingEpoch, afterProtect)
      XCTAssertTrue(space.unmapRange(base: mapped, size: 2 * 4096))
      XCTAssertGreaterThan(space.mappingEpoch, afterProtect)
      guard case .unmapped = virtMemoryFaultLookup(at: mapped, in: space, objects: memory)
      else { XCTFail("expected unmapped after removal"); return false }
      return true
    }
    XCTAssertEqual(result, true)
  }

  func testBackingIdentityKeysDistinguishStorageNamespacesAndGenerations() {
    let result: Bool? = withSpace { memory, space in
      _ = space
      guard let object = memory.create(kind: .anonymous, pages: 1) else {
        XCTFail("setup")
        return false
      }
      func identity(
        _ storage: MemoryBackingIdentity.Storage, frame: Int = -1, swapSlot: Int = -1,
        swapNonce: UInt64 = 0, leaseToken: UInt64 = 0, leasePhysical: UInt64 = 0
      ) -> MemoryBackingIdentity {
        MemoryBackingIdentity(
          storage: storage, frame: frame, exclusive: true, compressed: nil,
          swapSlot: swapSlot, swapNonce: swapNonce, leaseToken: leaseToken,
          leasePhysical: leasePhysical, leaseWritable: false, leaseDirty: false, tagged: false)
      }
      // Numerically coincident identifiers of different storage systems are
      // never the same backing.
      let frameKey = virtBackingKey(
        of: identity(.residentFrame, frame: 3), object: object, page: 0)
      let swapKey = virtBackingKey(
        of: identity(.swapSlot, swapSlot: 3, swapNonce: 9), object: object, page: 0)
      let leaseKey = virtBackingKey(
        of: identity(.fileLease, leaseToken: 3, leasePhysical: 0x9000), object: object, page: 0)
      XCTAssertNotEqual(frameKey, swapKey)
      XCTAssertNotEqual(frameKey, leaseKey)
      XCTAssertNotEqual(swapKey, leaseKey)
      // A reissued swap generation of the same slot is new backing.
      let reissued = virtBackingKey(
        of: identity(.swapSlot, swapSlot: 3, swapNonce: 10), object: object, page: 0)
      XCTAssertNotEqual(swapKey, reissued)
      // Two holes of one object never share a placeholder key, and the same
      // hole keys deterministically.
      let firstHole = virtBackingKey(of: identity(.demandZero), object: object, page: 0)
      let secondHole = virtBackingKey(of: identity(.demandZero), object: object, page: 1)
      XCTAssertNotEqual(firstHole, secondHole)
      XCTAssertEqual(
        firstHole, virtBackingKey(of: identity(.demandZero), object: object, page: 0))
      return true
    }
    XCTAssertEqual(result, true)
  }
}
