import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt
import TarwinMMVirtReclaim
import XCTest

private final class VirtFileEvictionPager {
  var nextToken: UInt64 = 1
  var released: [(token: UInt64, dirty: Bool)] = []

  func pin(
    object: UInt64, offset: UInt64, validBytes: UInt64, pageSize: UInt64, write: Bool
  ) -> FilePageLease {
    guard object == 7, !write, pageSize == 4096, offset % 4096 == 0,
      offset + validBytes <= 4096
    else { return FilePageLease(token: 0, physical: 0) }
    let token = nextToken
    nextToken += 1
    return FilePageLease(token: token, physical: 0x20_0000 + token * 4096)
  }

  func unpin(_ token: UInt64, dirty: Bool) {
    released.append((token: token, dirty: dirty))
  }

  func upgrade(_ token: UInt64) -> FilePageLease {
    FilePageLease(token: 0, physical: 0)
  }
}

private func withVirtFileEvictionDirector(
  shareCapacity: Int = 64,
  handoffCapacity: Int = 4,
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

private func admitFileEvictionTranslation(
  _ director: borrowing VirtFaultDirector,
  identity: VirtBackingIdentity,
  lease: VirtPagerLease,
  consumer: VirtConsumer,
  virtualAddress: UInt64
) -> Bool {
  guard let handoff = director.handoffs.openForPublication(
    identity, kind: .fileShared, lease: lease),
    director.handoffs.publish(handoff, write: false),
    director.shares.insert(
      identity, consumer: consumer, virtualAddress: virtualAddress,
      write: false, execute: false) != nil
  else { return false }
  return true
}

/// Real object memory holding one one-page file object whose clean lease was
/// installed through the real object-fault path. The body executes inside the
/// lifetimes of all fixed object, compressed-pool and swap scratch storage.
private func withCleanFileEvictionFixture(
  _ body: (borrowing MemoryObjectSpace, MemoryObjectHandle, VirtFileEvictionPager) -> Void
) {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else { XCTFail("memory object space"); return }
        guard let file = space.create(kind: .file, pages: 1, fileObject: 7, fileSize: 4096)
        else { XCTFail("file object"); return }

        let pager = VirtFileEvictionPager()
        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 2)
        var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 1)
        let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
        let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
        let frameMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
        let compressedMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
        defer {
          keyMemory.deallocate()
          nonceMemory.deallocate()
          frameMemory.deallocate()
          compressedMemory.deallocate()
        }
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
            swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
              guard var pool = CompressedSegment(
                identity: 1601, storage: poolStorage, slots: compressedSlotBuffer)
              else { XCTFail("compressed pool"); return }
              var ledger = SwapLedger(slots: swapSlotBuffer)
              let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
              guard let key = BootSwapKey(key: keyBuffer)
              else { XCTFail("swap key"); return }
              let frameScratch = UnsafeMutableBufferPointer(start: frameMemory, count: 4224)
              let compressedScratch = UnsafeMutableBufferPointer(start: compressedMemory, count: 4224)
              let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
              let pin: FilePagePin = { object, offset, validBytes, pageSize, write in
                pager.pin(
                  object: object, offset: offset, validBytes: validBytes,
                  pageSize: pageSize, write: write)
              }
              let unpin: FilePageUnpin = { token, dirty in pager.unpin(token, dirty: dirty) }
              let upgrade: FilePageUpgrade = { token in pager.upgrade(token) }
              let resolution = space.resolveFault(
                file, page: 0, writable: false, frameScratch: frameScratch,
                compressedPool: &pool, ledger: &ledger, key: key,
                swapInput: { _ in nil }, compressedScratch: compressedScratch,
                nonceScratch: nonceScratch, pinFilePage: pin, unpinFilePage: unpin,
                upgradeFilePage: upgrade)
              guard resolution == .mapReadOnly else {
                XCTFail("file fault did not install a clean lease")
                return
              }
              guard space.cleanFileReclaimCandidateCount() == 1 else {
                XCTFail("clean lease was not indexed for eviction")
                return
              }
              body(space, file, pager)
            }
          }
        }
      }
    }
  }
}

private func evictionLease(_ backing: MemoryBackingIdentity) -> VirtPagerLease {
  VirtPagerLease(
    token: backing.leaseToken, physical: backing.leasePhysical,
    write: backing.leaseWritable, dirty: backing.leaseDirty)
}

final class VirtFileEvictionHandoffTests: XCTestCase {
  /// A published consumer of a clean file lease is revoked before eviction;
  /// the object entry becomes a file hole, the backing epoch closes, and the
  /// pager release happens only after completion has closed that epoch.
  func testFileEvictionRevokesLeaseAndReleasesPagerAfterEpochCompletion() {
    withCleanFileEvictionFixture { space, file, pager in
      guard let backingBefore = space.backingIdentity(of: file, page: 0)
      else { return XCTFail("backing before") }
      XCTAssertEqual(backingBefore.storage, .fileLease)
      let identity = virtBackingIdentity(of: backingBefore, object: file, page: 0)
      let lease = evictionLease(backingBefore)

      withVirtFileEvictionDirector { director in
        XCTAssertTrue(
          admitFileEvictionTranslation(
            director, identity: identity, lease: lease,
            consumer: .cpu(addressSpace: 300), virtualAddress: 0x1000))
        var cursor = VirtTranslationRevocationCursor()
        var invalidated = 0
        let report = executeVirtCleanFileEvictionBatch(
          space: space, pages: 1,
          unpinFilePage: { token, dirty in pager.unpin(token, dirty: dirty) },
          director: director, revocationCursor: &cursor,
          invalidate: { _ in
            invalidated += 1
            return true
          })

        XCTAssertEqual(report.invocations, 1)
        XCTAssertEqual(report.evicted, 1)
        XCTAssertEqual(report.candidatesBefore, 1)
        XCTAssertEqual(report.candidatesAfter, 0)
        XCTAssertFalse(report.blocked)
        XCTAssertEqual(report.revocationNotReady, 0)
        XCTAssertEqual(report.transferRefusals, 0)
        XCTAssertEqual(report.transferFinishRefusals, 0)
        XCTAssertEqual(report.leasesReleased, 1)
        XCTAssertEqual(invalidated, 1)
        XCTAssertEqual(pager.released.count, 1)
        XCTAssertEqual(pager.released.first?.token, backingBefore.leaseToken)
        XCTAssertEqual(pager.released.first?.dirty, false)
        XCTAssertEqual(space.faultBacking(file, page: 0), .file)
        XCTAssertNil(director.handoffs.snapshot(of: identity))
        XCTAssertEqual(director.shares.activeCount(), 0)
      }
    }
  }

  /// A thirty-three-consumer fan-out is too large for one revocation quantum.
  /// The first eviction attempt drains 32, cancels the incomplete transfer
  /// before returning and evicts nothing, so admission is open rather than
  /// stranding the page behind pressure work that may never resume. A newly
  /// republished consumer plus the one never invalidated are both revoked by
  /// the next quantum, which then evicts and releases the lease exactly once.
  func testFileEvictionCancelsIncompleteFanoutAndRetriesFromLiveConsumers() {
    withCleanFileEvictionFixture { space, file, pager in
      guard let backingBefore = space.backingIdentity(of: file, page: 0)
      else { return XCTFail("backing before") }
      let identity = virtBackingIdentity(of: backingBefore, object: file, page: 0)
      let lease = evictionLease(backingBefore)

      withVirtFileEvictionDirector { director in
        for index in 0..<33 {
          XCTAssertTrue(
            admitFileEvictionTranslation(
              director, identity: identity, lease: lease,
              consumer: .cpu(addressSpace: UInt64(500 + index)),
              virtualAddress: UInt64(0x20_000 + index * 0x1000)))
        }
        var cursor = VirtTranslationRevocationCursor()
        var invalidated = 0
        let invalidate: (VirtShareEntry) -> Bool = { _ in
          invalidated += 1
          return true
        }
        let unpin: FilePageUnpin = { token, dirty in pager.unpin(token, dirty: dirty) }

        let firstQuantum = executeVirtCleanFileEvictionBatch(
          space: space, pages: 1, unpinFilePage: unpin,
          director: director, revocationCursor: &cursor, invalidate: invalidate)
        XCTAssertEqual(firstQuantum.invocations, 1)
        XCTAssertEqual(firstQuantum.evicted, 0)
        XCTAssertTrue(firstQuantum.blocked)
        XCTAssertEqual(firstQuantum.revocationNotReady, 1)
        XCTAssertEqual(firstQuantum.incompleteTransferCancellations, 1)
        XCTAssertEqual(firstQuantum.transferRefusals, 0)
        XCTAssertEqual(firstQuantum.transferFinishRefusals, 0)
        XCTAssertEqual(invalidated, 32)
        XCTAssertEqual(director.handoffs.snapshot(of: identity)?.consumers, 1)
        XCTAssertEqual(director.handoffs.snapshot(of: identity)?.state, .open)
        XCTAssertNil(director.handoffs.snapshot(of: identity)?.mutation)
        XCTAssertEqual(space.cleanFileReclaimCandidateCount(), 1)
        XCTAssertTrue(pager.released.isEmpty)

        XCTAssertTrue(
          admitFileEvictionTranslation(
            director, identity: identity, lease: lease,
            consumer: .cpu(addressSpace: 599), virtualAddress: 0x60_000))

        let secondQuantum = executeVirtCleanFileEvictionBatch(
          space: space, pages: 1, unpinFilePage: unpin,
          director: director, revocationCursor: &cursor, invalidate: invalidate)
        XCTAssertEqual(secondQuantum.invocations, 1)
        XCTAssertEqual(secondQuantum.evicted, 1)
        XCTAssertFalse(secondQuantum.blocked)
        XCTAssertEqual(secondQuantum.revocationNotReady, 0)
        XCTAssertEqual(secondQuantum.transferFinishRefusals, 0)
        XCTAssertEqual(secondQuantum.leasesReleased, 1)
        XCTAssertEqual(invalidated, 34)
        XCTAssertEqual(pager.released.count, 1)
        XCTAssertEqual(pager.released.first?.token, backingBefore.leaseToken)
        XCTAssertEqual(space.faultBacking(file, page: 0), .file)
        XCTAssertNil(director.handoffs.snapshot(of: identity))
        XCTAssertEqual(director.shares.activeCount(), 0)
      }
    }
  }
}
