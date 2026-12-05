import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt
import TarwinMMVirtReclaim
import XCTest

private struct VirtRecompressionTestTable: MatchTable {
  var entries = [UInt16](repeating: 0, count: 4096)

  mutating func clear() {
    for index in entries.indices { entries[index] = 0 }
  }

  func previous(_ bucket: UInt16) -> UInt16 { entries[Int(bucket)] }

  mutating func record(_ bucket: UInt16, positionPlusOne: UInt16) {
    entries[Int(bucket)] = positionPlusOne
  }
}

private func withVirtRecompressionDirector(
  shareCapacity: Int = 48,
  handoffCapacity: Int = 4,
  _ body: (borrowing VirtFaultDirector) -> Void
) {
  var shareRecords = [VirtShareRecord](repeating: VirtShareRecord(), count: shareCapacity)
  var shareState = VirtShareIndexState()
  var handoffRecords = [VirtHandoffRecord](repeating: VirtHandoffRecord(), count: handoffCapacity)
  var handoffState = VirtHandoffIndexState()
  var transactions = [VirtFaultTransactionRecord](repeating: VirtFaultTransactionRecord(), count: 1)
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

private func admitRecompressionTranslation(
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

final class VirtRecompressionHandoffTests: XCTestCase {
  /// A thirty-three-consumer fan-out cannot be compressed maintenance work's
  /// unbounded critical section. The first quantum revokes thirty-two and
  /// cancels its incomplete transfer without retargeting the object; the
  /// second drains the survivor, retargets the owner to zstd storage and
  /// closes the exact old compressed backing epoch.
  func testRecompressionDrainsFanoutInQuantaThenClosesSourceEpoch() {
    var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
    var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
    var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
    var memoryIndex = MemoryObjectSpaceIndex()
    let backingMemory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { backingMemory.deallocate() }

    objectSlots.withUnsafeMutableBufferPointer { objects in
      entrySlots.withUnsafeMutableBufferPointer { entries in
        pageSlots.withUnsafeMutableBufferPointer { pages in
          let bytes = UnsafeMutableRawBufferPointer(start: backingMemory, count: 4096)
          guard let space = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
          else { return XCTFail("space") }

          var compressedBytes = [UInt8](repeating: 0, count: 4096)
          var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 8)
          compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
            compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
              guard var pool = CompressedSegment(
                identity: 9101, storage: poolStorage, slots: compressedSlotBuffer)
              else { return XCTFail("pool") }
              guard let object = space.create(kind: .anonymous, pages: 1)
              else { return XCTFail("object") }

              let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
              let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
              defer {
                inputMemory.deallocate()
                scratchMemory.deallocate()
              }
              for index in 0..<4096 {
                inputMemory[index] = index % 512 == 0 ? UInt8(index / 512) : 0x5a
              }
              let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
              let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
              XCTAssertTrue(space.write(object, offset: 0, from: input))
              var table = VirtRecompressionTestTable()
              XCTAssertTrue(
                space.compressPage(
                  object, page: 0, tagged: false, scratch: scratch, pool: &pool,
                  table: &table))
              guard let sourceReference = space.compressedReference(object, page: 0),
                let backingBefore = space.backingIdentity(of: object, page: 0)
              else { return XCTFail("compressed source") }
              XCTAssertEqual(pool.codec(sourceReference), .lz4Reclaim)
              for _ in 0..<6 { pool.ageCompressedBlocks() }
              let sourceIdentity = virtBackingIdentity(of: backingBefore, object: object, page: 0)

              withVirtRecompressionDirector { director in
                // A fault admitted against the old compressed epoch but not
                // yet published is exactly the race the transfer completion
                // must invalidate: it may never publish storage whose owning
                // object entry has moved to the replacement generation.
                guard let inflightAdmission = director.handoffs.openForPublication(
                  sourceIdentity, kind: .compressed, lease: nil)
                else { return XCTFail("in-flight admission") }
                for index in 0..<33 {
                  XCTAssertTrue(
                    admitRecompressionTranslation(
                      director, identity: sourceIdentity,
                      consumer: .cpu(addressSpace: UInt64(600 + index)),
                      virtualAddress: UInt64(0x30_000 + index * 0x1000)))
                }

                var cursor = VirtTranslationRevocationCursor()
                var workspace = ZstdWorkspace()
                var invalidated = 0
                let invalidate: (VirtShareEntry) -> Bool = { _ in
                  invalidated += 1
                  return true
                }
                let first = executeVirtObjectRecompressionBatch(
                  space: space, pool: &pool,
                  coldThreshold: machineColdnessThresholds().coldest,
                  blocks: 1, scratch: scratch, table: &table,
                  workspace: &workspace, director: director,
                  revocationCursor: &cursor, invalidate: invalidate)

                XCTAssertEqual(first.base.attempted, 0)
                XCTAssertEqual(first.base.recompressed, 0)
                XCTAssertEqual(first.blocked, 1)
                XCTAssertEqual(first.transferFinishRefusals, 0)
                XCTAssertEqual(invalidated, 32)
                XCTAssertEqual(space.compressedReference(object, page: 0), sourceReference)
                XCTAssertEqual(director.handoffs.snapshot(of: sourceIdentity)?.consumers, 1)
                XCTAssertEqual(director.handoffs.snapshot(of: sourceIdentity)?.state, .open)

                var segmentRecords = [SegmentRecord](repeating: SegmentRecord(), count: 1)
                segmentRecords.withUnsafeMutableBufferPointer { recordBuffer in
                  var directory = CompressedPoolDirectory(records: recordBuffer)
                  guard let poolIndex = directory.register(capacity: 4096)
                  else { return XCTFail("directory") }
                  let usedBytes = pool.usedBytes
                  directory.noteStored(
                    poolIndex, liveBytes: UInt32(max(0, usedBytes)), pageCount: 1)
                  directory.noteColdestAge(poolIndex, age: compressedSegmentColdestAge(pool))
                  directory.noteColdestLZ4Age(
                    poolIndex, age: compressedSegmentColdestLZ4Age(pool))

                  let second = executeVirtRecompressionVictimPass(
                    space: space, directory: &directory,
                    thresholds: machineColdnessThresholds(),
                    blocks: 1, scratch: scratch, table: &table,
                    workspace: &workspace,
                    withPoolSegment: { index, body in
                      guard index == poolIndex else { return false }
                      body(&pool)
                      return true
                    },
                    director: director,
                    revocationCursor: &cursor, invalidate: invalidate)

                  XCTAssertEqual(second.victimsAttempted, 1)
                  XCTAssertEqual(second.attempted, 1)
                  XCTAssertEqual(second.recompressed, 1)
                  XCTAssertEqual(second.failed, 0)
                  XCTAssertEqual(second.blocked, 0)
                  XCTAssertEqual(directory.record(poolIndex)?.coldestLZ4Age, 255)
                  XCTAssertEqual(invalidated, 33)
                }
                guard let replacement = space.compressedReference(object, page: 0)
                else { return XCTFail("replacement") }
                XCTAssertNotEqual(replacement, sourceReference)
                XCTAssertEqual(pool.codec(replacement), .zstdLevel1Background)
                XCTAssertLessThanOrEqual(
                  pool.accessAge(replacement) ?? 255, machineColdnessThresholds().coldest)
                XCTAssertEqual(director.shares.activeCount(), 0)
                XCTAssertNil(director.handoffs.snapshot(of: sourceIdentity))
                XCTAssertFalse(director.handoffs.publish(inflightAdmission, write: false))
              }
            }
          }
        }
      }
    }
  }

  /// A conversion refusal cancels the ready transfer: source backing remains
  /// LZ4 and the unpublished coordination record closes instead of leaking
  /// fixed handoff storage across background maintenance history.
  func testRecompressionFailureCancelsTransferAndLeavesSourceExact() {
    var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
    var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
    var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
    var memoryIndex = MemoryObjectSpaceIndex()
    let backingMemory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { backingMemory.deallocate() }

    objectSlots.withUnsafeMutableBufferPointer { objects in
      entrySlots.withUnsafeMutableBufferPointer { entries in
        pageSlots.withUnsafeMutableBufferPointer { pages in
          let bytes = UnsafeMutableRawBufferPointer(start: backingMemory, count: 4096)
          guard let space = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
          else { return XCTFail("space") }

          var compressedBytes = [UInt8](repeating: 0, count: 4096)
          var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 8)
          compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
            compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
              guard var pool = CompressedSegment(
                identity: 9102, storage: poolStorage, slots: compressedSlotBuffer)
              else { return XCTFail("pool") }
              guard let object = space.create(kind: .anonymous, pages: 1)
              else { return XCTFail("object") }
              let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
              let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
              defer {
                inputMemory.deallocate()
                scratchMemory.deallocate()
              }
              for index in 0..<4096 { inputMemory[index] = 0x4b }
              let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
              let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
              XCTAssertTrue(space.write(object, offset: 0, from: input))
              var table = VirtRecompressionTestTable()
              XCTAssertTrue(
                space.compressPage(
                  object, page: 0, tagged: false, scratch: scratch, pool: &pool,
                  table: &table))
              guard let sourceReference = space.compressedReference(object, page: 0),
                let backingBefore = space.backingIdentity(of: object, page: 0)
              else { return XCTFail("compressed source") }
              for _ in 0..<6 { pool.ageCompressedBlocks() }
              let sourceIdentity = virtBackingIdentity(of: backingBefore, object: object, page: 0)

              withVirtRecompressionDirector { director in
                var cursor = VirtTranslationRevocationCursor()
                var workspace = ZstdWorkspace()
                var badScratchBytes = [UInt8](repeating: 0, count: 32)
                let report = badScratchBytes.withUnsafeMutableBufferPointer { badScratch in
                  executeVirtObjectRecompressionBatch(
                    space: space, pool: &pool,
                    coldThreshold: machineColdnessThresholds().coldest,
                    blocks: 1, scratch: badScratch, table: &table,
                    workspace: &workspace, director: director,
                    revocationCursor: &cursor, invalidate: { _ in true })
                }
                XCTAssertEqual(report.base.attempted, 1)
                XCTAssertEqual(report.base.recompressed, 0)
                XCTAssertEqual(report.base.failed, 1)
                XCTAssertEqual(report.blocked, 0)
                XCTAssertEqual(report.transferFinishRefusals, 0)
                XCTAssertEqual(space.compressedReference(object, page: 0), sourceReference)
                XCTAssertEqual(pool.codec(sourceReference), .lz4Reclaim)
                XCTAssertNil(director.handoffs.snapshot(of: sourceIdentity))
              }
            }
          }
        }
      }
    }
  }

  /// Maintenance scheduling is the missing half of the bounded victim pass:
  /// an aging tick is consumed before victim selection, a full conversion
  /// quantum continues on the next serialized turn without aging again, and
  /// the continuation ends exactly when the victim evidence is exhausted.
  func testRecompressionMaintenanceContinuesAFullQuantumWithoutAnotherAgingEpoch() {
    var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
    var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
    var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
    var memoryIndex = MemoryObjectSpaceIndex()
    let backingMemory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { backingMemory.deallocate() }

    objectSlots.withUnsafeMutableBufferPointer { objects in
      entrySlots.withUnsafeMutableBufferPointer { entries in
        pageSlots.withUnsafeMutableBufferPointer { pages in
          let bytes = UnsafeMutableRawBufferPointer(start: backingMemory, count: 4096)
          guard let space = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
          else { return XCTFail("space") }

          var compressedBytes = [UInt8](repeating: 0, count: 4096)
          var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 8)
          var segmentRecords = [SegmentRecord](repeating: SegmentRecord(), count: 1)
          compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
            compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
              segmentRecords.withUnsafeMutableBufferPointer { recordBuffer in
                guard var pool = CompressedSegment(
                  identity: 9103, storage: poolStorage, slots: compressedSlotBuffer)
                else { return XCTFail("pool") }
                guard let object = space.create(kind: .anonymous, pages: 1)
                else { return XCTFail("object") }

                let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                defer {
                  inputMemory.deallocate()
                  scratchMemory.deallocate()
                }
                for index in 0..<4096 {
                  inputMemory[index] = index % 512 == 0 ? UInt8(index / 512) : 0x36
                }
                let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
                let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
                XCTAssertTrue(space.write(object, offset: 0, from: input))
                var table = VirtRecompressionTestTable()
                XCTAssertTrue(
                  space.compressPage(
                    object, page: 0, tagged: false, scratch: scratch, pool: &pool,
                    table: &table))
                for _ in 0..<6 { pool.ageCompressedBlocks() }

                var directory = CompressedPoolDirectory(records: recordBuffer)
                guard let poolIndex = directory.register(capacity: 4096)
                else { return XCTFail("directory") }
                let accessPool: PoolSegmentAccess = { index, body in
                  guard index == poolIndex else { return false }
                  body(&pool)
                  return true
                }

                withVirtRecompressionDirector { director in
                  var state = VirtRecompressionMaintenanceState()
                  var cursor = VirtTranslationRevocationCursor()
                  var workspace = ZstdWorkspace()
                  state.noteAgingEpoch()
                  XCTAssertTrue(state.workPending)
                  XCTAssertEqual(state.pendingAgingEpochs, 1)

                  let first = executeVirtRecompressionMaintenance(
                    state: &state, space: space, directory: &directory,
                    thresholds: machineColdnessThresholds(), blocks: 1,
                    scratch: scratch, table: &table, workspace: &workspace,
                    withPoolSegment: accessPool, director: director,
                    revocationCursor: &cursor, invalidate: { _ in true })

                  guard let first else { return XCTFail("aging maintenance did not run") }
                  XCTAssertEqual(first.cause, .agingEpoch)
                  XCTAssertEqual(first.aging?.segmentsAged, 1)
                  XCTAssertTrue(first.ranVictimPass)
                  XCTAssertEqual(first.pass.attempted, 1)
                  XCTAssertEqual(first.pass.recompressed, 1)
                  XCTAssertTrue(first.continuationPending)
                  XCTAssertTrue(state.continuationPending)
                  XCTAssertEqual(state.pendingAgingEpochs, 0)
                  guard let replacement = space.compressedReference(object, page: 0),
                    let ageAfterFirst = pool.accessAge(replacement)
                  else { return XCTFail("replacement") }
                  XCTAssertEqual(pool.codec(replacement), .zstdLevel1Background)

                  let second = executeVirtRecompressionMaintenance(
                    state: &state, space: space, directory: &directory,
                    thresholds: machineColdnessThresholds(), blocks: 1,
                    scratch: scratch, table: &table, workspace: &workspace,
                    withPoolSegment: accessPool, director: director,
                    revocationCursor: &cursor, invalidate: { _ in true })

                  guard let second else { return XCTFail("continuation did not run") }
                  XCTAssertEqual(second.cause, .continuation)
                  XCTAssertNil(second.aging)
                  XCTAssertTrue(second.ranVictimPass)
                  XCTAssertEqual(second.pass.attempted, 0)
                  XCTAssertTrue(second.pass.exhaustedVictims)
                  XCTAssertFalse(second.continuationPending)
                  XCTAssertFalse(state.workPending)
                  XCTAssertEqual(pool.accessAge(replacement), ageAfterFirst)

                  XCTAssertNil(
                    executeVirtRecompressionMaintenance(
                      state: &state, space: space, directory: &directory,
                      thresholds: machineColdnessThresholds(), blocks: 1,
                      scratch: scratch, table: &table, workspace: &workspace,
                      withPoolSegment: accessPool, director: director,
                      revocationCursor: &cursor, invalidate: { _ in true }))
                }
              }
            }
          }
        }
      }
    }
  }
}
