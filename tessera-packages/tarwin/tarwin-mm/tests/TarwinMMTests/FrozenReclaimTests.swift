@testable import TarwinMM
import Testing

/// §11.1: "frozen processes use no CPU and are first in line for memory
/// reclamation". A running process holds long-unused pages; a frozen one
/// holds pages it used a moment before it was frozen. Reclamation must take
/// the frozen process's pages first, and stop doing so once it is thawed or
/// its pages are used.
@Test func frozenProcessPagesAreReclaimedBeforeAnyOther() {
  let unrelated = 64
  let objectCount = unrelated + 2
  let pagesPerObject = 4
  let frameCount = objectCount * pagesPerObject
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](
    repeating: MemoryObjectPage(), count: objectCount * pagesPerObject)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: frameCount)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: frameCount * 4096, alignment: 4096)
  defer { backing.deallocate() }

  var compressedBytes = [UInt8](repeating: 0, count: 4 * 4096)
  var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 256)
  var compressedShards = [CompressedSegmentShard](
    repeating: CompressedSegmentShard(), count: 4)
  var compressedPositions = [Int](repeating: 0, count: 4)
  var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 1)
  var keyBytes = [UInt8](repeating: 0, count: 32)
  for i in 0..<32 { keyBytes[i] = UInt8(i &* 7 &+ 3) }
  var nonceBytes = [UInt8](repeating: 0, count: 24)
  var scratchBytes = [UInt8](repeating: 0, count: 4096)
  var frozenMappings = [MappingRecord](repeating: MappingRecord(), count: 4)
  var frozenReservations = [ReservationRecord](repeating: ReservationRecord(), count: 1)
  var runningMappings = [MappingRecord](repeating: MappingRecord(), count: 4)
  var runningReservations = [ReservationRecord](repeating: ReservationRecord(), count: 1)
  var frozenIndex = UserAddressSpaceIndex()
  var runningIndex = UserAddressSpaceIndex()

  objectSlots.withUnsafeMutableBufferPointer { objects in
  entrySlots.withUnsafeMutableBufferPointer { entries in
  pageSlots.withUnsafeMutableBufferPointer { pages in
  compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
  compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
  compressedShards.withUnsafeMutableBufferPointer { shardBuffer in
  compressedPositions.withUnsafeMutableBufferPointer { positionBuffer in
  swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
  keyBytes.withUnsafeMutableBufferPointer { keyBuffer in
  nonceBytes.withUnsafeMutableBufferPointer { nonceScratch in
  scratchBytes.withUnsafeMutableBufferPointer { scratch in
  frozenMappings.withUnsafeMutableBufferPointer { frozenMappingBuffer in
  frozenReservations.withUnsafeMutableBufferPointer { frozenReservationBuffer in
  runningMappings.withUnsafeMutableBufferPointer { runningMappingBuffer in
  runningReservations.withUnsafeMutableBufferPointer { runningReservationBuffer in
    let bytes = UnsafeMutableRawBufferPointer(start: backing, count: frameCount * 4096)
    guard let space = MemoryObjectSpace(
      objects: objects, entries: entries, pages: pages, bytes: bytes,
      index: &memoryIndex, pageCapacity: pagesPerObject, pageSize: 4096),
      var pool = CompressedSegment(
        identity: 11, storage: poolStorage, slots: slotBuffer,
        shards: shardBuffer, shardPositions: positionBuffer),
      let swapKey = BootSwapKey(key: keyBuffer),
      let frozen = UserAddressSpace(
        mappings: frozenMappingBuffer, reservations: frozenReservationBuffer,
        index: &frozenIndex, architecture: .x64, userBits: 47),
      let running = UserAddressSpace(
        mappings: runningMappingBuffer, reservations: runningReservationBuffer,
        index: &runningIndex, architecture: .x64, userBits: 47),
      let runningObject = space.create(kind: .anonymous, pages: pagesPerObject),
      let frozenObject = space.create(kind: .anonymous, pages: pagesPerObject)
    else {
      Issue.record("setup")
      return
    }
    var ledger = SwapLedger(slots: swapSlotBuffer)
    var table = TestTable()
    let noSwapOutput = UnsafeMutableBufferPointer<UInt8>(start: nil, count: 0)

    // Other processes' objects, live and resident but recently used.
    var others: [MemoryObjectHandle] = []
    for i in 0..<unrelated {
      guard let other = space.create(kind: .anonymous, pages: pagesPerObject) else {
        Issue.record("other \(i)")
        return
      }
      others.append(other)
    }

    func fill(_ object: MemoryObjectHandle, _ seed: UInt8) {
      for page in 0..<pagesPerObject {
        var byte = seed &+ UInt8(page)
        let wrote = withUnsafeBytes(of: &byte) {
          space.write(object, offset: page * 4096, from: $0)
        }
        #expect(wrote)
      }
    }
    func compressedPages(_ object: MemoryObjectHandle) -> Int {
      var count = 0
      for page in 0..<pagesPerObject where space.compressedReference(object, page: page) != nil {
        count += 1
      }
      return count
    }
    func step(coldThreshold: UInt8) -> ReclaimMechanism {
      space.reclaimStep(
        compressedPool: &pool, ledger: &ledger, key: swapKey,
        device: .phone, coldThreshold: coldThreshold,
        frameScratch: scratch, compressedScratch: scratch,
        swapOutput: { _ in noSwapOutput }, nonceScratch: nonceScratch, table: &table)
    }

    // The running process's pages go cold; the frozen process and everyone
    // else used theirs just now.
    fill(runningObject, 0x10)
    for _ in 0..<8 { space.ageResidentPages() }
    fill(frozenObject, 0x40)
    for (i, other) in others.enumerated() { fill(other, UInt8(truncatingIfNeeded: i)) }

    let size = UInt64(pagesPerObject * 4096)
    let mappedRunning = running.map(
      space: space, object: runningObject, objectOffset: 0, size: size, fixedBase: nil,
      dynamicBase: UInt64(1) << 40, protection: .readWrite, writeRight: true,
      executeRight: false)
    let mappedFrozen = frozen.map(
      space: space, object: frozenObject, objectOffset: 0, size: size, fixedBase: nil,
      dynamicBase: UInt64(1) << 41, protection: .readWrite, writeRight: true,
      executeRight: false)
    #expect(mappedRunning != nil)
    #expect(mappedFrozen != nil)

    // Before the freeze the cold pages of the running process are the only
    // candidates under the cold threshold.
    #expect(space.compressionCandidate(coldThreshold: 0)?.handle == runningObject)

    #expect(frozen.setFrozen(true, objects: space) == pagesPerObject)
    #expect(memoryIndex.firstInLineCandidateCount == pagesPerObject)
    // Freezing again changes nothing.
    #expect(frozen.setFrozen(true, objects: space) == 0)

    // Selection is from the line itself: one node inspected, whatever else
    // is resident.
    #expect(space.compressionCandidate(coldThreshold: 0)?.handle == frozenObject)
    #expect(memoryIndex.lastCompressionCandidateVisits == 1)

    // Two reclamation steps take two of the frozen process's pages, although
    // they were used more recently than the running process's.
    #expect(step(coldThreshold: 0) == .compress)
    #expect(memoryIndex.lastCompressionCandidateVisits == 1)
    #expect(step(coldThreshold: 0) == .compress)
    #expect(compressedPages(frozenObject) == 2)
    #expect(compressedPages(runningObject) == 0)

    // A page somebody uses leaves the line.
    var remaining: [Int] = []
    for page in 0..<pagesPerObject where space.compressedReference(frozenObject, page: page) == nil {
      remaining.append(page)
    }
    #expect(remaining.count == 2)
    #expect(space.isReclaimFirst(frozenObject, page: remaining[0]) == true)
    #expect(space.noteAccess(frozenObject, page: remaining[0]) == true)
    #expect(space.isReclaimFirst(frozenObject, page: remaining[0]) == false)
    #expect(memoryIndex.firstInLineCandidateCount == 1)

    // Thaw: the last marked page leaves the line, and reclamation goes back
    // to the cold pages of the running process.
    #expect(frozen.setFrozen(false, objects: space) == 1)
    #expect(memoryIndex.firstInLineCandidateCount == 0)
    #expect(step(coldThreshold: 0) == .compress)
    #expect(compressedPages(frozenObject) == 2)
    #expect(compressedPages(runningObject) == 1)

    // A page that comes back by decompression is an ordinary, recently used
    // page: it is not in the line of a process that is no longer frozen.
    var readBack = UInt8(0)
    var compressedPage = -1
    for page in 0..<pagesPerObject where space.compressedReference(frozenObject, page: page) != nil {
      compressedPage = page
      break
    }
    let decompressed = space.decompressPage(
      frozenObject, page: compressedPage, scratch: scratch, pool: &pool)
    #expect(decompressed)
    let read = withUnsafeMutableBytes(of: &readBack) {
      space.read(frozenObject, offset: compressedPage * 4096, into: $0)
    }
    #expect(read)
    #expect(readBack == 0x40 &+ UInt8(compressedPage))
    #expect(space.isReclaimFirst(frozenObject, page: compressedPage) == false)
  }}}}}}}}}}}}}}}
}

/// A frame two processes share copy-on-write is not a compression candidate,
/// so freezing one of them does not put it in the line; it joins when the
/// other sharer goes away while the process is still frozen.
@Test func sharedFramesJoinTheLineOnlyWhenTheFrozenProcessOwnsThemAlone() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 2)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 2)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 4)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4 * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096),
          let parent = space.create(kind: .anonymous, pages: 1)
        else {
          Issue.record("setup")
          return
        }
        var byte = UInt8(9)
        let wrote = withUnsafeBytes(of: &byte) { space.write(parent, offset: 0, from: $0) }
        #expect(wrote)
        guard let clone = space.clone(parent) else {
          Issue.record("clone")
          return
        }
        #expect(space.setReclaimFirst(parent, pageRange: 0..<1, true) == 1)
        #expect(memoryIndex.firstInLineCandidateCount == 0)
        #expect(space.compressionCandidate(coldThreshold: 0) == nil)
        let destroyed = space.destroy(clone)
        #expect(destroyed)
        #expect(memoryIndex.firstInLineCandidateCount == 1)
        #expect(space.compressionCandidate(coldThreshold: 0)?.handle == parent)
        // Out-of-range requests change nothing.
        #expect(space.setReclaimFirst(parent, pageRange: 0..<2, false) == 0)
        #expect(memoryIndex.firstInLineCandidateCount == 1)
      }
    }
  }
}
