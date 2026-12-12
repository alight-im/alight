import KCore
import TRFS
import TRFSKernel
import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt
import TarwinMMVirtReclaim
import XCTest

private func victimTestFrame(_ seed: UInt8) -> [UInt8] {
  var data = [UInt8](repeating: 0, count: 4096)
  for index in data.indices {
    data[index] = index % 128 < 104 ? seed : UInt8(index % 241)
  }
  return data
}

private func victimTestKey(_ seed: UInt8) -> [UInt8] {
  var key = [UInt8](repeating: 0, count: 32)
  for index in key.indices { key[index] = seed &+ UInt8(index * 7) }
  return key
}

private struct VictimRestoreFrame: ByteBuffer {
  var data: [UInt8]

  func byteCount() -> UInt64 { UInt64(data.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { data[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { data[Int(offset)] = value }
}

private func withVictimVirtDirector<Result>(
  shareCapacity: Int = 48,
  handoffCapacity: Int = 4,
  transactionCapacity: Int = 1,
  _ body: (borrowing VirtFaultDirector) -> Result
) -> Result {
  var shareRecords = [VirtShareRecord](repeating: VirtShareRecord(), count: shareCapacity)
  var shareState = VirtShareIndexState()
  var handoffRecords = [VirtHandoffRecord](repeating: VirtHandoffRecord(), count: handoffCapacity)
  var handoffState = VirtHandoffIndexState()
  var transactions = [VirtFaultTransactionRecord](
    repeating: VirtFaultTransactionRecord(), count: transactionCapacity)
  var transactionState = VirtFaultTransactionIndexState()
  return shareRecords.withUnsafeMutableBufferPointer { shareBuffer in
    handoffRecords.withUnsafeMutableBufferPointer { handoffBuffer in
      transactions.withUnsafeMutableBufferPointer { transactionBuffer in
        let shares = VirtShareIndex(records: shareBuffer, state: &shareState)
        let handoffs = VirtHandoffLedger(records: handoffBuffer, state: &handoffState)
        let director = VirtFaultDirector(
          transactions: transactionBuffer, transactionState: &transactionState,
          shares: shares, handoffs: handoffs)
        return body(director)
      }
    }
  }
}

private func admitVictimSwapTranslation(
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

/// Victim-ordered and governed owner-aware write-out over real TRFS reserved
/// sectors. These tests deliberately use no memory-image swap sink: every
/// successful conversion has crossed the sector-backed publication edge.
final class KernelSwapVictimTests: XCTestCase {
  private func openVictimBacking(
    volume: inout TrfsVolume<MemoryDisk>,
    geometry: SwapFileGeometry,
    staging: UnsafeMutableRawBufferPointer
  ) -> KernelTrfsSwapBacking? {
    guard let governor = SwapFileGovernor(device: .laptop, geometry: geometry) else { return nil }
    let name = Array("swap".utf8)
    return name.withUnsafeBytes {
      openKernelTrfsSwapBacking(
        volume: &volume, directory: 1, nameBytes: $0, governor: governor, staging: staging)
    }
  }

  /// Exact victim order and owner atomicity survive the virtual-memory
  /// transfer edge: a thirty-three-consumer fan-out blocks the first pass
  /// after one bounded revocation quantum, writes no TRFS sector and leaves
  /// admission open through cancellation; the next serialized rung revokes
  /// the survivor and a newly admitted consumer before publishing. The colder
  /// segment still drains before the warmer one is touched, a clone-shared
  /// compressed block moves both of its owners to one slot in the same
  /// operation, object memory names the slots rather than any unconsumed
  /// publication evidence, and a swapped frame read back through TRFS
  /// authenticates and decompresses to its original bytes.
  func testVirtVictimWriteOutCancelsFanoutThenConvertsOwnersInOrderThroughTrfsSectors() throws {
    struct Outcome {
      var blockedPass: SwapVictimPassReport
      var report: SwapVictimRungReport
      var invalidations: Int
      var invalidationWriteCounts: [Int]
      var writeCountBefore: Int
      var firstExtentWrites: Int
      var admittedAfterCancellation: Bool
      var handoffClosed: Bool
      var swappedA: Int
      var swappedB: Int
      var cloneSharedSlot: Bool
      var directoryAPages: UInt32?
      var directoryTotalPages: UInt64
      var activeSlots: Int
      var restored: [UInt8]?
      var restoreOutcome: SwapRestoreOutcome?
      var destroyed: Int
      var extentWrites: Int
    }
    struct Execution {
      var blockedPass: SwapVictimPassReport
      var report: SwapVictimRungReport
      var invalidations: Int
      var invalidationWriteCounts: [Int]
      var writeCountBefore: Int
      var firstExtentWrites: Int
      var admittedAfterCancellation: Bool
      var handoffClosed: Bool
      var restored: [UInt8]?
      var restoreOutcome: SwapRestoreOutcome?
    }

    let disk = MemoryDisk(blocks: 256)
    let volumeScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    let frameMemory = UnsafeMutableRawPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
    let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    defer {
      volumeScratch.deallocate()
      staging.deallocate()
      frameMemory.deallocate()
      scratchMemory.deallocate()
      keyMemory.deallocate()
      nonceMemory.deallocate()
    }
    var volume = TrfsVolume(media: disk, scratch: volumeScratch)!
    XCTAssertTrue(volume.formatBlank())
    let geometry = try XCTUnwrap(SwapFileGeometry(stride: 4096, slots: 4, ceiling: 4))
    let backing = try XCTUnwrap(openVictimBacking(volume: &volume, geometry: geometry, staging: staging))

    var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 8)
    var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 8)
    var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 8)
    var memoryIndex = MemoryObjectSpaceIndex()
    var poolBytesA = [UInt8](repeating: 0, count: 4096)
    var poolBytesB = [UInt8](repeating: 0, count: 4096)
    var compressedSlotsA = [CompressedSlot](repeating: CompressedSlot(), count: 4)
    var compressedSlotsB = [CompressedSlot](repeating: CompressedSlot(), count: 4)
    var tableEntries = [UInt16](repeating: 0, count: 4096)
    var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 4)
    var ledgerSlots = [SwapSlot](repeating: SwapSlot(), count: 4)

    let outcome = objectSlots.withUnsafeMutableBufferPointer { objects in
      entrySlots.withUnsafeMutableBufferPointer { entries in
        pageSlots.withUnsafeMutableBufferPointer { pages -> Outcome? in
          let bytes = UnsafeMutableRawBufferPointer(start: frameMemory, count: 8 * 4096)
          guard let space = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
          else { return nil }

          return poolBytesA.withUnsafeMutableBufferPointer { storageA in
            poolBytesB.withUnsafeMutableBufferPointer { storageB in
              compressedSlotsA.withUnsafeMutableBufferPointer { compressedA in
                compressedSlotsB.withUnsafeMutableBufferPointer { compressedB in
                  tableEntries.withUnsafeMutableBufferPointer { tableStorage in
                    directorySlots.withUnsafeMutableBufferPointer { directoryRecords in
                      ledgerSlots.withUnsafeMutableBufferPointer { ledgerStorage -> Outcome? in
                        guard var poolA = CompressedSegment(
                          identity: 12_101, storage: storageA, slots: compressedA),
                          var poolB = CompressedSegment(
                            identity: 12_102, storage: storageB, slots: compressedB),
                          var table = PageMatchTable(tableStorage)
                        else { return nil }

                        let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
                        var objectsA: [MemoryObjectHandle] = []
                        var objectsB: [MemoryObjectHandle] = []
                        for index in 0..<2 {
                          guard let object = space.create(kind: .anonymous, pages: 1) else { return nil }
                          let input = victimTestFrame(UInt8(0x40 + index))
                          guard input.withUnsafeBytes({ space.write(object, offset: 0, from: $0) }),
                            space.compressPage(
                              object, page: 0, tagged: false, scratch: scratch,
                              pool: &poolA, table: &table)
                          else { return nil }
                          objectsA.append(object)
                        }
                        for index in 0..<2 {
                          guard let object = space.create(kind: .anonymous, pages: 1) else { return nil }
                          let input = victimTestFrame(UInt8(0x60 + index))
                          guard input.withUnsafeBytes({ space.write(object, offset: 0, from: $0) }),
                            space.compressPage(
                              object, page: 0, tagged: false, scratch: scratch,
                              pool: &poolB, table: &table)
                          else { return nil }
                          objectsB.append(object)
                        }
                        var ledger = SwapLedger(slots: ledgerStorage, publishedSlots: 4)
                        guard let firstA = objectsA.first,
                          let cloneA = space.clone(
                            firstA, compressedPool: &poolA, swapLedger: &ledger)
                        else { return nil }
                        objectsA.append(cloneA)
                        for _ in 0..<7 { poolA.ageCompressedBlocks() }
                        for _ in 0..<6 { poolB.ageCompressedBlocks() }

                        var directory = CompressedPoolDirectory(records: directoryRecords)
                        guard let indexA = directory.register(capacity: 4096),
                          let indexB = directory.register(capacity: 4096)
                        else { return nil }
                        directory.noteStored(
                          indexA, liveBytes: UInt32(poolA.usedBytes),
                          pageCount: compressedSegmentPageCount(poolA))
                        directory.noteColdestAge(indexA, age: compressedSegmentColdestAge(poolA))
                        directory.noteStored(
                          indexB, liveBytes: UInt32(poolB.usedBytes),
                          pageCount: compressedSegmentPageCount(poolB))
                        directory.noteColdestAge(indexB, age: compressedSegmentColdestAge(poolB))

                        var keyBytes = victimTestKey(17)
                        let writesBefore = disk.writes
                        let execution: Execution? = keyBytes.withUnsafeMutableBufferPointer { keyBuffer in
                          guard let key = BootSwapKey(key: keyBuffer) else { return nil }
                          let nonce = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
                          guard let object = objectsA.first,
                            let backingBefore = space.backingIdentity(of: object, page: 0)
                          else { return nil }
                          let transferIdentity = virtBackingIdentity(
                            of: backingBefore, object: object, page: 0)
                          return withVictimVirtDirector { director -> Execution? in
                            for index in 0..<33 {
                              guard admitVictimSwapTranslation(
                                director, identity: transferIdentity,
                                consumer: .cpu(addressSpace: UInt64(500 + index)),
                                virtualAddress: UInt64(0x50_000 + index * 0x1000))
                              else { return nil }
                            }
                            var cursor = VirtTranslationRevocationCursor()
                            var invalidations = 0
                            var invalidationWriteCounts: [Int] = []
                            let invalidate: (VirtShareEntry) -> Bool = { _ in
                              invalidations += 1
                              invalidationWriteCounts.append(disk.writes)
                              return true
                            }
                            let firstWritesBefore = disk.writes
                            let blockedPass = executeVirtKernelTrfsSwapVictimPass(
                              space: space, directory: &directory,
                              thresholds: machineColdnessThresholds(), blocks: 3,
                              volume: volume, store: backing.store,
                              withPoolSegment: { victim, body in
                                if victim == indexA {
                                  body(&poolA)
                                  return true
                                }
                                if victim == indexB {
                                  body(&poolB)
                                  return true
                                }
                                return false
                              },
                              ledger: &ledger, key: key,
                              compressedScratch: scratch, nonceScratch: nonce,
                              director: director, revocationCursor: &cursor,
                              invalidate: invalidate)
                            let firstExtentWrites = disk.writes - firstWritesBefore
                            let admittedAfterCancellation = admitVictimSwapTranslation(
                              director, identity: transferIdentity,
                              consumer: .cpu(addressSpace: 999),
                              virtualAddress: 0x99_000)

                            let report = executeVirtKernelTrfsSwapVictimRung(
                              space: space, directory: &directory,
                              thresholds: machineColdnessThresholds(), pages: 3,
                              volume: volume, store: backing.store,
                              withPoolSegment: { victim, body in
                                if victim == indexA {
                                  body(&poolA)
                                  return true
                                }
                                if victim == indexB {
                                  body(&poolB)
                                  return true
                                }
                                return false
                              },
                              ledger: &ledger, key: key,
                              compressedScratch: scratch, nonceScratch: nonce,
                              director: director, revocationCursor: &cursor,
                              invalidate: invalidate)

                            guard let identity = space.backingIdentity(of: object, page: 0),
                              identity.swapSlot >= 0
                            else {
                              return Execution(
                                blockedPass: blockedPass, report: report,
                                invalidations: invalidations,
                                invalidationWriteCounts: invalidationWriteCounts,
                                writeCountBefore: firstWritesBefore,
                                firstExtentWrites: firstExtentWrites,
                                admittedAfterCancellation: admittedAfterCancellation,
                                handoffClosed: director.handoffs.snapshot(of: transferIdentity) == nil,
                                restored: nil, restoreOutcome: nil)
                            }
                            var output = [UInt8](repeating: 0, count: 4096)
                            var frame = VictimRestoreFrame(data: output)
                            let restore = restoreKernelTrfsSwapFrame(
                              volume: volume, store: backing.store, ledger: ledger, key: key,
                              slot: identity.swapSlot,
                              compressedScratch: scratch, logicalOutput: &frame,
                              nonceScratch: nonce)
                            output = frame.data
                            return Execution(
                              blockedPass: blockedPass, report: report,
                              invalidations: invalidations,
                              invalidationWriteCounts: invalidationWriteCounts,
                              writeCountBefore: firstWritesBefore,
                              firstExtentWrites: firstExtentWrites,
                              admittedAfterCancellation: admittedAfterCancellation,
                              handoffClosed: director.handoffs.snapshot(of: transferIdentity) == nil,
                              restored: output, restoreOutcome: restore)
                          }
                        }
                        guard let execution else { return nil }
                        let report = execution.report
                        let restored = execution.restored
                        let restoreOutcome = execution.restoreOutcome

                        let swappedA = objectsA.filter { space.pageSwapped($0, page: 0) == true }.count
                        let swappedB = objectsB.filter { space.pageSwapped($0, page: 0) == true }.count
                        var cloneSharedSlot = false
                        if let first = objectsA.first, let clone = objectsA.last,
                          let firstIdentity = space.backingIdentity(of: first, page: 0),
                          let cloneIdentity = space.backingIdentity(of: clone, page: 0)
                        {
                          cloneSharedSlot = firstIdentity.swapSlot >= 0
                            && firstIdentity.swapSlot == cloneIdentity.swapSlot
                        }
                        var destroyed = 0
                        for object in objectsA {
                          if space.destroy(object, compressedPool: &poolA, swapLedger: &ledger) {
                            destroyed += 1
                          }
                        }
                        for object in objectsB {
                          if space.destroy(object, compressedPool: &poolB, swapLedger: &ledger) {
                            destroyed += 1
                          }
                        }
                        return Outcome(
                          blockedPass: execution.blockedPass,
                          report: report,
                          invalidations: execution.invalidations,
                          invalidationWriteCounts: execution.invalidationWriteCounts,
                          writeCountBefore: execution.writeCountBefore,
                          firstExtentWrites: execution.firstExtentWrites,
                          admittedAfterCancellation: execution.admittedAfterCancellation,
                          handoffClosed: execution.handoffClosed,
                          swappedA: swappedA,
                          swappedB: swappedB,
                          cloneSharedSlot: cloneSharedSlot,
                          directoryAPages: directory.record(indexA)?.pageCount,
                          directoryTotalPages: directory.totalPages,
                          activeSlots: ledger.activeSlotCount(),
                          restored: restored, restoreOutcome: restoreOutcome,
                          destroyed: destroyed,
                          extentWrites: disk.writes - writesBefore)
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }

    let result = try XCTUnwrap(outcome)
    XCTAssertEqual(result.blockedPass.victimsAttempted, 1)
    XCTAssertEqual(result.blockedPass.attempted, 1)
    XCTAssertEqual(result.blockedPass.swapped, 0)
    XCTAssertEqual(result.blockedPass.failed, 0)
    XCTAssertEqual(result.blockedPass.blocked, 1)
    XCTAssertEqual(result.blockedPass.incompleteTransferCancellations, 1)
    XCTAssertEqual(result.blockedPass.cancellationRefusals, 0)
    XCTAssertEqual(result.firstExtentWrites, 0)
    XCTAssertTrue(result.admittedAfterCancellation)
    XCTAssertEqual(result.report.victimsAttempted, 2)
    XCTAssertEqual(result.report.attempted, 3)
    XCTAssertEqual(result.report.swapped, 3)
    XCTAssertEqual(result.report.failed, 0)
    XCTAssertEqual(result.report.blocked, 0)
    XCTAssertEqual(result.report.transferFinishRefusals, 0)
    XCTAssertEqual(result.report.victimsDrained, 1)
    XCTAssertTrue(result.report.complete)
    XCTAssertFalse(result.report.victimRepeated)
    XCTAssertEqual(result.invalidations, 34)
    XCTAssertEqual(result.invalidationWriteCounts.count, 34)
    XCTAssertTrue(result.invalidationWriteCounts.allSatisfy { $0 == result.writeCountBefore })
    XCTAssertTrue(result.handoffClosed)
    XCTAssertEqual(result.swappedA, 3)
    XCTAssertEqual(result.swappedB, 1)
    XCTAssertTrue(result.cloneSharedSlot)
    XCTAssertEqual(result.directoryAPages, 0)
    XCTAssertEqual(result.directoryTotalPages, 1)
    XCTAssertEqual(result.extentWrites, 3)
    if case .restored(let frame)? = result.restoreOutcome {
      XCTAssertEqual(frame.logicalBytes, 4096)
      XCTAssertEqual(frame.codec, .lz4Reclaim)
    } else {
      XCTFail("the TRFS ciphertext source did not restore the converted owner")
    }
    XCTAssertEqual(result.restored, victimTestFrame(0x40))
    XCTAssertEqual(result.destroyed, 5)
    XCTAssertEqual(result.activeSlots, 0)
  }

  /// Growth is planned before virt-joined conversion and remains inside the
  /// ceiling boot already reserved. Once the initial published window is
  /// full, the TRFS extension proof admits the rest of that fixed extent,
  /// the ledger's publication window moves with the governor, and only then
  /// do victim conversions whose backing transfers are ready consume the
  /// newly published slots.
  func testGovernedVirtRungGrowsIntoReservedCeilingBeforeVictimConversion() throws {
    struct Outcome {
      var initialSwapped: UInt64
      var preparation: SwapFileWritePreparation
      var freeSlots: UInt64
      var rung: SwapVictimRungReport
      var invalidations: Int
      var governorSlots: UInt64
      var publishedSlots: Int
      var swappedObjects: Int
      var destroyed: Int
      var activeSlots: Int
      var extentWrites: Int
    }

    let disk = MemoryDisk(blocks: 512)
    let volumeScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    let frameMemory = UnsafeMutableRawPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
    let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    defer {
      volumeScratch.deallocate()
      staging.deallocate()
      frameMemory.deallocate()
      scratchMemory.deallocate()
      keyMemory.deallocate()
      nonceMemory.deallocate()
    }
    var volume = TrfsVolume(media: disk, scratch: volumeScratch)!
    XCTAssertTrue(volume.formatBlank())
    let geometry = try XCTUnwrap(SwapFileGeometry(stride: 4096, slots: 4, ceiling: 8))
    let backing = try XCTUnwrap(openVictimBacking(volume: &volume, geometry: geometry, staging: staging))
    XCTAssertEqual(backing.store.slots, 8)

    var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 8)
    var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 8)
    var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 8)
    var memoryIndex = MemoryObjectSpaceIndex()
    var poolBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 8)
    var tableEntries = [UInt16](repeating: 0, count: 4096)
    var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 2)
    var ledgerSlots = [SwapSlot](repeating: SwapSlot(), count: 8)

    let outcome = objectSlots.withUnsafeMutableBufferPointer { objects in
      entrySlots.withUnsafeMutableBufferPointer { entries in
        pageSlots.withUnsafeMutableBufferPointer { pages -> Outcome? in
          let bytes = UnsafeMutableRawBufferPointer(start: frameMemory, count: 8 * 4096)
          guard let space = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
          else { return nil }

          return poolBytes.withUnsafeMutableBufferPointer { storage in
            compressedSlots.withUnsafeMutableBufferPointer { compressed in
              tableEntries.withUnsafeMutableBufferPointer { tableStorage in
                directorySlots.withUnsafeMutableBufferPointer { directoryRecords in
                  ledgerSlots.withUnsafeMutableBufferPointer { ledgerStorage -> Outcome? in
                    guard var pool = CompressedSegment(
                      identity: 12_201, storage: storage, slots: compressed),
                      var table = PageMatchTable(tableStorage)
                    else { return nil }
                    let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
                    var objectHandles: [MemoryObjectHandle] = []
                    for index in 0..<6 {
                      guard let object = space.create(kind: .anonymous, pages: 1) else { return nil }
                      let input = victimTestFrame(UInt8(0x70 + index))
                      guard input.withUnsafeBytes({ space.write(object, offset: 0, from: $0) }) else { return nil }
                      guard space.compressPage(
                        object, page: 0, tagged: false, scratch: scratch,
                        pool: &pool, table: &table)
                      else { return nil }
                      objectHandles.append(object)
                    }
                    for _ in 0..<6 { pool.ageCompressedBlocks() }

                    var directory = CompressedPoolDirectory(records: directoryRecords)
                    guard let poolIndex = directory.register(capacity: 4096) else { return nil }
                    directory.noteStored(
                      poolIndex, liveBytes: UInt32(pool.usedBytes),
                      pageCount: compressedSegmentPageCount(pool))
                    directory.noteColdestAge(poolIndex, age: compressedSegmentColdestAge(pool))

                    var ledger = SwapLedger(slots: ledgerStorage, publishedSlots: 4)
                    var keyBytes = victimTestKey(29)
                    return keyBytes.withUnsafeMutableBufferPointer { keyBuffer -> Outcome? in
                      guard let key = BootSwapKey(key: keyBuffer) else { return nil }
                      let nonce = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
                      let thresholds = machineColdnessThresholds()
                      let writesBefore = disk.writes
                      let initial = executeKernelTrfsSwapVictimRung(
                        space: space, directory: &directory,
                        thresholds: thresholds, pages: 4,
                        volume: volume, store: backing.store,
                        withPoolSegment: { victim, body in
                          guard victim == poolIndex else { return false }
                          body(&pool)
                          return true
                        },
                        ledger: &ledger, key: key,
                        compressedScratch: scratch, nonceScratch: nonce)
                      guard initial.swapped == 4, ledger.activeSlotCount() == 4 else {
                        return nil
                      }
                      directory.noteStored(
                        poolIndex, liveBytes: UInt32(pool.usedBytes),
                        pageCount: compressedSegmentPageCount(pool))
                      directory.noteColdestAge(poolIndex, age: compressedSegmentColdestAge(pool))

                      guard var governor = SwapFileGovernor(device: .laptop, geometry: geometry)
                      else { return nil }
                      var invalidations = 0
                      let governed = withVictimVirtDirector { director in
                        var cursor = VirtTranslationRevocationCursor()
                        return executeGovernedVirtKernelTrfsSwapVictimRung(
                          governor: &governor, space: space, directory: &directory,
                          thresholds: thresholds, pages: 2,
                          volume: volume, store: backing.store,
                          withPoolSegment: { victim, body in
                            guard victim == poolIndex else { return false }
                            body(&pool)
                            return true
                          },
                          ledger: &ledger, key: key,
                          compressedScratch: scratch, nonceScratch: nonce,
                          director: director, revocationCursor: &cursor,
                          invalidate: { _ in invalidations += 1; return true })
                      }

                      let swappedObjects = objectHandles.filter {
                        space.pageSwapped($0, page: 0) == true
                      }.count
                      var destroyed = 0
                      for object in objectHandles {
                        if space.destroy(object, compressedPool: &pool, swapLedger: &ledger) {
                          destroyed += 1
                        }
                      }
                      return Outcome(
                        initialSwapped: initial.swapped,
                        preparation: governed.preparation,
                        freeSlots: governed.freeSlots,
                        rung: governed.rung,
                        invalidations: invalidations,
                        governorSlots: governor.geometry.slots,
                        publishedSlots: ledger.publishedSlotCount(),
                        swappedObjects: swappedObjects,
                        destroyed: destroyed,
                        activeSlots: ledger.activeSlotCount(),
                        extentWrites: disk.writes - writesBefore)
                    }
                  }
                }
              }
            }
          }
        }
      }
    }

    let result = try XCTUnwrap(outcome)
    XCTAssertEqual(result.initialSwapped, 4)
    guard case .grew(let occupancy, from: 4, to: 8) = result.preparation else {
      XCTFail("TRFS growth did not admit the reserved ceiling before conversion: \(result.preparation)")
      return
    }
    XCTAssertEqual(occupancy.usedSlots, 4)
    XCTAssertEqual(occupancy.freeSlots, 4)
    XCTAssertEqual(result.freeSlots, 4)
    XCTAssertEqual(result.rung.assigned, 2)
    XCTAssertEqual(result.rung.swapped, 2)
    XCTAssertTrue(result.rung.complete)
    XCTAssertEqual(result.rung.failed, 0)
    XCTAssertEqual(result.rung.transferFinishRefusals, 0)
    XCTAssertEqual(result.invalidations, 0)
    XCTAssertEqual(result.governorSlots, 8)
    XCTAssertEqual(result.publishedSlots, 8)
    XCTAssertEqual(result.swappedObjects, 6)
    XCTAssertEqual(result.extentWrites, 6)
    XCTAssertEqual(result.destroyed, 6)
    XCTAssertEqual(result.activeSlots, 0)
  }

  /// A scratch refusal is non-destructive candidate evidence, never a half
  /// publication: no slot becomes active, no extent sector is written, the
  /// object remains compressed, and the same candidate converts when the
  /// composition retries with correctly sized pinned scratch.
  func testOwnerBatchScratchRefusalPreservesCandidateAndEvidence() throws {
    struct Outcome {
      var refused: KernelTrfsObjectSwapBatchReport
      var converted: KernelTrfsObjectSwapBatchReport
      var compressedAfterRefusal: Bool
      var swappedAfterRetry: Bool
      var poolBytesAfterRefusal: Int
      var extentWrites: Int
      var destroyed: Bool
    }

    let disk = MemoryDisk(blocks: 256)
    let volumeScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    let frameMemory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    defer {
      volumeScratch.deallocate()
      staging.deallocate()
      frameMemory.deallocate()
      scratchMemory.deallocate()
      keyMemory.deallocate()
      nonceMemory.deallocate()
    }
    var volume = TrfsVolume(media: disk, scratch: volumeScratch)!
    XCTAssertTrue(volume.formatBlank())
    let geometry = try XCTUnwrap(SwapFileGeometry(stride: 4096, slots: 1, ceiling: 1))
    let backing = try XCTUnwrap(openVictimBacking(volume: &volume, geometry: geometry, staging: staging))

    var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
    var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
    var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
    var memoryIndex = MemoryObjectSpaceIndex()
    var poolBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 2)
    var tableEntries = [UInt16](repeating: 0, count: 4096)
    var ledgerSlots = [SwapSlot](repeating: SwapSlot(), count: 1)

    let outcome = objectSlots.withUnsafeMutableBufferPointer { objects in
      entrySlots.withUnsafeMutableBufferPointer { entries in
        pageSlots.withUnsafeMutableBufferPointer { pages -> Outcome? in
          let bytes = UnsafeMutableRawBufferPointer(start: frameMemory, count: 4096)
          guard let space = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
          else { return nil }
          return poolBytes.withUnsafeMutableBufferPointer { storage in
            compressedSlots.withUnsafeMutableBufferPointer { compressed in
              tableEntries.withUnsafeMutableBufferPointer { tableStorage in
                ledgerSlots.withUnsafeMutableBufferPointer { ledgerStorage -> Outcome? in
                  guard var pool = CompressedSegment(
                    identity: 12_301, storage: storage, slots: compressed),
                    var table = PageMatchTable(tableStorage),
                    let object = space.create(kind: .anonymous, pages: 1)
                  else { return nil }
                  let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
                  let input = victimTestFrame(0x90)
                  guard input.withUnsafeBytes({ space.write(object, offset: 0, from: $0) }),
                    space.compressPage(
                      object, page: 0, tagged: false, scratch: scratch,
                      pool: &pool, table: &table)
                  else { return nil }
                  for _ in 0..<6 { pool.ageCompressedBlocks() }

                  var ledger = SwapLedger(slots: ledgerStorage, publishedSlots: 1)
                  var keyBytes = victimTestKey(41)
                  return keyBytes.withUnsafeMutableBufferPointer { keyBuffer -> Outcome? in
                    guard let key = BootSwapKey(key: keyBuffer) else { return nil }
                    let nonce = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
                    let emptyScratch = UnsafeMutableBufferPointer<UInt8>(start: nil, count: 0)
                    let writesBefore = disk.writes
                    let refused = executeKernelTrfsObjectSwapBatch(
                      space: space, pool: &pool, volume: volume, store: backing.store,
                      coldThreshold: machineColdnessThresholds().coldest, blocks: 1,
                      ledger: &ledger, key: key,
                      compressedScratch: emptyScratch, nonceScratch: nonce)
                    let extentWritesAfterRefusal = disk.writes - writesBefore
                    let compressedAfterRefusal = space.pageCompressed(object, page: 0) == true
                    let poolBytesAfterRefusal = pool.usedBytes
                    guard ledger.activeSlotCount() == 0 else { return nil }

                    let converted = executeKernelTrfsObjectSwapBatch(
                      space: space, pool: &pool, volume: volume, store: backing.store,
                      coldThreshold: machineColdnessThresholds().coldest, blocks: 1,
                      ledger: &ledger, key: key,
                      compressedScratch: scratch, nonceScratch: nonce)
                    let swappedAfterRetry = space.pageSwapped(object, page: 0) == true
                    let destroyed = space.destroy(object, compressedPool: &pool, swapLedger: &ledger)
                    return Outcome(
                      refused: refused, converted: converted,
                      compressedAfterRefusal: compressedAfterRefusal,
                      swappedAfterRetry: swappedAfterRetry,
                      poolBytesAfterRefusal: poolBytesAfterRefusal,
                      extentWrites: extentWritesAfterRefusal,
                      destroyed: destroyed)
                  }
                }
              }
            }
          }
        }
      }
    }

    let result = try XCTUnwrap(outcome)
    XCTAssertEqual(result.refused.batch.attempted, 1)
    XCTAssertEqual(result.refused.batch.failed, 1)
    XCTAssertEqual(result.refused.batch.swapped, 0)
    XCTAssertEqual(result.refused.publicationFailure, .scratchTooSmall)
    XCTAssertNil(result.refused.adoptionFailure)
    XCTAssertNil(result.refused.adoptionAbort)
    XCTAssertTrue(result.compressedAfterRefusal)
    XCTAssertGreaterThan(result.poolBytesAfterRefusal, 0)
    XCTAssertEqual(result.extentWrites, 0)
    XCTAssertEqual(result.converted.batch.swapped, 1)
    XCTAssertEqual(result.converted.batch.failed, 0)
    XCTAssertTrue(result.swappedAfterRetry)
    XCTAssertTrue(result.destroyed)
  }

  /// Owner metadata, not a composition constant, authenticates the swapped
  /// frame: a tagged compressed page publishes with the tagged logical-frame
  /// length and restores as that exact frame geometry through the TRFS
  /// ciphertext source.
  func testOwnerBatchPublishesTaggedFrameMetadataFromBackingIdentity() throws {
    struct Outcome {
      var report: KernelTrfsObjectSwapBatchReport
      var logicalBytes: Int?
      var tagged: Bool?
      var references: UInt32?
      var restoreOutcome: SwapRestoreOutcome?
      var restored: [UInt8]
      var destroyed: Bool
    }

    let disk = MemoryDisk(blocks: 256)
    let volumeScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
    let frameMemory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    defer {
      volumeScratch.deallocate()
      staging.deallocate()
      frameMemory.deallocate()
      scratchMemory.deallocate()
      keyMemory.deallocate()
      nonceMemory.deallocate()
    }
    var volume = TrfsVolume(media: disk, scratch: volumeScratch)!
    XCTAssertTrue(volume.formatBlank())
    let geometry = try XCTUnwrap(SwapFileGeometry(stride: 4224, slots: 1, ceiling: 1))
    let backing = try XCTUnwrap(openVictimBacking(volume: &volume, geometry: geometry, staging: staging))

    var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
    var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
    var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
    var memoryIndex = MemoryObjectSpaceIndex()
    var poolBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 2)
    var tableEntries = [UInt16](repeating: 0, count: 4096)
    var ledgerSlots = [SwapSlot](repeating: SwapSlot(), count: 1)

    let outcome = objectSlots.withUnsafeMutableBufferPointer { objects in
      entrySlots.withUnsafeMutableBufferPointer { entries in
        pageSlots.withUnsafeMutableBufferPointer { pages -> Outcome? in
          let bytes = UnsafeMutableRawBufferPointer(start: frameMemory, count: 4096)
          guard let space = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
          else { return nil }
          return poolBytes.withUnsafeMutableBufferPointer { storage in
            compressedSlots.withUnsafeMutableBufferPointer { compressed in
              tableEntries.withUnsafeMutableBufferPointer { tableStorage in
                ledgerSlots.withUnsafeMutableBufferPointer { ledgerStorage -> Outcome? in
                  guard var pool = CompressedSegment(
                    identity: 12_401, storage: storage, slots: compressed),
                    var table = PageMatchTable(tableStorage),
                    let object = space.create(kind: .anonymous, pages: 1)
                  else { return nil }
                  let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
                  let input = victimTestFrame(0xa0)
                  guard input.withUnsafeBytes({ space.write(object, offset: 0, from: $0) }),
                    space.setMemoryTag(object, page: 0, granule: 0, tag: 5),
                    space.compressPage(
                      object, page: 0, tagged: true, scratch: scratch,
                      pool: &pool, table: &table)
                  else { return nil }
                  for _ in 0..<6 { pool.ageCompressedBlocks() }

                  var ledger = SwapLedger(slots: ledgerStorage, publishedSlots: 1)
                  var keyBytes = victimTestKey(53)
                  return keyBytes.withUnsafeMutableBufferPointer { keyBuffer -> Outcome? in
                    guard let key = BootSwapKey(key: keyBuffer) else { return nil }
                    let nonce = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
                    let report = executeKernelTrfsObjectSwapBatch(
                      space: space, pool: &pool, volume: volume, store: backing.store,
                      coldThreshold: machineColdnessThresholds().coldest, blocks: 1,
                      ledger: &ledger, key: key,
                      compressedScratch: scratch, nonceScratch: nonce)
                    guard report.batch.swapped == 1,
                      let identity = space.backingIdentity(of: object, page: 0),
                      identity.swapSlot >= 0,
                      let metadata = ledger.metadata(identity.swapSlot)
                    else { return nil }
                    var restoredFrame = VictimRestoreFrame(data: [UInt8](repeating: 0, count: 4224))
                    let restore = restoreKernelTrfsSwapFrame(
                      volume: volume, store: backing.store, ledger: ledger, key: key,
                      slot: identity.swapSlot,
                      compressedScratch: scratch, logicalOutput: &restoredFrame,
                      nonceScratch: nonce)
                    let references = ledger.referenceCount(identity.swapSlot)
                    let destroyed = space.destroy(object, compressedPool: &pool, swapLedger: &ledger)
                    return Outcome(
                      report: report,
                      logicalBytes: metadata.logicalBytes,
                      tagged: metadata.tagged,
                      references: references,
                      restoreOutcome: restore,
                      restored: restoredFrame.data,
                      destroyed: destroyed)
                  }
                }
              }
            }
          }
        }
      }
    }

    let result = try XCTUnwrap(outcome)
    XCTAssertEqual(result.report.batch.attempted, 1)
    XCTAssertEqual(result.report.batch.swapped, 1)
    XCTAssertEqual(result.report.batch.failed, 0)
    XCTAssertEqual(result.logicalBytes, 4224)
    XCTAssertEqual(result.tagged, true)
    XCTAssertEqual(result.references, 1)
    if case .restored(let frame)? = result.restoreOutcome {
      XCTAssertEqual(frame.logicalBytes, 4224)
      XCTAssertTrue(frame.tagged)
    } else {
      XCTFail("tagged TRFS swap restoration failed: \(String(describing: result.restoreOutcome))")
    }
    XCTAssertEqual(result.restored.count, 4224)
    XCTAssertEqual(Array(result.restored.prefix(4096)), victimTestFrame(0xa0))
    XCTAssertEqual(result.restored[4096], 5)
    XCTAssertTrue(result.restored[4097..<4224].allSatisfy { $0 == 0 })
    XCTAssertTrue(result.destroyed)
  }
}
