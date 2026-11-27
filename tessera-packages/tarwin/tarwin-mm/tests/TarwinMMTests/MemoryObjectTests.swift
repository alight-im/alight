import TarwinMM
import Testing

private func withMemorySpace(
  objectCount: Int = 6, pageCapacity: Int = 4, pageSlots: Int = 8,
  _ body: (borrowing MemoryObjectSpace) -> Void
) {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount * pageCapacity)
  var pages = [MemoryPageSlot](repeating: MemoryPageSlot(), count: pageSlots)
  var reserveWords = [UInt64](repeating: 0, count: (pageSlots + 63) / 64)
  for page in max(0, pageSlots - 2)..<pageSlots {
    reserveWords[page / 64] |= UInt64(1) << UInt64(page % 64)
  }
  let backing = UnsafeMutableRawPointer.allocate(byteCount: pageSlots * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pages.withUnsafeMutableBufferPointer { pageBuffer in
        reserveWords.withUnsafeBufferPointer { reserve in
          let bytes = UnsafeMutableRawBufferPointer(start: backing, count: pageSlots * 4096)
          guard let space = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pageBuffer, bytes: bytes,
            pageCapacity: pageCapacity, pageSize: 4096, contiguousReserve: reserve)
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
      let ordinarySecond = space.create(kind: .anonymous, pages: 3)
    else {
      Issue.record("ordinary reserve pressure")
      return
    }
    let firstCommitted = space.commit(ordinaryFirst, pageRange: 0..<3)
    let secondCommitted = space.commit(ordinarySecond, pageRange: 0..<3)
    #expect(firstCommitted && secondCommitted)
    guard let ordinaryOverflow = space.create(kind: .anonymous, pages: 1) else {
      Issue.record("ordinary overflow object")
      return
    }
    let overflowCommitted = space.commit(ordinaryOverflow, pageRange: 0..<1)
    let overflowDestroyed = space.destroy(ordinaryOverflow)
    #expect(!overflowCommitted && overflowDestroyed)
    let purposelessPhysical = space.create(kind: .physical, pages: 1, physicalBase: 8192)
    #expect(purposelessPhysical == nil)
    let misusedContiguous = space.create(
      kind: .contiguous, pages: 2, physicalBase: 1 << 20, physicalUse: .mmioRange)
    #expect(misusedContiguous == nil)
    guard let contiguous = space.create(kind: .contiguous, pages: 2, physicalBase: 1 << 20),
      let physical = space.create(
        kind: .physical, pages: 1, physicalBase: 8192, physicalUse: .mmioRange)
    else {
      Issue.record("create kinds")
      return
    }
    let physicalPurpose = space.physicalUse(physical)
    #expect(physicalPurpose == .mmioRange)
    let contiguousClone = space.clone(contiguous)
    #expect(contiguousClone == nil)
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
  }
}
