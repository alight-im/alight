import TarwinMM
import Testing

private func withMemorySpace(
  objectCount: Int = 6, pageCapacity: Int = 4, pageSlots: Int = 9, reserveCount: Int = 2,
  _ body: (borrowing MemoryObjectSpace) -> Void
) {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount * pageCapacity)
  var pages = [MemoryPageSlot](repeating: MemoryPageSlot(), count: pageSlots)
  var memoryIndex = MemoryObjectSpaceIndex()
  var reserveWords = [UInt64](repeating: 0, count: (pageSlots + 63) / 64)
  for page in max(0, pageSlots - reserveCount)..<pageSlots {
    reserveWords[page / 64] |= UInt64(1) << UInt64(page % 64)
  }
  var physicalWords = [UInt64](repeating: 0, count: (pageSlots + 63) / 64)
  let physicalPage = pageSlots - reserveCount - 1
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
              index: &memoryIndex,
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


@Test func memoryObjectCapacityFollowsTheSection32ByteLimit() {
  // A 4,097-page anonymous object is beyond the old small-test capacity but
  // far below §32's 2^46-byte object limit. Because anonymous backing is
  // demand-zero, creation proves the object metadata shape without requiring
  // four thousand resident frames.
  withMemorySpace(objectCount: 1, pageCapacity: 4097, pageSlots: 1, reserveCount: 0) { space in
    guard let object = space.create(kind: .anonymous, pages: 4097) else {
      Issue.record("large-capacity anonymous object")
      return
    }
    let pages = space.info(object)?.pages
    let destroyed = space.destroy(object)
    #expect(pages == 4097)
    #expect(destroyed)
  }

  #expect(memoryObjectPageLimit(pageSize: 4096) == 1 << 34)
  #expect(memoryObjectPageLimit(pageSize: 16384) == 1 << 32)
  #expect(memoryObjectPageLimit(pageSize: 8192) == nil)
}

@Test func frameBytesAreZeroedWhenAllocatedNotWhenReservedOrReleased() {
  // Boot cannot afford to erase all of RAM while the physical-memory
  // allocator is being constructed, and a free path that erases again makes
  // every reclamation pay for what allocation already guarantees. Free-frame
  // bytes are unreachable storage; the security boundary is the exact zero
  // fill before a frame becomes object backing again.
  let pageSlots = 10
  let reserveCount = 2
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
  var pageMetadata = [MemoryPageSlot](repeating: MemoryPageSlot(), count: pageSlots)
  var memoryIndex = MemoryObjectSpaceIndex()
  var reserveWords = [UInt64](repeating: 0, count: (pageSlots + 63) / 64)
  for page in (pageSlots - reserveCount)..<pageSlots {
    reserveWords[page / 64] |= UInt64(1) << UInt64(page % 64)
  }
  let backing = UnsafeMutableRawPointer.allocate(byteCount: pageSlots * 4096, alignment: 4096)
  backing.initializeMemory(as: UInt8.self, repeating: 0xa5, count: pageSlots * 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageMetadata.withUnsafeMutableBufferPointer { pages in
        reserveWords.withUnsafeBufferPointer { reserve in
          let bytes = UnsafeMutableRawBufferPointer(start: backing, count: pageSlots * 4096)
          guard let space = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: 1, pageSize: 4096,
            contiguousReserve: reserve)
          else {
            Issue.record("frame zeroing space")
            return
          }

          let reserveOffset = 8 * 4096
          #expect(backing.load(fromByteOffset: 0, as: UInt8.self) == 0xa5)
          #expect(backing.load(fromByteOffset: reserveOffset, as: UInt8.self) == 0xa5)

          guard let contiguous = space.create(kind: .contiguous, pages: 1) else {
            Issue.record("contiguous allocation")
            return
          }
          #expect(space.info(contiguous)?.physicalBase == UInt64(reserveOffset))
          #expect(backing.load(fromByteOffset: reserveOffset, as: UInt8.self) == 0)

          var byte: UInt8 = 0x7c
          let written = withUnsafeBytes(of: &byte) {
            space.write(contiguous, offset: 0, from: $0)
          }
          #expect(written)
          #expect(backing.load(fromByteOffset: reserveOffset, as: UInt8.self) == 0x7c)
          let destroyed = space.destroy(contiguous)
          #expect(destroyed)
          #expect(backing.load(fromByteOffset: reserveOffset, as: UInt8.self) == 0x7c)

          guard let reused = space.create(kind: .contiguous, pages: 1) else {
            Issue.record("contiguous reallocation")
            return
          }
          #expect(space.info(reused)?.physicalBase == UInt64(reserveOffset))
          #expect(backing.load(fromByteOffset: reserveOffset, as: UInt8.self) == 0)
          let reusedDestroyed = space.destroy(reused)
          #expect(reusedDestroyed)
        }
      }
    }
  }
}

@Test func allocatorIndexesSurviveFragmentedLifecycleAtScale() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 600)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 600)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1024)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 1024 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 1024 * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else {
          Issue.record("scale space")
          return
        }
        var persistent: [MemoryObjectHandle] = []
        for _ in 0..<512 {
          guard let object = space.create(kind: .anonymous, pages: 1) else {
            Issue.record("persistent create")
            return
          }
          var byte = UInt8(1)
          let written = withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) }
          #expect(written)
          persistent.append(object)
        }
        #expect(memoryIndex.objectFreeCount == 88)
        #expect(memoryIndex.ordinaryFreeCount == 512)

        // Interleaved create/write/destroy cycles against a fragmented front
        // of the tables exercise the indexed paths rather than allocation
        // scans. Counts return exactly after every bounded batch.
        for round in 0..<2048 {
          guard let object = space.create(kind: .anonymous, pages: 1) else {
            Issue.record("transient create \(round)")
            return
          }
          var byte = UInt8(round & 0xff)
          let written = withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) }
          let destroyed = space.destroy(object)
          #expect(written)
          #expect(destroyed)
        }
        #expect(memoryIndex.objectFreeCount == 88)
        #expect(memoryIndex.ordinaryFreeCount == 512)

        for object in persistent {
          let persistentDestroyed = space.destroy(object)
          #expect(persistentDestroyed)
        }
        #expect(memoryIndex.objectFreeCount == 600)
        #expect(memoryIndex.ordinaryFreeCount == 1024)
      }
    }
  }
}

@Test func memoryObjectReadCopiesUnalignedPageExtentsAndHolesExactly() {
  withMemorySpace { space in
    guard let object = space.create(kind: .anonymous, pages: 3) else {
      Issue.record("create")
      return
    }
    var input = [UInt8](repeating: 0, count: 8192)
    for index in input.indices { input[index] = UInt8((index * 31 + 7) & 0xff) }
    var output = [UInt8](repeating: 0xff, count: 8000)
    let written = input.withUnsafeBytes { space.write(object, offset: 0, from: $0) }
    let read = output.withUnsafeMutableBytes { space.read(object, offset: 4090, into: $0) }
    var expected = Array(input[4090..<8192])
    expected.append(contentsOf: repeatElement(0, count: 8000 - expected.count))
    #expect(written && read && output == expected)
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
    outputMemory[0] = 0xff
    let sealedZeroRead = space.read(
      parent, offset: 8192, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 1))
    let sealedDecommit = space.decommit(parent, pageRange: 2..<3)
    #expect(sealedCommit && sealedZeroRead && outputMemory[0] == 0 && !sealedDecommit)
    let destroyed = space.destroy(clone)
    #expect(destroyed)
  }
}

@Test func sealedSharedWindowsProtectBackingUntilLastWindowRetires() {
  withMemorySpace { space in
    guard let parent = space.create(kind: .anonymous, pages: 3),
      let first = space.sliceShared(parent, offset: 1, count: 1),
      let second = space.sliceShared(parent, offset: 1, count: 1)
    else {
      Issue.record("objects")
      return
    }
    let byte = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer { byte.deallocate() }
    byte[0] = 0xa5
    let input = UnsafeRawBufferPointer(start: byte, count: 1)
    let output = UnsafeMutableRawBufferPointer(start: byte, count: 1)
    let initial = space.write(parent, offset: 4096, from: input)
    let pinned = space.pin(parent, pageRange: 1..<2)
    let refusedSeal = space.seal(first)
    let unpinned = space.unpin(parent, pageRange: 1..<2)
    let markedVolatile = space.markPurgeable(parent, volatile: true)
    let firstSeal = space.seal(first)
    let repeatedSeal = space.seal(first)
    let secondSeal = space.seal(second)
    #expect(initial && pinned && !refusedSeal && unpinned)
    #expect(markedVolatile == true && firstSeal && repeatedSeal && secondSeal)
    let deniedParent = space.write(parent, offset: 4096, from: input)
    let deniedSecond = space.write(second, offset: 0, from: input)
    let allowedOutside = space.write(parent, offset: 0, from: input)
    let deniedPin = space.pin(parent, pageRange: 1..<2)
    let deniedDecommit = space.decommit(parent, pageRange: 1..<2)
    let committedSealedWindow = space.commit(parent, pageRange: 1..<2)
    #expect(!deniedParent && !deniedSecond && allowedOutside && !deniedPin && !deniedDecommit)
    #expect(committedSealedWindow)
    guard let clone = space.clone(first) else {
      Issue.record("private snapshot")
      return
    }
    byte[0] = 0x5a
    let cloneWrite = space.write(clone, offset: 0, from: input)
    let discarded = space.discardVolatile(parent)
    byte[0] = 0
    let readProtected = space.read(parent, offset: 4096, into: output)
    #expect(cloneWrite && discarded == 0 && readProtected && byte[0] == 0xa5)
    let firstDestroyed = space.destroy(first)
    let stillDenied = space.write(parent, offset: 4096, from: input)
    let secondDestroyed = space.destroy(second)
    let allowedAfterRetirement = space.write(parent, offset: 4096, from: input)
    let discardedAfterRetirement = space.discardVolatile(parent)
    let cloneDestroyed = space.destroy(clone)
    #expect(firstDestroyed && !stillDenied && secondDestroyed && allowedAfterRetirement && cloneDestroyed)
    #expect(discardedAfterRetirement == 2)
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
    let suppliedBaseContiguous = space.create(kind: .contiguous, pages: 2, physicalBase: 1 << 20)
    #expect(misusedContiguous == nil && suppliedBaseContiguous == nil)
    guard let contiguous = space.create(kind: .contiguous, pages: 2),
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
    let physicalIsDeviceMemory = space.isDeviceMemory(physical)
    let ramIsDeviceMemory = space.isDeviceMemory(contiguous)
    guard let physicalWindow = space.sliceShared(physical, offset: 0, count: 1) else {
      Issue.record("device memory window")
      return
    }
    let windowIsDeviceMemory = space.isDeviceMemory(physicalWindow)
    let destroyedPhysicalWindow = space.destroy(physicalWindow)
    #expect(physicalIsDeviceMemory && !ramIsDeviceMemory && windowIsDeviceMemory)
    #expect(destroyedPhysicalWindow)
    let physicalResident = space.pageDebugState(physical, page: 0)?.resident
    let physicalResize = space.resize(physical, pages: 2)
    let physicalDecommit = space.decommit(physical, pageRange: 0..<1)
    let physicalCommit = space.commit(physical, pageRange: 0..<1)
    #expect(physicalResident == true)
    #expect(!physicalResize && !physicalDecommit)
    #expect(physicalCommit)
    let contiguousInfo = space.info(contiguous)
    #expect(contiguousInfo?.physicalBase == UInt64(7 * 4096))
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
    let generationBefore = space.cachePolicyGeneration(physical)
    #expect(generationBefore == 0)
    let physicalUncached = space.setCachePolicy(physical, policy: .uncached)
    #expect(physicalUncached)
    let generationAfter = space.cachePolicyGeneration(physical)
    #expect(generationAfter == 1)
    let physicalSealed = space.seal(physical)
    #expect(physicalSealed)
    let sealedPolicy = space.setCachePolicy(physical, policy: .device)
    #expect(!sealedPolicy)
    let generationSealed = space.cachePolicyGeneration(physical)
    #expect(generationSealed == 1)
    let ordinaryFirstDestroyed = space.destroy(ordinaryFirst)
    let ordinarySecondDestroyed = space.destroy(ordinarySecond)
    #expect(ordinaryFirstDestroyed && ordinarySecondDestroyed)
    let contiguousDestroyed = space.destroy(contiguous)
    #expect(contiguousDestroyed)
    let physicalDestroyed = space.destroy(physical)
    #expect(physicalDestroyed)
    // Firmware tables are reserved RAM, not device MMIO: their physical
    // objects default to write-back and may use that cache policy. The MMIO
    // exclusion above remains specific to device memory.
    guard let firmwareTable = space.create(
      kind: .physical, pages: 1, physicalBase: physicalBase, physicalUse: .firmwareTable)
    else {
      Issue.record("firmware-table physical object")
      return
    }
    #expect(space.info(firmwareTable)?.cachePolicy == .writeBack)
    let firmwareIsDeviceMemory = space.isDeviceMemory(firmwareTable)
    #expect(!firmwareIsDeviceMemory)
    let firmwareWriteBack = space.setCachePolicy(firmwareTable, policy: .writeBack)
    #expect(firmwareWriteBack)
    let firmwareDestroyed = space.destroy(firmwareTable)
    #expect(firmwareDestroyed)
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



@Test func contiguousCopyOnWritePreservesSnapshotAndParentPlacement() {
  withMemorySpace { space in
    guard let parent = space.create(kind: .contiguous, pages: 2) else {
      Issue.record("create contiguous")
      return
    }
    let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer {
      inputMemory.deallocate()
      outputMemory.deallocate()
    }
    inputMemory[0] = 11
    let initialWrite = space.write(parent, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 1))
    #expect(initialWrite)
    guard let clone = space.clone(parent), let secondClone = space.clone(parent) else {
      Issue.record("clone contiguous")
      return
    }
    #expect(space.info(clone)?.kind == .clone)
    #expect(space.info(clone)?.physicalBase == 0)
    #expect(space.info(secondClone)?.physicalBase == 0)

    inputMemory[0] = 22
    let parentOverwrite = space.write(parent, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 1))
    #expect(parentOverwrite)
    outputMemory[0] = 0
    let parentFirstRead = space.read(parent, offset: 0, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 1))
    #expect(parentFirstRead)
    #expect(outputMemory[0] == 22)
    outputMemory[0] = 0
    let cloneRead = space.read(clone, offset: 0, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 1))
    #expect(cloneRead)
    #expect(outputMemory[0] == 11)
    outputMemory[0] = 0
    let secondCloneRead = space.read(secondClone, offset: 0, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 1))
    #expect(secondCloneRead)
    #expect(outputMemory[0] == 11)
    #expect(space.info(parent)?.physicalBase == UInt64(7 * 4096))

    inputMemory[0] = 33
    let cloneWrite = space.write(clone, offset: 4096, from: UnsafeRawBufferPointer(start: inputMemory, count: 1))
    #expect(cloneWrite)
    outputMemory[0] = 99
    let parentSecondRead = space.read(parent, offset: 4096, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 1))
    #expect(parentSecondRead)
    #expect(outputMemory[0] == 0)
    outputMemory[0] = 0
    let cloneSecondRead = space.read(clone, offset: 4096, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 1))
    #expect(cloneSecondRead)
    #expect(outputMemory[0] == 33)

    let pinned = space.pin(parent, pageRange: 0..<1)
    #expect(pinned)
    let unpinned = space.unpin(parent, pageRange: 0..<1)
    #expect(unpinned)
    let parentDestroyed = space.destroy(parent)
    #expect(parentDestroyed)
    outputMemory[0] = 0
    let cloneFinalRead = space.read(clone, offset: 0, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 1))
    #expect(cloneFinalRead)
    #expect(outputMemory[0] == 11)
    let cloneDestroyed = space.destroy(clone)
    let secondCloneDestroyed = space.destroy(secondClone)
    #expect(cloneDestroyed && secondCloneDestroyed)
  }
}


@Test func contiguousCowReverseSharesSkipUnrelatedObjectsAtScale() {
  let objectCount = 128
  let pageCapacity = 2
  let pageSlots = 160
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](
    repeating: MemoryObjectPage(), count: objectCount * pageCapacity)
  var pageRecords = [MemoryPageSlot](repeating: MemoryPageSlot(), count: pageSlots)
  var memoryIndex = MemoryObjectSpaceIndex()
  var reserveWords = [UInt64](repeating: 0, count: (pageSlots + 63) / 64)
  for page in (pageSlots - 8)..<pageSlots {
    reserveWords[page / 64] |= UInt64(1) << UInt64(page % 64)
  }
  let backing = UnsafeMutableRawPointer.allocate(byteCount: pageSlots * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageRecords.withUnsafeMutableBufferPointer { pages in
        reserveWords.withUnsafeBufferPointer { reserve in
          let bytes = UnsafeMutableRawBufferPointer(start: backing, count: pageSlots * 4096)
          guard let space = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: pageCapacity, pageSize: 4096,
            contiguousReserve: reserve)
          else {
            Issue.record("contiguous reverse-share space")
            return
          }

          // History in unrelated objects used to be scanned twice by every
          // contiguous COW write. The reverse share list must visit only the
          // contiguous owner and the clone entries sharing the written frame.
          var noise: [MemoryObjectHandle] = []
          for _ in 0..<96 {
            guard let object = space.create(kind: .anonymous, pages: 1) else {
              Issue.record("noise object")
              return
            }
            noise.append(object)
          }
          guard let parent = space.create(kind: .contiguous, pages: 2) else {
            Issue.record("contiguous parent")
            return
          }
          var byte: UInt8 = 11
          let initialWritten = withUnsafeBytes(of: &byte) {
            space.write(parent, offset: 0, from: $0)
          }
          #expect(initialWritten)
          guard let firstClone = space.clone(parent), let secondClone = space.clone(parent) else {
            Issue.record("contiguous clones")
            return
          }

          byte = 22
          let parentWritten = withUnsafeBytes(of: &byte) {
            space.write(parent, offset: 0, from: $0)
          }
          #expect(parentWritten)
          #expect(memoryIndex.lastContiguousCowShareVisits == 3)

          let firstDestroyed = space.destroy(firstClone)
          #expect(firstDestroyed)
          byte = 33
          let secondPageWritten = withUnsafeBytes(of: &byte) {
            space.write(parent, offset: 4096, from: $0)
          }
          #expect(secondPageWritten)
          #expect(memoryIndex.lastContiguousCowShareVisits == 2)

          var readByte: UInt8 = 0
          let cloneFirstRead = withUnsafeMutableBytes(of: &readByte) {
            space.read(firstClone, offset: 0, into: $0)
          }
          // The destroyed handle is generation-checked rather than read. The
          // surviving clone still has both original snapshots.
          #expect(!cloneFirstRead)
          let snapshotFirst = withUnsafeMutableBytes(of: &readByte) {
            space.read(secondClone, offset: 0, into: $0)
          }
          #expect(snapshotFirst && readByte == 11)
          readByte = 0
          let snapshotSecond = withUnsafeMutableBytes(of: &readByte) {
            space.read(secondClone, offset: 4096, into: $0)
          }
          #expect(snapshotSecond && readByte == 0)

          var cleanup = space.destroy(secondClone)
          cleanup = space.destroy(parent) && cleanup
          for object in noise {
            cleanup = space.destroy(object) && cleanup
          }
          #expect(cleanup)
        }
      }
    }
  }
}


@Test func contiguousDiscardIsWholeObjectAndRematerializesContiguously() {
  withMemorySpace(pageSlots: 12, reserveCount: 4) { space in
    guard let parent = space.create(kind: .contiguous, pages: 2) else {
      Issue.record("create contiguous")
      return
    }
    let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer {
      inputMemory.deallocate()
      outputMemory.deallocate()
    }
    inputMemory[0] = 77
    let initialWrite = space.write(parent, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 1))
    #expect(initialWrite)
    guard let clone = space.clone(parent) else {
      Issue.record("clone contiguous")
      return
    }
    let volatileMarked = space.markPurgeable(parent, volatile: true)
    #expect(volatileMarked == true)
    let discarded = space.discardVolatile(parent)
    #expect(discarded == 2)
    #expect(space.info(parent)?.physicalBase == 0)

    outputMemory[0] = 0
    let discardedRead = space.read(parent, offset: 0, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 1))
    #expect(discardedRead)
    #expect(outputMemory[0] == 0)
    outputMemory[0] = 0
    let cloneSnapshotRead = space.read(clone, offset: 0, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 1))
    #expect(cloneSnapshotRead)
    #expect(outputMemory[0] == 77)

    guard let shared = space.sliceShared(parent, offset: 1, count: 1) else {
      Issue.record("shared slice")
      return
    }
    let committed = space.commit(shared, pageRange: 0..<1)
    let committedBytes = space.committedBytes(parent, pageRange: 0..<2)
    #expect(committed && committedBytes == 8192)
    #expect(space.info(parent)?.physicalBase == UInt64(10 * 4096))

    inputMemory[0] = 88
    let rewrite = space.write(parent, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 1))
    #expect(rewrite)
    #expect(space.info(parent)?.physicalBase == UInt64(10 * 4096))
    outputMemory[0] = 0
    let rewrittenRead = space.read(parent, offset: 0, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 1))
    #expect(rewrittenRead)
    #expect(outputMemory[0] == 88)

    let nonvolatile = space.markPurgeable(parent, volatile: false)
    #expect(nonvolatile == false)
    let volatileAgain = space.markPurgeable(parent, volatile: true)
    #expect(volatileAgain == true)
    let pinned = space.pin(parent, pageRange: 0..<1)
    #expect(pinned)
    let pinnedDiscard = space.discardVolatile(parent)
    #expect(pinnedDiscard == 0)
    let unpinned = space.unpin(parent, pageRange: 0..<1)
    #expect(unpinned)
    let secondDiscard = space.discardVolatile(parent)
    #expect(secondDiscard == 2)
    let repinned = space.pin(parent, pageRange: 0..<1)
    #expect(repinned)
    #expect(space.info(parent)?.physicalBase == UInt64(10 * 4096))
    let repinReleased = space.unpin(parent, pageRange: 0..<1)
    #expect(repinReleased)
    let sharedDestroyed = space.destroy(shared)
    let cloneDestroyed = space.destroy(clone)
    let parentDestroyed = space.destroy(parent)
    #expect(sharedDestroyed && cloneDestroyed && parentDestroyed)
  }
}

@Test func contiguousResizeExtendsInPlaceAndReleasesReserveTail() {
  withMemorySpace(pageSlots: 12, reserveCount: 5) { space in
    guard let contiguous = space.create(kind: .contiguous, pages: 2) else {
      Issue.record("create contiguous")
      return
    }
    #expect(space.info(contiguous)?.physicalBase == UInt64(7 * 4096))
    let growThree = space.resize(contiguous, pages: 3)
    #expect(growThree)
    #expect(space.info(contiguous)?.physicalBase == UInt64(7 * 4096))
    guard let blocker = space.create(kind: .contiguous, pages: 2) else {
      Issue.record("create blocker")
      return
    }
    #expect(space.info(blocker)?.physicalBase == UInt64(10 * 4096))
    let blockedGrow = space.resize(contiguous, pages: 4)
    #expect(!blockedGrow)
    let blockerDestroyed = space.destroy(blocker)
    #expect(blockerDestroyed)
    let growFour = space.resize(contiguous, pages: 4)
    #expect(growFour)
    #expect(space.info(contiguous)?.physicalBase == UInt64(7 * 4096))

    let pinned = space.pin(contiguous, pageRange: 3..<4)
    #expect(pinned)
    let pinnedShrink = space.resize(contiguous, pages: 3)
    #expect(!pinnedShrink)
    let unpinned = space.unpin(contiguous, pageRange: 3..<4)
    #expect(unpinned)
    let shrinkThree = space.resize(contiguous, pages: 3)
    #expect(shrinkThree)
    #expect(space.info(contiguous)?.pages == 3)
    let shrinkZero = space.resize(contiguous, pages: 0)
    #expect(shrinkZero)
    #expect(space.info(contiguous)?.physicalBase == 0)
    let regrow = space.resize(contiguous, pages: 2)
    #expect(regrow)
    #expect(space.info(contiguous)?.physicalBase == UInt64(7 * 4096))
    let destroyed = space.destroy(contiguous)
    #expect(destroyed)
  }
}

@Test func fileKindCreationFailsClosedWithoutPager() {
  withMemorySpace { space in
    // No pager binding exists in this package, so file-kind creation must
    // fail rather than produce a demand-zero object serving zeros as file
    // content. Other kinds are unaffected.
    let file = space.create(kind: .file, pages: 1)
    #expect(file == nil)
    let anonymous = space.create(kind: .anonymous, pages: 1)
    #expect(anonymous != nil)
    if let anonymous {
      let destroyed = space.destroy(anonymous)
      #expect(destroyed)
    }
  }
}

@Test func cloneRejectsPinnedFrames() {
  withMemorySpace { space in
    guard let object = space.create(kind: .anonymous, pages: 1) else {
      Issue.record("create")
      return
    }
    let byte = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer { byte.deallocate() }
    byte[0] = 1
    let written = space.write(object, offset: 0, from: UnsafeRawBufferPointer(start: byte, count: 1))
    #expect(written)

    // Unpinned objects clone freely.
    let unpinnedClone = space.clone(object)
    #expect(unpinnedClone != nil)
    if let unpinnedClone {
      let destroyed = space.destroy(unpinnedClone)
      #expect(destroyed)
    }

    // A pinned frame is wired for DMA by its owner; sharing its pin count
    // with a clone that never took the pin would let the clone drop the
    // owner wiring. Clone fails closed until the pin is released.
    let pinned = space.pin(object, pageRange: 0..<1)
    #expect(pinned)
    let pinnedClone = space.clone(object)
    #expect(pinnedClone == nil)
    let unpinned = space.unpin(object, pageRange: 0..<1)
    #expect(unpinned)
    let cloneAfterUnpin = space.clone(object)
    #expect(cloneAfterUnpin != nil)
    if let cloneAfterUnpin {
      let destroyedClone = space.destroy(cloneAfterUnpin)
      #expect(destroyedClone)
    }
    let destroyed = space.destroy(object)
    #expect(destroyed)
  }
}

@Test func memoryObjectBitmapsAreValidated() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 4)
  var pages = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 4)
  var memoryIndex = MemoryObjectSpaceIndex()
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
            index: &memoryIndex,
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


@Test func memoryTagWritesRespectSharedSealsAndCowSnapshots() {
  withMemorySpace { space in
    guard let parent = space.create(kind: .anonymous, pages: 2) else {
      Issue.record("parent")
      return
    }
    let input = [UInt8](repeating: 0x5a, count: 1)
    let firstWritten = input.withUnsafeBytes { space.write(parent, offset: 0, from: $0) }
    let secondWritten = input.withUnsafeBytes { space.write(parent, offset: 4096, from: $0) }
    let initialTag = space.setMemoryTag(parent, page: 0, granule: 0, tag: 5)
    #expect(firstWritten && secondWritten && initialTag)
    guard let shared = space.sliceShared(parent, offset: 0, count: 1),
      let copy = space.sliceCopyOnWrite(parent, offset: 0, count: 2)
    else {
      Issue.record("slices")
      return
    }
    let retagged = space.setMemoryTag(shared, page: 0, granule: 0, tag: 7)
    let parentTag = space.memoryTag(parent, page: 0, granule: 0)
    let sharedTag = space.memoryTag(shared, page: 0, granule: 0)
    let copyTag = space.memoryTag(copy, page: 0, granule: 0)
    #expect(retagged && parentTag == 7 && sharedTag == 7 && copyTag == 5)
    let sealed = space.seal(shared)
    let deniedParent = space.setMemoryTag(parent, page: 0, granule: 0, tag: 8)
    let deniedShared = space.setMemoryTag(shared, page: 0, granule: 0, tag: 8)
    let otherPage = space.setMemoryTag(parent, page: 1, granule: 0, tag: 9)
    let independent = space.setMemoryTag(copy, page: 0, granule: 0, tag: 10)
    let finalParentTag = space.memoryTag(parent, page: 0, granule: 0)
    let finalCopyTag = space.memoryTag(copy, page: 0, granule: 0)
    #expect(sealed && !deniedParent && !deniedShared && otherPage && independent)
    #expect(finalParentTag == 7 && finalCopyTag == 10)
  }
}

@Test func cachePolicyChangePreservesPinnedAndSharedFramesOnFailure() {
  withMemorySpace(pageSlots: 3, reserveCount: 1) { space in
    guard let parent = space.create(kind: .anonymous, pages: 1) else {
      Issue.record("parent")
      return
    }
    let input = [UInt8](repeating: 0x5a, count: 1)
    let written = input.withUnsafeBytes { space.write(parent, offset: 0, from: $0) }
    let tagged = space.setMemoryTag(parent, page: 0, granule: 0, tag: 5)
    let pinned = space.pin(parent, pageRange: 0..<1)
    let pinnedChange = space.setCachePolicy(parent, policy: .writeCombining)
    let unpinned = space.unpin(parent, pageRange: 0..<1)
    #expect(written && tagged && pinned && !pinnedChange && unpinned)
    guard let clone = space.clone(parent) else {
      Issue.record("clone")
      return
    }
    // There is no spare ordinary frame for the required COW separation.
    let exhaustedChange = space.setCachePolicy(parent, policy: .writeCombining)
    let shared = space.pageDebugState(parent, page: 0)?.shared
    let parentPolicy = space.info(parent)?.cachePolicy
    let clonePolicy = space.info(clone)?.cachePolicy
    let tag = space.memoryTag(parent, page: 0, granule: 0)
    #expect(!exhaustedChange && shared == true)
    #expect(parentPolicy == .writeBack && clonePolicy == .writeBack && tag == 5)
    let destroyed = space.destroy(clone)
    let changed = space.setCachePolicy(parent, policy: .writeCombining)
    #expect(destroyed && changed)
  }
}

@Test func cachePolicySharedViewListSkipsUnrelatedObjectsAtScale() {
  let objectCount = 128
  let pageSlots = 160
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount)
  var pageRecords = [MemoryPageSlot](repeating: MemoryPageSlot(), count: pageSlots)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: pageSlots * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageRecords.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: pageSlots * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else {
          Issue.record("cache-policy scale space")
          return
        }

        // Unrelated live objects and shared windows are history in the same
        // space. They must not participate in one backing's cache-policy
        // domain update.
        var noise: [MemoryObjectHandle] = []
        for _ in 0..<96 {
          guard let object = space.create(kind: .anonymous, pages: 1) else {
            Issue.record("noise object")
            return
          }
          noise.append(object)
        }
        guard let noiseParent = space.create(kind: .anonymous, pages: 1),
          let parent = space.create(kind: .anonymous, pages: 1)
        else {
          Issue.record("cache-policy parents")
          return
        }
        var byte: UInt8 = 0x5a
        let noiseWritten = withUnsafeBytes(of: &byte) {
          space.write(noiseParent, offset: 0, from: $0)
        }
        let parentWritten = withUnsafeBytes(of: &byte) {
          space.write(parent, offset: 0, from: $0)
        }
        #expect(noiseWritten && parentWritten)

        var noiseViews: [MemoryObjectHandle] = []
        for _ in 0..<8 {
          guard let view = space.sliceShared(noiseParent, offset: 0, count: 1) else {
            Issue.record("noise shared view")
            return
          }
          noiseViews.append(view)
        }
        var views: [MemoryObjectHandle] = []
        for _ in 0..<5 {
          guard let view = space.sliceShared(parent, offset: 0, count: 1) else {
            Issue.record("shared view")
            return
          }
          views.append(view)
        }

        let domain = space.cachePolicyDomain(views[2])
        #expect(domain?.object == parent)
        #expect(domain?.pages == 1)
        let combiningChanged = space.setCachePolicy(views[2], policy: .writeCombining)
        #expect(combiningChanged)
        #expect(memoryIndex.lastCachePolicyObjectVisits == 6)
        #expect(space.info(parent)?.cachePolicy == .writeCombining)
        for view in views {
          #expect(space.info(view)?.cachePolicy == .writeCombining)
        }
        #expect(space.info(noiseParent)?.cachePolicy == .writeBack)
        for view in noiseViews {
          #expect(space.info(view)?.cachePolicy == .writeBack)
        }

        // Arbitrary member destruction is constant-time list removal. A later
        // update visits only the owner and the three surviving members.
        let firstViewDestroyed = space.destroy(views[0])
        let secondViewDestroyed = space.destroy(views[1])
        #expect(firstViewDestroyed && secondViewDestroyed)
        let uncachedChanged = space.setCachePolicy(parent, policy: .uncached)
        #expect(uncachedChanged)
        #expect(memoryIndex.lastCachePolicyObjectVisits == 4)
        #expect(space.info(parent)?.cachePolicy == .uncached)
        for view in views.dropFirst(2) {
          #expect(space.info(view)?.cachePolicy == .uncached)
        }
        #expect(space.info(noiseParent)?.cachePolicy == .writeBack)

        var cleanup = true
        for view in views.dropFirst(2) {
          let destroyed = space.destroy(view)
          cleanup = destroyed && cleanup
        }
        let parentDestroyed = space.destroy(parent)
        cleanup = parentDestroyed && cleanup
        for view in noiseViews {
          let destroyed = space.destroy(view)
          cleanup = destroyed && cleanup
        }
        let noiseParentDestroyed = space.destroy(noiseParent)
        cleanup = noiseParentDestroyed && cleanup
        for object in noise {
          let destroyed = space.destroy(object)
          cleanup = destroyed && cleanup
        }
        #expect(cleanup)
      }
    }
  }
}

@Test func compressedMemoryObjectsCloneResolveAndReleaseSafely() {
  withMemorySpace { space in
    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 4)
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        guard var pool = CompressedSegment(identity: 23, storage: poolStorage, slots: slotBuffer) else {
          Issue.record("compressed pool")
          return
        }
        guard let object = space.create(kind: .anonymous, pages: 2) else {
          Issue.record("create compressed object")
          return
        }
        let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { inputMemory.deallocate() }
        for i in 0..<4096 { inputMemory[i] = 0x61 }
        let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
        let initialWrite = space.write(object, offset: 0, from: input)
        let tagSet = space.setMemoryTag(object, page: 0, granule: 0, tag: 5)
        #expect(initialWrite && tagSet)

        let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
        defer { scratchMemory.deallocate() }
        let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
        var table = TestTable()
        let compressed = space.compressPage(
          object, page: 0, tagged: true, scratch: scratch, pool: &pool, table: &table)
        let compressedState = space.pageCompressed(object, page: 0)
        let residentState = space.pageDebugState(object, page: 0)?.resident
        #expect(compressed && compressedState == true && residentState == false)

        let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 16)
        defer { outputMemory.deallocate() }
        for i in 0..<16 { outputMemory[i] = 0 }
        let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 16)
        let unresolvedRead = space.read(object, offset: 0, into: output)
        let unresolvedWrite = space.write(object, offset: 0, from: input)
        let unresolvedPin = space.pin(object, pageRange: 0..<1)
        let unresolvedDecommit = space.decommit(object, pageRange: 0..<1)
        let unresolvedCommit = space.commit(object, pageRange: 0..<2)
        let untouchedHole = space.faultBacking(object, page: 1)
        #expect(!unresolvedRead && !unresolvedWrite && !unresolvedPin && !unresolvedDecommit)
        #expect(!unresolvedCommit && untouchedHole == .demandZero)

        let plainClone = space.clone(object)
        #expect(plainClone == nil)
        guard let clone = space.clone(object, compressedPool: &pool) else {
          Issue.record("compressed clone")
          return
        }
        let cloneCompressed = space.pageCompressed(clone, page: 0)
        let originalDestroyed = space.destroy(object, compressedPool: &pool)
        #expect(cloneCompressed == true && originalDestroyed)

        let restored = space.decompressPage(clone, page: 0, scratch: scratch, pool: &pool)
        let restoredState = space.pageCompressed(clone, page: 0)
        outputMemory[0] = 0
        let restoredRead = space.read(clone, offset: 0, into: output)
        let restoredTag = space.memoryTag(clone, page: 0, granule: 0)
        #expect(restored && restoredState == false && restoredRead)
        #expect(outputMemory[0] == 0x61 && restoredTag == 5)

        let recompressed = space.compressPage(
          clone, page: 0, tagged: true, scratch: scratch, pool: &pool, table: &table)
        outputMemory[0] = 0
        let transparentRead = space.read(
          clone, offset: 0, into: output, scratch: scratch, compressedPool: &pool)
        #expect(recompressed && transparentRead && outputMemory[0] == 0x61)

        inputMemory[0] = 0x62
        let transparentWrite = space.write(
          clone, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 1),
          scratch: scratch, compressedPool: &pool)
        outputMemory[0] = 0
        let writtenRead = space.read(clone, offset: 0, into: output)
        #expect(transparentWrite && writtenRead && outputMemory[0] == 0x62)

        let pinned = space.pin(
          clone, pageRange: 0..<1, scratch: scratch, compressedPool: &pool)
        let unpinned = space.unpin(clone, pageRange: 0..<1)
        #expect(pinned && unpinned)

        let compressedForDecommit = space.compressPage(
          clone, page: 0, tagged: true, scratch: scratch, pool: &pool, table: &table)
        let compressedDecommit = space.decommit(clone, pageRange: 0..<1, compressedPool: &pool)
        outputMemory[0] = 0xaa
        let decommittedRead = space.read(clone, offset: 0, into: output)
        #expect(compressedForDecommit && compressedDecommit)
        #expect(decommittedRead && outputMemory[0] == 0)

        inputMemory[0] = 0x62
        let rewrite = space.write(
          clone, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 1))
        let untaggedScratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
        let compressedForVolatile = space.compressPage(
          clone, page: 0, tagged: false, scratch: untaggedScratch, pool: &pool, table: &table)
        let volatileMarked = space.markPurgeable(clone, volatile: true)
        let volatileDiscarded = space.discardVolatile(clone, compressedPool: &pool)
        let volatileSurvived = space.markPurgeable(clone, volatile: false)
        #expect(rewrite)
        #expect(compressedForVolatile)
        #expect(volatileMarked == true)
        #expect(volatileDiscarded == 1 && volatileSurvived == false)

        let destroyedClone = space.destroy(clone, compressedPool: &pool)
        #expect(destroyedClone)
      }
    }
  }
}

@Test func cloneSharedCompressedBlockSwapsOutForEveryOwner() {
  withMemorySpace { space in
    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 4)
    var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 2)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    defer {
      keyMemory.deallocate()
      nonceMemory.deallocate()
      scratchMemory.deallocate()
      secondScratchMemory.deallocate()
    }
    for i in 0..<32 { keyMemory[i] = UInt8(i &+ 11) }
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
    let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
    let secondScratch = UnsafeMutableBufferPointer(start: secondScratchMemory, count: 4096)
    guard let swapKey = BootSwapKey(key: keyBuffer) else {
      Issue.record("key")
      return
    }

    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(
            identity: 43, storage: poolStorage, slots: compressedSlotBuffer)
          else {
            Issue.record("pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          guard let object = space.create(kind: .anonymous, pages: 1) else {
            Issue.record("create")
            return
          }
          let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
          defer { inputMemory.deallocate() }
          for i in 0..<4096 { inputMemory[i] = 0x73 }
          let written = space.write(
            object, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 4096))
          #expect(written)
          var table = TestTable()
          let compressed = space.compressPage(
            object, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
          #expect(compressed)
          guard let clone = space.clone(object, compressedPool: &pool, swapLedger: &ledger) else {
            Issue.record("clone")
            return
          }

          var swapImage = [UInt8](repeating: 0, count: 4096)
          let migrated = swapImage.withUnsafeMutableBufferPointer { image in
            space.swapOutCompressedPage(
              object, page: 0, ledger: &ledger, key: swapKey, pool: &pool,
              compressedScratch: scratch, swapOutput: { _ in image }, nonceScratch: nonceScratch)
          }
          #expect(migrated)
          #expect(pool.usedBytes == 0)
          #expect(space.pageSwapped(object, page: 0) == true)
          #expect(space.pageSwapped(clone, page: 0) == true)
          #expect(space.pageCompressed(object, page: 0) == false)
          #expect(space.pageCompressed(clone, page: 0) == false)

          // Restoring one owner retires only its reference: the clone still
          // owns the same encrypted publication and can restore it later.
          let originalRestored = swapImage.withUnsafeBufferPointer { image in
            space.swapInPage(
              object, page: 0, ledger: &ledger, key: swapKey,
              swapInput: UnsafeRawBufferPointer(image),
              frameScratch: scratch, compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          #expect(originalRestored)
          #expect(space.pageSwapped(object, page: 0) == false)
          #expect(space.pageSwapped(clone, page: 0) == true)
          let originalDestroyed = space.destroy(object, compressedPool: &pool, swapLedger: &ledger)
          #expect(originalDestroyed)
          #expect(space.pageSwapped(clone, page: 0) == true)

          let cloneRestored = swapImage.withUnsafeBufferPointer { image in
            space.swapInPage(
              clone, page: 0, ledger: &ledger, key: swapKey,
              swapInput: UnsafeRawBufferPointer(image),
              frameScratch: scratch, compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          #expect(cloneRestored)
          var byte: UInt8 = 0
          let readBack = withUnsafeMutableBytes(of: &byte) {
            space.read(clone, offset: 0, into: $0)
          }
          #expect(readBack && byte == 0x73)
          let cloneDestroyed = space.destroy(clone, compressedPool: &pool, swapLedger: &ledger)
          #expect(cloneDestroyed)
        }
      }
    }
  }
}

@Test func objectLevelZstdRecompressionConvertsReferences() {
  var workspace = ZstdWorkspace()
  withMemorySpace { space in
    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 4)
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        guard var pool = CompressedSegment(identity: 31, storage: poolStorage, slots: slotBuffer) else {
          Issue.record("compressed pool")
          return
        }
        guard let object = space.create(kind: .anonymous, pages: 1) else {
          Issue.record("create")
          return
        }
        // Uniformly compressible data, so zstd fits below one resident page.
        let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { inputMemory.deallocate() }
        for i in 0..<4096 { inputMemory[i] = 0x44 }
        let written = space.write(
          object, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 4096))
        #expect(written)

        let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { scratchMemory.deallocate() }
        let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
        var table = TestTable()
        let compressed = space.compressPage(
          object, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
        #expect(compressed)
        guard let beforeRef = space.compressedReference(object, page: 0) else {
          Issue.record("compressed reference")
          return
        }
        let lz4Codec = pool.codec(beforeRef)
        #expect(lz4Codec == .lz4Reclaim)

        // The compactor scan finds the hot block only at the hottest
        // threshold; cold scans skip it until aging cools it.
        let coldMiss = space.zstdRecompressionCandidate(pool: pool, coldThreshold: 0)
        let hotHit = space.zstdRecompressionCandidate(pool: pool, coldThreshold: 255)
        #expect(coldMiss == nil && hotHit != nil)

        let recompressed = space.recompressCompressedPage(
          object, page: 0, pool: &pool, scratch: scratch, table: &table, workspace: &workspace)
        #expect(recompressed)
        guard let afterRef = space.compressedReference(object, page: 0) else {
          Issue.record("converted reference")
          return
        }
        let zstdCodec = pool.codec(afterRef)
        #expect(zstdCodec == .zstdLevel1Background)
        #expect(afterRef != beforeRef)

        // The converted block is already zstd: never a recompression
        // candidate again, and a second conversion attempt fails cleanly.
        let againCandidate = space.zstdRecompressionCandidate(pool: pool, coldThreshold: 255)
        let again = space.recompressCompressedPage(object, page: 0, pool: &pool, scratch: scratch, table: &table, workspace: &workspace)
        #expect(againCandidate == nil && !again)

        // Data survives the lz4 → zstd conversion intact.
        let restored = space.decompressPage(object, page: 0, scratch: scratch, pool: &pool)
        let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 16)
        defer { outputMemory.deallocate() }
        for i in 0..<16 { outputMemory[i] = 0 }
        let readBack = space.read(
          object, offset: 0, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 16))
        #expect(restored && readBack && outputMemory[0] == 0x44 && outputMemory[15] == 0x44)

        // Clone-shared blocks: converting one owner's reference leaves the
        // other owner's reference to the old lz4 block valid.
        let recompressed2 = space.compressPage(
          object, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
        #expect(recompressed2)
        guard let clone = space.clone(object, compressedPool: &pool) else {
          Issue.record("clone")
          return
        }
        guard let sharedRef = space.compressedReference(object, page: 0) else {
          Issue.record("shared reference")
          return
        }
        let sharedConverted = space.recompressCompressedPage(
          object, page: 0, pool: &pool, scratch: scratch, table: &table, workspace: &workspace)
        #expect(sharedConverted)
        // The clone still holds the original lz4 block and decompresses it.
        let cloneRef = space.compressedReference(clone, page: 0)
        let cloneCodec = cloneRef.flatMap { pool.codec($0) }
        #expect(cloneRef == sharedRef && cloneCodec == .lz4Reclaim)
        let cloneRestored = space.decompressPage(clone, page: 0, scratch: scratch, pool: &pool)
        for i in 0..<16 { outputMemory[i] = 0 }
        let cloneRead = space.read(
          clone, offset: 0, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 16))
        #expect(cloneRestored && cloneRead && outputMemory[0] == 0x44)

        let destroyedClone = space.destroy(clone, compressedPool: &pool)
        let destroyed = space.destroy(object, compressedPool: &pool)
        #expect(destroyedClone && destroyed)
      }
    }
  }
}

@Test func faultBackingReflectsObjectPageState() {
  withMemorySpace { space in
    guard let object = space.create(kind: .anonymous, pages: 2) else {
      Issue.record("create")
      return
    }
    let holeBacking = space.faultBacking(object, page: 0)
    #expect(holeBacking == .demandZero)
    #expect(faultAction(holeBacking, writable: false, executable: false) == .zeroFill)

    let byte = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer { byte.deallocate() }
    byte[0] = 1
    let written = space.write(object, offset: 0, from: UnsafeRawBufferPointer(start: byte, count: 1))
    let residentBacking = space.faultBacking(object, page: 0)
    #expect(written && residentBacking == .resident)
    #expect(faultAction(residentBacking, writable: false, executable: false) == .mapResident)

    guard let clone = space.clone(object) else {
      Issue.record("clone")
      return
    }
    let sharedBacking = space.faultBacking(clone, page: 0)
    #expect(sharedBacking == .copyOnWrite)
    #expect(faultAction(sharedBacking, writable: true, executable: false) == .privateCopy)
    #expect(faultAction(sharedBacking, writable: false, executable: false) == .mapResident)

    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 2)
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        guard var pool = CompressedSegment(identity: 31, storage: poolStorage, slots: slotBuffer) else {
          Issue.record("pool")
          return
        }
        // Compress a private page of the original object: page 1 is written
        // only in the parent, so it is exclusively owned there.
        byte[0] = 7
        let secondWrite = space.write(
          object, offset: 4096, from: UnsafeRawBufferPointer(start: byte, count: 1))
        let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { scratchMemory.deallocate() }
        let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
        var table = TestTable()
        let compressed = space.compressPage(
          object, page: 1, tagged: false, scratch: scratch, pool: &pool, table: &table)
        let compressedBacking = space.faultBacking(object, page: 1)
        #expect(secondWrite && compressed && compressedBacking == .compressed)
        #expect(faultAction(compressedBacking, writable: false, executable: false) == .decompress)

        let restored = space.decompressPage(object, page: 1, scratch: scratch, pool: &pool)
        let restoredBacking = space.faultBacking(object, page: 1)
        #expect(restored && restoredBacking == .resident)
      }
    }
  }
}

@Test func swappedMemoryObjectsCloneResolveAndReleaseSafely() {
  withMemorySpace { space in
    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 4)
    var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 4)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    defer {
      keyMemory.deallocate()
      nonceMemory.deallocate()
    }
    for i in 0..<32 { keyMemory[i] = UInt8(i &* 3 &+ 1) }
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
    guard let swapKey = BootSwapKey(key: keyBuffer) else {
      Issue.record("key")
      return
    }
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(identity: 41, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          guard let object = space.create(kind: .anonymous, pages: 2) else {
            Issue.record("create")
            return
          }
          let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
          defer { inputMemory.deallocate() }
          for i in 0..<4096 { inputMemory[i] = 0x51 }
          let written = space.write(
            object, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 4096))
          let tagSet = space.setMemoryTag(object, page: 0, granule: 0, tag: 9)
          #expect(written && tagSet)

          let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
          let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
          defer {
            scratchMemory.deallocate()
            secondScratchMemory.deallocate()
          }
          let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
          let secondScratch = UnsafeMutableBufferPointer(start: secondScratchMemory, count: 4224)
          var table = TestTable()
          let compressed = space.compressPage(
            object, page: 0, tagged: true, scratch: scratch, pool: &pool, table: &table)
          #expect(compressed)

          var swapImage = [UInt8](repeating: 0, count: 4096)
          let swappedOut = swapImage.withUnsafeMutableBufferPointer { image in
            space.swapOutCompressedPage(
              object, page: 0, ledger: &ledger, key: swapKey, pool: &pool,
              compressedScratch: scratch, swapOutput: { _ in image }, nonceScratch: nonceScratch)
          }
          let swappedState = space.pageSwapped(object, page: 0)
          let backing = space.faultBacking(object, page: 0)
          #expect(swappedOut && swappedState == true)
          #expect(backing == .swapped)
          #expect(faultAction(backing, writable: false, executable: false) == .swapIn)
          #expect(pool.usedBytes == 0)
          let unresolvedCommit = space.commit(object, pageRange: 0..<2)
          let untouchedHole = space.faultBacking(object, page: 1)
          #expect(!unresolvedCommit && untouchedHole == .demandZero)

          // The ciphertext in the swap image is not the plaintext frame.
          let imageNonzero = swapImage.contains { $0 != 0 }
          #expect(imageNonzero)

          let missingSwap = space.commit(
            object, pageRange: 0..<2, frameScratch: scratch,
            compressedPool: &pool, ledger: &ledger, key: swapKey,
            swapInput: { _ in nil }, compressedScratch: secondScratch, nonceScratch: nonceScratch)
          let stillSwapped = space.faultBacking(object, page: 0)
          let stillHole = space.faultBacking(object, page: 1)
          #expect(!missingSwap && stillSwapped == .swapped && stillHole == .demandZero)
          let providerCommit = swapImage.withUnsafeBufferPointer { image in
            space.commit(
              object, pageRange: 0..<2, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          let committed = space.committedBytes(object, pageRange: 0..<2)
          let committedTag = space.memoryTag(object, page: 0, granule: 0)
          var committedByte: UInt8 = 0
          let committedRead = withUnsafeMutableBytes(of: &committedByte) {
            space.read(object, offset: 0, into: $0)
          }
          #expect(providerCommit && committed == 8192 && committedTag == 9)
          #expect(committedRead && committedByte == 0x51)
          let recompressedForClone = space.compressPage(
            object, page: 0, tagged: true, scratch: scratch, pool: &pool, table: &table)
          let reswappedForClone = swapImage.withUnsafeMutableBufferPointer { image in
            space.swapOutCompressedPage(
              object, page: 0, ledger: &ledger, key: swapKey, pool: &pool,
              compressedScratch: scratch, swapOutput: { _ in image }, nonceScratch: nonceScratch)
          }
          #expect(recompressedForClone && reswappedForClone)

          guard let slice = space.sliceCopyOnWrite(
            object, offset: 0, count: 1, compressedPool: &pool, swapLedger: &ledger)
          else {
            Issue.record("swapped slice")
            return
          }
          let sliceRestored = swapImage.withUnsafeBufferPointer { image in
            space.commit(
              slice, pageRange: 0..<1, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          var sliceByte: UInt8 = 0
          let sliceRead = withUnsafeMutableBytes(of: &sliceByte) {
            space.read(slice, offset: 0, into: $0)
          }
          let originalStillSwapped = space.faultBacking(object, page: 0)
          let destroyedSlice = space.destroy(slice, compressedPool: &pool, swapLedger: &ledger)
          #expect(sliceRestored && sliceRead && sliceByte == 0x51 && originalStillSwapped == .swapped)
          #expect(destroyedSlice)

          guard let clone = space.clone(object, compressedPool: &pool, swapLedger: &ledger) else {
            Issue.record("clone")
            return
          }
          let originalDestroyed = space.destroy(object, compressedPool: &pool, swapLedger: &ledger)
          let cloneSwapped = space.pageSwapped(clone, page: 0)
          #expect(originalDestroyed && cloneSwapped == true)

          // Swap-in restores bytes and tags, then retires the final reference.
          let swappedIn = swapImage.withUnsafeBufferPointer { image in
            space.swapInPage(
              clone, page: 0, ledger: &ledger, key: swapKey,
              swapInput: UnsafeRawBufferPointer(image),
              frameScratch: scratch, compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          let residentBacking = space.faultBacking(clone, page: 0)
          #expect(swappedIn && residentBacking == .resident)

          let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4)
          defer { outputMemory.deallocate() }
          outputMemory[0] = 0
          let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 1)
          let readBack = space.read(clone, offset: 0, into: output)
          let restoredTag = space.memoryTag(clone, page: 0, granule: 0)
          #expect(readBack && outputMemory[0] == 0x51 && restoredTag == 9)

          let destroyedClone = space.destroy(clone, compressedPool: &pool, swapLedger: &ledger)
          #expect(destroyedClone)

          // Combined decommit drops the swap reference exactly once.
          guard let second = space.create(kind: .anonymous, pages: 1) else {
            Issue.record("second")
            return
          }
          let rewritten = space.write(
            second, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 4096))
          let untaggedScratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
          let recompressed = space.compressPage(
            second, page: 0, tagged: false, scratch: untaggedScratch, pool: &pool, table: &table)
          let reswapped = swapImage.withUnsafeMutableBufferPointer { image in
            space.swapOutCompressedPage(
              second, page: 0, ledger: &ledger, key: swapKey, pool: &pool,
              compressedScratch: scratch, swapOutput: { _ in image }, nonceScratch: nonceScratch)
          }
          #expect(rewritten && recompressed && reswapped)
          let activeSlotsBefore = (0..<4).filter { ledger.metadata($0) != nil }.count
          let decommitted = space.decommit(
            second, pageRange: 0..<1, compressedPool: &pool, swapLedger: &ledger)
          let activeSlotsAfter = (0..<4).filter { ledger.metadata($0) != nil }.count
          #expect(decommitted && activeSlotsBefore == 1 && activeSlotsAfter == 0)

          // Volatile discard of a swapped page drops its swap reference.
          let rewrittenAgain = space.write(
            second, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 4096))
          let compressedAgain = space.compressPage(
            second, page: 0, tagged: false, scratch: untaggedScratch, pool: &pool, table: &table)
          let swappedAgain = swapImage.withUnsafeMutableBufferPointer { image in
            space.swapOutCompressedPage(
              second, page: 0, ledger: &ledger, key: swapKey, pool: &pool,
              compressedScratch: scratch, swapOutput: { _ in image }, nonceScratch: nonceScratch)
          }
          let volatileMarked = space.markPurgeable(second, volatile: true)
          let volatileDiscarded = space.discardVolatile(
            second, compressedPool: &pool, swapLedger: &ledger)
          let activeSlotsFinal = (0..<4).filter { ledger.metadata($0) != nil }.count
          #expect(rewrittenAgain && compressedAgain && swappedAgain && volatileMarked == true)
          #expect(volatileDiscarded == 1 && activeSlotsFinal == 0)

          let destroyedSecond = space.destroy(second, compressedPool: &pool, swapLedger: &ledger)
          #expect(destroyedSecond)
        }
      }
    }
  }
}

@Test func faultResolutionDriverRestoresAndClassifies() {
  withMemorySpace { space in
    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 4)
    var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 4)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    defer {
      keyMemory.deallocate()
      nonceMemory.deallocate()
    }
    for i in 0..<32 { keyMemory[i] = UInt8(i &* 5 &+ 1) }
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
    guard let swapKey = BootSwapKey(key: keyBuffer) else {
      Issue.record("key")
      return
    }
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(identity: 53, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          guard let object = space.create(kind: .anonymous, pages: 2) else {
            Issue.record("create")
            return
          }
          let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
          let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
          defer {
            scratchMemory.deallocate()
            secondScratchMemory.deallocate()
          }
          let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
          let secondScratch = UnsafeMutableBufferPointer(start: secondScratchMemory, count: 4224)
          var swapImage = [UInt8](repeating: 0, count: 4096)

          // Stale handles and out-of-range pages are exceptions.
          guard let sacrificial = space.create(kind: .anonymous, pages: 1) else {
            Issue.record("sacrificial")
            return
          }
          let sacrificialDestroyed = space.destroy(sacrificial)
          let invalidResolve = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              sacrificial, page: 0, writable: false,
              frameScratch: scratch, compressedPool: &pool,
              ledger: &ledger, key: swapKey, swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          let outOfRange = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              object, page: 9, writable: false,
              frameScratch: scratch, compressedPool: &pool,
              ledger: &ledger, key: swapKey, swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          #expect(sacrificialDestroyed && invalidResolve == .exception && outOfRange == .exception)

          // Demand-zero read fault publishes read-only even though the
          // materialized frame is privately owned: a later write must fault
          // again so its dirty accounting is never bypassed.
          let zeroReadFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              object, page: 0, writable: false,
              frameScratch: scratch, compressedPool: &pool,
              ledger: &ledger, key: swapKey, swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          #expect(zeroReadFault == .mapReadOnly)

          // Demand-zero write fault materializes a writable zeroed frame.
          let zeroFill = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              object, page: 0, writable: true,
              frameScratch: scratch, compressedPool: &pool,
              ledger: &ledger, key: swapKey, swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          let zeroBacking = space.faultBacking(object, page: 0)
          #expect(zeroFill == .mapWritable && zeroBacking == .resident)

          // Resident read fault publishes read-only; write fault writable.
          let residentRead = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              object, page: 0, writable: false,
              frameScratch: scratch, compressedPool: &pool,
              ledger: &ledger, key: swapKey, swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          let residentWrite = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              object, page: 0, writable: true,
              frameScratch: scratch, compressedPool: &pool,
              ledger: &ledger, key: swapKey, swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          #expect(residentRead == .mapReadOnly && residentWrite == .mapWritable)

          // Compressed write fault restores the page with its data.
          let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
          defer { inputMemory.deallocate() }
          for i in 0..<4096 { inputMemory[i] = 0x33 }
          let written = space.write(
            object, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 4096))
          #expect(written)
          let untaggedScratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
          var table = TestTable()
          let compressed = space.compressPage(
            object, page: 0, tagged: false, scratch: untaggedScratch, pool: &pool, table: &table)
          #expect(compressed)
          let compressedResolve = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              object, page: 0, writable: true,
              frameScratch: scratch, compressedPool: &pool,
              ledger: &ledger, key: swapKey, swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          let compressedBacking = space.faultBacking(object, page: 0)
          #expect(compressedResolve == .mapWritable && compressedBacking == .resident)
          let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4)
          defer { outputMemory.deallocate() }
          outputMemory[0] = 0
          let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 1)
          let dataRead = space.read(object, offset: 0, into: output)
          #expect(dataRead && outputMemory[0] == 0x33)

          // Copy-on-write: a read fault shares the frame read-only without
          // copying; a write fault materializes a private copy.
          guard let clone = space.clone(object) else {
            Issue.record("clone")
            return
          }
          let cowRead = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              clone, page: 0, writable: false,
              frameScratch: scratch, compressedPool: &pool,
              ledger: &ledger, key: swapKey, swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          let stillShared = space.faultBacking(clone, page: 0)
          #expect(cowRead == .mapReadOnly && stillShared == .copyOnWrite)
          let cowWrite = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              clone, page: 0, writable: true,
              frameScratch: scratch, compressedPool: &pool,
              ledger: &ledger, key: swapKey, swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          let privateBacking = space.faultBacking(clone, page: 0)
          #expect(cowWrite == .mapWritable && privateBacking == .resident)

          // Swapped write fault decrypts and restores through the ledger.
          let recompressed = space.compressPage(
            object, page: 0, tagged: false, scratch: untaggedScratch, pool: &pool, table: &table)
          #expect(recompressed)
          let swappedOut = swapImage.withUnsafeMutableBufferPointer { image in
            space.swapOutCompressedPage(
              object, page: 0, ledger: &ledger, key: swapKey, pool: &pool,
              compressedScratch: untaggedScratch, swapOutput: { _ in image }, nonceScratch: nonceScratch)
          }
          #expect(swappedOut)
          let swappedResolve = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              object, page: 0, writable: true,
              frameScratch: scratch, compressedPool: &pool,
              ledger: &ledger, key: swapKey, swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          let swappedBacking = space.faultBacking(object, page: 0)
          #expect(swappedResolve == .mapWritable && swappedBacking == .resident)
          outputMemory[0] = 0
          let swapDataRead = space.read(object, offset: 0, into: output)
          #expect(swapDataRead && outputMemory[0] == 0x33)

          // A compressed fault with undersized scratch is an exception and
          // leaves the compressed representation intact.
          let recompressed2 = space.compressPage(
            object, page: 0, tagged: false, scratch: untaggedScratch, pool: &pool, table: &table)
          #expect(recompressed2)
          let tinyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 16)
          defer { tinyMemory.deallocate() }
          let tinyScratch = UnsafeMutableBufferPointer(start: tinyMemory, count: 16)
          let failedResolve = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              object, page: 0, writable: true,
              frameScratch: tinyScratch, compressedPool: &pool,
              ledger: &ledger, key: swapKey, swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          let intactBacking = space.faultBacking(object, page: 0)
          #expect(failedResolve == .exception && intactBacking == .compressed)

          let destroyedClone = space.destroy(clone, compressedPool: &pool, swapLedger: &ledger)
          let destroyed = space.destroy(object, compressedPool: &pool, swapLedger: &ledger)
          #expect(destroyedClone && destroyed)
        }
      }
    }
  }
}

@Test func footprintAccountingCountsPrivateAndDeduplicatesCompressed() {
  withMemorySpace { space in
    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 3)
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        guard var pool = CompressedSegment(identity: 53, storage: poolStorage, slots: slotBuffer) else {
          Issue.record("pool")
          return
        }
        guard let object = space.create(kind: .anonymous, pages: 2) else {
          Issue.record("create")
          return
        }
        let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { inputMemory.deallocate() }
        for i in 0..<4096 { inputMemory[i] = 0x33 }
        let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
        let write0 = space.write(object, offset: 0, from: input)
        let write1 = space.write(object, offset: 4096, from: input)
        #expect(write0 && write1)
        let privateResident = space.residentPrivateBytes(object)
        #expect(privateResident == 8192)

        // Compress page 0 privately, then clone: the compressed block is shared.
        let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { scratchMemory.deallocate() }
        let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
        var table = TestTable()
        let compressed = space.compressPage(
          object, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
        #expect(compressed)
        guard let clone = space.clone(object, compressedPool: &pool) else {
          Issue.record("clone")
          return
        }
        let parentRef = space.compressedReference(object, page: 0)
        let cloneRef = space.compressedReference(clone, page: 0)
        #expect(parentRef != nil && parentRef == cloneRef)

        // Deduplicated compressed bytes enter the footprint once, at compressed size.
        var seen: [CompressedPage] = []
        var compressedTotal: UInt64 = 0
        for reference in [parentRef, cloneRef] {
          if let reference, !seen.contains(reference) {
            seen.append(reference)
            compressedTotal += reference.storedBytes
          }
        }
        #expect(seen.count == 1)
        #expect(compressedTotal == parentRef!.storedBytes)
        #expect(compressedTotal < 4096)

        // Page 1 is resident but shared through the clone: not private in either.
        let parentPrivate = space.residentPrivateBytes(object)
        let clonePrivate = space.residentPrivateBytes(clone)
        #expect(parentPrivate == 0 && clonePrivate == 0)

        // Copy-on-write makes the parent's page private again.
        inputMemory[0] = 0x34
        let cowWrite = space.write(object, offset: 4096, from: UnsafeRawBufferPointer(start: inputMemory, count: 1))
        let parentPrivateAfterCow = space.residentPrivateBytes(object)
        #expect(cowWrite && parentPrivateAfterCow == 4096)

        let total = footprint(
          (parentPrivateAfterCow ?? 0) + (clonePrivate ?? 0), compressedStored: compressedTotal,
          gpu: 0, kernel: 0)
        #expect(total == 4096 + compressedTotal)

        let destroyedClone = space.destroy(clone, compressedPool: &pool)
        let destroyedObject = space.destroy(object, compressedPool: &pool)
        #expect(destroyedClone && destroyedObject)
      }
    }
  }
}

@Test func compressionCandidatesReflectColdnessAndExclusions() {
  withMemorySpace { space in
    guard let object = space.create(kind: .anonymous, pages: 2) else {
      Issue.record("create")
      return
    }
    let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    defer { inputMemory.deallocate() }
    for i in 0..<4096 { inputMemory[i] = 0x22 }
    let written = space.write(
      object, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 4096))
    #expect(written)

    // Freshly written pages are hot.
    let hotCandidate = space.compressionCandidate(coldThreshold: 31)
    #expect(hotCandidate == nil)

    // Three aging epochs cool the page: 255 -> 127 -> 63 -> 31.
    space.ageResidentPages()
    space.ageResidentPages()
    space.ageResidentPages()
    guard let candidate = space.compressionCandidate(coldThreshold: 31) else {
      Issue.record("cold candidate missing")
      return
    }
    #expect(candidate.page == 0)

    // An access makes it hot again.
    let accessed = space.noteAccess(candidate.handle, page: candidate.page)
    #expect(accessed)
    #expect(space.compressionCandidate(coldThreshold: 31) == nil)

    // Pinned pages are never candidates, however cold.
    space.ageResidentPages()
    space.ageResidentPages()
    space.ageResidentPages()
    let pinned = space.pin(object, pageRange: 0..<1)
    #expect(pinned)
    #expect(space.compressionCandidate(coldThreshold: 255) == nil)
    let unpinned = space.unpin(object, pageRange: 0..<1)
    #expect(unpinned)

    // Clone-shared pages are never candidates.
    guard let clone = space.clone(object) else {
      Issue.record("clone")
      return
    }
    #expect(space.compressionCandidate(coldThreshold: 255) == nil)
    let destroyedClone = space.destroy(clone)
    #expect(destroyedClone)

    // After unsharing and further aging, the page is a candidate again.
    // (Pinning legitimately accessed it through the materialization path.)
    space.ageResidentPages()
    space.ageResidentPages()
    space.ageResidentPages()
    guard let coldAgain = space.compressionCandidate(coldThreshold: 31) else {
      Issue.record("unshared cold candidate missing")
      return
    }
    #expect(coldAgain.page == 0)

    let destroyed = space.destroy(object)
    #expect(destroyed)
  }
}

@Test func backingTransparentAccessRestoresCompressedAndSwappedPages() {
  withMemorySpace { space in
    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 4)
    var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 4)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    defer {
      keyMemory.deallocate()
      nonceMemory.deallocate()
      scratchMemory.deallocate()
      secondScratchMemory.deallocate()
    }
    for i in 0..<32 { keyMemory[i] = UInt8(i &* 3 &+ 2) }
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    guard let swapKey = BootSwapKey(key: keyBuffer) else {
      Issue.record("key")
      return
    }
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(identity: 83, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          guard let object = space.create(kind: .anonymous, pages: 2) else {
            Issue.record("create")
            return
          }
          let frameScratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
          let compressedScratch = UnsafeMutableBufferPointer(
            start: secondScratchMemory, count: 4224)
          let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
          let untaggedScratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)

          // Page 0 holds 0x21, page 1 holds 0x37.
          let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 8192)
          defer { inputMemory.deallocate() }
          for i in 0..<4096 { inputMemory[i] = 0x21 }
          for i in 4096..<8192 { inputMemory[i] = 0x37 }
          let written = space.write(
            object, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 8192))
          #expect(written)

          // Compress both pages, then swap out page 1.
          var table = TestTable()
          let compressed0 = space.compressPage(
            object, page: 0, tagged: false, scratch: untaggedScratch, pool: &pool, table: &table)
          let compressed1 = space.compressPage(
            object, page: 1, tagged: false, scratch: untaggedScratch, pool: &pool, table: &table)
          #expect(compressed0 && compressed1)
          var swapImage = [UInt8](repeating: 0, count: 4096)
          let swappedOut = swapImage.withUnsafeMutableBufferPointer { image in
            space.swapOutCompressedPage(
              object, page: 1, ledger: &ledger, key: swapKey, pool: &pool,
              compressedScratch: compressedScratch, swapOutput: { _ in image }, nonceScratch: nonceScratch)
          }
          #expect(swappedOut)

          // The compressed-only transparent read must fail on the swapped
          // page range; the full-context read restores both backing states.
          let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 8192)
          defer { outputMemory.deallocate() }
          for i in 0..<8192 { outputMemory[i] = 0 }
          let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 8192)
          let compressedOnlyRead = space.read(
            object, offset: 0, into: output, scratch: untaggedScratch, compressedPool: &pool)
          #expect(!compressedOnlyRead)
          let fullRead = swapImage.withUnsafeBufferPointer { image in
            space.read(
              object, offset: 0, into: output,
              frameScratch: frameScratch, compressedPool: &pool,
              ledger: &ledger, key: swapKey, swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: compressedScratch, nonceScratch: nonceScratch)
          }
          #expect(fullRead)
          #expect(outputMemory[0] == 0x21 && outputMemory[4095] == 0x21)
          #expect(outputMemory[4096] == 0x37 && outputMemory[8191] == 0x37)
          let backing0 = space.faultBacking(object, page: 0)
          let backing1 = space.faultBacking(object, page: 1)
          #expect(backing0 == .resident && backing1 == .resident)

          // Compress and swap again, then write transparently across both.
          let recompressed0 = space.compressPage(
            object, page: 0, tagged: false, scratch: untaggedScratch, pool: &pool, table: &table)
          let recompressed1 = space.compressPage(
            object, page: 1, tagged: false, scratch: untaggedScratch, pool: &pool, table: &table)
          #expect(recompressed0 && recompressed1)
          let swappedAgain = swapImage.withUnsafeMutableBufferPointer { image in
            space.swapOutCompressedPage(
              object, page: 1, ledger: &ledger, key: swapKey, pool: &pool,
              compressedScratch: compressedScratch, swapOutput: { _ in image }, nonceScratch: nonceScratch)
          }
          #expect(swappedAgain)
          inputMemory[0] = 0x42
          inputMemory[4096] = 0x43
          let writeInput = UnsafeRawBufferPointer(start: inputMemory, count: 8192)
          let fullWrite = swapImage.withUnsafeBufferPointer { image in
            space.write(
              object, offset: 0, from: writeInput,
              frameScratch: frameScratch, compressedPool: &pool,
              ledger: &ledger, key: swapKey, swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: compressedScratch, nonceScratch: nonceScratch)
          }
          #expect(fullWrite)
          // Whole-range overwrite leaves 0x42/0x43 at the first bytes.
          for i in 0..<4096 { inputMemory[i] = 0x42 }
          for i in 4096..<8192 { inputMemory[i] = 0x43 }
          let fullWrite2 = swapImage.withUnsafeBufferPointer { image in
            space.write(
              object, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 8192),
              frameScratch: frameScratch, compressedPool: &pool,
              ledger: &ledger, key: swapKey, swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: compressedScratch, nonceScratch: nonceScratch)
          }
          #expect(fullWrite2)
          for i in 0..<8192 { outputMemory[i] = 0 }
          let verifyRead = space.read(object, offset: 0, into: output)
          #expect(verifyRead && outputMemory[0] == 0x42 && outputMemory[4096] == 0x43)

          // Pin across compressed and swapped backing restores then pins.
          let repinned0 = space.compressPage(
            object, page: 0, tagged: false, scratch: untaggedScratch, pool: &pool, table: &table)
          #expect(repinned0)
          let pinned = swapImage.withUnsafeBufferPointer { image in
            space.pin(
              object, pageRange: 0..<2,
              frameScratch: frameScratch, compressedPool: &pool,
              ledger: &ledger, key: swapKey, swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: compressedScratch, nonceScratch: nonceScratch)
          }
          let pinBacking = space.faultBacking(object, page: 0)
          #expect(pinned && pinBacking == .resident)
          let unpinned = space.unpin(object, pageRange: 0..<2)
          #expect(unpinned)

          let destroyed = space.destroy(object, compressedPool: &pool, swapLedger: &ledger)
          #expect(destroyed)
        }
      }
    }
  }
}

@Test func memoryObjectsSurviveRandomizedBackingLifecycle() {
  withMemorySpace { space in
    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 6)
    var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 6)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    // Slot-strided swap backing store: each ledger slot owns an independent
    // ciphertext location, exactly like blocks of the swap file.
    let storeMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 6 * 4224)
    defer {
      keyMemory.deallocate()
      nonceMemory.deallocate()
      scratchMemory.deallocate()
      secondScratchMemory.deallocate()
      storeMemory.deallocate()
    }
    for i in 0..<32 { keyMemory[i] = UInt8(truncatingIfNeeded: i &* 11 &+ 3) }
    for i in 0..<(6 * 4224) { storeMemory[i] = 0 }
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    guard let swapKey = BootSwapKey(key: keyBuffer) else {
      Issue.record("key")
      return
    }
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(identity: 97, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          guard let object = space.create(kind: .anonymous, pages: 4) else {
            Issue.record("create")
            return
          }
          let frameScratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
          let compressedScratch = UnsafeMutableBufferPointer(
            start: secondScratchMemory, count: 4224)
          let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
          let untaggedScratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
          var table = TestTable()
          let sink: SwapFrameSink = { slot in
            slot >= 0 && slot < 6
              ? UnsafeMutableBufferPointer(start: storeMemory + slot * 4224, count: 4224) : nil
          }
          let source: SwapFrameSource = { slot in
            slot >= 0 && slot < 6
              ? UnsafeRawBufferPointer(start: storeMemory + slot * 4224, count: 4224) : nil
          }

          let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
          let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4 * 4096)
          defer {
            inputMemory.deallocate()
            outputMemory.deallocate()
          }

          // Uniform-byte pages keep verification exact: expected[p] is the
          // byte every sample of page p must hold, zero for a hole.
          var expected: [UInt8] = [0, 0, 0, 0]
          var volatileOn = false
          var workspace = ZstdWorkspace()
          var purgeLost = false
          var rngState: UInt64 = 0x853c49e6748fea9b
          func nextRandom() -> UInt64 {
            rngState = rngState &* 6364136223846793005 &+ 1442695040888963407
            return rngState >> 33
          }

          var stepsRun = 0
          for step in 0..<400 {
            let choice = nextRandom() % 10
            let page = Int(nextRandom() % 4)
            switch choice {
            case 0:
              // Uniform write of a full page through the transparent path.
              let byte = UInt8(truncatingIfNeeded: (nextRandom() % 254) + 1)
              for i in 0..<4096 { inputMemory[i] = byte }
              let ok = space.write(
                object, offset: page * 4096,
                from: UnsafeRawBufferPointer(start: inputMemory, count: 4096),
                frameScratch: frameScratch, compressedPool: &pool,
                ledger: &ledger, key: swapKey, swapInput: source,
                compressedScratch: compressedScratch, nonceScratch: nonceScratch)
              if ok { expected[page] = byte }
            case 1:
              _ = space.compressPage(
                object, page: page, tagged: false, scratch: untaggedScratch, pool: &pool,
                table: &table)
            case 2:
              _ = space.swapOutCompressedPage(
                object, page: page, ledger: &ledger, key: swapKey, pool: &pool,
                compressedScratch: compressedScratch, swapOutput: sink,
                nonceScratch: nonceScratch)
            case 3:
              let decommitted = space.decommit(
                object, pageRange: page..<(page + 1), compressedPool: &pool, swapLedger: &ledger)
              if decommitted { expected[page] = 0 }
            case 4:
              if let clone = space.clone(object, compressedPool: &pool, swapLedger: &ledger) {
                // Sample one byte of the clone through the transparent path;
                // it must match the model before the clone is destroyed.
                for i in 0..<16 { outputMemory[i] = 0 }
                let sample = UnsafeMutableRawBufferPointer(start: outputMemory, count: 1)
                let cloneRead = space.read(
                  clone, offset: page * 4096, into: sample,
                  frameScratch: frameScratch, compressedPool: &pool,
                  ledger: &ledger, key: swapKey, swapInput: source,
                  compressedScratch: compressedScratch, nonceScratch: nonceScratch)
                #expect(cloneRead && outputMemory[0] == expected[page])
                let destroyedClone = space.destroy(
                  clone, compressedPool: &pool, swapLedger: &ledger)
                #expect(destroyedClone)
              }
            case 5:
              let mechanism = space.reclaimStep(
                compressedPool: &pool, ledger: &ledger, key: swapKey,
                device: .laptop, coldThreshold: 200,
                frameScratch: frameScratch, compressedScratch: compressedScratch,
                swapOutput: sink, nonceScratch: nonceScratch, table: &table)
              // A purge reverts every volatile page to a demand-zero hole in
              // every backing state; the survival cross-check observes it.
              if mechanism == .purgeVolatile && volatileOn {
                for i in 0..<4 { expected[i] = 0 }
                purgeLost = true
              }
            case 6:
              // Backing-transparent pin cycle: restoration, pin and unpin
              // must leave the content model untouched.
              let pinned = space.pin(
                object, pageRange: page..<(page + 1),
                frameScratch: frameScratch, compressedPool: &pool,
                ledger: &ledger, key: swapKey, swapInput: source,
                compressedScratch: compressedScratch, nonceScratch: nonceScratch)
              if pinned {
                let unpinned = space.unpin(object, pageRange: page..<(page + 1))
                #expect(unpinned)
              }
            case 7:
              // zstd conversion of this page compressed block, when cold and
              // lz4: ownership converts in place, content is invariant.
              _ = space.recompressCompressedPage(
                object, page: page, pool: &pool, scratch: untaggedScratch, table: &table, workspace: &workspace)
            case 8:
              if volatileOn {
                // Survival must exactly match whether a purge was observed
                // since the object was marked volatile.
                let survived = space.markPurgeable(object, volatile: false)
                #expect(survived == !purgeLost)
                volatileOn = false
                purgeLost = false
              } else {
                let marked = space.markPurgeable(object, volatile: true)
                #expect(marked == true)
                volatileOn = true
              }
            default:
              space.ageResidentPages()
              pool.ageCompressedBlocks()
            }
            stepsRun = step

            // Invariant every 16 steps: sample first, middle and last bytes
            // of every page through the backing-transparent read.
            if step % 16 == 15 {
              let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 4 * 4096)
              for i in 0..<(4 * 4096) { outputMemory[i] = 0 }
              let fullRead = space.read(
                object, offset: 0, into: output,
                frameScratch: frameScratch, compressedPool: &pool,
                ledger: &ledger, key: swapKey, swapInput: source,
                compressedScratch: compressedScratch, nonceScratch: nonceScratch)
              guard fullRead else {
                Issue.record("transparent read failed at step \(step)")
                return
              }
              for p in 0..<4 {
                let base = p * 4096
                let first = outputMemory[base]
                let middle = outputMemory[base + 2048]
                let last = outputMemory[base + 4095]
                #expect(first == expected[p], "page \(p) first byte at step \(step)")
                #expect(middle == expected[p], "page \(p) middle byte at step \(step)")
                #expect(last == expected[p], "page \(p) last byte at step \(step)")
              }
            }
          }
          #expect(stepsRun == 399)
          let destroyed = space.destroy(object, compressedPool: &pool, swapLedger: &ledger)
          #expect(destroyed)
        }
      }
    }
  }
}

@Test func taggedMemoryObjectsSurviveRandomizedBackingLifecycle() {
  withMemorySpace { space in
    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 4)
    var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 4)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    let storeMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4 * 4224)
    defer {
      keyMemory.deallocate()
      nonceMemory.deallocate()
      scratchMemory.deallocate()
      secondScratchMemory.deallocate()
      storeMemory.deallocate()
    }
    for i in 0..<32 { keyMemory[i] = UInt8(truncatingIfNeeded: i &* 13 &+ 7) }
    for i in 0..<(4 * 4224) { storeMemory[i] = 0 }
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    guard let swapKey = BootSwapKey(key: keyBuffer) else {
      Issue.record("key")
      return
    }
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(identity: 113, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          guard let object = space.create(kind: .anonymous, pages: 2) else {
            Issue.record("create")
            return
          }
          let frameScratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
          let compressedScratch = UnsafeMutableBufferPointer(
            start: secondScratchMemory, count: 4224)
          let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
          var table = TestTable()
          let sink: SwapFrameSink = { slot in
            slot >= 0 && slot < 4
              ? UnsafeMutableBufferPointer(start: storeMemory + slot * 4224, count: 4224) : nil
          }
          let source: SwapFrameSource = { slot in
            slot >= 0 && slot < 4
              ? UnsafeRawBufferPointer(start: storeMemory + slot * 4224, count: 4224) : nil
          }

          let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
          let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 2 * 4096)
          defer {
            inputMemory.deallocate()
            outputMemory.deallocate()
          }

          // Model: uniform data byte per page plus a uniform tag per page
          // applied to every granule. Zero data byte means a demand-zero
          // hole; zero tag means untagged.
          var expectedData: [UInt8] = [0, 0]
          var expectedTag: [UInt8] = [0, 0]
          var rngState: UInt64 = 0x9e3779b97f4a7c15
          func nextRandom() -> UInt64 {
            rngState = rngState &* 6364136223846793005 &+ 1442695040888963407
            return rngState >> 33
          }

          for step in 0..<240 {
            let choice = nextRandom() % 6
            let page = Int(nextRandom() % 2)
            switch choice {
            case 0:
              // Uniform write plus a fresh uniform tag on every granule.
              let byte = UInt8(truncatingIfNeeded: (nextRandom() % 254) + 1)
              let tag = UInt8(truncatingIfNeeded: (nextRandom() % 15) + 1)
              for i in 0..<4096 { inputMemory[i] = byte }
              let ok = space.write(
                object, offset: page * 4096,
                from: UnsafeRawBufferPointer(start: inputMemory, count: 4096),
                frameScratch: frameScratch, compressedPool: &pool,
                ledger: &ledger, key: swapKey, swapInput: source,
                compressedScratch: compressedScratch, nonceScratch: nonceScratch)
              if ok {
                expectedData[page] = byte
                var tagsApplied = true
                for granule in 0..<256 {
                  if !space.setMemoryTag(object, page: page, granule: granule, tag: tag) {
                    tagsApplied = false
                    break
                  }
                }
                if tagsApplied { expectedTag[page] = tag }
              }
            case 1:
              _ = space.compressPage(
                object, page: page, tagged: true, scratch: frameScratch, pool: &pool,
                table: &table)
            case 2:
              _ = space.swapOutCompressedPage(
                object, page: page, ledger: &ledger, key: swapKey, pool: &pool,
                compressedScratch: compressedScratch, swapOutput: sink,
                nonceScratch: nonceScratch)
            case 3:
              let decommitted = space.decommit(
                object, pageRange: page..<(page + 1), compressedPool: &pool, swapLedger: &ledger)
              if decommitted {
                expectedData[page] = 0
                expectedTag[page] = 0
              }
            case 4:
              if let clone = space.clone(object, compressedPool: &pool, swapLedger: &ledger) {
                let destroyedClone = space.destroy(
                  clone, compressedPool: &pool, swapLedger: &ledger)
                #expect(destroyedClone)
              }
            default:
              space.ageResidentPages()
              pool.ageCompressedBlocks()
            }

            // Invariant every 12 steps: restore everything through the
            // transparent read, then check data samples and granule tags.
            if step % 12 == 11 {
              let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 2 * 4096)
              for i in 0..<(2 * 4096) { outputMemory[i] = 0 }
              let fullRead = space.read(
                object, offset: 0, into: output,
                frameScratch: frameScratch, compressedPool: &pool,
                ledger: &ledger, key: swapKey, swapInput: source,
                compressedScratch: compressedScratch, nonceScratch: nonceScratch)
              guard fullRead else {
                Issue.record("tagged transparent read failed at step \(step)")
                return
              }
              for p in 0..<2 {
                let base = p * 4096
                #expect(outputMemory[base] == expectedData[p], "page \(p) data at step \(step)")
                #expect(
                  outputMemory[base + 4095] == expectedData[p], "page \(p) tail at step \(step)")
                if expectedData[p] != 0 && expectedTag[p] != 0 {
                  for granule in [0, 17, 128, 255] {
                    let tag = space.memoryTag(object, page: p, granule: granule)
                    #expect(
                      tag == expectedTag[p],
                      "page \(p) granule \(granule) tag at step \(step)")
                  }
                }
              }
            }
          }
          let destroyed = space.destroy(object, compressedPool: &pool, swapLedger: &ledger)
          #expect(destroyed)
        }
      }
    }
  }
}

@Test func sixteenKiBPageObjectsCompressSwapAndCloneEndToEnd() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 3)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 6)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 4)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4 * 16384, alignment: 16384)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pageBuffer in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4 * 16384)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pageBuffer, bytes: bytes,
          index: &memoryIndex,
          pageCapacity: 2, pageSize: 16384)
        else {
          Issue.record("16 KiB space")
          return
        }
        guard let object = space.create(kind: .anonymous, pages: 1) else {
          Issue.record("create")
          return
        }
        let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 16384)
        defer { inputMemory.deallocate() }
        for i in 0..<16384 { inputMemory[i] = 0x2e }
        let written = space.write(
          object, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 16384))
        var tagsOk = written
        for granule in [0, 511, 1023] {
          tagsOk = space.setMemoryTag(object, page: 0, granule: granule, tag: 11) && tagsOk
        }
        #expect(tagsOk)

        var compressedBytes = [UInt8](repeating: 0, count: 16384)
        var compressedSlots = [CompressedSlot](repeating: .init(), count: 3)
        var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 3)
        let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
        let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
        let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 16896)
        let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 16896)
        let storeMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 3 * 16896)
        defer {
          keyMemory.deallocate()
          nonceMemory.deallocate()
          scratchMemory.deallocate()
          secondScratchMemory.deallocate()
          storeMemory.deallocate()
        }
        for i in 0..<32 { keyMemory[i] = UInt8(truncatingIfNeeded: i &* 3 &+ 5) }
        for i in 0..<(3 * 16896) { storeMemory[i] = 0 }
        let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
        guard let swapKey = BootSwapKey(key: keyBuffer) else {
          Issue.record("key")
          return
        }
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
            swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
              guard var pool = CompressedSegment(
                identity: 131, storage: poolStorage, slots: slotBuffer)
              else {
                Issue.record("16 KiB pool")
                return
              }
              var ledger = SwapLedger(slots: swapSlotBuffer)
              let frameScratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 16896)
              let compressedScratch = UnsafeMutableBufferPointer(
                start: secondScratchMemory, count: 16896)
              let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
              let sink: SwapFrameSink = { slot in
                slot >= 0 && slot < 3
                  ? UnsafeMutableBufferPointer(start: storeMemory + slot * 16896, count: 16896)
                  : nil
              }
              let source: SwapFrameSource = { slot in
                slot >= 0 && slot < 3
                  ? UnsafeRawBufferPointer(start: storeMemory + slot * 16896, count: 16896) : nil
              }

              var table = TestTable()
              let compressed = space.compressPage(
                object, page: 0, tagged: true, scratch: frameScratch, pool: &pool, table: &table)
              #expect(compressed)

              // Clone survival after owner destruction, then swap the clone
              // page out and restore it through the transparent read.
              guard let clone = space.clone(object, compressedPool: &pool) else {
                Issue.record("clone")
                return
              }
              let originalDestroyed = space.destroy(object, compressedPool: &pool)
              #expect(originalDestroyed)
              let swappedOut = space.swapOutCompressedPage(
                clone, page: 0, ledger: &ledger, key: swapKey, pool: &pool,
                compressedScratch: compressedScratch, swapOutput: sink,
                nonceScratch: nonceScratch)
              #expect(swappedOut)

              let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 16384)
              defer { outputMemory.deallocate() }
              for i in 0..<16384 { outputMemory[i] = 0 }
              let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 16384)
              let fullRead = space.read(
                clone, offset: 0, into: output,
                frameScratch: frameScratch, compressedPool: &pool,
                ledger: &ledger, key: swapKey, swapInput: source,
                compressedScratch: compressedScratch, nonceScratch: nonceScratch)
              #expect(fullRead)
              #expect(outputMemory[0] == 0x2e && outputMemory[16383] == 0x2e)
              for granule in [0, 511, 1023] {
                let tag = space.memoryTag(clone, page: 0, granule: granule)
                #expect(tag == 11)
              }
              let destroyedClone = space.destroy(clone, compressedPool: &pool, swapLedger: &ledger)
              #expect(destroyedClone)
            }
          }
        }
      }
    }
  }
}

@Test func cloneChainsPreserveBackingAcrossGenerations() {
  withMemorySpace { space in
    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 4)
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        guard var pool = CompressedSegment(identity: 139, storage: poolStorage, slots: slotBuffer)
        else {
          Issue.record("pool")
          return
        }
        guard let original = space.create(kind: .anonymous, pages: 2) else {
          Issue.record("create")
          return
        }
        let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 8192)
        defer { inputMemory.deallocate() }
        for i in 0..<4096 { inputMemory[i] = 0x5a }
        for i in 4096..<8192 { inputMemory[i] = 0x6b }
        let written = space.write(
          original, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 8192))
        #expect(written)

        // Page 0 compressed before cloning; page 1 stays a shared resident
        // frame. Both backing states cross two clone generations.
        let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
        defer { scratchMemory.deallocate() }
        let untaggedScratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
        var table = TestTable()
        let compressed = space.compressPage(
          original, page: 0, tagged: false, scratch: untaggedScratch, pool: &pool, table: &table)
        #expect(compressed)

        guard let first = space.clone(original, compressedPool: &pool),
          let second = space.clone(first, compressedPool: &pool)
        else {
          Issue.record("clone chain")
          return
        }
        // Destroying the middle of the chain must not disturb either backing
        // state visible to the grandchild.
        let firstDestroyed = space.destroy(first, compressedPool: &pool)
        #expect(firstDestroyed)

        let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 8192)
        defer { outputMemory.deallocate() }
        for i in 0..<8192 { outputMemory[i] = 0 }
        let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 8192)
        let scratch2Memory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
        defer { scratch2Memory.deallocate() }
        // Read through the compressed-only transparent variant: page 0 needs
        // decompression, page 1 is a plain shared frame.
        let chainRead = space.read(
          second, offset: 0, into: output, scratch: untaggedScratch, compressedPool: &pool)
        #expect(chainRead)
        #expect(outputMemory[0] == 0x5a && outputMemory[4095] == 0x5a)
        #expect(outputMemory[4096] == 0x6b && outputMemory[8191] == 0x6b)

        // A write to the grandchild copy-on-write materializes both pages:
        // the original object content is unchanged.
        inputMemory[0] = 0x7c
        let cowWrite = space.write(
          second, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 1),
          scratch: untaggedScratch, compressedPool: &pool)
        #expect(cowWrite)
        outputMemory[0] = 0
        let originalSample = UnsafeMutableRawBufferPointer(start: outputMemory, count: 1)
        let originalRead = space.read(
          original, offset: 0, into: originalSample,
          scratch: untaggedScratch, compressedPool: &pool)
        #expect(originalRead && outputMemory[0] == 0x5a)

        // Destroying the original leaves the grandchild fully intact.
        let originalDestroyed = space.destroy(original, compressedPool: &pool)
        #expect(originalDestroyed)
        for i in 0..<8192 { outputMemory[i] = 0 }
        let finalRead = space.read(
          second, offset: 0, into: output, scratch: untaggedScratch, compressedPool: &pool)
        #expect(finalRead)
        #expect(outputMemory[0] == 0x7c && outputMemory[1] == 0x5a)
        #expect(outputMemory[4096] == 0x6b && outputMemory[8191] == 0x6b)

        let secondDestroyed = space.destroy(second, compressedPool: &pool)
        #expect(secondDestroyed)
        #expect(pool.usedBytes == 0)
      }
    }
  }
}

@Test func reclaimStepFollowsMechanismOrder() {
  withMemorySpace { space in
    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 4)
    var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 4)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    let compressedScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    let swapOutputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    defer {
      keyMemory.deallocate()
      nonceMemory.deallocate()
      scratchMemory.deallocate()
      compressedScratchMemory.deallocate()
      swapOutputMemory.deallocate()
    }
    for i in 0..<32 { keyMemory[i] = UInt8(i &* 7 &+ 1) }
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    guard let swapKey = BootSwapKey(key: keyBuffer) else {
      Issue.record("key")
      return
    }
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(identity: 71, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let frameScratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
          let compressedScratch = UnsafeMutableBufferPointer(
            start: compressedScratchMemory, count: 4224)
          let swapOutput = UnsafeMutableBufferPointer(start: swapOutputMemory, count: 4224)
          let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
          var table = TestTable()

          // Nothing to reclaim: exhausted is the jetsam precondition.
          #expect(space.reclaimStep(
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              device: .laptop, coldThreshold: 255,
              frameScratch: frameScratch, compressedScratch: compressedScratch,
              swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table) == .exhausted)

          let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
          defer { inputMemory.deallocate() }
          guard let incompressible = space.create(kind: .anonymous, pages: 1),
            let compressible = space.create(kind: .anonymous, pages: 1)
          else {
            Issue.record("compression candidates")
            return
          }
          var random: UInt32 = 0x1234_5678
          for i in 0..<4096 {
            random = random &* 1_664_525 &+ 1_013_904_223
            inputMemory[i] = UInt8(truncatingIfNeeded: random >> 24)
          }
          let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
          let wroteIncompressible = space.write(incompressible, offset: 0, from: input)
          space.ageResidentPages()
          space.ageResidentPages()
          for i in 0..<4096 { inputMemory[i] = 0x71 }
          let wroteCompressible = space.write(compressible, offset: 0, from: input)
          space.ageResidentPages()
          let firstCandidate = space.compressionCandidate(coldThreshold: 127)
          #expect(wroteIncompressible && wroteCompressible && firstCandidate?.handle == incompressible)
          let fallback = space.reclaimStep(
            compressedPool: &pool, ledger: &ledger, key: swapKey,
            device: .phone, coldThreshold: 127,
            frameScratch: frameScratch, compressedScratch: compressedScratch,
            swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table)
          let firstBacking = space.faultBacking(incompressible, page: 0)
          let secondBacking = space.faultBacking(compressible, page: 0)
          #expect(fallback == .compress && firstBacking == .resident && secondBacking == .compressed)
          let exhausted = space.reclaimStep(
            compressedPool: &pool, ledger: &ledger, key: swapKey,
            device: .phone, coldThreshold: 127,
            frameScratch: frameScratch, compressedScratch: compressedScratch,
            swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table)
          #expect(exhausted == .exhausted)
          let firstDestroyed = space.destroy(incompressible, compressedPool: &pool, swapLedger: &ledger)
          let secondDestroyed = space.destroy(compressible, compressedPool: &pool, swapLedger: &ledger)
          #expect(firstDestroyed && secondDestroyed)

          guard let larger = space.create(kind: .anonymous, pages: 1),
            let smaller = space.create(kind: .anonymous, pages: 1)
          else {
            Issue.record("swap candidates")
            return
          }
          for i in 0..<4096 {
            random = random &* 1_664_525 &+ 1_013_904_223
            inputMemory[i] = i < 1024 ? UInt8(truncatingIfNeeded: random >> 24) : 0
          }
          let wroteLarger = space.write(larger, offset: 0, from: input)
          let pageScratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
          let compressedLarger = space.compressPage(
            larger, page: 0, tagged: false, scratch: pageScratch, pool: &pool, table: &table)
          pool.ageCompressedBlocks()
          for i in 0..<4096 { inputMemory[i] = 0x71 }
          let wroteSmaller = space.write(smaller, offset: 0, from: input)
          let compressedSmaller = space.compressPage(
            smaller, page: 0, tagged: false, scratch: pageScratch, pool: &pool, table: &table)
          guard let largeBlock = space.compressedReference(larger, page: 0),
            let smallBlock = space.compressedReference(smaller, page: 0),
            smallBlock.storedBytes < largeBlock.storedBytes
          else {
            Issue.record("compressed block sizes")
            return
          }
          #expect(wroteLarger && compressedLarger && wroteSmaller && compressedSmaller)
          let firstSwapCandidate = space.swapCandidate(pool: pool, coldThreshold: 255)
          #expect(firstSwapCandidate?.handle == larger)
          // Compression-cold is not swap-cold. With the compression boundary
          // hot enough to admit everything but the swap boundary below both
          // compressed blocks' ages, no compressed page may be written out.
          let notYetSwapCold = space.reclaimStep(
            compressedPool: &pool, ledger: &ledger, key: swapKey,
            device: .laptop, compressionColdThreshold: 255, swapColdThreshold: 63,
            frameScratch: frameScratch, compressedScratch: compressedScratch,
            swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table)
          #expect(notYetSwapCold == .exhausted)
          #expect(space.faultBacking(larger, page: 0) == .compressed)
          #expect(space.faultBacking(smaller, page: 0) == .compressed)
          let shortSwapOutput = UnsafeMutableBufferPointer(
            start: swapOutputMemory, count: Int(smallBlock.storedBytes))
          let swapFallback = space.reclaimStep(
            compressedPool: &pool, ledger: &ledger, key: swapKey,
            device: .laptop, coldThreshold: 255,
            frameScratch: frameScratch, compressedScratch: compressedScratch,
            swapOutput: { _ in shortSwapOutput }, nonceScratch: nonceScratch, table: &table)
          let largeBacking = space.faultBacking(larger, page: 0)
          let smallBacking = space.faultBacking(smaller, page: 0)
          #expect(swapFallback == .swap && largeBacking == .compressed && smallBacking == .swapped)
          let largerDestroyed = space.destroy(larger, compressedPool: &pool, swapLedger: &ledger)
          let smallerDestroyed = space.destroy(smaller, compressedPool: &pool, swapLedger: &ledger)
          #expect(largerDestroyed && smallerDestroyed)

          // Volatile purge beats compression and swap.
          guard let volatileObject = space.create(kind: .anonymous, pages: 1),
            let ordinary = space.create(kind: .anonymous, pages: 1)
          else {
            Issue.record("create")
            return
          }
          let volatileWrite = space.write(volatileObject, offset: 0, from: input)
          let ordinaryWrite = space.write(ordinary, offset: 0, from: input)
          let volatileMarked = space.markPurgeable(volatileObject, volatile: true)
          #expect(volatileWrite && ordinaryWrite && volatileMarked == true)

          // Age the ordinary page cold so it is a compression candidate.
          space.ageResidentPages()
          let purged = space.reclaimStep(
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              device: .laptop, coldThreshold: 127,
              frameScratch: frameScratch, compressedScratch: compressedScratch,
              swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table)
          #expect(purged == .purgeVolatile)

          // Compression beats swap even when a cold compressed block exists:
          // first compress the ordinary page, then cool it in the pool, then
          // add a second cold resident page.
          let compressedFirst = space.reclaimStep(
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              device: .laptop, coldThreshold: 127,
              frameScratch: frameScratch, compressedScratch: compressedScratch,
              swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table)
          let ordinaryBacking = space.faultBacking(ordinary, page: 0)
          #expect(compressedFirst == .compress && ordinaryBacking == .compressed)

          pool.ageCompressedBlocks()
          guard let second = space.create(kind: .anonymous, pages: 1) else {
            Issue.record("create second")
            return
          }
          let secondWrite = space.write(second, offset: 0, from: input)
          #expect(secondWrite)
          space.ageResidentPages()
          let compressedSecond = space.reclaimStep(
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              device: .laptop, coldThreshold: 127,
              frameScratch: frameScratch, compressedScratch: compressedScratch,
              swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table)
          #expect(compressedSecond == .compress)

          // Only cold compressed blocks remain: swap on a laptop, never on a
          // phone.
          pool.ageCompressedBlocks()
          let phoneStep = space.reclaimStep(
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              device: .phone, coldThreshold: 127,
              frameScratch: frameScratch, compressedScratch: compressedScratch,
              swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table)
          #expect(phoneStep == .exhausted)
          let swapped = space.reclaimStep(
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              device: .laptop, coldThreshold: 127,
              frameScratch: frameScratch, compressedScratch: compressedScratch,
              swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table)
          #expect(swapped == .swap)

          // After everything swapped or compressed-cold, the pool warms the
          // remaining block? No: swap does not refresh age, so further steps
          // keep swapping until no private compressed candidates remain.
          let final = space.reclaimStep(
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              device: .laptop, coldThreshold: 127,
              frameScratch: frameScratch, compressedScratch: compressedScratch,
              swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table)
          #expect(final == .swap || final == .exhausted)

          _ = space.destroy(volatileObject, compressedPool: &pool, swapLedger: &ledger)
          _ = space.destroy(ordinary, compressedPool: &pool, swapLedger: &ledger)
          _ = space.destroy(second, compressedPool: &pool, swapLedger: &ledger)
        }
      }
    }
  }
}

@Test func reclaimOrderingAndCandidateScans() {
  // §13.10.3 order: purge, compression, swap where allowed, then jetsam.
  #expect(reclaimMechanism(
    volatileAvailable: true, cleanFileAvailable: true, compressibleAvailable: true, swappableAvailable: true,
    device: .laptop) == .purgeVolatile)
  #expect(reclaimMechanism(
    volatileAvailable: false, cleanFileAvailable: true, compressibleAvailable: true, swappableAvailable: true,
    device: .laptop) == .evictCleanFile)
  #expect(reclaimMechanism(
    volatileAvailable: false, cleanFileAvailable: false, compressibleAvailable: true,
    swappableAvailable: true, device: .laptop) == .compress)
  #expect(reclaimMechanism(
    volatileAvailable: false, cleanFileAvailable: false, compressibleAvailable: false, swappableAvailable: true,
    device: .server) == .swap)
  #expect(reclaimMechanism(
    volatileAvailable: false, cleanFileAvailable: false, compressibleAvailable: false, swappableAvailable: true,
    device: .phone) == .exhausted)
  #expect(reclaimMechanism(
    volatileAvailable: false, cleanFileAvailable: false, compressibleAvailable: false, swappableAvailable: false,
    device: .laptop) == .exhausted)

  withMemorySpace { space in
    guard let object = space.create(kind: .anonymous, pages: 1) else {
      Issue.record("create")
      return
    }
    #expect(space.volatileReclaimCandidate() == nil)
    let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    defer { inputMemory.deallocate() }
    for i in 0..<4096 { inputMemory[i] = 0x44 }
    let written = space.write(
      object, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 4096))
    #expect(written)

    // Volatile marking alone does not produce a candidate for empty objects;
    // this one holds a resident page.
    let marked = space.markPurgeable(object, volatile: true)
    #expect(marked == true)
    #expect(space.volatileReclaimCandidate() != nil)

    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 2)
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        guard var pool = CompressedSegment(identity: 67, storage: poolStorage, slots: slotBuffer) else {
          Issue.record("pool")
          return
        }
        #expect(space.swapCandidate(pool: pool, coldThreshold: 255) == nil)
        let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { scratchMemory.deallocate() }
        let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
        var table = TestTable()
        let compressed = space.compressPage(
          object, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
        #expect(compressed)
        // A freshly compressed block is hot: it is a candidate only at the
        // hottest threshold, never for a genuinely cold scan.
        #expect(space.swapCandidate(pool: pool, coldThreshold: 254) == nil)
        guard let swapCandidate = space.swapCandidate(pool: pool, coldThreshold: 255) else {
          Issue.record("swap candidate missing")
          return
        }
        #expect(swapCandidate.page == 0)

        // Clone-shared compressed blocks remain swappable: the exact owner
        // index retargets every reference to one shared encrypted swap slot.
        guard let clone = space.clone(object, compressedPool: &pool) else {
          Issue.record("clone")
          return
        }
        #expect(space.swapCandidate(pool: pool, coldThreshold: 255) != nil)
        let destroyedClone = space.destroy(clone, compressedPool: &pool)
        #expect(destroyedClone)
        #expect(space.swapCandidate(pool: pool, coldThreshold: 255) != nil)

        let destroyed = space.destroy(object, compressedPool: &pool)
        #expect(destroyed)
      }
    }
  }
}


@Test func sharedSlicesWriteThroughAliasHolesAndLifetime() {
  withMemorySpace { space in
    guard let parent = space.create(kind: .anonymous, pages: 3),
      let slice = space.sliceShared(parent, offset: 1, count: 2)
    else {
      Issue.record("create shared slice")
      return
    }
    let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer {
      inputMemory.deallocate()
      outputMemory.deallocate()
    }
    let input = UnsafeRawBufferPointer(start: inputMemory, count: 1)
    let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 1)

    // A write through the slice materializes the parent's demand-zero hole;
    // both views then read the same byte.
    inputMemory[0] = 0x41
    let childWrite = space.write(slice, offset: 0, from: input)
    let parentRead = space.read(parent, offset: 4096, into: output)
    #expect(childWrite)
    #expect(parentRead)
    #expect(outputMemory[0] == 0x41)

    // A write through the parent is visible through the aliased slice page.
    inputMemory[0] = 0x62
    let parentWrite = space.write(parent, offset: 2 * 4096, from: input)
    let childRead = space.read(slice, offset: 4096, into: output)
    #expect(parentWrite)
    #expect(childRead)
    #expect(outputMemory[0] == 0x62)

    // The parent cannot be finalized or resized underneath live aliases.
    // Decommitting the aliased backing does not end the window's shape
    // ownership: reverse alias references are independent of resident state.
    let decommittedAliasedBacking = space.decommit(parent, pageRange: 1..<3)
    let earlyParentDestroy = space.destroy(parent)
    let aliasedResize = space.resize(parent, pages: 1)
    #expect(decommittedAliasedBacking)
    #expect(!earlyParentDestroy)
    #expect(!aliasedResize)
    let sliceDestroy = space.destroy(slice)
    let resizeAfterSliceDestroy = space.resize(parent, pages: 1)
    let parentDestroy = space.destroy(parent)
    #expect(sliceDestroy)
    #expect(resizeAfterSliceDestroy)
    #expect(parentDestroy)
  }
}

@Test func sharedSlicePinsBelongToTheirOwningView() {
  withMemorySpace { space in
    guard let parent = space.create(kind: .anonymous, pages: 1),
      let slice = space.sliceShared(parent, offset: 0, count: 1)
    else {
      Issue.record("create shared slice")
      return
    }
    let committed = space.commit(parent, pageRange: 0..<1)
    #expect(committed)

    // A parent pin is not the slice's pin.
    let parentPin = space.pin(parent, pageRange: 0..<1)
    let sliceStealsParentPin = space.unpin(slice, pageRange: 0..<1)
    let parentUnpin = space.unpin(parent, pageRange: 0..<1)
    #expect(parentPin)
    #expect(!sliceStealsParentPin)
    #expect(parentUnpin)

    // A slice pin wires the same frame but is owned by the slice: neither the
    // parent nor destruction of the slice may release or bypass that wiring.
    let slicePin = space.pin(slice, pageRange: 0..<1)
    let parentStealsSlicePin = space.unpin(parent, pageRange: 0..<1)
    let pinnedSliceDestroy = space.destroy(slice)
    let sliceUnpin = space.unpin(slice, pageRange: 0..<1)
    let sliceDestroy = space.destroy(slice)
    let parentDestroy = space.destroy(parent)
    #expect(slicePin)
    #expect(!parentStealsSlicePin)
    #expect(!pinnedSliceDestroy)
    #expect(sliceUnpin)
    #expect(sliceDestroy)
    #expect(parentDestroy)
  }
}

@Test func nestedSharedSlicesFlattenToUltimateParent() {
  withMemorySpace { space in
    guard let parent = space.create(kind: .anonymous, pages: 3),
      let slice = space.sliceShared(parent, offset: 1, count: 2),
      let nested = space.sliceShared(slice, offset: 0, count: 2)
    else {
      Issue.record("create nested shared slices")
      return
    }
    let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer {
      inputMemory.deallocate()
      outputMemory.deallocate()
    }
    let input = UnsafeRawBufferPointer(start: inputMemory, count: 1)
    let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 1)

    // Destroying the intermediate window must not break the nested window:
    // nested entries target the ultimate parent, never the intermediate slice.
    let sliceDestroy = space.destroy(slice)
    inputMemory[0] = 0x51
    let nestedWrite = space.write(nested, offset: 4096, from: input)
    let parentRead = space.read(parent, offset: 2 * 4096, into: output)
    #expect(sliceDestroy)
    #expect(nestedWrite)
    #expect(parentRead)
    #expect(outputMemory[0] == 0x51)

    let parentDestroyEarly = space.destroy(parent)
    let nestedDestroy = space.destroy(nested)
    let parentDestroy = space.destroy(parent)
    #expect(!parentDestroyEarly)
    #expect(nestedDestroy)
    #expect(parentDestroy)
  }
}

@Test func sharedSliceFollowsCopyOnWriteRetargeting() {
  withMemorySpace { space in
    guard let source = space.create(kind: .anonymous, pages: 1) else {
      Issue.record("create source")
      return
    }
    let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer {
      inputMemory.deallocate()
      outputMemory.deallocate()
    }
    let input = UnsafeRawBufferPointer(start: inputMemory, count: 1)
    let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 1)
    inputMemory[0] = 0x41
    let initialWrite = space.write(source, offset: 0, from: input)
    guard initialWrite, let cow = space.clone(source),
      let shared = space.sliceShared(cow, offset: 0, count: 1)
    else {
      Issue.record("create copy-on-write shared slice")
      return
    }

    // The write through the shared window copies the clone's backing entry.
    // The alias follows that retargeted entry while the source keeps the old frame.
    inputMemory[0] = 0x62
    let sharedWrite = space.write(shared, offset: 0, from: input)
    outputMemory[0] = 0
    let sourceRead = space.read(source, offset: 0, into: output)
    #expect(sharedWrite)
    #expect(sourceRead)
    #expect(outputMemory[0] == 0x41)
    outputMemory[0] = 0
    let sharedRead = space.read(shared, offset: 0, into: output)
    #expect(sharedRead)
    #expect(outputMemory[0] == 0x62)

    // Source copy-on-write does not overwrite the clone's now-private frame.
    inputMemory[0] = 0x43
    let sourceWrite = space.write(source, offset: 0, from: input)
    outputMemory[0] = 0
    let sharedReadAfterSourceWrite = space.read(shared, offset: 0, into: output)
    #expect(sourceWrite)
    #expect(sharedReadAfterSourceWrite)
    #expect(outputMemory[0] == 0x62)

    let sharedDestroy = space.destroy(shared)
    let cowDestroy = space.destroy(cow)
    let sourceDestroy = space.destroy(source)
    #expect(sharedDestroy && cowDestroy && sourceDestroy)
  }
}

@Test func sharedSliceCommitAndDecommitWriteThrough() {
  withMemorySpace { space in
    guard let parent = space.create(kind: .anonymous, pages: 1),
      let slice = space.sliceShared(parent, offset: 0, count: 1)
    else {
      Issue.record("create shared slice")
      return
    }
    let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer {
      inputMemory.deallocate()
      outputMemory.deallocate()
    }
    let input = UnsafeRawBufferPointer(start: inputMemory, count: 1)
    let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 1)

    let commitThroughSlice = space.commit(slice, pageRange: 0..<1)
    let parentResident = space.pageDebugState(parent, page: 0)?.resident
    #expect(commitThroughSlice)
    #expect(parentResident == true)

    inputMemory[0] = 0x71
    let parentWrite = space.write(parent, offset: 0, from: input)
    let decommitThroughSlice = space.decommit(slice, pageRange: 0..<1)
    outputMemory[0] = 0xaa
    let parentReadAfterDecommit = space.read(parent, offset: 0, into: output)
    #expect(parentWrite)
    #expect(decommitThroughSlice)
    #expect(parentReadAfterDecommit)
    #expect(outputMemory[0] == 0)

    // A pin taken by either view is backing-wide DMA wiring and blocks the
    // destructive decommit until that exact owner releases it.
    let commitAgain = space.commit(parent, pageRange: 0..<1)
    let slicePin = space.pin(slice, pageRange: 0..<1)
    let pinnedParentDecommit = space.decommit(parent, pageRange: 0..<1)
    let sliceUnpin = space.unpin(slice, pageRange: 0..<1)
    let parentDecommit = space.decommit(parent, pageRange: 0..<1)
    #expect(commitAgain)
    #expect(slicePin)
    #expect(!pinnedParentDecommit)
    #expect(sliceUnpin)
    #expect(parentDecommit)

    let sliceDestroy = space.destroy(slice)
    let parentDestroy = space.destroy(parent)
    #expect(sliceDestroy && parentDestroy)
  }
}

@Test func sharedSliceCompressedBackingRestoresThroughAlias() {
  withMemorySpace { space in
    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 2)
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        guard var pool = CompressedSegment(identity: 91, storage: poolStorage, slots: slotBuffer),
          let parent = space.create(kind: .anonymous, pages: 1),
          let slice = space.sliceShared(parent, offset: 0, count: 1)
        else {
          Issue.record("compressed shared slice setup")
          return
        }
        let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
        defer {
          inputMemory.deallocate()
          scratchMemory.deallocate()
        }
        for index in 0..<4096 { inputMemory[index] = 0x61 }
        let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
        let initialWrite = space.write(parent, offset: 0, from: input)
        let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
        var table = TestTable()
        let compressed = space.compressPage(
          parent, page: 0, tagged: true, scratch: scratch, pool: &pool, table: &table)
        let compressedThroughSlice = space.pageCompressed(slice, page: 0)
        #expect(initialWrite)
        #expect(compressed)
        #expect(compressedThroughSlice == true)

        inputMemory[0] = 0x62
        let transparentWrite = space.write(
          slice, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 1),
          scratch: scratch, compressedPool: &pool)
        let parentCompressed = space.pageCompressed(parent, page: 0)
        let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { outputMemory.deallocate() }
        let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 1)
        let parentRead = space.read(parent, offset: 0, into: output)
        #expect(transparentWrite)
        #expect(parentCompressed == false)
        #expect(parentRead)
        #expect(outputMemory[0] == 0x62)

        let sliceDestroy = space.destroy(slice, compressedPool: &pool)
        let parentDestroy = space.destroy(parent, compressedPool: &pool)
        #expect(sliceDestroy && parentDestroy)
      }
    }
  }
}

/// §13.5 backing coordination (MM-245): the memory owner exposes the exact
/// storage generation, sharing state and compressed-block identity behind
/// every object page. Copy-on-write aliases must agree while they share a
/// frame, and compression must replace the resident-frame generation rather
/// than leave coordination keyed to storage that no longer owns the data.
@Test func backingIdentityTracksExactStorageGenerations() {
  withMemorySpace { space in
    guard let parent = space.create(kind: .anonymous, pages: 1) else {
      Issue.record("create")
      return
    }
    guard let hole = space.backingIdentity(of: parent, page: 0) else {
      Issue.record("hole identity")
      return
    }
    #expect(hole.storage == .demandZero)
    #expect(hole.frame == -1)
    #expect(hole.compressed == nil)
    #expect(space.backingIdentity(of: parent, page: 1) == nil)

    let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    defer { inputMemory.deallocate() }
    for i in 0..<4096 { inputMemory[i] = 0x5a }
    let written = space.write(
      parent, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 4096))
    #expect(written)
    guard let resident = space.backingIdentity(of: parent, page: 0) else {
      Issue.record("resident identity")
      return
    }
    #expect(resident.storage == .residentFrame)
    #expect(resident.frame >= 0)
    #expect(resident.exclusive)

    guard let clone = space.clone(parent) else {
      Issue.record("clone")
      return
    }
    guard let sharedParent = space.backingIdentity(of: parent, page: 0),
      let sharedClone = space.backingIdentity(of: clone, page: 0)
    else {
      Issue.record("shared identities")
      return
    }
    #expect(sharedParent == sharedClone)
    #expect(sharedParent.frame == resident.frame)
    #expect(!sharedParent.exclusive)

    // A private write breaks copy-on-write sharing before compression. The
    // parent receives a new resident generation while the clone keeps the
    // original frame, and both frames are now exclusively owned.
    inputMemory[0] = 0x5b
    let copied = space.write(
      parent, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 1))
    #expect(copied)
    guard let privateParent = space.backingIdentity(of: parent, page: 0),
      let privateClone = space.backingIdentity(of: clone, page: 0)
    else {
      Issue.record("post-copy identities")
      return
    }
    #expect(privateParent.storage == .residentFrame)
    #expect(privateClone.storage == .residentFrame)
    #expect(privateParent.exclusive && privateClone.exclusive)
    #expect(privateParent.frame != privateClone.frame)
    #expect(privateClone.frame == resident.frame)

    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 2)
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        guard var pool = CompressedSegment(identity: 73, storage: poolStorage, slots: slotBuffer) else {
          Issue.record("compressed pool")
          return
        }
        let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
        defer { scratchMemory.deallocate() }
        let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
        var table = TestTable()
        // Compression replaces the parent's private resident generation with
        // a compressed generation while the clone remains backed by the
        // original resident frame. Their identities must now differ.
        let compressed = space.compressPage(
          parent, page: 0, tagged: true, scratch: scratch, pool: &pool, table: &table)
        #expect(compressed)
        guard let compressedParent = space.backingIdentity(of: parent, page: 0),
          let residentClone = space.backingIdentity(of: clone, page: 0)
        else {
          Issue.record("post-compression identities")
          return
        }
        #expect(compressedParent.storage == .compressedBlock)
        #expect(compressedParent.compressed != nil)
        #expect(compressedParent.tagged)
        #expect(residentClone.storage == .residentFrame)
        #expect(residentClone.exclusive)
        #expect(compressedParent != residentClone)
        if let compressedBlock = compressedParent.compressed {
          #expect(compressedBlock.segmentIdentity == 73)
          #expect(compressedBlock.mutationSerial != 0)
          #expect(compressedBlock.slotIndex >= 0)
          #expect(compressedBlock.storedBytes != 0)
        }

        let parentDestroy = space.destroy(parent, compressedPool: &pool)
        let cloneDestroy = space.destroy(clone, compressedPool: &pool)
        #expect(parentDestroy && cloneDestroy)
      }
    }
  }
}

@Test func residentFrameEvacuationRetargetsSharedOwnersAndRetiresSource() {
  withMemorySpace(objectCount: 40, pageCapacity: 2, pageSlots: 24, reserveCount: 2) { space in
    var noise: [MemoryObjectHandle] = []
    for _ in 0..<12 {
      guard let object = space.create(kind: .anonymous, pages: 1) else {
        Issue.record("evacuation noise object")
        return
      }
      noise.append(object)
    }
    guard let parent = space.create(kind: .anonymous, pages: 2) else {
      Issue.record("evacuation parent")
      return
    }
    let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    defer {
      inputMemory.deallocate()
      outputMemory.deallocate()
    }
    for index in 0..<4096 { inputMemory[index] = UInt8((index * 31 + 7) & 0xff) }
    let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
    let evacuationInputWritten = space.write(parent, offset: 0, from: input)
    #expect(evacuationInputWritten)
    var clones: [MemoryObjectHandle] = []
    for _ in 0..<16 {
      guard let clone = space.clone(parent) else {
        Issue.record("evacuation clone")
        return
      }
      clones.append(clone)
    }
    guard let before = space.backingIdentity(of: parent, page: 0), before.storage == .residentFrame
    else {
      Issue.record("resident source identity")
      return
    }
    let source = before.frame
    let freeBefore = space.freeOrdinaryPages()
    var revokedOwners = 0
    var revokedPages = 0
    let result = space.evacuateResidentFrameForRetirement(source) { object, pages in
      // Revocation must be asked of each exact backing owner, not of a table
      // scan or a superset range. The owner count is the operation's cost.
      if space.info(object) != nil, pages.count == 1 {
        revokedOwners += 1
        revokedPages += pages.count
      }
      return true
    }
    guard case .moved(let replacement, let owners) = result else {
      Issue.record("evacuation did not move")
      return
    }
    #expect(owners == clones.count + 1)
    #expect(revokedOwners == owners)
    #expect(revokedPages == owners)
    #expect(replacement != source)
    #expect(space.healthRetiredFrames() == 1)
    #expect(space.freeOrdinaryPages() == freeBefore - 1)

    for object in [parent] + clones {
      guard let identity = space.backingIdentity(of: object, page: 0) else {
        Issue.record("post-evacuation backing identity")
        return
      }
      #expect(identity.storage == .residentFrame)
      #expect(identity.frame == replacement)
      #expect(!identity.exclusive)
      #expect(space.translationFrame(object, page: 0)?.location == .frame(replacement))
      for index in 0..<4096 { outputMemory[index] = 0 }
      let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 4096)
      let evacuationOutputRead = space.read(object, offset: 0, into: output)
      #expect(evacuationOutputRead)
      var identical = true
      for index in 0..<4096 where outputMemory[index] != inputMemory[index] { identical = false }
      #expect(identical)
    }

    // Retired memory is not release-to-free memory. Use every frame the test
    // fixture can still supply; the source frame must never reappear as
    // backing even under allocation pressure.
    var allocated: [MemoryObjectHandle] = []
    while space.freeOrdinaryPages() > 0 {
      guard let object = space.create(kind: .anonymous, pages: 1),
        space.commit(object, pageRange: 0..<1)
      else { break }
      allocated.append(object)
    }
    for object in allocated {
      #expect(space.backingIdentity(of: object, page: 0)?.frame != source)
    }
    #expect(space.backingIdentity(of: parent, page: 0)?.frame == replacement)
  }
}

@Test func residentFrameEvacuationPreservesTagsDirtyStateAndReclaimPriority() {
  withMemorySpace(objectCount: 3, pageCapacity: 1, pageSlots: 8, reserveCount: 1) { space in
    guard let object = space.create(kind: .anonymous, pages: 1) else {
      Issue.record("tagged evacuation object")
      return
    }
    var byte: UInt8 = 0x64
    let written = withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) }
    #expect(written)
    let tagSet = space.setMemoryTag(object, page: 0, granule: 3, tag: 11)
    #expect(tagSet)
    let prioritySet = space.setReclaimFirst(object, pageRange: 0..<1, true)
    #expect(prioritySet == 1)
    guard let before = space.backingIdentity(of: object, page: 0) else {
      Issue.record("tagged evacuation backing")
      return
    }
    let result = space.evacuateResidentFrameForRetirement(before.frame) { _, _ in true }
    guard case .moved(let replacement, _) = result else {
      Issue.record("tagged backing did not evacuate")
      return
    }
    #expect(replacement != before.frame)
    let tagAfterEvacuation = space.memoryTag(object, page: 0, granule: 3)
    let dirtyAfterEvacuation = space.pageDebugState(object, page: 0)?.dirty
    let priorityAfterEvacuation = space.isReclaimFirst(object, page: 0)
    #expect(tagAfterEvacuation == 11)
    #expect(dirtyAfterEvacuation == true)
    #expect(priorityAfterEvacuation)
  }
}

@Test func residentFrameEvacuationRefusalLeavesBackingUnchanged() {
  withMemorySpace(objectCount: 3, pageCapacity: 2, pageSlots: 8, reserveCount: 1) { space in
    guard let parent = space.create(kind: .anonymous, pages: 1) else {
      Issue.record("refusal parent")
      return
    }
    var byte: UInt8 = 91
    #expect(withUnsafeBytes(of: &byte) { space.write(parent, offset: 0, from: $0) })
    guard let before = space.backingIdentity(of: parent, page: 0) else {
      Issue.record("refusal source identity")
      return
    }
    let freeBefore = space.freeOrdinaryPages()
    let refused = space.evacuateResidentFrameForRetirement(before.frame) { _, _ in false }
    #expect(refused == .revocationRefused)
    #expect(space.backingIdentity(of: parent, page: 0) == before)
    #expect(space.freeOrdinaryPages() == freeBefore)
    #expect(space.healthRetiredFrames() == 0)

    let refusalPinned = space.pin(parent, pageRange: 0..<1)
    #expect(refusalPinned)
    let pinned = space.evacuateResidentFrameForRetirement(before.frame) { _, _ in true }
    #expect(pinned == .pinned)
    #expect(space.backingIdentity(of: parent, page: 0) == before)
    let refusalUnpinned = space.unpin(parent, pageRange: 0..<1)
    #expect(refusalUnpinned)
  }
}

@Test func residentFrameEvacuationMovesReserveBackingAfterContiguousOwnerLeaves() {
  withMemorySpace { space in
    guard let parent = space.create(kind: .contiguous, pages: 1) else {
      Issue.record("contiguous evacuation parent")
      return
    }
    var byte: UInt8 = 0x72
    #expect(withUnsafeBytes(of: &byte) { space.write(parent, offset: 0, from: $0) })
    guard let clone = space.clone(parent), let secondClone = space.clone(parent) else {
      Issue.record("contiguous evacuation clones")
      return
    }
    let parentDestroyed = space.destroy(parent)
    #expect(parentDestroyed)
    guard let before = space.backingIdentity(of: clone, page: 0) else {
      Issue.record("contiguous evacuation backing")
      return
    }
    // The failed frame is still in the contiguous reserve, but the contiguous
    // object that made position part of its contract is gone. The clone owns
    // ordinary copy-on-write backing now, so correctable retirement can move
    // it transparently to an ordinary replacement frame.
    let result = space.evacuateResidentFrameForRetirement(before.frame) { object, pages in
      #expect(object == clone || object == secondClone)
      #expect(pages == 0..<1)
      return true
    }
    guard case .moved(let replacement, let owners) = result else {
      Issue.record("reserve backing did not evacuate after its contiguous owner left")
      return
    }
    #expect(owners == 2)
    #expect(replacement != before.frame)
    #expect(space.backingIdentity(of: clone, page: 0)?.frame == replacement)
    #expect(space.backingIdentity(of: secondClone, page: 0)?.frame == replacement)
    var output: UInt8 = 0
    #expect(withUnsafeMutableBytes(of: &output) { space.read(clone, offset: 0, into: $0) })
    #expect(output == byte)
    let cloneDestroyed = space.destroy(clone)
    let secondCloneDestroyed = space.destroy(secondClone)
    #expect(cloneDestroyed)
    #expect(secondCloneDestroyed)
  }
}

@Test func residentFrameEvacuationRefusesReserveBackingOwnedByLiveContiguousObject() {
  withMemorySpace { space in
    guard let parent = space.create(kind: .contiguous, pages: 1) else {
      Issue.record("live contiguous evacuation parent")
      return
    }
    var byte: UInt8 = 0x39
    #expect(withUnsafeBytes(of: &byte) { space.write(parent, offset: 0, from: $0) })
    guard let clone = space.clone(parent) else {
      Issue.record("live contiguous evacuation clone")
      return
    }
    guard let backing = space.backingIdentity(of: parent, page: 0) else {
      Issue.record("live contiguous evacuation backing")
      return
    }
    var revoked = false
    let result = space.evacuateResidentFrameForRetirement(backing.frame) { _, _ in
      revoked = true
      return true
    }
    #expect(result == .notResident)
    #expect(!revoked)
    #expect(space.backingIdentity(of: parent, page: 0)?.frame == backing.frame)
    #expect(space.backingIdentity(of: clone, page: 0)?.frame == backing.frame)
    let cloneDestroyed = space.destroy(clone)
    let parentDestroyed = space.destroy(parent)
    #expect(cloneDestroyed)
    #expect(parentDestroyed)
  }
}

@Test func uncorrectableMemoryErrorFailsBackingAndRetiresFrameForever() {
  withMemorySpace(objectCount: 16, pageCapacity: 2, pageSlots: 10, reserveCount: 2) { space in
    guard let parent = space.create(kind: .anonymous, pages: 2) else {
      Issue.record("memory-error parent")
      return
    }
    var byte: UInt8 = 0x5d
    let initialWrite = withUnsafeBytes(of: &byte) { space.write(parent, offset: 0, from: $0) }
    #expect(initialWrite)
    guard let clone = space.clone(parent) else {
      Issue.record("memory-error clone")
      return
    }
    guard let before = space.backingIdentity(of: parent, page: 0), before.storage == .residentFrame
    else {
      Issue.record("memory-error source identity")
      return
    }
    var visits = 0
    var revocations = 0
    var events: [UInt8] = []
    let result = space.failResidentFrameForUncorrectableError(
      before.frame,
      revokeTranslations: { _, pages in
        #expect(pages.count == 1)
        events.append(2)
        revocations += 1
        return true
      },
      visitOwner: { _, _ in
        events.append(1)
        visits += 1
      })
    #expect(result == .failed(owners: 2))
    #expect(visits == 2)
    #expect(revocations == 2)
    // Victim enumeration precedes the first revocation: termination is for
    // the processes mapping the page when the machine check arrived.
    #expect(events == [1, 1, 2, 2])
    let retiredAfterFailure = space.healthRetiredFrames()
    #expect(retiredAfterFailure == 1)

    // The poisoned frame is never reinterpreted as resident, demand-zero or
    // copyable backing. Pin teardown remains exact because the failure keeps
    // shape metadata rather than corrupting the entry into a hole.
    let parentIdentity = space.backingIdentity(of: parent, page: 0)
    let cloneIdentity = space.backingIdentity(of: clone, page: 0)
    let failedFaultBacking = space.faultBacking(parent, page: 0)
    let failedTranslation = space.translationFrame(parent, page: 0)
    let failedTag = space.memoryTag(parent, page: 0, granule: 0)
    let tagSetAfterFailure = space.setMemoryTag(parent, page: 0, granule: 0, tag: 3)
    let commitAfterFailure = space.commit(parent, pageRange: 0..<1)
    let pinAfterFailure = space.pin(parent, pageRange: 0..<1)
    let cachePolicyAfterFailure = space.setCachePolicy(parent, policy: .uncached)
    #expect(parentIdentity == nil)
    #expect(cloneIdentity == nil)
    #expect(failedFaultBacking == nil)
    #expect(failedTranslation == nil)
    #expect(failedTag == nil)
    #expect(!tagSetAfterFailure)
    #expect(!commitAfterFailure)
    #expect(!pinAfterFailure)
    #expect(!cachePolicyAfterFailure)
    var output: UInt8 = 0
    let readAfterFailure = withUnsafeMutableBytes(of: &output) {
      space.read(parent, offset: 0, into: $0)
    }
    let writeAfterFailure = withUnsafeBytes(of: &byte) {
      space.write(parent, offset: 0, from: $0)
    }
    #expect(!readAfterFailure)
    #expect(!writeAfterFailure)

    visits = 0
    revocations = 0
    let repeated = space.failResidentFrameForUncorrectableError(
      before.frame,
      revokeTranslations: { _, _ in
        revocations += 1
        return true
      },
      visitOwner: { _, _ in visits += 1 })
    #expect(repeated == .alreadyFailed(owners: 2))
    #expect(visits == 0)
    #expect(revocations == 0)
    // Correctable evacuation is not a repair path for the same frame either:
    // once uncorrectable failure owns retirement, nothing copies its bytes.
    let correctableRetry = space.evacuateResidentFrameForRetirement(before.frame) { _, _ in
      revocations += 1
      return true
    }
    #expect(correctableRetry == .notResident)
    #expect(revocations == 0)

    let freeAfterFailure = space.freeOrdinaryPages()
    let parentDestroyed = space.destroy(parent)
    let cloneDestroyed = space.destroy(clone)
    #expect(parentDestroyed)
    #expect(cloneDestroyed)
    // Destroying the last reference does not resurrect the retired frame as
    // free memory. Every later allocation must come from another frame.
    let freeAfterDestroy = space.freeOrdinaryPages()
    #expect(freeAfterDestroy == freeAfterFailure)
    var allocated: [MemoryObjectHandle] = []
    while space.freeOrdinaryPages() != 0 {
      guard let object = space.create(kind: .anonymous, pages: 1),
        space.commit(object, pageRange: 0..<1)
      else { break }
      allocated.append(object)
    }
    #expect(!allocated.isEmpty)
    for object in allocated {
      let allocatedIdentity = space.backingIdentity(of: object, page: 0)
      #expect(allocatedIdentity?.frame != before.frame)
    }
  }
}

@Test func uncorrectableMemoryErrorRevocationRefusalLeavesBackingLive() {
  withMemorySpace(objectCount: 3, pageCapacity: 1, pageSlots: 6, reserveCount: 1) { space in
    guard let object = space.create(kind: .anonymous, pages: 1) else {
      Issue.record("memory-error refusal object")
      return
    }
    var byte: UInt8 = 44
    let refusalWrite = withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) }
    #expect(refusalWrite)
    guard let before = space.backingIdentity(of: object, page: 0) else {
      Issue.record("memory-error refusal identity")
      return
    }
    var visited = 0
    let result = space.failResidentFrameForUncorrectableError(
      before.frame,
      revokeTranslations: { _, _ in false },
      visitOwner: { _, _ in visited += 1 })
    #expect(result == .revocationRefused)
    #expect(visited == 1)
    let retiredAfterRefusal = space.healthRetiredFrames()
    let identityAfterRefusal = space.backingIdentity(of: object, page: 0)
    let translationAfterRefusal = space.translationFrame(object, page: 0)
    #expect(retiredAfterRefusal == 0)
    #expect(identityAfterRefusal == before)
    #expect(translationAfterRefusal?.location == .frame(before.frame))
  }
}

@Test func uncorrectableMemoryErrorRetiresEveryCloneOwnerAtScale() {
  withMemorySpace(objectCount: 80, pageCapacity: 1, pageSlots: 16, reserveCount: 1) { space in
    guard let parent = space.create(kind: .anonymous, pages: 1) else {
      Issue.record("scale memory-error parent")
      return
    }
    var byte: UInt8 = 0xc3
    let written = withUnsafeBytes(of: &byte) { space.write(parent, offset: 0, from: $0) }
    #expect(written)
    var clones: [MemoryObjectHandle] = []
    for _ in 0..<64 {
      guard let clone = space.clone(parent) else {
        Issue.record("scale memory-error clone")
        return
      }
      clones.append(clone)
    }
    guard let backing = space.backingIdentity(of: parent, page: 0) else {
      Issue.record("scale memory-error backing")
      return
    }
    var visited = 0
    var revoked = 0
    let result = space.failResidentFrameForUncorrectableError(
      backing.frame,
      revokeTranslations: { _, pages in
        if pages.count == 1 { revoked += 1 }
        return true
      },
      visitOwner: { _, _ in visited += 1 })
    let ownerCount = clones.count + 1
    #expect(result == .failed(owners: ownerCount))
    #expect(visited == ownerCount)
    #expect(revoked == ownerCount)
    let parentAfter = space.backingIdentity(of: parent, page: 0)
    let lastCloneAfter = space.backingIdentity(of: clones[clones.count - 1], page: 0)
    let retired = space.healthRetiredFrames()
    #expect(parentAfter == nil)
    #expect(lastCloneAfter == nil)
    #expect(retired == 1)
  }
}

@Test func uncorrectableMemoryErrorKeepsPinnedTeardownExact() {
  withMemorySpace(objectCount: 2, pageCapacity: 1, pageSlots: 6, reserveCount: 1) { space in
    guard let object = space.create(kind: .anonymous, pages: 1) else {
      Issue.record("pinned memory-error object")
      return
    }
    var byte: UInt8 = 0x91
    let written = withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) }
    #expect(written)
    guard let backing = space.backingIdentity(of: object, page: 0) else {
      Issue.record("pinned memory-error backing")
      return
    }
    let pinnedBeforeFailure = space.pin(object, pageRange: 0..<1)
    #expect(pinnedBeforeFailure)
    let result = space.failResidentFrameForUncorrectableError(
      backing.frame, revokeTranslations: { _, _ in true }, visitOwner: { _, _ in })
    #expect(result == .failed(owners: 1))
    // Failure is not a license to lose pin ownership. The pin can be torn
    // down exactly once, while a new device pin is refused because no device
    // may be promised failed bytes.
    let unpinned = space.unpin(object, pageRange: 0..<1)
    let repinned = space.pin(object, pageRange: 0..<1)
    #expect(unpinned)
    #expect(!repinned)
    let destroyed = space.destroy(object)
    #expect(destroyed)
  }
}

@Test func uncorrectableMemoryErrorLeavesAPermanentContiguousReserveHole() {
  withMemorySpace(objectCount: 8, pageCapacity: 1, pageSlots: 12, reserveCount: 4) { space in
    guard let object = space.create(kind: .contiguous, pages: 1),
      let base = space.info(object)?.physicalBase
    else {
      Issue.record("contiguous memory-error object")
      return
    }
    let frame = Int(base / 4096)
    var byte: UInt8 = 0x44
    let written = withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) }
    #expect(written)
    let result = space.failResidentFrameForUncorrectableError(
      frame, revokeTranslations: { _, _ in true }, visitOwner: { _, _ in })
    #expect(result == .failed(owners: 1))
    let destroyed = space.destroy(object)
    #expect(destroyed)

    // The hole splits the four-frame reserve wherever it stands. No later
    // contiguous allocation may span or reuse the retired frame, even though
    // enough individual reserve frames remain.
    let whole = space.create(kind: .contiguous, pages: 4)
    #expect(whole == nil)
    var bases: [UInt64] = []
    for _ in 0..<3 {
      guard let reused = space.create(kind: .contiguous, pages: 1),
        let reusedBase = space.info(reused)?.physicalBase
      else { break }
      bases.append(reusedBase)
    }
    #expect(bases.count == 3)
    for reusedBase in bases { #expect(reusedBase != base) }
  }
}

@Test func uncorrectableMemoryErrorBreaksContainingLargePageReservation() {
  withMemorySpace(objectCount: 20, pageCapacity: 2, pageSlots: 16, reserveCount: 0) { space in
    guard let object = space.create(kind: .anonymous, pages: 2) else {
      Issue.record("reservation memory-error object")
      return
    }
    var byte: UInt8 = 0x27
    let written = withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) }
    #expect(written)
    guard let backing = space.backingIdentity(of: object, page: 0) else {
      Issue.record("reservation memory-error backing")
      return
    }
    // A two-page object's first materialization is placed in a transparent
    // large-page reservation when the buddy pool can supply one. Retirement
    // must dismantle that reservation rather than leave a hidden hole in it.
    let result = space.failResidentFrameForUncorrectableError(
      backing.frame, revokeTranslations: { _, _ in true }, visitOwner: { _, _ in })
    #expect(result == .failed(owners: 1))
    let destroyed = space.destroy(object)
    #expect(destroyed)

    var allocated: [MemoryObjectHandle] = []
    while space.freeOrdinaryPages() != 0 {
      guard let replacement = space.create(kind: .anonymous, pages: 1),
        space.commit(replacement, pageRange: 0..<1)
      else { break }
      allocated.append(replacement)
    }
    #expect(!allocated.isEmpty)
    for replacement in allocated {
      let identity = space.backingIdentity(of: replacement, page: 0)
      #expect(identity?.frame != backing.frame)
    }
  }
}

@Test func taggedObjectCopiesRestoreCompressedBackingBeforeValidation() {
  withMemorySpace { space in
    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 4)
    var swapSlots = [SwapSlot](repeating: .init(), count: 1)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    let compressedScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    defer {
      keyMemory.deallocate()
      nonceMemory.deallocate()
      scratchMemory.deallocate()
      compressedScratchMemory.deallocate()
    }
    for index in 0..<32 { keyMemory[index] = UInt8(index &+ 17) }
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
    let frameScratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
    let compressedScratch = UnsafeMutableBufferPointer(start: compressedScratchMemory, count: 4224)
    guard let swapKey = BootSwapKey(key: keyBuffer) else {
      Issue.record("swap key")
      return
    }
    let noSwapInput: SwapFrameSource = { _ in nil }

    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(
            identity: 61, storage: poolStorage, slots: compressedSlotBuffer)
          else {
            Issue.record("compressed pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          guard let object = space.create(kind: .anonymous, pages: 1) else {
            Issue.record("tagged compressed object")
            return
          }
          let initial = [UInt8](repeating: 0x61, count: 16)
          let written = initial.withUnsafeBytes {
            space.write(object, offset: 0, from: $0)
          }
          let tagSet = space.setMemoryTag(object, page: 0, granule: 0, tag: 6)
          #expect(written && tagSet)
          var table = TestTable()
          let compressed = space.compressPage(
            object, page: 0, tagged: true, scratch: frameScratch, pool: &pool, table: &table)
          #expect(compressed)

          var swapImage = [UInt8](repeating: 0, count: 4096)
          let swappedOut = swapImage.withUnsafeMutableBufferPointer { image in
            space.swapOutCompressedPage(
              object, page: 0, ledger: &ledger, key: swapKey, pool: &pool,
              compressedScratch: compressedScratch, swapOutput: { _ in image },
              nonceScratch: nonceScratch)
          }
          #expect(swappedOut)
          #expect(space.pageSwapped(object, page: 0) == true)

          let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 16)
          defer { outputMemory.deallocate() }
          for index in 0..<16 { outputMemory[index] = 0 }
          let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 16)
          let wrongRead = swapImage.withUnsafeBufferPointer { image in
            space.readTagged(
              object, offset: 0, tag: 7, into: output, frameScratch: frameScratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: compressedScratch, nonceScratch: nonceScratch)
          }
          #expect(!wrongRead)
          #expect(outputMemory[0] == 0)
          // Even the failing validation had first restored the encrypted swap
          // backing: cold backing is not mistaken for missing tag state, while
          // the all-or-nothing copy still moved no bytes.
          #expect(space.pageSwapped(object, page: 0) == false)
          #expect(space.pageCompressed(object, page: 0) == false)
          let correctRead = space.readTagged(
            object, offset: 0, tag: 6, into: output, frameScratch: frameScratch,
            compressedPool: &pool, ledger: &ledger, key: swapKey, swapInput: noSwapInput,
            compressedScratch: compressedScratch, nonceScratch: nonceScratch)
          #expect(correctRead)
          #expect(outputMemory[0] == 0x61)

          let recompressed = space.compressPage(
            object, page: 0, tagged: true, scratch: frameScratch, pool: &pool, table: &table)
          #expect(recompressed)
          let replacement = [UInt8](repeating: 0x62, count: 16)
          let wrongWrite = replacement.withUnsafeBytes {
            space.writeTagged(
              object, offset: 0, tag: 7, from: $0, frameScratch: frameScratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey, swapInput: noSwapInput,
              compressedScratch: compressedScratch, nonceScratch: nonceScratch)
          }
          #expect(!wrongWrite)
          #expect(space.pageCompressed(object, page: 0) == false)
          outputMemory[0] = 0
          let afterWrongWrite = space.read(object, offset: 0, into: output)
          #expect(afterWrongWrite && outputMemory[0] == 0x61)
          let correctWrite = replacement.withUnsafeBytes {
            space.writeTagged(
              object, offset: 0, tag: 6, from: $0, frameScratch: frameScratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey, swapInput: noSwapInput,
              compressedScratch: compressedScratch, nonceScratch: nonceScratch)
          }
          outputMemory[0] = 0
          let afterCorrectWrite = space.read(object, offset: 0, into: output)
          #expect(correctWrite && afterCorrectWrite && outputMemory[0] == 0x62)
          let destroyed = space.destroy(object, compressedPool: &pool, swapLedger: &ledger)
          #expect(destroyed)
        }
      }
    }
  }
}
