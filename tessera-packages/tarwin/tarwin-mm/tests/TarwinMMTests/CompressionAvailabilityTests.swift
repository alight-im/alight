import TarwinMM
import Testing

// Exact compression-candidate availability (Tarwin section 13.10 rule 3's
// compress rung): the pressure ladder's availability snapshot reads
// `compressionReclaimCandidateCount` in constant time, so the count must be
// exact after every backing, sharing, pin and frozen-state transition, never
// a scan-time approximation. These tests drive the operation matrix of one
// memory object space and assert the count through the public accessor after
// each step.

/// One object space of fixed geometry over caller storage, plus the
/// compressed pool every backing-changing operation is given. Modelled on
/// the compressed-index suite's setup: one page per entry row unless the
/// test sizes objects itself.
private func withCompressionSpace<TestResult>(
  objectCount: Int,
  pagesPerObject: Int = 1,
  _ body: (borrowing MemoryObjectSpace, inout CompressedSegment, UnsafeMutableBufferPointer<UInt8>, inout TestTable) -> TestResult
) -> TestResult? {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount * pagesPerObject)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: objectCount * pagesPerObject + 8)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(
    byteCount: (objectCount * pagesPerObject + 8) * 4096, alignment: 4096)
  defer { backing.deallocate() }
  var result: TestResult?
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(
          start: backing, count: (objectCount * pagesPerObject + 8) * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: pagesPerObject, pageSize: 4096)
        else {
          Issue.record("space")
          return
        }
        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 8)
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
            guard var pool = CompressedSegment(
              identity: 771, storage: poolStorage, slots: slotBuffer)
            else {
              Issue.record("compressed pool")
              return
            }
            let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
            defer { scratchMemory.deallocate() }
            let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
            var table = TestTable()
            result = body(space, &pool, scratch, &table)
          }
        }
      }
    }
  }
  return result
}

private func writeByte(_ space: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, page: Int) -> Bool {
  var byte = UInt8(0xa5)
  return withUnsafeBytes(of: &byte) { space.write(object, offset: page * 4096, from: $0) }
}

/// Write one byte and record a test issue on failure. `#expect` cannot
/// evaluate a call that takes the noncopyable object space as an argument,
/// so writes are proven by control flow rather than inside the macro.
private func requireWrite(
  _ space: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, page: Int
) -> Bool {
  if writeByte(space, object, page: page) { return true }
  Issue.record("write failed")
  return false
}

@Test func compressionCandidateCountTracksResidentBackingExactly() {
  let ran: Void? = withCompressionSpace(objectCount: 8) { space, pool, scratch, table in
    #expect(space.compressionReclaimCandidateCount() == 0)

    // A resident anonymous page is a candidate the moment it exists; holes
    // and never-written objects are not memory and never count.
    guard let first = space.create(kind: .anonymous, pages: 1),
      let second = space.create(kind: .anonymous, pages: 1)
    else {
      Issue.record("create")
      return
    }
    #expect(space.compressionReclaimCandidateCount() == 0)
    guard requireWrite(space, first, page: 0) else { return }
    #expect(space.compressionReclaimCandidateCount() == 1)
    guard requireWrite(space, second, page: 0) else { return }
    #expect(space.compressionReclaimCandidateCount() == 2)

    // Compression takes the page out of the resident class exactly;
    // decompression restores it.
    let compressedPage1 = space.compressPage(first, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
    #expect(compressedPage1)
    #expect(space.compressionReclaimCandidateCount() == 1)
    let decompressedPage = space.decompressPage(first, page: 0, scratch: scratch, pool: &pool)
    #expect(decompressedPage)
    #expect(space.compressionReclaimCandidateCount() == 2)

    // Destruction of a backed object drops its candidates; destruction of a
    // compressed one changes nothing resident.
    let compressedPage2 = space.compressPage(first, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
    #expect(compressedPage2)
    #expect(space.compressionReclaimCandidateCount() == 1)
    let destroyedObject1 = space.destroy(first, compressedPool: &pool)
    #expect(destroyedObject1)
    #expect(space.compressionReclaimCandidateCount() == 1)
    let destroyedObject2 = space.destroy(second, compressedPool: &pool)
    #expect(destroyedObject2)
    #expect(space.compressionReclaimCandidateCount() == 0)
  }
  #expect(ran != nil)
}

@Test func compressionCandidateCountTracksSharingExactly() {
  let ran: Void? = withCompressionSpace(objectCount: 8) { space, pool, scratch, table in
    guard let parent = space.create(kind: .anonymous, pages: 1) else {
      Issue.record("create")
      return
    }
    guard requireWrite(space, parent, page: 0) else { return }
    #expect(space.compressionReclaimCandidateCount() == 1)

    // A copy-on-write clone shares the frame: two references means no
    // private owner, so neither entry is a compression candidate while the
    // sharing lasts.
    guard let clone = space.clone(parent) else {
      Issue.record("clone")
      return
    }
    #expect(space.compressionReclaimCandidateCount() == 0)

    // Writing through the clone copies: the original frame becomes private
    // to the parent again and the copy is a new private frame, so exactly
    // two candidate pages exist afterwards.
    guard requireWrite(space, clone, page: 0) else { return }
    #expect(space.compressionReclaimCandidateCount() == 2)

    // Destroying the clone leaves the parent's private candidate.
    let destroyedObject3 = space.destroy(clone, compressedPool: &pool)
    #expect(destroyedObject3)
    #expect(space.compressionReclaimCandidateCount() == 1)
    let destroyedObject4 = space.destroy(parent, compressedPool: &pool)
    #expect(destroyedObject4)
    #expect(space.compressionReclaimCandidateCount() == 0)
  }
  #expect(ran != nil)
}

@Test func compressionCandidateCountTracksPinsAndFrozenOrderExactly() {
  let ran: Void? = withCompressionSpace(objectCount: 8) { space, pool, scratch, table in
    guard let object = space.create(kind: .anonymous, pages: 1) else {
      Issue.record("create")
      return
    }
    guard requireWrite(space, object, page: 0) else { return }
    #expect(space.compressionReclaimCandidateCount() == 1)

    // A pinned frame is memory in use by a device or copy, never a
    // compression candidate; unpinning restores candidacy exactly.
    let pinned = space.pin(object, pageRange: 0..<1)
    #expect(pinned)
    #expect(space.compressionReclaimCandidateCount() == 0)
    let unpinned = space.unpin(object, pageRange: 0..<1)
    #expect(unpinned)
    #expect(space.compressionReclaimCandidateCount() == 1)

    // Frozen first-in-line pages remain compression candidates: the mark
    // orders them ahead of the age lists without leaving the class.
    let reclaimFirstChanged1 = space.setReclaimFirst(object, pageRange: 0..<1, true)
    #expect(reclaimFirstChanged1 == 1)
    #expect(space.compressionReclaimCandidateCount() == 1)
    let reclaimFirstChanged2 = space.setReclaimFirst(object, pageRange: 0..<1, false)
    #expect(reclaimFirstChanged2 == 1)
    #expect(space.compressionReclaimCandidateCount() == 1)

    // Decommitting the page releases its backing; the hole is no memory and
    // no candidate.
    let decommitted = space.decommit(object, pageRange: 0..<1)
    #expect(decommitted)
    #expect(space.compressionReclaimCandidateCount() == 0)

    // Rewriting the hole materializes a fresh candidate.
    guard requireWrite(space, object, page: 0) else { return }
    #expect(space.compressionReclaimCandidateCount() == 1)
    let destroyedObject5 = space.destroy(object, compressedPool: &pool)
    #expect(destroyedObject5)
    #expect(space.compressionReclaimCandidateCount() == 0)
  }
  #expect(ran != nil)
}
