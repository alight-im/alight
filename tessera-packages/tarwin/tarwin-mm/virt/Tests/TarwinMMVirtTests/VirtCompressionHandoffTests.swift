import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt
import TarwinMMVirtReclaim
import XCTest

private struct VirtCompressionTestTable: MatchTable {
  var entries = [UInt16](repeating: 0, count: 4096)

  mutating func clear() {
    for index in entries.indices { entries[index] = 0 }
  }

  func previous(_ bucket: UInt16) -> UInt16 { entries[Int(bucket)] }

  mutating func record(_ bucket: UInt16, positionPlusOne: UInt16) {
    entries[Int(bucket)] = positionPlusOne
  }
}

private func withVirtCompressionDirector(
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

private func admitCompressionTranslation(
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

private func fillCompressionInput(_ memory: UnsafeMutablePointer<UInt8>, compressible: Bool) {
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

final class VirtCompressionHandoffTests: XCTestCase {
  /// The compression rung over real object memory and the real reverse-index:
  /// a failed compression cancels the drained backing epoch without charging
  /// a coordination refusal, then a thirty-three-consumer fan-out is revoked
  /// in fixed 32-consumer quanta before the frame is compressed and its old
  /// backing epoch closed. The incomplete first quantum reopens admission
  /// rather than stranding users behind a compression the pressure thread may
  /// never finish; a consumer that republishes before the next quantum is
  /// revoked exactly once more.
  func testCompressionRungCancelsFailureAndCompletesAfterBoundedFanoutDrain() {
    var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
    var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
    var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 2)
    var memoryIndex = MemoryObjectSpaceIndex()
    let frameMemory = UnsafeMutableRawPointer.allocate(byteCount: 2 * 4096, alignment: 4096)
    defer { frameMemory.deallocate() }

    objectSlots.withUnsafeMutableBufferPointer { objects in
      entrySlots.withUnsafeMutableBufferPointer { entries in
        pageSlots.withUnsafeMutableBufferPointer { pages in
          let bytes = UnsafeMutableRawBufferPointer(start: frameMemory, count: 2 * 4096)
          guard let space = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
          else { return XCTFail("memory object space") }

          var poolBytes = [UInt8](repeating: 0, count: 4096)
          var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 64)
          var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
          poolBytes.withUnsafeMutableBufferPointer { poolStorage in
            compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
              directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
                guard var pool = CompressedSegment(
                  identity: 7101, storage: poolStorage, slots: compressedSlotBuffer)
                else { return XCTFail("compressed segment") }
                var directory = CompressedPoolDirectory(records: directoryBuffer)
                guard let poolIndex = directory.register(capacity: 4096),
                  let object = space.create(kind: .anonymous, pages: 1)
                else { return XCTFail("compression fixture") }

                let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
                defer {
                  inputMemory.deallocate()
                  scratchMemory.deallocate()
                }
                fillCompressionInput(inputMemory, compressible: false)
                let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
                XCTAssertTrue(space.write(object, offset: 0, from: input))
                for _ in 0..<5 { executeResidentAgingEpoch(space: space) }
                guard let initialBacking = space.backingIdentity(of: object, page: 0)
                else { return XCTFail("initial backing identity") }
                XCTAssertEqual(initialBacking.storage, .residentFrame)
                let initialIdentity = virtBackingIdentity(of: initialBacking, object: object, page: 0)
                let initialKind: VirtBackingKind = initialBacking.exclusive ? .resident : .copyOnWrite

                withVirtCompressionDirector { director in
                  XCTAssertTrue(
                    admitCompressionTranslation(
                      director, identity: initialIdentity, kind: initialKind,
                      consumer: .cpu(addressSpace: 300), virtualAddress: 0x1000))

                  var cursor = VirtTranslationRevocationCursor()
                  var table = VirtCompressionTestTable()
                  var invalidated = 0
                  let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
                  let invalidate: (VirtShareEntry) -> Bool = { _ in
                    invalidated += 1
                    return true
                  }
                  let failedRun = executeVirtPoolCompressionRung(
                    space: space, directory: &directory,
                    coldThreshold: machineColdnessThresholds().cold,
                    pages: 1, frameScratch: scratch, table: &table,
                    withPoolSegment: { index, body in
                      guard index == poolIndex else { return false }
                      body(&pool)
                      return true
                    },
                    director: director, revocationCursor: &cursor,
                    invalidate: invalidate)

                  XCTAssertEqual(failedRun.attempted, 1)
                  XCTAssertEqual(failedRun.compressed, 0)
                  XCTAssertTrue(failedRun.failed)
                  XCTAssertEqual(failedRun.transferFinishRefusals, 0)
                  XCTAssertEqual(invalidated, 1)
                  XCTAssertNotEqual(space.pageCompressed(object, page: 0), true)
                  XCTAssertEqual(director.shares.activeCount(), 0)
                  XCTAssertNil(director.handoffs.snapshot(of: initialIdentity))

                  // The failed compression left the page resident. Replacing
                  // its bytes with compressible contents and aging it cold
                  // again must restart from that same honest backing state.
                  fillCompressionInput(inputMemory, compressible: true)
                  XCTAssertTrue(space.write(object, offset: 0, from: input))
                  for _ in 0..<5 { executeResidentAgingEpoch(space: space) }
                  guard let currentBacking = space.backingIdentity(of: object, page: 0)
                  else { return XCTFail("current backing identity") }
                  let currentIdentity = virtBackingIdentity(of: currentBacking, object: object, page: 0)
                  let currentKind: VirtBackingKind = currentBacking.exclusive ? .resident : .copyOnWrite
                  for index in 0..<33 {
                    XCTAssertTrue(
                      admitCompressionTranslation(
                        director, identity: currentIdentity, kind: currentKind,
                        consumer: .cpu(addressSpace: UInt64(400 + index)),
                        virtualAddress: UInt64(0x20_000 + index * 0x1000)))
                  }

                  let invalidationsBeforeFanout = invalidated
                  let firstQuantum = executeVirtPoolCompressionRung(
                    space: space, directory: &directory,
                    coldThreshold: machineColdnessThresholds().cold,
                    pages: 1, frameScratch: scratch, table: &table,
                    withPoolSegment: { index, body in
                      guard index == poolIndex else { return false }
                      body(&pool)
                      return true
                    },
                    director: director, revocationCursor: &cursor,
                    invalidate: invalidate)
                  XCTAssertEqual(firstQuantum.compressed, 0)
                  XCTAssertTrue(firstQuantum.failed)
                  XCTAssertEqual(firstQuantum.transferFinishRefusals, 0)
                  XCTAssertEqual(invalidated - invalidationsBeforeFanout, 32)
                  XCTAssertEqual(director.handoffs.snapshot(of: currentIdentity)?.consumers, 1)
                  XCTAssertEqual(
                    director.handoffs.snapshot(of: currentIdentity)?.state,
                    .open)
                  XCTAssertNil(director.handoffs.snapshot(of: currentIdentity)?.mutation)
                  XCTAssertNotEqual(space.pageCompressed(object, page: 0), true)

                  // Cancellation reopened the backing epoch. A consumer that
                  // touches the page before the next pressure quantum may
                  // publish again; the next compression attempt owes its
                  // revocation exactly as it owes the one consumer never
                  // invalidated in the first quantum.
                  XCTAssertTrue(
                    admitCompressionTranslation(
                      director, identity: currentIdentity, kind: currentKind,
                      consumer: .cpu(addressSpace: 499), virtualAddress: 0x50_000))

                  let secondQuantum = executeVirtPoolCompressionRung(
                    space: space, directory: &directory,
                    coldThreshold: machineColdnessThresholds().cold,
                    pages: 1, frameScratch: scratch, table: &table,
                    withPoolSegment: { index, body in
                      guard index == poolIndex else { return false }
                      body(&pool)
                      return true
                    },
                    director: director, revocationCursor: &cursor,
                    invalidate: invalidate)
                  XCTAssertEqual(secondQuantum.compressed, 1)
                  XCTAssertFalse(secondQuantum.failed)
                  XCTAssertEqual(secondQuantum.transferFinishRefusals, 0)
                  XCTAssertEqual(invalidated - invalidationsBeforeFanout, 34)
                  XCTAssertEqual(space.pageCompressed(object, page: 0), true)
                  XCTAssertEqual(director.shares.activeCount(), 0)
                  XCTAssertNil(director.handoffs.snapshot(of: currentIdentity))
                  XCTAssertEqual(directory.record(poolIndex)?.pageCount, 1)
                  XCTAssertEqual(directory.record(poolIndex)?.liveBytes, UInt32(pool.usedBytes))
                }
              }
            }
          }
        }
      }
    }
  }
}
