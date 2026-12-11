import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt
import TarwinMMVirtReclaim
import XCTest

private struct VirtSwapTestTable: MatchTable {
  var entries = [UInt16](repeating: 0, count: 4096)

  mutating func clear() {
    for index in entries.indices { entries[index] = 0 }
  }

  func previous(_ bucket: UInt16) -> UInt16 { entries[Int(bucket)] }

  mutating func record(_ bucket: UInt16, positionPlusOne: UInt16) {
    entries[Int(bucket)] = positionPlusOne
  }
}

private func withVirtSwapDirector(
  shareCapacity: Int = 48,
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

private func admitSwapTranslation(
  _ director: borrowing VirtFaultDirector,
  identity: VirtBackingIdentity,
  consumer: VirtConsumer,
  virtualAddress: UInt64
) -> Bool {
  guard let handoff = director.handoffs.openForPublication(identity, kind: .compressed, lease: nil),
    director.handoffs.publish(handoff, write: false),
    director.shares.insert(
      identity, consumer: consumer, virtualAddress: virtualAddress,
      write: false, execute: false) != nil
  else { return false }
  return true
}

/// One compressed anonymous page in real object memory, aged cold, with its
/// compressed pool, swap ledger, geometry and scratch storage. The body runs
/// inside every buffer's lifetime exactly as the serialized composition does.
private func withColdCompressedFixture(
  initialPublishedSwapSlots: Int? = nil,
  _ body: (
    borrowing MemoryObjectSpace, inout CompressedSegment, inout SwapLedger,
    MemoryObjectHandle, borrowing BootSwapKey,
    UnsafeMutableBufferPointer<UInt8>, UnsafeMutableBufferPointer<UInt8>
  ) -> Void
) {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 2)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 2)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 2)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 2 * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 2 * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else { XCTFail("space"); return }

        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 4)
        var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 2)
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
            swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
              guard var pool = CompressedSegment(
                identity: 1401, storage: poolStorage, slots: compressedSlotBuffer)
              else { XCTFail("pool"); return }
              var ledger = SwapLedger(
                slots: swapSlotBuffer, publishedSlots: initialPublishedSwapSlots)
              guard let object = space.create(kind: .anonymous, pages: 1)
              else { XCTFail("create"); return }

              let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
              let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
              let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
              let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
              defer {
                inputMemory.deallocate()
                scratchMemory.deallocate()
                keyMemory.deallocate()
                nonceMemory.deallocate()
              }
              for i in 0..<4096 { inputMemory[i] = i % 128 < 100 ? 0x5d : UInt8(i % 241) }
              for i in 0..<32 { keyMemory[i] = UInt8(i &+ 3) }
              let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
              let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
              let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
              guard let key = BootSwapKey(
                key: UnsafeMutableBufferPointer(start: keyMemory, count: 32))
              else { XCTFail("key"); return }

              XCTAssertTrue(space.write(object, offset: 0, from: input))
              var table = VirtSwapTestTable()
              XCTAssertTrue(
                space.compressPage(
                  object, page: 0, tagged: false, scratch: scratch, pool: &pool,
                  table: &table))
              for _ in 0..<6 { pool.ageCompressedBlocks() }
              body(space, &pool, &ledger, object, key, scratch, nonceScratch)
            }
          }
        }
      }
    }
  }
}

final class VirtSwapHandoffTests: XCTestCase {
  /// A compressed page with no translation consumers converts immediately:
  /// the ledger admits the transfer as already drained, the owner-aware
  /// mechanism publishes encrypted ciphertext before retargeting the owner,
  /// and completion closes the compressed backing epoch exactly.
  func testSwapBatchConvertsConsumerlessCompressedBackingAndClosesEpoch() {
    withColdCompressedFixture { space, pool, ledger, object, key, scratch, nonceScratch in
      guard let backingBefore = space.backingIdentity(of: object, page: 0)
      else { return XCTFail("backing before") }
      XCTAssertEqual(backingBefore.storage, .compressedBlock)
      let identity = virtBackingIdentity(of: backingBefore, object: object, page: 0)

      withVirtSwapDirector { director in
        guard let geometry = SwapFileGeometry(stride: 4096, slots: 2, ceiling: 2)
        else { return XCTFail("geometry") }
        var image = [UInt8](repeating: 0, count: 8192)
        var cursor = VirtTranslationRevocationCursor()
        var invalidated = 0
        let report = image.withUnsafeMutableBufferPointer { imageBuffer in
          executeVirtSwapBatch(
            space: space, pool: &pool,
            coldThreshold: machineColdnessThresholds().coldest,
            blocks: swapBatchExecutionLimit(), ledger: &ledger, key: key,
            compressedScratch: scratch,
            swapOutput: { slot in
              swapSlotWriteWindow(backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
            },
            nonceScratch: nonceScratch, director: director,
            revocationCursor: &cursor,
            invalidate: { _ in invalidated += 1; return true })
        }
        XCTAssertEqual(report.base.attempted, 1)
        XCTAssertEqual(report.base.swapped, 1)
        XCTAssertEqual(report.base.failed, 0)
        XCTAssertEqual(report.blocked, 0)
        XCTAssertEqual(report.transferFinishRefusals, 0)
        XCTAssertTrue(report.base.exhaustedCandidates)
        XCTAssertEqual(invalidated, 0)
        XCTAssertEqual(space.pageSwapped(object, page: 0), true)
        XCTAssertNil(director.handoffs.snapshot(of: identity))
        XCTAssertEqual(director.shares.activeCount(), 0)
      }
    }
  }

  /// The conversion entry point is not tied to a whole memory-image swap
  /// file: its publisher edge can commit one ciphertext frame through whatever
  /// backing owns the slot. This test uses the memory-image writer inside the
  /// custom edge so the encrypted bytes remain restorable, while the explicit
  /// commit count proves the backing edge ran exactly once before adoption.
  func testSwapConversionPublishesThroughBackingCommitPortBeforeOwnerAdoption() {
    withColdCompressedFixture { space, pool, ledger, object, key, scratch, nonceScratch in
      guard let backingBefore = space.backingIdentity(of: object, page: 0),
        let compressed = backingBefore.compressed
      else { return XCTFail("compressed backing") }
      let identity = virtBackingIdentity(of: backingBefore, object: object, page: 0)

      withVirtSwapDirector { director in
        guard let geometry = SwapFileGeometry(stride: 4096, slots: 2, ceiling: 2)
        else { return XCTFail("geometry") }
        var image = [UInt8](repeating: 0, count: 8192)
        var cursor = VirtTranslationRevocationCursor()
        var commitCounts: [Int] = []
        let report = image.withUnsafeMutableBufferPointer { imageBuffer in
          let publisher: SwapSlotPublisher = {
            input, logical, tagged, codec, writeLedger, writeKey, writeNonce in
            let slot = swapWriteFrame(
              ledger: &writeLedger, key: writeKey, compressed: input,
              logicalBytes: logical, tagged: tagged, codec: codec,
              swapOutput: { slot in
                swapSlotWriteWindow(
                  backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
              },
              nonceScratch: writeNonce)
            if slot != nil { commitCounts.append(input.count) }
            return slot
          }
          return executeVirtSwapConversion(
            object: object, page: 0, backing: backingBefore,
            space: space, pool: &pool, ledger: &ledger, key: key,
            compressedScratch: scratch, nonceScratch: nonceScratch,
            publisher: publisher,
            director: director, revocationCursor: &cursor,
            invalidate: { _ in true })
        }

        XCTAssertEqual(commitCounts, [Int(compressed.storedBytes)])
        XCTAssertEqual(report.adoption, .adopted(owners: 1))
        XCTAssertTrue(report.converted)
        if case .published(let publication) = report.publicationOutcome {
          XCTAssertEqual(publication.logicalBytes, 4096)
          XCTAssertEqual(publication.tagged, false)
          XCTAssertEqual(ledger.referenceCount(publication.slot), 1)
        } else {
          XCTFail("publication outcome")
        }
        XCTAssertNil(report.abort)
        XCTAssertEqual(space.pageSwapped(object, page: 0), true)
        XCTAssertNil(director.handoffs.snapshot(of: identity))
      }
    }
  }

  /// If publication evidence has already acquired another memory reference,
  /// adoption must fail closed rather than retargeting owners or abandoning a
  /// slot that may now be live backing. The transfer is cancelled and the
  /// compressed source remains intact.
  func testSwapConversionNeverAbortsAlreadyConsumedPublication() {
    withColdCompressedFixture { space, pool, ledger, object, key, scratch, nonceScratch in
      guard let backingBefore = space.backingIdentity(of: object, page: 0)
      else { return XCTFail("compressed backing") }
      let identity = virtBackingIdentity(of: backingBefore, object: object, page: 0)

      withVirtSwapDirector { director in
        guard let geometry = SwapFileGeometry(stride: 4096, slots: 2, ceiling: 2)
        else { return XCTFail("geometry") }
        var image = [UInt8](repeating: 0, count: 8192)
        var cursor = VirtTranslationRevocationCursor()
        let report = image.withUnsafeMutableBufferPointer { imageBuffer in
          let publisher: SwapSlotPublisher = {
            input, logical, tagged, codec, writeLedger, writeKey, writeNonce in
            guard let slot = swapWriteFrame(
              ledger: &writeLedger, key: writeKey, compressed: input,
              logicalBytes: logical, tagged: tagged, codec: codec,
              swapOutput: { slot in
                swapSlotWriteWindow(
                  backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
              },
              nonceScratch: writeNonce)
            else { return nil }
            // Simulate another owner winning the publication before adoption.
            XCTAssertTrue(writeLedger.retainSlot(slot))
            return slot
          }
          return executeVirtSwapConversion(
            object: object, page: 0, backing: backingBefore,
            space: space, pool: &pool, ledger: &ledger, key: key,
            compressedScratch: scratch, nonceScratch: nonceScratch,
            publisher: publisher,
            director: director, revocationCursor: &cursor,
            invalidate: { _ in true })
        }

        XCTAssertEqual(report.adoption, .publicationAlreadyConsumed)
        XCTAssertEqual(report.abort?.leftConsumed, true)
        XCTAssertEqual(report.abort?.abandoned, false)
        XCTAssertEqual(report.transferOutcome, .cancelled)
        XCTAssertFalse(report.converted)
        XCTAssertEqual(space.pageCompressed(object, page: 0), true)
        XCTAssertEqual(space.pageSwapped(object, page: 0), false)
        XCTAssertNil(director.handoffs.snapshot(of: identity))
      }
    }
  }

  /// A thirty-three-consumer fan-out is too large for one revocation quantum:
  /// the first batch drains exactly 32 consumers, blocks truthfully and
  /// converts nothing, then cancels its incomplete transfer so backing
  /// admission reopens. A consumer admitted before the second quantum is not
  /// hidden by the abandoned scan: the fresh transfer revokes it together
  /// with the survivor, converts the block and closes the backing epoch.
  func testSwapBatchCancelsLargeFanoutQuantumAndReopensAdmission() {
    withColdCompressedFixture { space, pool, ledger, object, key, scratch, nonceScratch in
      guard let backingBefore = space.backingIdentity(of: object, page: 0)
      else { return XCTFail("backing before") }
      let identity = virtBackingIdentity(of: backingBefore, object: object, page: 0)

      withVirtSwapDirector { director in
        for index in 0..<33 {
          XCTAssertTrue(
            admitSwapTranslation(
              director, identity: identity,
              consumer: .cpu(addressSpace: UInt64(400 + index)),
              virtualAddress: UInt64(0x20_000 + index * 0x1000)))
        }
        guard let geometry = SwapFileGeometry(stride: 4096, slots: 2, ceiling: 2)
        else { return XCTFail("geometry") }
        var image = [UInt8](repeating: 0, count: 8192)
        var cursor = VirtTranslationRevocationCursor()
        var invalidated = 0
        let invalidate: (VirtShareEntry) -> Bool = { _ in invalidated += 1; return true }

        let firstQuantum = image.withUnsafeMutableBufferPointer { imageBuffer in
          executeVirtSwapBatch(
            space: space, pool: &pool,
            coldThreshold: machineColdnessThresholds().coldest,
            blocks: swapBatchExecutionLimit(), ledger: &ledger, key: key,
            compressedScratch: scratch,
            swapOutput: { slot in
              swapSlotWriteWindow(backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
            },
            nonceScratch: nonceScratch, director: director,
            revocationCursor: &cursor, invalidate: invalidate)
        }
        XCTAssertEqual(firstQuantum.base.attempted, 1)
        XCTAssertEqual(firstQuantum.base.swapped, 0)
        XCTAssertEqual(firstQuantum.base.failed, 0)
        XCTAssertEqual(firstQuantum.blocked, 1)
        XCTAssertEqual(firstQuantum.transferFinishRefusals, 0)
        XCTAssertEqual(firstQuantum.incompleteTransferCancellations, 1)
        XCTAssertEqual(firstQuantum.cancellationRefusals, 0)
        XCTAssertEqual(invalidated, 32)
        XCTAssertEqual(space.pageSwapped(object, page: 0), false)
        XCTAssertEqual(director.handoffs.snapshot(of: identity)?.consumers, 1)
        XCTAssertEqual(director.handoffs.snapshot(of: identity)?.state, .open)
        XCTAssertTrue(
          admitSwapTranslation(
            director, identity: identity, consumer: .cpu(addressSpace: 999),
            virtualAddress: 0x99_000))
        XCTAssertEqual(director.handoffs.snapshot(of: identity)?.consumers, 2)

        let secondQuantum = image.withUnsafeMutableBufferPointer { imageBuffer in
          executeVirtSwapBatch(
            space: space, pool: &pool,
            coldThreshold: machineColdnessThresholds().coldest,
            blocks: swapBatchExecutionLimit(), ledger: &ledger, key: key,
            compressedScratch: scratch,
            swapOutput: { slot in
              swapSlotWriteWindow(backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
            },
            nonceScratch: nonceScratch, director: director,
            revocationCursor: &cursor, invalidate: invalidate)
        }
        XCTAssertEqual(secondQuantum.base.attempted, 1)
        XCTAssertEqual(secondQuantum.base.swapped, 1)
        XCTAssertEqual(secondQuantum.base.failed, 0)
        XCTAssertEqual(secondQuantum.blocked, 0)
        XCTAssertEqual(secondQuantum.transferFinishRefusals, 0)
        XCTAssertEqual(secondQuantum.incompleteTransferCancellations, 0)
        XCTAssertEqual(secondQuantum.cancellationRefusals, 0)
        XCTAssertEqual(invalidated, 34)
        XCTAssertEqual(space.pageSwapped(object, page: 0), true)
        XCTAssertNil(director.handoffs.snapshot(of: identity))
        XCTAssertEqual(director.shares.activeCount(), 0)
      }
    }
  }

  /// When the mechanism refuses conversion after revocation — here because
  /// the swap output sink offers no window — the transfer is cancelled, the
  /// compressed backing epoch reopens or closes unpublished, the page stays
  /// compressed, and no coordination refusal is charged.
  func testSwapBatchCancelsTransferWhenConversionFails() {
    withColdCompressedFixture { space, pool, ledger, object, key, scratch, nonceScratch in
      guard let backingBefore = space.backingIdentity(of: object, page: 0)
      else { return XCTFail("backing before") }
      let identity = virtBackingIdentity(of: backingBefore, object: object, page: 0)

      withVirtSwapDirector { director in
        XCTAssertTrue(
          admitSwapTranslation(
            director, identity: identity,
            consumer: .cpu(addressSpace: 300), virtualAddress: 0x1000))
        var cursor = VirtTranslationRevocationCursor()
        var invalidated = 0
        let report = executeVirtSwapBatch(
          space: space, pool: &pool,
          coldThreshold: machineColdnessThresholds().coldest,
          blocks: swapBatchExecutionLimit(), ledger: &ledger, key: key,
          compressedScratch: scratch,
          swapOutput: { _ in nil },
          nonceScratch: nonceScratch, director: director,
          revocationCursor: &cursor,
          invalidate: { _ in invalidated += 1; return true })
        XCTAssertEqual(report.base.attempted, 1)
        XCTAssertEqual(report.base.swapped, 0)
        XCTAssertEqual(report.base.failed, 1)
        XCTAssertEqual(report.blocked, 0)
        XCTAssertEqual(report.transferFinishRefusals, 0)
        XCTAssertEqual(invalidated, 1)
        XCTAssertEqual(space.pageSwapped(object, page: 0), false)
        XCTAssertEqual(director.shares.activeCount(), 0)
        // Cancellation with no remaining consumers or admissions closes the
        // unpublished epoch rather than leaking fixed handoff storage.
        XCTAssertNil(director.handoffs.snapshot(of: identity))
      }
    }
  }

  /// The victim-rung composition: one cold compressed page in a registered
  /// pool segment is written out through the directory's victim ordering with
  /// the same revocation and ownership edges, and the victim's accounting is
  /// republished to zero live pages after the conversion.
  func testVirtSwapVictimRungConvertsThroughVictimOrdering() {
    withColdCompressedFixture { space, pool, ledger, object, key, scratch, nonceScratch in
      var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
      directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
        var directory = CompressedPoolDirectory(records: directoryBuffer)
        guard let poolIndex = directory.register(capacity: 4096)
        else { return XCTFail("register") }
        let used = pool.usedBytes
        directory.noteStored(
          poolIndex, liveBytes: used < 0 ? 0 : UInt32(min(UInt64(used), UInt64(UInt32.max))),
          pageCount: compressedSegmentPageCount(pool))
        directory.noteColdestAge(poolIndex, age: compressedSegmentColdestAge(pool))

        withVirtSwapDirector { director in
          guard let geometry = SwapFileGeometry(stride: 4096, slots: 2, ceiling: 2)
          else { return XCTFail("geometry") }
          var image = [UInt8](repeating: 0, count: 8192)
          var cursor = VirtTranslationRevocationCursor()
          let report = image.withUnsafeMutableBufferPointer { imageBuffer in
            executeVirtSwapVictimRung(
              space: space, directory: &directory,
              thresholds: machineColdnessThresholds(), pages: 1,
              ledger: &ledger, key: key, compressedScratch: scratch,
              swapOutput: { slot in
                swapSlotWriteWindow(backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
              },
              nonceScratch: nonceScratch,
              withPoolSegment: { index, body in
                guard index == poolIndex else { return false }
                body(&pool)
                return true
              },
              director: director, revocationCursor: &cursor,
              invalidate: { _ in true })
          }
          XCTAssertEqual(report.assigned, 1)
          XCTAssertEqual(report.swapped, 1)
          XCTAssertEqual(report.failed, 0)
          XCTAssertEqual(report.blocked, 0)
          XCTAssertEqual(report.transferFinishRefusals, 0)
          XCTAssertTrue(report.complete)
          XCTAssertEqual(space.pageSwapped(object, page: 0), true)
          XCTAssertEqual(directory.record(poolIndex)?.pageCount, 0)
          XCTAssertEqual(directory.record(poolIndex)?.liveBytes, 0)
        }
      }
    }
  }

  /// Victim-rung evidence preserves a large-fanout blocked quantum exactly:
  /// the first rung revokes one bounded batch, produces nothing without
  /// masquerading as repeated-victim zero progress and cancels the incomplete
  /// transfer before returning; the next serialized rung starts from the
  /// consumers then honestly published and completes the conversion.
  func testVirtSwapVictimRungPropagatesBlockedFanoutEvidence() {
    withColdCompressedFixture { space, pool, ledger, object, key, scratch, nonceScratch in
      guard let backingBefore = space.backingIdentity(of: object, page: 0)
      else { return XCTFail("backing before") }
      let identity = virtBackingIdentity(of: backingBefore, object: object, page: 0)
      var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
      directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
        var directory = CompressedPoolDirectory(records: directoryBuffer)
        guard let poolIndex = directory.register(capacity: 4096)
        else { return XCTFail("register") }
        let used = pool.usedBytes
        directory.noteStored(
          poolIndex, liveBytes: used < 0 ? 0 : UInt32(min(UInt64(used), UInt64(UInt32.max))),
          pageCount: compressedSegmentPageCount(pool))
        directory.noteColdestAge(poolIndex, age: compressedSegmentColdestAge(pool))

        withVirtSwapDirector { director in
          for index in 0..<33 {
            XCTAssertTrue(
              admitSwapTranslation(
                director, identity: identity,
                consumer: .cpu(addressSpace: UInt64(700 + index)),
                virtualAddress: UInt64(0x50_000 + index * 0x1000)))
          }
          guard let geometry = SwapFileGeometry(stride: 4096, slots: 2, ceiling: 2)
          else { return XCTFail("geometry") }
          var image = [UInt8](repeating: 0, count: 8192)
          var cursor = VirtTranslationRevocationCursor()
          var invalidated = 0
          let invalidate: (VirtShareEntry) -> Bool = { _ in invalidated += 1; return true }
          let first = image.withUnsafeMutableBufferPointer { imageBuffer in
            executeVirtSwapVictimRung(
              space: space, directory: &directory,
              thresholds: machineColdnessThresholds(), pages: 2,
              ledger: &ledger, key: key, compressedScratch: scratch,
              swapOutput: { slot in
                swapSlotWriteWindow(backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
              },
              nonceScratch: nonceScratch,
              withPoolSegment: { index, body in
                guard index == poolIndex else { return false }
                body(&pool)
                return true
              },
              director: director, revocationCursor: &cursor, invalidate: invalidate)
          }
          XCTAssertEqual(first.passes, 1)
          XCTAssertEqual(first.attempted, 1)
          XCTAssertEqual(first.swapped, 0)
          XCTAssertEqual(first.blocked, 1)
          XCTAssertEqual(first.transferFinishRefusals, 0)
          XCTAssertEqual(first.incompleteTransferCancellations, 1)
          XCTAssertEqual(first.cancellationRefusals, 0)
          XCTAssertFalse(first.victimRepeated)
          XCTAssertEqual(invalidated, 32)
          XCTAssertEqual(space.pageSwapped(object, page: 0), false)
          XCTAssertEqual(director.handoffs.snapshot(of: identity)?.state, .open)

          let second = image.withUnsafeMutableBufferPointer { imageBuffer in
            executeVirtSwapVictimRung(
              space: space, directory: &directory,
              thresholds: machineColdnessThresholds(), pages: 1,
              ledger: &ledger, key: key, compressedScratch: scratch,
              swapOutput: { slot in
                swapSlotWriteWindow(backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
              },
              nonceScratch: nonceScratch,
              withPoolSegment: { index, body in
                guard index == poolIndex else { return false }
                body(&pool)
                return true
              },
              director: director, revocationCursor: &cursor, invalidate: invalidate)
          }
          XCTAssertEqual(second.passes, 1)
          XCTAssertEqual(second.swapped, 1)
          XCTAssertEqual(second.blocked, 0)
          XCTAssertEqual(second.transferFinishRefusals, 0)
          XCTAssertTrue(second.complete)
          XCTAssertEqual(invalidated, 33)
          XCTAssertEqual(space.pageSwapped(object, page: 0), true)
          XCTAssertNil(director.handoffs.snapshot(of: identity))
        }
      }
    }
  }

  /// The governed virt rung grows the file before committing write-out when
  /// every published slot is occupied, then uses only the newly published
  /// capacity while preserving the same ownership-transfer completion as the
  /// ungoverned virt rung.
  func testGovernedVirtSwapVictimRungExtendsFileBeforeWriteOut() {
    withColdCompressedFixture(initialPublishedSwapSlots: 1) {
      space, pool, ledger, object, key, scratch, nonceScratch in
      var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
      directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
        var directory = CompressedPoolDirectory(records: directoryBuffer)
        guard let poolIndex = directory.register(capacity: 4096)
        else { return XCTFail("register") }
        let used = pool.usedBytes
        directory.noteStored(
          poolIndex, liveBytes: used < 0 ? 0 : UInt32(min(UInt64(used), UInt64(UInt32.max))),
          pageCount: compressedSegmentPageCount(pool))
        directory.noteColdestAge(poolIndex, age: compressedSegmentColdestAge(pool))

        // Fill the one published slot so correct occupancy is no free space.
        // The publication itself is only occupancy evidence here; it is never
        // read back or retired by this fixture.
        XCTAssertNotNil(ledger.publish(
          compressedBytes: 16, logicalBytes: 4096, tagged: false, codec: .lz4Reclaim))
        guard let geometry = SwapFileGeometry(stride: 4096, slots: 1, ceiling: 2),
          var governor = SwapFileGovernor(device: .server, geometry: geometry)
        else { return XCTFail("governor") }

        withVirtSwapDirector { director in
          var image = [UInt8](repeating: 0, count: 8192)
          var cursor = VirtTranslationRevocationCursor()
          var growth: [(slots: UInt64, bytes: UInt64)] = []
          var fileGeometry = geometry
          let report = image.withUnsafeMutableBufferPointer { imageBuffer in
            executeGovernedVirtSwapVictimRung(
              governor: &governor,
              space: space, directory: &directory,
              thresholds: machineColdnessThresholds(), pages: 1,
              ledger: &ledger, key: key, compressedScratch: scratch,
              swapOutput: { slot in
                swapSlotWriteWindow(backing: imageBuffer, geometry: fileGeometry, slot: UInt64(slot))
              },
              nonceScratch: nonceScratch,
              withPoolSegment: { index, body in
                guard index == poolIndex else { return false }
                body(&pool)
                return true
              },
              director: director, revocationCursor: &cursor,
              invalidate: { _ in true },
              extendFile: { slots, bytes in
                growth.append((slots, bytes))
                guard slots == 2 && bytes == 8192 else { return false }
                return fileGeometry.adoptGrowth(to: slots)
              })
          }
          XCTAssertEqual(growth.count, 1)
          guard case .grew(_, from: 1, to: 2) = report.preparation
          else { return XCTFail("expected file growth") }
          XCTAssertEqual(report.freeSlots, 1)
          XCTAssertFalse(report.geometryBlocked)
          XCTAssertEqual(report.rung.swapped, 1)
          XCTAssertEqual(report.rung.failed, 0)
          XCTAssertEqual(report.rung.transferFinishRefusals, 0)
          XCTAssertTrue(report.rung.complete)
          XCTAssertEqual(space.pageSwapped(object, page: 0), true)
          XCTAssertEqual(ledger.publishedSlotCount(), 2)
          XCTAssertEqual(governor.geometry.slots, 2)
        }
      }
    }
  }
}
