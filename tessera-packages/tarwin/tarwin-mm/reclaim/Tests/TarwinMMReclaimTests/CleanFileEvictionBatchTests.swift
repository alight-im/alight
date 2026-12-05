import TarwinMM
import TarwinMMReclaim
import Testing

/// A minimal pager oracle for clean-cache eviction. Physical values are only
/// lease identities here; the test never dereferences them. Unpin records let
/// the assertions prove every eviction released exactly one clean lease.
private struct CleanFileBatchPager {
  var nextToken: UInt64 = 1
  var released: [(token: UInt64, dirty: Bool)] = []

  mutating func pin(
    object: UInt64, offset: UInt64, validBytes: UInt64, pageSize: UInt64, write: Bool
  ) -> FilePageLease {
    guard object == 7, !write, pageSize == 4096, offset % 4096 == 0,
      offset + validBytes <= 8192
    else { return FilePageLease(token: 0, physical: 0) }
    let token = nextToken
    nextToken += 1
    return FilePageLease(token: token, physical: 0x20_0000 + token * 4096)
  }

  mutating func unpin(_ token: UInt64, _ dirty: Bool) {
    released.append((token, dirty))
  }

  mutating func upgrade(_ token: UInt64) -> FilePageLease {
    FilePageLease(token: 0, physical: 0)
  }
}

private func withCleanFileBatchSpace(
  _ body: (borrowing MemoryObjectSpace) -> Void
) {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 2)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 4)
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
          index: &memoryIndex, pageCapacity: 2, pageSize: 4096)
        else {
          Issue.record("memory object space setup")
          return
        }
        body(space)
      }
    }
  }
}

/// Populate two clean file-cache leases through real fault resolution, then
/// evict the planned two pages. Every unit is revoked before release, the
/// releases are clean, and the indexed candidate class empties exactly.
@Test func cleanFileEvictionBatchEvictsAssignedPagesInOrder() {
  withCleanFileBatchSpace { space in
    guard let file = space.create(kind: .file, pages: 2, fileObject: 7, fileSize: 8192)
    else {
      Issue.record("file object")
      return
    }
    var pager = CleanFileBatchPager()
    let pin: FilePagePin = { object, offset, validBytes, pageSize, write in
      pager.pin(object: object, offset: offset, validBytes: validBytes, pageSize: pageSize, write: write)
    }
    let unpin: FilePageUnpin = { token, dirty in pager.unpin(token, dirty) }
    let upgrade: FilePageUpgrade = { token in pager.upgrade(token) }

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
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    guard let key = BootSwapKey(key: keyBuffer) else {
      Issue.record("swap key")
      return
    }
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(identity: 141, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("compressed pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let frameScratch = UnsafeMutableBufferPointer(start: frameMemory, count: 4224)
          let compressedScratch = UnsafeMutableBufferPointer(start: compressedMemory, count: 4224)
          let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
          for page in 0..<2 {
            let resolution = space.resolveFault(
              file, page: page, writable: false, frameScratch: frameScratch,
              compressedPool: &pool, ledger: &ledger, key: key,
              swapInput: { _ in nil }, compressedScratch: compressedScratch,
              nonceScratch: nonceScratch, pinFilePage: pin, unpinFilePage: unpin,
              upgradeFilePage: upgrade)
            #expect(resolution == .mapReadOnly)
          }
          #expect(space.cleanFileReclaimCandidateCount() == 2)

          var revoked: [[Int]] = []
          let report = executeCleanFileEvictionBatch(
            space: space, pages: 2, unpinFilePage: unpin
          ) { _, range in
            revoked.append(Array(range))
            return true
          }

          // New candidates enter at the head, so page 1 is first. The batch
          // still evicts the whole assignment and then sees the exact class empty.
          #expect(revoked == [[1], [0]])
          #expect(report.invocations == 2)
          #expect(report.evicted == 2)
          #expect(report.candidatesBefore == 2)
          #expect(report.candidatesAfter == 0)
          #expect(!report.blocked)
          #expect(!report.exhaustedCandidates)
          #expect(!cleanFileEvictionWorkRemains(report, budget: 2))
          #expect(pager.released.count == 2)
          #expect(pager.released.allSatisfy { !$0.dirty })
          #expect(space.faultBacking(file, page: 0) == .file)
          #expect(space.faultBacking(file, page: 1) == .file)
        }
      }
    }
  }
}

/// A refusing revocation is a pass boundary. The batch invokes the mechanism
/// once and reports blocked rather than repeatedly scanning the same rotating
/// clean-candidate list while unrelated memory pressure waits.
@Test func cleanFileEvictionBatchStopsBlockedRatherThanRescanningRefusedCandidates() {
  withCleanFileBatchSpace { space in
    guard let file = space.create(kind: .file, pages: 2, fileObject: 7, fileSize: 8192)
    else {
      Issue.record("file object")
      return
    }
    var pager = CleanFileBatchPager()
    let pin: FilePagePin = { object, offset, validBytes, pageSize, write in
      pager.pin(object: object, offset: offset, validBytes: validBytes, pageSize: pageSize, write: write)
    }
    let unpin: FilePageUnpin = { token, dirty in pager.unpin(token, dirty) }
    let upgrade: FilePageUpgrade = { token in pager.upgrade(token) }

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
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    guard let key = BootSwapKey(key: keyBuffer) else {
      Issue.record("swap key")
      return
    }
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(identity: 142, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("compressed pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let frameScratch = UnsafeMutableBufferPointer(start: frameMemory, count: 4224)
          let compressedScratch = UnsafeMutableBufferPointer(start: compressedMemory, count: 4224)
          let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
          let resolution = space.resolveFault(
            file, page: 0, writable: false, frameScratch: frameScratch,
            compressedPool: &pool, ledger: &ledger, key: key,
            swapInput: { _ in nil }, compressedScratch: compressedScratch,
            nonceScratch: nonceScratch, pinFilePage: pin, unpinFilePage: unpin,
            upgradeFilePage: upgrade)
          #expect(resolution == .mapReadOnly)
          #expect(space.cleanFileReclaimCandidateCount() == 1)

          var revocationCalls = 0
          let report = executeCleanFileEvictionBatch(
            space: space, pages: 4, unpinFilePage: unpin
          ) { _, _ in
            revocationCalls += 1
            return false
          }

          #expect(revocationCalls == 1)
          #expect(report.invocations == 1)
          #expect(report.evicted == 0)
          #expect(report.blocked)
          #expect(!report.exhaustedCandidates)
          #expect(report.candidatesAfter == 1)
          #expect(!cleanFileEvictionWorkRemains(report, budget: 4))
          #expect(pager.released.isEmpty)
          #expect(space.cleanFileReclaimCandidateCount() == 1)
        }
      }
    }
  }
}

/// Once the indexed class is empty the rung reports exhaustion without a
/// mechanism invocation. This keeps the ladder able to fall through to
/// compression rather than treating mere emptiness as a transient refusal.
@Test func cleanFileEvictionBatchReportsEmptyCandidateClassWithoutWork() {
  withCleanFileBatchSpace { space in
    var mechanismCalls = 0
    let report = executeCleanFileEvictionBatch(
      space: space, pages: 3, unpinFilePage: { _, _ in }
    ) { _, _ in
      mechanismCalls += 1
      return true
    }
    #expect(mechanismCalls == 0)
    #expect(report.invocations == 0)
    #expect(report.evicted == 0)
    #expect(report.exhaustedCandidates)
    #expect(!report.blocked)
    #expect(!cleanFileEvictionWorkRemains(report, budget: 3))
  }
}
