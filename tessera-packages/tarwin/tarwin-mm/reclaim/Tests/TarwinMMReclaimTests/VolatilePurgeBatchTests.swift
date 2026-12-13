import TarwinMM
import TarwinMMReclaim
import Testing

private func withVolatileBatchFixture(
  objectCount: Int = 4,
  pageCapacity: Int = 1,
  pageSlotCount: Int = 4,
  _ body: (
    borrowing MemoryObjectSpace, inout CompressedSegment, Int,
    inout CompressedPoolDirectory, inout SwapLedger
  ) -> Void
) {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](
    repeating: MemoryObjectPage(), count: objectCount * pageCapacity)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: pageSlotCount)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: pageSlotCount * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: pageSlotCount * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: pageCapacity, pageSize: 4096)
        else {
          Issue.record("memory object space setup")
          return
        }

        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 64)
        var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
        var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 4)
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
            directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
              swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
                guard var pool = CompressedSegment(
                  identity: 1701, storage: poolStorage, slots: compressedSlotBuffer)
                else {
                  Issue.record("compressed pool")
                  return
                }
                var directory = CompressedPoolDirectory(records: directoryBuffer)
                guard let poolSegment = directory.register(capacity: 4096)
                else {
                  Issue.record("pool registration")
                  return
                }
                var ledger = SwapLedger(slots: swapSlotBuffer)
                body(space, &pool, poolSegment, &directory, &ledger)
              }
            }
          }
        }
      }
    }
  }
}

private func writeVolatilePage(
  _ space: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, byte: UInt8
) -> Bool {
  var value = byte
  return withUnsafeBytes(of: &value) { space.write(object, offset: 0, from: $0) }
}

@Test func volatilePurgeBatchDiscardsIndexedObjectsOnlyUpToTheAssignment() {
  withVolatileBatchFixture { space, pool, poolSegment, directory, ledger in
    guard let first = space.create(kind: .anonymous, pages: 1),
      let second = space.create(kind: .anonymous, pages: 1)
    else {
      Issue.record("create")
      return
    }
    let firstWritten = writeVolatilePage(space, first, byte: 1)
    let secondWritten = writeVolatilePage(space, second, byte: 2)
    #expect(firstWritten)
    #expect(secondWritten)
    #expect(space.markPurgeable(first, volatile: true) == true)
    #expect(space.markPurgeable(second, volatile: true) == true)
    #expect(space.volatileReclaimCandidate() == second)

    var revoked: [(MemoryObjectHandle, [Int])] = []
    let report = executeVolatilePurgeBatch(
      space: space, pages: 1, pool: &pool, poolSegment: poolSegment,
      directory: &directory, ledger: &ledger, unpinFilePage: nil
    ) { handle, range in
      revoked.append((handle, Array(range)))
      return true
    }

    // New volatile candidates enter at the head. One owed page discards exactly
    // the head object; the older object remains resident and volatile.
    #expect(revoked.count == 1)
    #expect(revoked.first?.0 == second)
    #expect(revoked.first?.1 == [0])
    #expect(report.objectsAttempted == 1)
    #expect(report.objectsDiscarded == 1)
    #expect(report.pagesDiscarded == 1)
    #expect(!report.blocked)
    #expect(!report.exhaustedCandidates)
    #expect(volatilePurgeBatchWorkRemains(report, budget: 1))
    #expect(space.residentReference(second, page: 0) == nil)
    #expect(space.residentReference(first, page: 0) != nil)
    #expect(space.volatileReclaimCandidate() == first)
    #expect(space.markPurgeable(second, volatile: false) == false)
    #expect(space.markPurgeable(first, volatile: false) == true)
  }
}

@Test func volatilePurgeStepResultCertifiesOnlyTheDiscardedObjectBoundary() {
  withVolatileBatchFixture(objectCount: 1, pageCapacity: 4, pageSlotCount: 3) {
    space, pool, poolSegment, directory, ledger in
    guard let object = space.create(kind: .anonymous, pages: 3)
    else {
      Issue.record("create")
      return
    }
    for page in 0..<3 {
      var value = UInt8(page + 1)
      let written = withUnsafeBytes(of: &value) {
        space.write(object, offset: page * 4096, from: $0)
      }
      #expect(written)
    }
    #expect(space.markPurgeable(object, volatile: true) == true)

    let report = executeVolatilePurgeBatch(
      space: space, pages: 1, pool: &pool, poolSegment: poolSegment,
      directory: &directory, ledger: &ledger, unpinFilePage: nil
    ) { _, _ in true }
    let production = volatilePurgeStepResult(report, ask: 1)

    // The one-page assignment selected a three-page volatile object. Its
    // whole backing is gone, but only the two pages past that assignment are
    // certified atomic overshoot; they are not mechanism overreporting.
    #expect(report.pagesDiscarded == 3)
    #expect(production == RungStepResult(produced: 3, atomicOvershoot: 2))
  }
}

@Test func volatilePurgeBatchRetiresCompressedBackingAndPublishesExactAccounting() {
  withVolatileBatchFixture { space, pool, poolSegment, directory, ledger in
    guard let object = space.create(kind: .anonymous, pages: 1)
    else {
      Issue.record("create")
      return
    }
    let written = writeVolatilePage(space, object, byte: 0x42)
    #expect(written)

    var scratchBytes = [UInt8](repeating: 0, count: 4096)
    var table = ReclaimTestTable()
    let compressed = scratchBytes.withUnsafeMutableBufferPointer { scratch in
      space.compressPage(
        object, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
    }
    #expect(compressed)
    #expect(space.pageCompressed(object, page: 0) == true)
    #expect(space.markPurgeable(object, volatile: true) == true)
    #expect(
      noteCompressedSegmentAccounting(
        directory: &directory, segmentIndex: poolSegment, segment: pool))
    let observedNoncopyable169 = directory.totalPages == 1
    #expect(observedNoncopyable169)

    let report = executeVolatilePurgeBatch(
      space: space, pages: 1, pool: &pool, poolSegment: poolSegment,
      directory: &directory, ledger: &ledger, unpinFilePage: nil
    ) { _, _ in true }

    // The discard is not only resident-frame reclamation: the compressed copy
    // is retired from the pool and the directory receives absolute post-batch
    // accounting rather than a possibly drifting per-page delta.
    #expect(report.objectsDiscarded == 1)
    #expect(report.pagesDiscarded == 1)
    #expect(report.exhaustedCandidates)
    let observedNoncopyable182 = directory.totalPages == 0
    #expect(observedNoncopyable182)
    let observedNoncopyable183 = directory.totalLiveBytes == 0
    #expect(observedNoncopyable183)
    let observedNoncopyable184 = directory.record(poolSegment)?.pageCount == 0
    #expect(observedNoncopyable184)
    let observedNoncopyable185 = directory.record(poolSegment)?.liveBytes == 0
    #expect(observedNoncopyable185)
    #expect(space.pageCompressed(object, page: 0) == false)
    #expect(space.markPurgeable(object, volatile: false) == false)
  }
}

@Test func volatilePurgeBatchStopsAtARevocationRefusalWithoutDroppingBacking() {
  withVolatileBatchFixture { space, pool, poolSegment, directory, ledger in
    guard let object = space.create(kind: .anonymous, pages: 1)
    else {
      Issue.record("create")
      return
    }
    let written = writeVolatilePage(space, object, byte: 3)
    #expect(written)
    #expect(space.markPurgeable(object, volatile: true) == true)

    var revocationCalls = 0
    let report = executeVolatilePurgeBatch(
      space: space, pages: 4, pool: &pool, poolSegment: poolSegment,
      directory: &directory, ledger: &ledger, unpinFilePage: nil
    ) { _, _ in
      revocationCalls += 1
      return false
    }

    // The same indexed head would be selected again immediately, so the batch
    // reports blocked after one mechanism attempt instead of scanning in place.
    #expect(revocationCalls == 1)
    #expect(report.objectsAttempted == 1)
    #expect(report.objectsDiscarded == 0)
    #expect(report.pagesDiscarded == 0)
    #expect(report.revocationRefusals == 1)
    #expect(report.blocked)
    #expect(!volatilePurgeBatchWorkRemains(report, budget: 4))
    #expect(space.residentReference(object, page: 0) != nil)
    #expect(space.markPurgeable(object, volatile: false) == true)
  }
}

@Test func volatilePurgeBatchReportsAnEmptyIndexedClassWithoutWork() {
  withVolatileBatchFixture { space, pool, poolSegment, directory, ledger in
    guard let object = space.create(kind: .anonymous, pages: 1)
    else {
      Issue.record("create")
      return
    }
    let written = writeVolatilePage(space, object, byte: 4)
    #expect(written)

    var revocationCalls = 0
    let report = executeVolatilePurgeBatch(
      space: space, pages: 4, pool: &pool, poolSegment: poolSegment,
      directory: &directory, ledger: &ledger, unpinFilePage: nil
    ) { _, _ in
      revocationCalls += 1
      return true
    }

    #expect(revocationCalls == 0)
    #expect(report.objectsAttempted == 0)
    #expect(report.pagesDiscarded == 0)
    #expect(report.exhaustedCandidates)
    #expect(!report.blocked)
    #expect(space.residentReference(object, page: 0) != nil)
  }
}

@Test func volatilePurgeBatchRotatesAPinnedHeadWithoutStarvingOtherVolatileObjects() {
  withVolatileBatchFixture { space, pool, poolSegment, directory, ledger in
    guard let first = space.create(kind: .anonymous, pages: 1),
      let second = space.create(kind: .anonymous, pages: 1),
      let third = space.create(kind: .anonymous, pages: 1)
    else {
      Issue.record("create")
      return
    }
    let firstWritten = writeVolatilePage(space, first, byte: 5)
    let secondWritten = writeVolatilePage(space, second, byte: 6)
    let thirdWritten = writeVolatilePage(space, third, byte: 7)
    #expect(firstWritten)
    #expect(secondWritten)
    #expect(thirdWritten)
    #expect(space.markPurgeable(first, volatile: true) == true)
    #expect(space.markPurgeable(second, volatile: true) == true)
    #expect(space.markPurgeable(third, volatile: true) == true)
    let secondPinned = space.pin(second, pageRange: 0..<1)
    let thirdPinned = space.pin(third, pageRange: 0..<1)
    #expect(secondPinned)
    #expect(thirdPinned)
    #expect(space.volatileReclaimCandidate() == third)

    var revocationCalls = 0
    let report = executeVolatilePurgeBatch(
      space: space, pages: 2, pool: &pool, poolSegment: poolSegment,
      directory: &directory, ledger: &ledger, unpinFilePage: nil
    ) { _, _ in
      revocationCalls += 1
      return true
    }

    // The pinned heads are real volatile memory whose means are blocked, but
    // they must not starve the other indexed object. Selection itself is
    // constant time; the batch rotates each refused head through the intrusive
    // tail in the same bounded object quantum. Both pinned objects remain
    // backed while the unpinned object is reclaimed.
    #expect(revocationCalls == 3)
    #expect(report.objectsAttempted == 3)
    #expect(report.objectsDiscarded == 1)
    #expect(report.discardRefusals == 2)
    #expect(!report.blocked)
    #expect(!report.exhaustedCandidates)
    #expect(space.residentReference(first, page: 0) == nil)
    #expect(space.residentReference(second, page: 0) != nil)
    #expect(space.residentReference(third, page: 0) != nil)
    #expect(space.volatileReclaimCandidate() == third)
  }
}

@Test func volatilePurgeBatchObjectQuantumIsBoundedIndependentlyOfThePageAssignment() {
  let objectLimit = Int(volatilePurgeBatchExecutionLimit())
  let objectCount = objectLimit * 4
  withVolatileBatchFixture(objectCount: objectCount, pageCapacity: 1, pageSlotCount: objectCount) {
    space, pool, poolSegment, directory, ledger in
    var objects: [MemoryObjectHandle] = []
    for index in 0..<objectCount {
      guard let object = space.create(kind: .anonymous, pages: 1) else {
        Issue.record("create \(index)")
        return
      }
      let written = writeVolatilePage(space, object, byte: UInt8(truncatingIfNeeded: index))
      #expect(written)
      #expect(space.markPurgeable(object, volatile: true) == true)
      objects.append(object)
    }

    var revocationCalls = 0
    let report = executeVolatilePurgeBatch(
      space: space, pages: UInt64(objectCount * 2), pool: &pool, poolSegment: poolSegment,
      directory: &directory, ledger: &ledger, unpinFilePage: nil
    ) { _, _ in
      revocationCalls += 1
      return true
    }

    // Every object has one page and the assignment asks for more than the
    // whole population, but one quantum still mutates only the fixed object
    // budget. The remaining three quarters of the population are later-pass
    // work, not a scan or mutation tail hidden inside this pass.
    #expect(revocationCalls == Int(volatilePurgeBatchExecutionLimit()))
    #expect(report.objectsAttempted == UInt64(volatilePurgeBatchExecutionLimit()))
    #expect(report.objectsDiscarded == UInt64(volatilePurgeBatchExecutionLimit()))
    #expect(report.pagesDiscarded == UInt64(volatilePurgeBatchExecutionLimit()))
    #expect(!report.blocked)
    #expect(!report.exhaustedCandidates)
    #expect(volatilePurgeBatchWorkRemains(report, budget: UInt64(objectCount * 2)))
    #expect(space.volatileReclaimCandidate() != nil)
    let surviving = objects.prefix(objectCount - objectLimit)
    #expect(surviving.allSatisfy { space.residentReference($0, page: 0) != nil })
  }
}
