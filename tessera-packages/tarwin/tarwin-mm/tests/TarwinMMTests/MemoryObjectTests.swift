import TarwinMM
import Testing

private func withMemorySpace(
  objectCount: Int = 6, pageCapacity: Int = 4, pageSlots: Int = 9,
  _ body: (borrowing MemoryObjectSpace) -> Void
) {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount * pageCapacity)
  var pages = [MemoryPageSlot](repeating: MemoryPageSlot(), count: pageSlots)
  var reserveWords = [UInt64](repeating: 0, count: (pageSlots + 63) / 64)
  for page in max(0, pageSlots - 2)..<pageSlots {
    reserveWords[page / 64] |= UInt64(1) << UInt64(page % 64)
  }
  var physicalWords = [UInt64](repeating: 0, count: (pageSlots + 63) / 64)
  let physicalPage = pageSlots - 3
  physicalWords[physicalPage / 64] |= UInt64(1) << UInt64(physicalPage % 64)
  let backing = UnsafeMutableRawPointer.allocate(byteCount: pageSlots * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pages.withUnsafeMutableBufferPointer { pageBuffer in
        reserveWords.withUnsafeBufferPointer { reserve in
          physicalWords.withUnsafeBufferPointer { physicalMemory in
            let bytes = UnsafeMutableRawBufferPointer(start: backing, count: pageSlots * 4096)
            guard let space = MemoryObjectSpace(
              objects: objects, entries: entries, pages: pageBuffer, bytes: bytes,
              pageCapacity: pageCapacity, pageSize: 4096, contiguousReserve: reserve,
              physicalMemory: physicalMemory)
            else {
              Issue.record("memory object space setup")
              return
            }
            body(space)
          }
        }
      }
    }
  }
}

@Test func memoryObjectsCopyOnWritePinsAndSeal() {
  withMemorySpace { space in
    guard let parent = space.create(kind: .anonymous, pages: 3) else {
      Issue.record("create")
      return
    }
    let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4100)
    defer { inputMemory.deallocate() }
    for i in 0..<4100 { inputMemory[i] = 0 }
    inputMemory[1] = 44
    inputMemory[4099] = 77
    let input = UnsafeRawBufferPointer(start: inputMemory, count: 4100)
    let firstWrite = space.write(parent, offset: 0, from: input)
    #expect(firstWrite)
    let firstTagSet = space.setMemoryTag(parent, page: 0, granule: 0, tag: 5)
    let secondTagSet = space.setMemoryTag(parent, page: 0, granule: 1, tag: 9)
    let lastTagSet = space.setMemoryTag(parent, page: 0, granule: 255, tag: 14)
    #expect(firstTagSet && secondTagSet && lastTagSet)
    #expect(space.memoryTag(parent, page: 0, granule: 0) == 5)
    #expect(space.memoryTag(parent, page: 0, granule: 1) == 9)
    #expect(space.memoryTag(parent, page: 0, granule: 255) == 14)
    inputMemory[0] = 88
    let taggedWrite = space.writeTagged(
      parent, offset: 0, tag: 5, from: UnsafeRawBufferPointer(start: inputMemory, count: 2))
    inputMemory[0] = 99
    let wrongTaggedWrite = space.writeTagged(
      parent, offset: 0, tag: 6, from: UnsafeRawBufferPointer(start: inputMemory, count: 2))
    let tagOutputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 2)
    defer { tagOutputMemory.deallocate() }
    tagOutputMemory[0] = 0
    tagOutputMemory[1] = 0
    let tagOutput = UnsafeMutableRawBufferPointer(start: tagOutputMemory, count: 2)
    let wrongTaggedRead = space.readTagged(parent, offset: 0, tag: 6, into: tagOutput)
    #expect(taggedWrite && !wrongTaggedWrite && !wrongTaggedRead)
    #expect(tagOutputMemory[0] == 0 && tagOutputMemory[1] == 0)
    let taggedRead = space.readTagged(parent, offset: 0, tag: 5, into: tagOutput)
    #expect(taggedRead)
    #expect(tagOutputMemory[0] == 88 && tagOutputMemory[1] == 44)
    guard let clone = space.clone(parent) else {
      Issue.record("clone")
      return
    }
    inputMemory[1] = 91
    let cowWrite = space.write(
      clone, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 2))
    #expect(cowWrite)
    let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 2)
    defer { outputMemory.deallocate() }
    outputMemory[0] = 0
    outputMemory[1] = 0
    let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 2)
    let parentRead = space.read(parent, offset: 0, into: output)
    #expect(parentRead)
    #expect(outputMemory[1] == 44)
    outputMemory[1] = 0
    let cloneRead = space.read(clone, offset: 0, into: output)
    #expect(cloneRead)
    #expect(outputMemory[1] == 91)
    outputMemory[0] = 0
    let tailRead = space.read(
      clone, offset: 4099, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 1))
    #expect(tailRead)
    #expect(outputMemory[0] == 77)
    let copiedTag = space.memoryTag(clone, page: 0, granule: 0)
    let retaggedParent = space.setMemoryTag(parent, page: 0, granule: 0, tag: 7)
    let parentTagAfterCopy = space.memoryTag(parent, page: 0, granule: 0)
    let cloneTagAfterCopy = space.memoryTag(clone, page: 0, granule: 0)
    #expect(copiedTag == 5 && retaggedParent)
    #expect(parentTagAfterCopy == 7 && cloneTagAfterCopy == 5)
    let holeTagSet = space.setMemoryTag(clone, page: 2, granule: 0, tag: 3)
    let invalidTag = space.memoryTag(clone, page: 0, granule: 256)
    #expect(!holeTagSet && invalidTag == nil)
    let cowShared = space.pageDebugState(clone, page: 0)?.shared
    let tailShared = space.pageDebugState(clone, page: 1)?.shared
    #expect(cowShared == false)
    #expect(tailShared == true)
    let committed = space.commit(clone, pageRange: 2..<3)
    #expect(committed)
    let pinned = space.pin(clone, pageRange: 2..<3)
    #expect(pinned)
    let pinnedDecommit = space.decommit(clone, pageRange: 2..<3)
    #expect(!pinnedDecommit)
    let pinnedDestroy = space.destroy(clone)
    #expect(!pinnedDestroy)
    let unpinned = space.unpin(clone, pageRange: 2..<3)
    #expect(unpinned)
    let decommitted = space.decommit(clone, pageRange: 2..<3)
    #expect(decommitted)
    let volatileMarked = space.markPurgeable(clone, volatile: true)
    #expect(volatileMarked == true)
    let discarded = space.discardVolatile(clone)
    #expect(discarded == 2)
    let survived = space.markPurgeable(clone, volatile: false)
    #expect(survived == false)
    let sealed = space.seal(parent)
    #expect(sealed)
    let sealedWrite = space.write(parent, offset: 0, from: input)
    #expect(!sealedWrite)
    let sealedResize = space.resize(parent, pages: 2)
    #expect(!sealedResize)
    let sealedCommit = space.commit(parent, pageRange: 2..<3)
    #expect(!sealedCommit)
    let destroyed = space.destroy(clone)
    #expect(destroyed)
  }
}

@Test func memoryObjectKindsAndContiguity() {
  withMemorySpace { space in
    guard let ordinaryFirst = space.create(kind: .anonymous, pages: 3),
      let ordinarySecond = space.create(kind: .anonymous, pages: 2)
    else {
      Issue.record("ordinary reserve pressure")
      return
    }
    let firstCommitted = space.commit(ordinaryFirst, pageRange: 0..<3)
    let secondCommitted = space.commit(ordinarySecond, pageRange: 0..<2)
    #expect(firstCommitted && secondCommitted)
    guard let ordinaryOverflow = space.create(kind: .anonymous, pages: 2) else {
      Issue.record("ordinary overflow object")
      return
    }
    let overflowCommitted = space.commit(ordinaryOverflow, pageRange: 0..<2)
    let firstOverflowState = space.pageDebugState(ordinaryOverflow, page: 0)
    let secondOverflowState = space.pageDebugState(ordinaryOverflow, page: 1)
    let overflowPin = space.pin(ordinaryOverflow, pageRange: 0..<2)
    let overflowDestroyed = space.destroy(ordinaryOverflow)
    #expect(!overflowCommitted && overflowDestroyed)
    #expect(firstOverflowState?.resident == false && secondOverflowState?.resident == false)
    #expect(!overflowPin)
    let physicalBase = UInt64(6 * 4096)
    let purposelessPhysical = space.create(kind: .physical, pages: 1, physicalBase: physicalBase)
    #expect(purposelessPhysical == nil)
    let unmarkedPhysical = space.create(
      kind: .physical, pages: 1, physicalBase: 4096, physicalUse: .mmioRange)
    let outsidePhysical = space.create(
      kind: .physical, pages: 1, physicalBase: UInt64(9 * 4096), physicalUse: .mmioRange)
    let unalignedPhysical = space.create(
      kind: .physical, pages: 1, physicalBase: physicalBase + 1, physicalUse: .mmioRange)
    #expect(unmarkedPhysical == nil && outsidePhysical == nil && unalignedPhysical == nil)
    let misusedContiguous = space.create(
      kind: .contiguous, pages: 2, physicalBase: 1 << 20, physicalUse: .mmioRange)
    #expect(misusedContiguous == nil)
    guard let contiguous = space.create(kind: .contiguous, pages: 2, physicalBase: 1 << 20),
      let physical = space.create(
        kind: .physical, pages: 1, physicalBase: physicalBase, physicalUse: .mmioRange)
    else {
      Issue.record("create kinds")
      return
    }
    let overlappingPhysical = space.create(
      kind: .physical, pages: 1, physicalBase: physicalBase, physicalUse: .firmwareTable)
    #expect(overlappingPhysical == nil)
    let physicalPurpose = space.physicalUse(physical)
    #expect(physicalPurpose == .mmioRange)
    let physicalResident = space.pageDebugState(physical, page: 0)?.resident
    let physicalResize = space.resize(physical, pages: 2)
    let physicalDecommit = space.decommit(physical, pageRange: 0..<1)
    let physicalCommit = space.commit(physical, pageRange: 0..<1)
    #expect(physicalResident == true)
    #expect(!physicalResize && !physicalDecommit)
    #expect(physicalCommit)
    let contiguousClone = space.clone(contiguous)
    #expect(contiguousClone == nil)
    let physicalByte = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer { physicalByte.deallocate() }
    physicalByte[0] = 0x5a
    let physicalWrite = space.write(
      physical, offset: 0, from: UnsafeRawBufferPointer(start: physicalByte, count: 1))
    physicalByte[0] = 0
    let physicalRead = space.read(
      physical, offset: 0, into: UnsafeMutableRawBufferPointer(start: physicalByte, count: 1))
    #expect(physicalWrite && physicalRead && physicalByte[0] == 0x5a)
    let physicalPolicy = space.info(physical)?.cachePolicy
    #expect(physicalPolicy == .device)
    let physicalWriteBack = space.setCachePolicy(physical, policy: .writeBack)
    #expect(!physicalWriteBack)
    let physicalUncached = space.setCachePolicy(physical, policy: .uncached)
    #expect(physicalUncached)
    let physicalSealed = space.seal(physical)
    #expect(physicalSealed)
    let sealedPolicy = space.setCachePolicy(physical, policy: .device)
    #expect(!sealedPolicy)
    let ordinaryFirstDestroyed = space.destroy(ordinaryFirst)
    let ordinarySecondDestroyed = space.destroy(ordinarySecond)
    #expect(ordinaryFirstDestroyed && ordinarySecondDestroyed)
    let contiguousDestroyed = space.destroy(contiguous)
    #expect(contiguousDestroyed)
    let physicalDestroyed = space.destroy(physical)
    #expect(physicalDestroyed)
    guard let recreatedPhysical = space.create(
      kind: .physical, pages: 1, physicalBase: physicalBase, physicalUse: .mmioRange)
    else {
      Issue.record("recreate physical")
      return
    }
    physicalByte[0] = 0
    let preservedRead = space.read(
      recreatedPhysical, offset: 0,
      into: UnsafeMutableRawBufferPointer(start: physicalByte, count: 1))
    #expect(preservedRead && physicalByte[0] == 0x5a)
    let recreatedDestroyed = space.destroy(recreatedPhysical)
    #expect(recreatedDestroyed)
  }
}

@Test func memoryObjectBitmapsAreValidated() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 4)
  var pages = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 4)
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4 * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pages.withUnsafeMutableBufferPointer { pageBuffer in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4 * 4096)
        func spaceExists(
          reserve: UnsafeBufferPointer<UInt64>?, physical: UnsafeBufferPointer<UInt64>?
        ) -> Bool {
          MemoryObjectSpace(
            objects: objects, entries: entries, pages: pageBuffer, bytes: bytes,
            pageCapacity: 4, pageSize: 4096, contiguousReserve: reserve,
            physicalMemory: physical) != nil
        }
        func rejectedSingle(_ words: [UInt64], physical: Bool) -> Bool {
          words.withUnsafeBufferPointer { bitmap in
            physical
              ? !spaceExists(reserve: nil, physical: bitmap)
              : !spaceExists(reserve: bitmap, physical: nil)
          }
        }

        let longRejected = rejectedSingle([0, 0], physical: false)
        let tailRejected = rejectedSingle([UInt64(1) << 4], physical: true)
        let overlappingReserve = [UInt64(1)]
        let overlappingPhysical = [UInt64(1)]
        let overlapRejected = overlappingReserve.withUnsafeBufferPointer { reserve in
          overlappingPhysical.withUnsafeBufferPointer { physical in
            !spaceExists(reserve: reserve, physical: physical)
          }
        }
        let disjointReserve = [UInt64(1)]
        let disjointPhysical = [UInt64(2)]
        let disjointAccepted = disjointReserve.withUnsafeBufferPointer { reserve in
          disjointPhysical.withUnsafeBufferPointer { physical in
            spaceExists(reserve: reserve, physical: physical)
          }
        }
        #expect(longRejected && tailRejected && overlapRejected)
        #expect(disjointAccepted)
      }
    }
  }
}

