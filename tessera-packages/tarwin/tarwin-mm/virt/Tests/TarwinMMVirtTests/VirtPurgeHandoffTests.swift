import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt
import TarwinMMVirtReclaim
import XCTest

private struct VirtPurgeTestTable: MatchTable {
  var entries = [UInt16](repeating: 0, count: 4096)

  mutating func clear() {
    for index in entries.indices { entries[index] = 0 }
  }

  func previous(_ bucket: UInt16) -> UInt16 { entries[Int(bucket)] }

  mutating func record(_ bucket: UInt16, positionPlusOne: UInt16) {
    entries[Int(bucket)] = positionPlusOne
  }
}

private func withVirtPurgeDirector(
  shareCapacity: Int = 48,
  handoffCapacity: Int = 8,
  transactionCapacity: Int = 1,
  _ body: (borrowing VirtFaultDirector) -> Void
) {
  var shareRecords = [VirtShareRecord](repeating: VirtShareRecord(), count: shareCapacity)
  var shareState = VirtShareIndexState()
  var handoffRecords = [VirtHandoffRecord](repeating: VirtHandoffRecord(), count: handoffCapacity)
  var handoffState = VirtHandoffIndexState()
  var transactions = [VirtFaultTransactionRecord](
    repeating: VirtFaultTransactionRecord(), count: transactionCapacity)
  var transactionState = VirtFaultTransactionIndexState()
  shareRecords.withUnsafeMutableBufferPointer { shareBuffer in
    handoffRecords.withUnsafeMutableBufferPointer { handoffBuffer in
      transactions.withUnsafeMutableBufferPointer { transactionBuffer in
        let shares = VirtShareIndex(records: shareBuffer, state: &shareState)
        let handoffs = VirtHandoffLedger(records: handoffBuffer, state: &handoffState)
        let director = VirtFaultDirector(
          transactions: transactionBuffer, transactionState: &transactionState,
          shares: shares, handoffs: handoffs)
        body(director)
      }
    }
  }
}

private func admitPurgeTranslation(
  _ director: borrowing VirtFaultDirector,
  identity: VirtBackingIdentity,
  kind: VirtBackingKind,
  consumer: VirtConsumer,
  virtualAddress: UInt64
) -> Bool {
  guard let handoff = director.handoffs.openForPublication(identity, kind: kind, lease: nil),
    director.handoffs.publish(handoff, write: false),
    director.shares.insert(
      identity, consumer: consumer, virtualAddress: virtualAddress,
      write: false, execute: false) != nil
  else { return false }
  return true
}

private func fillPurgeInput(_ memory: UnsafeMutablePointer<UInt8>, compressible: Bool) {
  if compressible {
    for index in 0..<4096 {
      memory[index] = index % 512 == 0 ? UInt8(index / 512) : 0x49
    }
    return
  }
  var state: UInt64 = 0x9e37_79b9_7f4a_7c15
  for index in 0..<4096 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    memory[index] = UInt8(truncatingIfNeeded: state >> 32)
  }
}

/// Real object memory with a compressed pool, pool directory and swap ledger
/// in fixed caller storage, shaped for volatile objects of up to three pages.
/// The body runs inside every buffer's lifetime exactly as the serialized
/// composition does.
private func withVolatilePurgeFixture(
  pageCapacity: Int = 3,
  _ body: (
    borrowing MemoryObjectSpace, inout CompressedSegment, Int,
    inout CompressedPoolDirectory, inout SwapLedger
  ) -> Void
) {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 3)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 3 * pageCapacity)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 6)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 6 * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 6 * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: pageCapacity, pageSize: 4096)
        else { XCTFail("space"); return }

        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 64)
        var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
        var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 4)
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
            directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
              swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
                guard var pool = CompressedSegment(
                  identity: 1501, storage: poolStorage, slots: compressedSlotBuffer)
                else { XCTFail("pool"); return }
                var directory = CompressedPoolDirectory(records: directoryBuffer)
                guard let poolSegment = directory.register(capacity: 4096)
                else { XCTFail("register"); return }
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

/// Run one virt-joined purge batch quantum inside the backing scratch's
/// lifetime. Scratch capacity covers the fixture's largest object exactly.
private func runPurgeQuantum(
  space: borrowing MemoryObjectSpace,
  pages: UInt64,
  pool: inout CompressedSegment,
  poolSegment: Int,
  directory: inout CompressedPoolDirectory,
  ledger: inout SwapLedger,
  director: borrowing VirtFaultDirector,
  cursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> VirtVolatilePurgeBatchReport {
  var scratchSlots = [MemoryBackingIdentity?](repeating: nil, count: 3)
  return scratchSlots.withUnsafeMutableBufferPointer { scratch in
    executeVirtVolatilePurgeBatch(
      space: space, pages: pages, pool: &pool, poolSegment: poolSegment,
      directory: &directory, ledger: &ledger, unpinFilePage: nil,
      backingScratch: scratch, director: director, revocationCursor: &cursor,
      invalidate: invalidate)
  }
}

final class VirtPurgeHandoffTests: XCTestCase {
  /// A volatile object with no translation consumers discards in one quantum:
  /// the ledger admits every backing page's purge transfer already drained,
  /// the object-granular discard runs, each completion closes its backing
  /// epoch exactly, and no coordination storage survives the batch.
  func testPurgeBatchDiscardsConsumerlessVolatileObjectAndClosesEpochs() {
    withVolatilePurgeFixture { space, pool, poolSegment, directory, ledger in
      guard let object = space.create(kind: .anonymous, pages: 1)
      else { return XCTFail("create") }
      var byte: UInt8 = 0x5a
      XCTAssertTrue(withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) })
      XCTAssertTrue(space.markPurgeable(object, volatile: true) == true)
      guard let backingBefore = space.backingIdentity(of: object, page: 0)
      else { return XCTFail("backing before") }
      XCTAssertEqual(backingBefore.storage, .residentFrame)
      let identity = virtBackingIdentity(of: backingBefore, object: object, page: 0)

      withVirtPurgeDirector { director in
        var cursor = VirtTranslationRevocationCursor()
        var invalidated = 0
        let report = runPurgeQuantum(
          space: space, pages: 2, pool: &pool, poolSegment: poolSegment,
          directory: &directory, ledger: &ledger, director: director, cursor: &cursor,
          invalidate: { _ in invalidated += 1; return true })
        XCTAssertEqual(report.objectsAttempted, 1)
        XCTAssertEqual(report.objectsDiscarded, 1)
        XCTAssertEqual(report.pagesDiscarded, 1)
        XCTAssertEqual(report.transferRefusals, 0)
        XCTAssertEqual(report.discardRefusals, 0)
        XCTAssertEqual(report.transferFinishRefusals, 0)
        XCTAssertEqual(report.objectsBlocked, 0)
        XCTAssertFalse(report.blocked)
        XCTAssertTrue(report.exhaustedCandidates)
        XCTAssertEqual(invalidated, 0)
        XCTAssertNil(space.residentReference(object, page: 0))
        XCTAssertNil(director.handoffs.snapshot(of: identity))
        XCTAssertEqual(director.shares.activeCount(), 0)
      }
    }
  }

  /// A pinned volatile head is blocked means, not a reason to scan object
  /// history or starve the rest of the class. The virt-joined quantum cancels
  /// that object's prepared ownership transfer, rotates it through the memory
  /// owner's intrusive volatile list and reclaims the next unpinned object in
  /// the same fixed object budget.
  func testPurgeBatchRotatesPinnedHeadAndDiscardsNextVolatileObject() {
    withVolatilePurgeFixture { space, pool, poolSegment, directory, ledger in
      guard let first = space.create(kind: .anonymous, pages: 1),
        let second = space.create(kind: .anonymous, pages: 1)
      else { return XCTFail("create") }
      var byte: UInt8 = 0x6b
      XCTAssertTrue(withUnsafeBytes(of: &byte) { space.write(first, offset: 0, from: $0) })
      XCTAssertTrue(withUnsafeBytes(of: &byte) { space.write(second, offset: 0, from: $0) })
      XCTAssertTrue(space.markPurgeable(first, volatile: true) == true)
      XCTAssertTrue(space.markPurgeable(second, volatile: true) == true)
      XCTAssertTrue(space.pin(second, pageRange: 0..<1))
      XCTAssertEqual(space.volatileReclaimCandidate(), second)
      guard let pinnedBacking = space.backingIdentity(of: second, page: 0)
      else { return XCTFail("pinned backing") }
      let pinnedIdentity = virtBackingIdentity(of: pinnedBacking, object: second, page: 0)

      withVirtPurgeDirector { director in
        var cursor = VirtTranslationRevocationCursor()
        let report = runPurgeQuantum(
          space: space, pages: 2, pool: &pool, poolSegment: poolSegment,
          directory: &directory, ledger: &ledger, director: director, cursor: &cursor,
          invalidate: { _ in true })
        XCTAssertEqual(report.objectsAttempted, 2)
        XCTAssertEqual(report.discardRefusals, 1)
        XCTAssertEqual(report.objectsDiscarded, 1)
        XCTAssertEqual(report.pagesDiscarded, 1)
        XCTAssertEqual(report.transferRefusals, 0)
        XCTAssertEqual(report.transferFinishRefusals, 0)
        XCTAssertFalse(report.blocked)
        XCTAssertFalse(report.exhaustedCandidates)
        XCTAssertNil(space.residentReference(first, page: 0))
        XCTAssertNotNil(space.residentReference(second, page: 0))
        XCTAssertEqual(space.volatileReclaimCandidate(), second)
        XCTAssertNil(director.handoffs.snapshot(of: pinnedIdentity))
        XCTAssertTrue(space.unpin(second, pageRange: 0..<1))
      }
    }
  }

  /// A thirty-three-consumer fan-out on the object's one resident page is too
  /// large for one revocation quantum: the first batch drains exactly 32
  /// consumers, blocks truthfully, discards nothing and cancels the
  /// opportunistic transfer before returning. Admission is therefore open
  /// again — proven by admitting a replacement consumer — while the completed
  /// revocations remain gone; the second quantum drains the surviving pair,
  /// discards the object and closes the backing epoch.
  func testPurgeBatchDrainsLargeFanoutAcrossBoundedQuantaBeforeDiscard() {
    withVolatilePurgeFixture { space, pool, poolSegment, directory, ledger in
      guard let object = space.create(kind: .anonymous, pages: 1)
      else { return XCTFail("create") }
      var byte: UInt8 = 0x31
      XCTAssertTrue(withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) })
      XCTAssertTrue(space.markPurgeable(object, volatile: true) == true)
      guard let backingBefore = space.backingIdentity(of: object, page: 0)
      else { return XCTFail("backing before") }
      let identity = virtBackingIdentity(of: backingBefore, object: object, page: 0)

      withVirtPurgeDirector { director in
        for index in 0..<33 {
          XCTAssertTrue(
            admitPurgeTranslation(
              director, identity: identity, kind: .resident,
              consumer: .cpu(addressSpace: UInt64(500 + index)),
              virtualAddress: UInt64(0x40_000 + index * 0x1000)))
        }
        var cursor = VirtTranslationRevocationCursor()
        var invalidated = 0
        let invalidate: (VirtShareEntry) -> Bool = { _ in invalidated += 1; return true }

        let firstQuantum = runPurgeQuantum(
          space: space, pages: 1, pool: &pool, poolSegment: poolSegment,
          directory: &directory, ledger: &ledger, director: director, cursor: &cursor,
          invalidate: invalidate)
        XCTAssertEqual(firstQuantum.objectsAttempted, 1)
        XCTAssertEqual(firstQuantum.objectsDiscarded, 0)
        XCTAssertEqual(firstQuantum.pagesDiscarded, 0)
        XCTAssertEqual(firstQuantum.objectsBlocked, 1)
        XCTAssertEqual(firstQuantum.transferRefusals, 0)
        XCTAssertEqual(firstQuantum.transferFinishRefusals, 0)
        XCTAssertEqual(firstQuantum.incompleteTransferCancellations, 1)
        XCTAssertTrue(firstQuantum.blocked)
        XCTAssertEqual(invalidated, 32)
        XCTAssertNotNil(space.residentReference(object, page: 0))
        XCTAssertEqual(director.handoffs.snapshot(of: identity)?.consumers, 1)
        XCTAssertEqual(director.handoffs.snapshot(of: identity)?.state, .open)
        XCTAssertNil(director.handoffs.snapshot(of: identity)?.mutation)
        XCTAssertTrue(
          admitPurgeTranslation(
            director, identity: identity, kind: .resident,
            consumer: .cpu(addressSpace: 999), virtualAddress: 0x80_000))

        let secondQuantum = runPurgeQuantum(
          space: space, pages: 1, pool: &pool, poolSegment: poolSegment,
          directory: &directory, ledger: &ledger, director: director, cursor: &cursor,
          invalidate: invalidate)
        XCTAssertEqual(secondQuantum.objectsAttempted, 1)
        XCTAssertEqual(secondQuantum.objectsDiscarded, 1)
        XCTAssertEqual(secondQuantum.pagesDiscarded, 1)
        XCTAssertEqual(secondQuantum.objectsBlocked, 0)
        XCTAssertEqual(secondQuantum.transferFinishRefusals, 0)
        XCTAssertFalse(secondQuantum.blocked)
        XCTAssertEqual(invalidated, 34)
        XCTAssertNil(space.residentReference(object, page: 0))
        XCTAssertNil(director.handoffs.snapshot(of: identity))
        XCTAssertEqual(director.shares.activeCount(), 0)
      }
    }
  }

  /// Object-granular cancellation is all or nothing: when page zero is
  /// already ready but page one's large fan-out cannot drain, both prepared
  /// transfers reopen before the quantum returns. Leaving page zero closed
  /// would strand live users behind a discard that never ran.
  func testPurgeBatchCancelsEarlierReadyPagesWhenLaterFanoutIsIncomplete() {
    withVolatilePurgeFixture { space, pool, poolSegment, directory, ledger in
      guard let object = space.create(kind: .anonymous, pages: 2)
      else { return XCTFail("create") }
      var byte: UInt8 = 0x71
      XCTAssertTrue(withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) })
      XCTAssertTrue(withUnsafeBytes(of: &byte) { space.write(object, offset: 4096, from: $0) })
      XCTAssertTrue(space.markPurgeable(object, volatile: true) == true)
      guard let backingZero = space.backingIdentity(of: object, page: 0),
        let backingOne = space.backingIdentity(of: object, page: 1)
      else { return XCTFail("backing before") }
      let identityZero = virtBackingIdentity(of: backingZero, object: object, page: 0)
      let identityOne = virtBackingIdentity(of: backingOne, object: object, page: 1)

      withVirtPurgeDirector { director in
        for index in 0..<33 {
          XCTAssertTrue(
            admitPurgeTranslation(
              director, identity: identityOne, kind: .resident,
              consumer: .cpu(addressSpace: UInt64(700 + index)),
              virtualAddress: UInt64(0x50_000 + index * 0x1000)))
        }
        var cursor = VirtTranslationRevocationCursor()
        var invalidated = 0
        let report = runPurgeQuantum(
          space: space, pages: 2, pool: &pool, poolSegment: poolSegment,
          directory: &directory, ledger: &ledger, director: director, cursor: &cursor,
          invalidate: { _ in invalidated += 1; return true })
        XCTAssertEqual(report.objectsAttempted, 1)
        XCTAssertEqual(report.objectsDiscarded, 0)
        XCTAssertEqual(report.objectsBlocked, 1)
        XCTAssertEqual(report.incompleteTransferCancellations, 2)
        XCTAssertEqual(report.transferRefusals, 0)
        XCTAssertEqual(invalidated, 32)
        XCTAssertNotNil(space.residentReference(object, page: 0))
        XCTAssertNotNil(space.residentReference(object, page: 1))
        // Page zero had no surviving consumer or in-flight admission, so
        // cancelling its transfer also closes its unpublished record rather
        // than leaking fixed handoff storage. Page one still has consumers,
        // so its epoch remains open for their future faults.
        XCTAssertNil(director.handoffs.snapshot(of: identityZero))
        XCTAssertEqual(director.handoffs.snapshot(of: identityOne)?.state, .open)
        XCTAssertNil(director.handoffs.snapshot(of: identityOne)?.mutation)
      }
    }
  }

  /// When the memory mechanism refuses discard after full revocation — here
  /// because the volatile object's compressed backing belongs to a different
  /// pool segment than the batch's, exactly the multi-pool production case —
  /// every page transfer is cancelled, the surviving backing epoch closes
  /// unpublished rather than leaking fixed handoff storage, and the backing
  /// remains compressed and exact.
  func testPurgeBatchCancelsTransfersWhenForeignPoolDiscardRefuses() {
    withVolatilePurgeFixture { space, pool, poolSegment, directory, ledger in
      guard let object = space.create(kind: .anonymous, pages: 1)
      else { return XCTFail("create") }
      let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
      let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
      defer {
        inputMemory.deallocate()
        scratchMemory.deallocate()
      }
      fillPurgeInput(inputMemory, compressible: true)
      let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
      XCTAssertTrue(space.write(object, offset: 0, from: input))

      // The object's compressed backing lives in this foreign pool, never in
      // the pool the purge batch carries. The discard mechanism's exact
      // validation then refuses, because retiring storage it cannot decode
      // would lose the bytes rather than reclaim them.
      var foreignBytes = [UInt8](repeating: 0, count: 4096)
      var foreignSlots = [CompressedSlot](repeating: CompressedSlot(), count: 4)
      foreignBytes.withUnsafeMutableBufferPointer { foreignStorage in
        foreignSlots.withUnsafeMutableBufferPointer { foreignSlotBuffer in
          guard var foreignPool = CompressedSegment(
            identity: 1502, storage: foreignStorage, slots: foreignSlotBuffer)
          else { return XCTFail("foreign pool") }
          var table = VirtPurgeTestTable()
          let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
          XCTAssertTrue(
            space.compressPage(
              object, page: 0, tagged: false, scratch: scratch, pool: &foreignPool,
              table: &table))
          XCTAssertTrue(space.markPurgeable(object, volatile: true) == true)
          guard let backingBefore = space.backingIdentity(of: object, page: 0)
          else { return XCTFail("backing before") }
          XCTAssertEqual(backingBefore.storage, .compressedBlock)
          let identity = virtBackingIdentity(of: backingBefore, object: object, page: 0)

          withVirtPurgeDirector { director in
            XCTAssertTrue(
              admitPurgeTranslation(
                director, identity: identity, kind: .compressed,
                consumer: .cpu(addressSpace: 300), virtualAddress: 0x1000))
            var cursor = VirtTranslationRevocationCursor()
            var invalidated = 0
            let report = runPurgeQuantum(
              space: space, pages: 1, pool: &pool, poolSegment: poolSegment,
              directory: &directory, ledger: &ledger, director: director, cursor: &cursor,
              invalidate: { _ in invalidated += 1; return true })
            XCTAssertEqual(report.objectsAttempted, 1)
            XCTAssertEqual(report.objectsDiscarded, 0)
            XCTAssertEqual(report.pagesDiscarded, 0)
            XCTAssertEqual(report.discardRefusals, 1)
            XCTAssertEqual(report.transferRefusals, 0)
            XCTAssertEqual(report.transferFinishRefusals, 0)
            XCTAssertEqual(report.objectsBlocked, 0)
            XCTAssertTrue(report.blocked)
            XCTAssertEqual(invalidated, 1)
            XCTAssertEqual(space.pageCompressed(object, page: 0), true)
            XCTAssertEqual(director.shares.activeCount(), 0)
            XCTAssertNil(director.handoffs.snapshot(of: identity))
          }
        }
      }
    }
  }

  /// One volatile object with mixed backing — a resident page, a compressed
  /// page and an untouched hole — finishes every page edge exactly: both
  /// storage pages drain their consumers in bounded batches, complete and
  /// close their epochs when the discard retires them, while the hole page
  /// provably needs no transfer because no translation can name storage that
  /// does not exist.
  func testPurgeBatchFinishesMixedBackingPerPageExactly() {
    withVolatilePurgeFixture { space, pool, poolSegment, directory, ledger in
      guard let object = space.create(kind: .anonymous, pages: 3)
      else { return XCTFail("create") }
      let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
      let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
      defer {
        inputMemory.deallocate()
        scratchMemory.deallocate()
      }
      fillPurgeInput(inputMemory, compressible: true)
      let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
      XCTAssertTrue(space.write(object, offset: 0, from: input))
      XCTAssertTrue(space.write(object, offset: 4096, from: input))
      var table = VirtPurgeTestTable()
      let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
      let compressed = space.compressPage(
        object, page: 1, tagged: false, scratch: scratch, pool: &pool, table: &table)
      XCTAssertTrue(compressed)
      XCTAssertTrue(space.pageCompressed(object, page: 1) == true)
      XCTAssertTrue(space.markPurgeable(object, volatile: true) == true)

      guard let residentBefore = space.backingIdentity(of: object, page: 0),
        let compressedBefore = space.backingIdentity(of: object, page: 1),
        let holeBefore = space.backingIdentity(of: object, page: 2)
      else { return XCTFail("backing snapshots") }
      XCTAssertEqual(residentBefore.storage, .residentFrame)
      XCTAssertEqual(compressedBefore.storage, .compressedBlock)
      XCTAssertEqual(holeBefore.storage, .demandZero)
      let residentIdentity = virtBackingIdentity(of: residentBefore, object: object, page: 0)
      let compressedIdentity = virtBackingIdentity(of: compressedBefore, object: object, page: 1)

      withVirtPurgeDirector { director in
        XCTAssertTrue(
          admitPurgeTranslation(
            director, identity: residentIdentity, kind: .resident,
            consumer: .cpu(addressSpace: 700), virtualAddress: 0x9000))
        XCTAssertTrue(
          admitPurgeTranslation(
            director, identity: compressedIdentity, kind: .compressed,
            consumer: .cpu(addressSpace: 701), virtualAddress: 0xa000))
        var cursor = VirtTranslationRevocationCursor()
        var invalidated = 0
        let report = runPurgeQuantum(
          space: space, pages: 2, pool: &pool, poolSegment: poolSegment,
          directory: &directory, ledger: &ledger, director: director, cursor: &cursor,
          invalidate: { _ in invalidated += 1; return true })
        XCTAssertEqual(report.objectsAttempted, 1)
        XCTAssertEqual(report.objectsDiscarded, 1)
        // The hole page carries no backing, so exactly the resident and
        // compressed pages count as discarded storage.
        XCTAssertEqual(report.pagesDiscarded, 2)
        XCTAssertEqual(report.transferRefusals, 0)
        XCTAssertEqual(report.transferFinishRefusals, 0)
        XCTAssertEqual(report.objectsBlocked, 0)
        XCTAssertFalse(report.blocked)
        XCTAssertEqual(invalidated, 2)
        XCTAssertNil(space.residentReference(object, page: 0))
        XCTAssertEqual(space.pageCompressed(object, page: 1), false)
        XCTAssertNil(director.handoffs.snapshot(of: residentIdentity))
        XCTAssertNil(director.handoffs.snapshot(of: compressedIdentity))
        XCTAssertEqual(director.shares.activeCount(), 0)
        XCTAssertEqual(directory.totalPages, 0)
      }
    }
  }
}
