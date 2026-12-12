import KCore
import TRFS
import TRFSKernel
import TarwinMM
import TarwinMMReclaim
import XCTest

/// Fixed logical frame storage for swap restoration tests.
private struct SwapTestFrame: ByteBuffer, Equatable {
  var data: [UInt8]

  func byteCount() -> UInt64 { UInt64(data.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { data[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { data[Int(offset)] = value }
}

private func swapTestFrame(_ seed: UInt8) -> SwapTestFrame {
  var data = [UInt8](repeating: 0, count: 4096)
  for index in data.indices {
    data[index] = index % 128 < 100 ? seed : UInt8(index % 241)
  }
  return SwapTestFrame(data: data)
}

private func swapTestKey(_ seed: UInt8) -> [UInt8] {
  var key = [UInt8](repeating: 0, count: 32)
  for index in key.indices { key[index] = seed &+ UInt8(index * 7) }
  return key
}

private struct SwapTestSetupFailure: Error {}

/// Kernel composition of the section 13.7 swap file over a TRFS reserved
/// extent. These tests use memory media and count its sector writes; they do
/// not use a memory image of the whole swap file.
final class KernelSwapFileTests: XCTestCase {
  private func withCompressedSegment<T>(
    identity: UInt64,
    frames: [SwapTestFrame],
    _ body: (inout CompressedSegment, [CompressedPage]) throws -> T
  ) rethrows -> T? {
    var backing = [UInt8](repeating: 0, count: 4096)
    var slots = [CompressedSlot](repeating: CompressedSlot(), count: 8)
    var tableEntries = [UInt16](repeating: 0, count: 4096)
    return try backing.withUnsafeMutableBufferPointer { storage in
      try slots.withUnsafeMutableBufferPointer { slotStorage in
        try tableEntries.withUnsafeMutableBufferPointer { tableStorage in
          guard var segment = CompressedSegment(
            identity: identity, storage: storage, slots: slotStorage),
            var table = PageMatchTable(tableStorage)
          else { return nil }
          var references: [CompressedPage] = []
          for frame in frames {
            guard let reference = segment.store(frame, tagged: false, table: &table) else {
              return nil
            }
            references.append(reference)
          }
          for _ in 0..<6 { segment.ageCompressedBlocks() }
          return try body(&segment, references)
        }
      }
    }
  }

  private func openBacking(
    volume: inout TrfsVolume<MemoryDisk>,
    governor: SwapFileGovernor,
    staging: UnsafeMutableRawBufferPointer
  ) -> KernelTrfsSwapBacking? {
    let name = Array("swap".utf8)
    return name.withUnsafeBytes {
      openKernelTrfsSwapBacking(
        volume: &volume, directory: 1, nameBytes: $0, governor: governor, staging: staging)
    }
  }

  /// Opening validates its pinned staging size before touching the volume.
  /// A composition that passed the wrong pin must receive nil without paying
  /// for or leaving behind half of a swap-file reservation, then correct
  /// pinned storage opens the backing normally.
  func testOpeningWithWrongStagingSizeDoesNotReserveExtent() throws {
    let disk = MemoryDisk(blocks: 256)
    let volumeScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let shortStaging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4095, alignment: 4096)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer {
      volumeScratch.deallocate()
      shortStaging.deallocate()
      staging.deallocate()
    }
    var volume = TrfsVolume(media: disk, scratch: volumeScratch)!
    XCTAssertTrue(volume.formatBlank())
    let before = volume.snapshot
    let governor = try XCTUnwrap(SwapFileGovernor(device: .laptop, stride: 4096, totalPages: 32))
    XCTAssertEqual(kernelTrfsSwapStagingBytes(geometry: governor.geometry), 4096)
    let roundedGeometry = try XCTUnwrap(SwapFileGeometry(stride: 4097, slots: 1, ceiling: 1))
    XCTAssertEqual(kernelTrfsSwapStagingBytes(geometry: roundedGeometry), 8192)

    XCTAssertNil(openBacking(volume: &volume, governor: governor, staging: shortStaging))
    XCTAssertEqual(volume.snapshot, before, "a refused open must not create or reserve the file")
    let backing = try XCTUnwrap(openBacking(volume: &volume, governor: governor, staging: staging))
    XCTAssertEqual(backing.store.slots, Int(governor.geometry.ceiling))
  }

  /// A boot reserves the governor's ceiling while publishing only its initial
  /// window. Write-out commits each encrypted frame before reusing the one
  /// staging pin, and both frames authenticate, decrypt and decompress back.
  func testBatchPublishesThroughTrfsOneFrameAtATime() throws {
    let disk = MemoryDisk(blocks: 256)
    disk.discardAccepted = true
    let volumeScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer {
      volumeScratch.deallocate()
      staging.deallocate()
    }
    var volume = TrfsVolume(media: disk, scratch: volumeScratch)!
    XCTAssertTrue(volume.formatBlank())
    let governor = try XCTUnwrap(SwapFileGovernor(device: .laptop, stride: 4096, totalPages: 32))
    XCTAssertEqual(governor.geometry.slots, 16)
    XCTAssertEqual(governor.geometry.ceiling, 32)
    let discardsBefore = disk.discards.count
    let backing = try XCTUnwrap(openBacking(volume: &volume, governor: governor, staging: staging))
    XCTAssertEqual(backing.store.slots, 32)
    XCTAssertTrue(backing.discardAccepted)
    XCTAssertEqual(disk.discards.count - discardsBefore, 1)
    XCTAssertEqual(disk.discards.last?.count, 32)

    let firstFrame = swapTestFrame(0x31)
    let secondFrame = swapTestFrame(0x53)
    struct Outcome {
      var report: KernelTrfsSwapBatchReport
      var references: [CompressedPage]
      var restored: SwapTestFrame?
    }

    let outcome = withCompressedSegment(identity: 9101, frames: [firstFrame, secondFrame]) {
      segment, references in
      var ledgerStorage = [SwapSlot](repeating: SwapSlot(), count: 32)
      return ledgerStorage.withUnsafeMutableBufferPointer { ledgerSlots -> Outcome in
        var ledger = SwapLedger(slots: ledgerSlots, publishedSlots: 16)
        var keyBytes = swapTestKey(5)
        return keyBytes.withUnsafeMutableBufferPointer { keyBuffer -> Outcome in
          guard let key = BootSwapKey(key: keyBuffer) else { preconditionFailure("key") }
          var compressedScratch = [UInt8](repeating: 0, count: 4096)
          var nonceBytes = [UInt8](repeating: 0, count: 24)
          let writesBefore = disk.writes
          let report = compressedScratch.withUnsafeMutableBufferPointer { scratch in
            nonceBytes.withUnsafeMutableBufferPointer { nonce in
              executeKernelTrfsSwapBatch(
                volume: volume, store: backing.store, segment: segment,
                coldThreshold: machineColdnessThresholds().coldest,
                blocks: swapBatchExecutionLimit(),
                metadata: { _ in SwapFrameMetadata(logicalBytes: 4096, tagged: false) },
                ledger: &ledger, key: key, scratch: scratch, nonceScratch: nonce)
            }
          }
          XCTAssertEqual(disk.writes - writesBefore, 2)
          guard report.publicationCount == 2,
            let firstPublication = report.publication(0)
          else { return Outcome(report: report, references: references, restored: nil) }

          var decryptScratch = [UInt8](repeating: 0, count: 4096)
          var restored = SwapTestFrame(data: [UInt8](repeating: 0, count: 4096))
          let restoredOutcome = decryptScratch.withUnsafeMutableBufferPointer { decrypt in
            nonceBytes.withUnsafeMutableBufferPointer { nonce in
              restoreKernelTrfsSwapFrame(
                volume: volume, store: backing.store, ledger: ledger, key: key,
                slot: firstPublication.publication.slot,
                compressedScratch: decrypt,
                logicalOutput: &restored, nonceScratch: nonce)
            }
          }
          guard case .restored = restoredOutcome else {
            return Outcome(report: report, references: references, restored: nil)
          }
          return Outcome(report: report, references: references, restored: restored)
        }
      }
    }

    let result = try XCTUnwrap(outcome)
    XCTAssertEqual(result.report.attempted, 2)
    XCTAssertEqual(result.report.published, 2)
    XCTAssertEqual(result.report.skippedInvalid, 0)
    XCTAssertFalse(result.report.writeFailed)
    XCTAssertTrue(result.report.exhaustedCandidates)
    XCTAssertEqual(result.references.count, 2)
    XCTAssertNotEqual(result.references[0], result.references[1])
    let firstPublication = try XCTUnwrap(result.report.publication(0))
    let secondPublication = try XCTUnwrap(result.report.publication(1))
    XCTAssertEqual(
      result.report.ciphertextBytes,
      UInt64(firstPublication.publication.compressedBytes + secondPublication.publication.compressedBytes))
    let expected = firstPublication.source == result.references[0] ? firstFrame : secondFrame
    XCTAssertEqual(result.restored, expected)
  }

  /// Low free-slot occupancy asks the governor to grow. The opened TRFS
  /// extent already covers the ceiling without moving ciphertext, so the
  /// backing callback admits exactly the governor's stride arithmetic and the
  /// ledger publishes the enlarged prefix.
  func testGovernorGrowthAdmitsAlreadyReservedCeilingSlots() throws {
    let disk = MemoryDisk(blocks: 128)
    let volumeScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer {
      volumeScratch.deallocate()
      staging.deallocate()
    }
    var volume = TrfsVolume(media: disk, scratch: volumeScratch)!
    XCTAssertTrue(volume.formatBlank())
    let geometry = try XCTUnwrap(SwapFileGeometry(stride: 4096, slots: 4, ceiling: 8))
    var governor = try XCTUnwrap(SwapFileGovernor(device: .laptop, geometry: geometry))
    let backing = try XCTUnwrap(openBacking(volume: &volume, governor: governor, staging: staging))

    var ledgerStorage = [SwapSlot](repeating: SwapSlot(), count: 8)
    ledgerStorage.withUnsafeMutableBufferPointer { slots in
      var ledger = SwapLedger(slots: slots, publishedSlots: 4)
      for _ in 0..<4 {
        XCTAssertNotNil(ledger.publish(
          compressedBytes: 1, logicalBytes: 4096, tagged: false, codec: .lz4Reclaim))
      }
      var seenTarget: (UInt64, UInt64)?
      let openingGeometry = governor.geometry
      let extendFile = kernelTrfsSwapFileExtension(
        store: backing.store, geometry: openingGeometry)
      let preparation = governor.prepareWrite(ledger: &ledger) { slots, bytes in
        seenTarget = (slots, bytes)
        return extendFile(slots, bytes)
      }
      XCTAssertEqual(seenTarget?.0, 8)
      XCTAssertEqual(seenTarget?.1, 8 * 4096)
      guard case .grew(let occupancy, from: 4, to: 8) = preparation else {
        return XCTFail("growth was not adopted: \(preparation)")
      }
      XCTAssertEqual(occupancy.usedSlots, 4)
      XCTAssertEqual(occupancy.freeSlots, 4)
      XCTAssertEqual(ledger.publishedSlotCount(), 8)
      XCTAssertTrue(extendFile(8, 8 * 4096), "the retainable ownership closure outlives preparation")
      XCTAssertFalse(kernelTrfsSwapBackingCovers(
        store: backing.store, geometry: governor.geometry, targetSlots: 8, targetBytes: 0))
      XCTAssertFalse(kernelTrfsSwapBackingCovers(
        store: backing.store, geometry: governor.geometry, targetSlots: 9, targetBytes: 9 * 4096))
    }
  }

  /// A full ledger is a pass-global write failure after the first committed
  /// frame. The second candidate is attempted but neither encrypts over nor
  /// destroys the first publication, which remains abortable exactly as the
  /// memory owner's non-destructive transaction requires.
  func testBatchStopsWhenThePublishedWindowIsFull() throws {
    let disk = MemoryDisk(blocks: 128)
    let volumeScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer {
      volumeScratch.deallocate()
      staging.deallocate()
    }
    var volume = TrfsVolume(media: disk, scratch: volumeScratch)!
    XCTAssertTrue(volume.formatBlank())
    let geometry = try XCTUnwrap(SwapFileGeometry(stride: 4096, slots: 1, ceiling: 1))
    let governor = try XCTUnwrap(SwapFileGovernor(device: .laptop, geometry: geometry))
    let backing = try XCTUnwrap(openBacking(volume: &volume, governor: governor, staging: staging))

    let outcome = withCompressedSegment(
      identity: 9102, frames: [swapTestFrame(0x77), swapTestFrame(0x78)]
    ) { segment, _ in
      var ledgerStorage = [SwapSlot](repeating: SwapSlot(), count: 1)
      return ledgerStorage.withUnsafeMutableBufferPointer { ledgerSlots -> KernelTrfsSwapBatchReport in
        var ledger = SwapLedger(slots: ledgerSlots, publishedSlots: 1)
        var keyBytes = swapTestKey(9)
        return keyBytes.withUnsafeMutableBufferPointer { keyBuffer -> KernelTrfsSwapBatchReport in
          guard let key = BootSwapKey(key: keyBuffer) else { preconditionFailure("key") }
          var compressedScratch = [UInt8](repeating: 0, count: 4096)
          var nonceBytes = [UInt8](repeating: 0, count: 24)
          let report = compressedScratch.withUnsafeMutableBufferPointer { scratch in
            nonceBytes.withUnsafeMutableBufferPointer { nonce in
              executeKernelTrfsSwapBatch(
                volume: volume, store: backing.store, segment: segment,
                coldThreshold: machineColdnessThresholds().coldest,
                blocks: swapBatchExecutionLimit(),
                metadata: { _ in SwapFrameMetadata(logicalBytes: 4096, tagged: false) },
                ledger: &ledger, key: key, scratch: scratch, nonceScratch: nonce)
            }
          }
          guard report.publicationCount == 1, let publication = report.publication(0) else {
            return report
          }
          XCTAssertTrue(abandonSwapPublication(ledger: &ledger, publication: publication.publication))
          XCTAssertNil(ledger.metadata(publication.publication.slot))
          return report
        }
      }
    }

    let report = try XCTUnwrap(outcome)
    XCTAssertEqual(report.attempted, 2)
    XCTAssertEqual(report.published, 1)
    XCTAssertTrue(report.writeFailed)
    XCTAssertFalse(report.exhaustedCandidates)
    XCTAssertFalse(kernelTrfsSwapBatchWorkRemains(report, budget: swapBatchExecutionLimit()))

    var partial = KernelTrfsSwapBatchReport()
    partial.attempted = 1
    XCTAssertTrue(kernelTrfsSwapBatchWorkRemains(partial, budget: 1))
    partial.exhaustedCandidates = true
    XCTAssertFalse(kernelTrfsSwapBatchWorkRemains(partial, budget: 1))
    partial.exhaustedCandidates = false
    partial.writeFailed = true
    XCTAssertFalse(kernelTrfsSwapBatchWorkRemains(partial, budget: 1))
  }

  /// Restoration checks the fault path's geometry before touching media, and
  /// authentication covers exactly the bytes read back from the reserved
  /// extent. Tampering is unreadable, never plaintext or a retired slot: the
  /// owner still holds the only copy until its restore transaction finishes.
  func testRestoreValidatesGeometryThenRejectsTamperedCiphertext() throws {
    let disk = MemoryDisk(blocks: 128)
    let volumeScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer {
      volumeScratch.deallocate()
      staging.deallocate()
    }
    var volume = TrfsVolume(media: disk, scratch: volumeScratch)!
    XCTAssertTrue(volume.formatBlank())
    let geometry = try XCTUnwrap(SwapFileGeometry(stride: 4096, slots: 1, ceiling: 1))
    let governor = try XCTUnwrap(SwapFileGovernor(device: .laptop, geometry: geometry))
    let backing = try XCTUnwrap(openBacking(volume: &volume, governor: governor, staging: staging))

    var ledgerStorage = [SwapSlot](repeating: SwapSlot(), count: 1)
    ledgerStorage.withUnsafeMutableBufferPointer { ledgerSlots in
      var ledger = SwapLedger(slots: ledgerSlots, publishedSlots: 1)
      var keyBytes = swapTestKey(13)
      keyBytes.withUnsafeMutableBufferPointer { keyBuffer in
        guard let key = BootSwapKey(key: keyBuffer) else { preconditionFailure("key") }
        var compressedBytes: [UInt8] = [0x51, 0x52, 0x53, 0x54]
        var nonceBytes = [UInt8](repeating: 0, count: 24)
        let slot = compressedBytes.withUnsafeMutableBytes { compressed in
          nonceBytes.withUnsafeMutableBufferPointer { nonce in
            trfsSwapOut(
              volume: volume, store: backing.store, ledger: &ledger, key: key,
              compressed: UnsafeRawBufferPointer(compressed), logicalBytes: 4096,
              tagged: false, codec: .lz4Reclaim, nonceScratch: nonce)
          }
        }
        guard let slot else { return XCTFail("publication failed") }

        let exactCount = loadKernelTrfsSwapCiphertext(
          volume: volume, store: backing.store, ledger: ledger, slot: slot)?.count
        XCTAssertEqual(exactCount, ledger.metadata(slot)?.compressedBytes)

        let sourceCount = withKernelTrfsSwapFrameSource(
          volume: volume, store: backing.store, ledger: ledger
        ) { source in
          source(slot)?.count
        }
        XCTAssertEqual(sourceCount, ledger.metadata(slot)?.compressedBytes)

        var shortOutput = SwapTestFrame(data: [UInt8](repeating: 0, count: 4095))
        var output = SwapTestFrame(data: [UInt8](repeating: 0, count: 4096))
        var compressedScratch = [UInt8](repeating: 0, count: 4096)
        let readsBeforeInvalid = disk.reads
        let invalid = compressedScratch.withUnsafeMutableBufferPointer { compressed in
          nonceBytes.withUnsafeMutableBufferPointer { nonce in
            restoreKernelTrfsSwapFrame(
              volume: volume, store: backing.store, ledger: ledger, key: key, slot: slot,
              compressedScratch: compressed,
              logicalOutput: &shortOutput, nonceScratch: nonce)
          }
        }
        guard case .invalidGeometry = invalid else {
          return XCTFail("short logical output was not invalid geometry: \(invalid)")
        }
        XCTAssertEqual(disk.reads, readsBeforeInvalid)

        let firstSector = backing.store.extent.first + UInt64(slot) * backing.store.stride
        guard var sector = disk.cells[firstSector] else {
          return XCTFail("published slot did not reach media")
        }
        sector[0] ^= 1
        disk.cells[firstSector] = sector
        let tampered = compressedScratch.withUnsafeMutableBufferPointer { compressed in
          nonceBytes.withUnsafeMutableBufferPointer { nonce in
            restoreKernelTrfsSwapFrame(
              volume: volume, store: backing.store, ledger: ledger, key: key, slot: slot,
              compressedScratch: compressed,
              logicalOutput: &output, nonceScratch: nonce)
          }
        }
        guard case .unreadableOrTampered = tampered else {
          return XCTFail("tampered ciphertext was not rejected: \(tampered)")
        }
        XCTAssertNotNil(ledger.metadata(slot))
        XCTAssertTrue(ledger.retire(slot))
      }
    }
  }

  /// The migration half is commit ordered and leaves reference cardinality
  /// to tarwin-mm's adoption edge. A completed clone-shared publication keeps
  /// the references that edge installs, while a later refusal abandons only
  /// its own unconsumed publication: the original publication reference
  /// leaves the ledger before the slot can recur.
  func testMigrationAdoptsSharedSlotsAndAbandonsUnconsumedTail() throws {
    struct Outcome {
      var report: KernelTrfsSwapBatchReport
      var migration: KernelTrfsSwapMigrationOutcome
      var firstSlot: Int
      var secondSlot: Int
      var firstActive: Bool
      var secondActive: Bool
      var firstReleaseCount: Int
      var migrationCalls: Int
      var firstCallReferences: UInt32
    }

    let disk = MemoryDisk(blocks: 128)
    let volumeScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer {
      volumeScratch.deallocate()
      staging.deallocate()
    }
    var volume = TrfsVolume(media: disk, scratch: volumeScratch)!
    XCTAssertTrue(volume.formatBlank())
    let geometry = try XCTUnwrap(SwapFileGeometry(stride: 4096, slots: 4, ceiling: 4))
    let governor = try XCTUnwrap(SwapFileGovernor(device: .laptop, geometry: geometry))
    let backing = try XCTUnwrap(openBacking(volume: &volume, governor: governor, staging: staging))

    let outcome = try withCompressedSegment(
      identity: 9103, frames: [swapTestFrame(0x81), swapTestFrame(0x82)]
    ) { segment, references in
      guard references.count == 2, segment.retain(references[0]), segment.retain(references[1])
      else { throw SwapTestSetupFailure() }
      var ledgerStorage = [SwapSlot](repeating: SwapSlot(), count: 4)
      return try ledgerStorage.withUnsafeMutableBufferPointer { ledgerSlots -> Outcome in
        var ledger = SwapLedger(slots: ledgerSlots, publishedSlots: 4)
        var keyBytes = swapTestKey(17)
        return try keyBytes.withUnsafeMutableBufferPointer { keyBuffer -> Outcome in
          guard let key = BootSwapKey(key: keyBuffer) else { preconditionFailure("key") }
          var compressedScratch = [UInt8](repeating: 0, count: 4096)
          var nonceBytes = [UInt8](repeating: 0, count: 24)
          let report = compressedScratch.withUnsafeMutableBufferPointer { scratch in
            nonceBytes.withUnsafeMutableBufferPointer { nonce in
              executeKernelTrfsSwapBatch(
                volume: volume, store: backing.store, segment: segment,
                coldThreshold: machineColdnessThresholds().coldest,
                blocks: 2,
                metadata: { _ in SwapFrameMetadata(logicalBytes: 4096, tagged: false) },
                ledger: &ledger, key: key, scratch: scratch, nonceScratch: nonce)
            }
          }
          guard report.publicationCount == 2,
            let first = report.publication(0), let second = report.publication(1)
          else { throw SwapTestSetupFailure() }
          var migrationCalls = 0
          var firstCallReferences: UInt32 = 0
          let migration = completeKernelTrfsSwapBatchMigration(
            report: report, ledger: &ledger
          ) { evidence, ledger in
            migrationCalls += 1
            guard migrationCalls == 1 else { return .invalidCompressedBacking }
            firstCallReferences = evidence.sourceReferences
            var retained = true
            var owners = 1
            while UInt32(owners) < evidence.sourceReferences {
              retained = ledger.retainSlot(evidence.publication.slot) && retained
              owners += 1
            }
            return retained ? .adopted(owners: owners) : .referenceCapacity
          }
          let firstSlot = first.publication.slot
          let secondSlot = second.publication.slot
          let firstActive = ledger.metadata(firstSlot) != nil
          let secondActive = ledger.metadata(secondSlot) != nil
          var firstReleaseCount = 0
          while firstReleaseCount < 4, ledger.retire(firstSlot) { firstReleaseCount += 1 }
          return Outcome(
            report: report, migration: migration, firstSlot: firstSlot, secondSlot: secondSlot,
            firstActive: firstActive, secondActive: secondActive,
            firstReleaseCount: firstReleaseCount, migrationCalls: migrationCalls,
            firstCallReferences: firstCallReferences)
        }
      }
    }

    let result = try XCTUnwrap(outcome)
    XCTAssertEqual(result.report.published, 2)
    var expectedAbort = SwapPublicationAbortReport()
    expectedAbort.abandoned = true
    XCTAssertEqual(
      result.migration,
      .adoptionFailed(
        publication: 1, completed: 1, adoption: .invalidCompressedBacking,
        abort: expectedAbort, tailAbandoned: true))
    XCTAssertEqual(result.migrationCalls, 2)
    XCTAssertEqual(result.firstCallReferences, 2)
    XCTAssertTrue(result.firstActive)
    XCTAssertFalse(result.secondActive)
    XCTAssertEqual(result.firstReleaseCount, 2)
    XCTAssertNotEqual(result.firstSlot, result.secondSlot)
  }

  /// The long-lived memory-provider form of the frame source captures only
  /// pinned wiring. It reads the same exact compressed prefix as the direct
  /// loader without copying the noncopyable volume or ledger into the
  /// escaping closure.
  func testEscapingFrameSourceLoadsExactCiphertextFromPinnedComposition() throws {
    let disk = MemoryDisk(blocks: 128)
    let volumeScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    let volumePointer = UnsafeMutablePointer<TrfsVolume<MemoryDisk>>.allocate(capacity: 1)
    let swapSlots = UnsafeMutableBufferPointer<SwapSlot>.allocate(capacity: 1)
    let ledgerPointer = UnsafeMutablePointer<SwapLedger>.allocate(capacity: 1)
    defer {
      ledgerPointer.deallocate()
      swapSlots.deallocate()
      volumePointer.deallocate()
      volumeScratch.deallocate()
      staging.deallocate()
    }
    swapSlots.initialize(repeating: SwapSlot())
    guard let createdVolume = TrfsVolume(media: disk, scratch: volumeScratch) else {
      return XCTFail("volume")
    }
    volumePointer.initialize(to: consume createdVolume)
    ledgerPointer.initialize(to: SwapLedger(slots: swapSlots, publishedSlots: 1))
    defer {
      ledgerPointer.deinitialize(count: 1)
      volumePointer.deinitialize(count: 1)
    }
    XCTAssertTrue(volumePointer.pointee.formatBlank())
    let geometry = try XCTUnwrap(SwapFileGeometry(stride: 4096, slots: 1, ceiling: 1))
    let governor = try XCTUnwrap(SwapFileGovernor(device: .laptop, geometry: geometry))
    let backing = try XCTUnwrap(openBacking(
      volume: &volumePointer.pointee, governor: governor, staging: staging))

    var keyBytes = swapTestKey(23)
    let outcome = keyBytes.withUnsafeMutableBufferPointer { keyBuffer -> (slot: Int, count: Int?)? in
      guard let key = BootSwapKey(key: keyBuffer) else { return nil }
      var compressedBytes: [UInt8] = [0x71, 0x72, 0x73, 0x74, 0x75]
      var nonceBytes = [UInt8](repeating: 0, count: 24)
      let slot = compressedBytes.withUnsafeMutableBytes { compressed in
        nonceBytes.withUnsafeMutableBufferPointer { nonce in
          trfsSwapOut(
            volume: volumePointer.pointee, store: backing.store,
            ledger: &ledgerPointer.pointee, key: key,
            compressed: UnsafeRawBufferPointer(compressed), logicalBytes: 4096,
            tagged: false, codec: .lz4Reclaim, nonceScratch: nonce)
        }
      }
      guard let slot else { return nil }
      let state = unsafe KernelTrfsSwapFrameSourceState(
        volume: UnsafePointer(volumePointer), store: backing.store,
        ledger: UnsafePointer(ledgerPointer))
      let source = unsafe kernelTrfsSwapFrameSource(state: state)
      guard let ciphertext = unsafe source(slot) else { return nil }
      XCTAssertEqual(
        ciphertext.baseAddress,
        backing.store.stage(slot)?.baseAddress.map { UnsafeRawPointer($0) },
        "the source must answer with the already staged bytes, not a second ciphertext copy")
      return (slot, ciphertext.count)
    }

    let result = try XCTUnwrap(outcome)
    XCTAssertEqual(result.count, ledgerPointer.pointee.metadata(result.slot)?.compressedBytes)
    XCTAssertTrue(ledgerPointer.pointee.retire(result.slot))
  }

  /// The long-lived memory-reclaim form of the publication edge commits one
  /// frame before answering its slot, then may reuse the same staging pin for
  /// the next frame without destroying the first. The escaping closure carries
  /// only pinned wiring; the scoped adapter is the same edge for a caller that
  /// does not need to retain it.
  func testSwapSlotPublisherCommitsStagedFramesBeforeReuse() throws {
    let disk = MemoryDisk(blocks: 128)
    let volumeScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    let volumePointer = UnsafeMutablePointer<TrfsVolume<MemoryDisk>>.allocate(capacity: 1)
    let swapSlots = UnsafeMutableBufferPointer<SwapSlot>.allocate(capacity: 2)
    let ledgerPointer = UnsafeMutablePointer<SwapLedger>.allocate(capacity: 1)
    defer {
      ledgerPointer.deallocate()
      swapSlots.deallocate()
      volumePointer.deallocate()
      volumeScratch.deallocate()
      staging.deallocate()
    }
    swapSlots.initialize(repeating: SwapSlot())
    guard let createdVolume = TrfsVolume(media: disk, scratch: volumeScratch) else {
      return XCTFail("volume")
    }
    volumePointer.initialize(to: consume createdVolume)
    ledgerPointer.initialize(to: SwapLedger(slots: swapSlots, publishedSlots: 2))
    defer {
      ledgerPointer.deinitialize(count: 1)
      volumePointer.deinitialize(count: 1)
    }
    XCTAssertTrue(volumePointer.pointee.formatBlank())
    let geometry = try XCTUnwrap(SwapFileGeometry(stride: 4096, slots: 2, ceiling: 2))
    let governor = try XCTUnwrap(SwapFileGovernor(device: .laptop, geometry: geometry))
    let backing = try XCTUnwrap(openBacking(
      volume: &volumePointer.pointee, governor: governor, staging: staging))

    var keyBytes = swapTestKey(29)
    let outcome = keyBytes.withUnsafeMutableBufferPointer {
      keyBuffer -> (first: Int, second: Int, restored: [UInt8]?)? in
      guard let key = BootSwapKey(key: keyBuffer) else { return nil }
      let firstBytes: [UInt8] = [0x51, 0x52, 0x53, 0x54]
      let secondBytes: [UInt8] = [0x61, 0x62, 0x63, 0x64, 0x65]
      var nonceBytes = [UInt8](repeating: 0, count: 24)
      let state = unsafe KernelTrfsSwapSlotPublisherState(
        volume: UnsafePointer(volumePointer), store: backing.store)
      let escaping = unsafe kernelTrfsSwapSlotPublisher(state: state)
      let first = firstBytes.withUnsafeBytes { compressed in
        nonceBytes.withUnsafeMutableBufferPointer { nonce in
          escaping(
            compressed, 4096, false, .lz4Reclaim,
            &ledgerPointer.pointee, key, nonce)
        }
      }
      let second = secondBytes.withUnsafeBytes { compressed in
        nonceBytes.withUnsafeMutableBufferPointer { nonce in
          withKernelTrfsSwapSlotPublisher(
            volume: volumePointer.pointee, store: backing.store
          ) { scoped in
            scoped(
              compressed, 4096, false, .lz4Reclaim,
              &ledgerPointer.pointee, key, nonce)
          }
        }
      }
      guard let first, let second else { return nil }
      var firstRead = [UInt8](repeating: 0, count: firstBytes.count)
      let restored = firstRead.withUnsafeMutableBufferPointer { output in
        nonceBytes.withUnsafeMutableBufferPointer { nonce in
          trfsSwapIn(
            volume: volumePointer.pointee, store: backing.store,
            ledger: ledgerPointer.pointee, key: key, slot: first,
            output: output, nonceScratch: nonce)
        }
      }
      return (first, second, restored == nil ? nil : firstRead)
    }

    let result = try XCTUnwrap(outcome)
    XCTAssertEqual(result.restored, [0x51, 0x52, 0x53, 0x54])
    XCTAssertNotEqual(result.first, result.second)
    XCTAssertEqual(ledgerPointer.pointee.referenceCount(result.first), 1)
    XCTAssertEqual(ledgerPointer.pointee.referenceCount(result.second), 1)
    XCTAssertTrue(ledgerPointer.pointee.retire(result.first))
    XCTAssertTrue(ledgerPointer.pointee.retire(result.second))
  }

  /// Adoption evidence is part of the migration transaction, not only of
  /// abort cleanup. If outside corruption retires and reuses a slot before
  /// migration, the memory owner's invalid-publication answer must not retarget
  /// owners to — or retire — the newer frame now occupying that slot.
  func testMigrationAdoptionRejectionDoesNotRetireReplacement() throws {
    struct Outcome {
      var migration: KernelTrfsSwapMigrationOutcome
      var adoptionCalls: Int
      var originalNonce: UInt64
      var replacementNonce: UInt64?
      var replacementActive: Bool
      var replacementRetired: Bool
    }

    let disk = MemoryDisk(blocks: 128)
    let volumeScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer {
      volumeScratch.deallocate()
      staging.deallocate()
    }
    var volume = TrfsVolume(media: disk, scratch: volumeScratch)!
    XCTAssertTrue(volume.formatBlank())
    let geometry = try XCTUnwrap(SwapFileGeometry(stride: 4096, slots: 1, ceiling: 1))
    let governor = try XCTUnwrap(SwapFileGovernor(device: .laptop, geometry: geometry))
    let backing = try XCTUnwrap(openBacking(volume: &volume, governor: governor, staging: staging))

    let outcome = try withCompressedSegment(identity: 9104, frames: [swapTestFrame(0x91)]) {
      segment, _ in
      var ledgerStorage = [SwapSlot](repeating: SwapSlot(), count: 1)
      return try ledgerStorage.withUnsafeMutableBufferPointer { ledgerSlots -> Outcome in
        var ledger = SwapLedger(slots: ledgerSlots, publishedSlots: 1)
        var keyBytes = swapTestKey(19)
        return try keyBytes.withUnsafeMutableBufferPointer { keyBuffer -> Outcome in
          guard let key = BootSwapKey(key: keyBuffer) else { preconditionFailure("key") }
          var compressedScratch = [UInt8](repeating: 0, count: 4096)
          var nonceBytes = [UInt8](repeating: 0, count: 24)
          let report = compressedScratch.withUnsafeMutableBufferPointer { scratch in
            nonceBytes.withUnsafeMutableBufferPointer { nonce in
              executeKernelTrfsSwapBatch(
                volume: volume, store: backing.store, segment: segment,
                coldThreshold: machineColdnessThresholds().coldest,
                blocks: 1,
                metadata: { _ in SwapFrameMetadata(logicalBytes: 4096, tagged: false) },
                ledger: &ledger, key: key, scratch: scratch, nonceScratch: nonce)
            }
          }
          guard report.publicationCount == 1, let original = report.publication(0) else {
            throw SwapTestSetupFailure()
          }
          guard abandonSwapPublication(ledger: &ledger, publication: original.publication) else {
            throw SwapTestSetupFailure()
          }

          var replacementBytes: [UInt8] = [0x61, 0x62, 0x63]
          let replacementSlot = replacementBytes.withUnsafeMutableBytes { compressed in
            nonceBytes.withUnsafeMutableBufferPointer { nonce in
              trfsSwapOut(
                volume: volume, store: backing.store, ledger: &ledger, key: key,
                compressed: UnsafeRawBufferPointer(compressed), logicalBytes: 4096,
                tagged: false, codec: .lz4Reclaim, nonceScratch: nonce)
            }
          }
          guard replacementSlot == original.publication.slot else {
            throw SwapTestSetupFailure()
          }

          var adoptionCalls = 0
          let migration = completeKernelTrfsSwapBatchMigration(
            report: report, ledger: &ledger
          ) { _, _ in
            adoptionCalls += 1
            return .invalidPublication
          }
          let slot = original.publication.slot
          let replacementActive = ledger.metadata(slot) != nil
          let replacementNonce = ledger.nonce(slot)
          let replacementRetired = ledger.retire(slot)
          return Outcome(
            migration: migration, adoptionCalls: adoptionCalls,
            originalNonce: original.publication.nonce, replacementNonce: replacementNonce,
            replacementActive: replacementActive, replacementRetired: replacementRetired)
        }
      }
    }

    let result = try XCTUnwrap(outcome)
    var expectedAbort = SwapPublicationAbortReport()
    expectedAbort.invalidPublicationEvidence = true
    XCTAssertEqual(
      result.migration,
      .adoptionFailed(
        publication: 0, completed: 0, adoption: .invalidPublication,
        abort: expectedAbort, tailAbandoned: true))
    XCTAssertEqual(result.adoptionCalls, 1)
    XCTAssertTrue(result.replacementActive)
    XCTAssertNotEqual(result.replacementNonce, result.originalNonce)
    XCTAssertTrue(result.replacementRetired)
  }


  /// The split batch composition wires its migration port to tarwin-mm's
  /// real adoption primitive, not a test double: the compressed object owner
  /// becomes swapped in the same transaction that releases its compressed
  /// storage, while the publication's initial ledger reference becomes that
  /// owner's reference without a spurious retain.
  func testMigrationUsesTarwinMMAdoptionForRealCompressedOwner() throws {
    let disk = MemoryDisk(blocks: 128)
    let volumeScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer {
      volumeScratch.deallocate()
      staging.deallocate()
    }
    var volume = TrfsVolume(media: disk, scratch: volumeScratch)!
    XCTAssertTrue(volume.formatBlank())
    let geometry = try XCTUnwrap(SwapFileGeometry(stride: 4096, slots: 1, ceiling: 1))
    let governor = try XCTUnwrap(SwapFileGovernor(device: .laptop, geometry: geometry))
    let backing = try XCTUnwrap(openBacking(volume: &volume, governor: governor, staging: staging))

    struct Outcome {
      var report: KernelTrfsSwapBatchReport
      var migration: KernelTrfsSwapMigrationOutcome
      var swapped: Bool
      var compressed: Bool
      var poolBytes: Int
      var references: UInt32?
      var destroyed: Bool
      var activeSlots: Int
    }

    var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
    var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
    var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
    var memoryIndex = MemoryObjectSpaceIndex()
    let resident = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { resident.deallocate() }

    let outcome = try objectSlots.withUnsafeMutableBufferPointer { objects in
      try entrySlots.withUnsafeMutableBufferPointer { entries in
        try pageSlots.withUnsafeMutableBufferPointer { pages -> Outcome in
          let bytes = UnsafeMutableRawBufferPointer(start: resident, count: 4096)
          guard let space = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: 1, pageSize: 4096),
            let object = space.create(kind: .anonymous, pages: 1)
          else { throw SwapTestSetupFailure() }

          var input = [UInt8](repeating: 0, count: 4096)
          for index in input.indices {
            input[index] = index % 128 < 112 ? 0x43 : UInt8(index % 241)
          }
          XCTAssertTrue(input.withUnsafeBytes { space.write(object, offset: 0, from: $0) })

          var poolStorageBytes = [UInt8](repeating: 0, count: 4096)
          var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 4)
          var tableEntries = [UInt16](repeating: 0, count: 4096)
          return try poolStorageBytes.withUnsafeMutableBufferPointer { poolStorage in
            try compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
              try tableEntries.withUnsafeMutableBufferPointer { tableStorage -> Outcome in
                guard var pool = CompressedSegment(
                  identity: 9105, storage: poolStorage, slots: compressedSlotBuffer),
                  var table = PageMatchTable(tableStorage)
                else { throw SwapTestSetupFailure() }
                var scratchBytes = [UInt8](repeating: 0, count: 4096)
                var ledgerStorage = [SwapSlot](repeating: SwapSlot(), count: 1)
                var keyBytes = swapTestKey(31)
                return try scratchBytes.withUnsafeMutableBufferPointer { scratch in
                  try ledgerStorage.withUnsafeMutableBufferPointer { ledgerSlots in
                    try keyBytes.withUnsafeMutableBufferPointer { keyBuffer -> Outcome in
                      guard let key = BootSwapKey(key: keyBuffer) else {
                        throw SwapTestSetupFailure()
                      }
                      guard space.compressPage(
                        object, page: 0, tagged: false, scratch: scratch,
                        pool: &pool, table: &table)
                      else { throw SwapTestSetupFailure() }
                      for _ in 0..<6 { pool.ageCompressedBlocks() }

                      var ledger = SwapLedger(slots: ledgerSlots, publishedSlots: 1)
                      var nonceBytes = [UInt8](repeating: 0, count: 24)
                      let report = nonceBytes.withUnsafeMutableBufferPointer { nonce in
                        executeKernelTrfsSwapBatch(
                          volume: volume, store: backing.store, segment: pool,
                          coldThreshold: machineColdnessThresholds().coldest,
                          blocks: 1,
                          metadata: { _ in SwapFrameMetadata(logicalBytes: 4096, tagged: false) },
                          ledger: &ledger, key: key, scratch: scratch, nonceScratch: nonce)
                      }
                      guard report.publicationCount == 1,
                        let publication = report.publication(0)
                      else { throw SwapTestSetupFailure() }

                      let migration = withKernelTrfsSwapPublicationAdoption(
                        space: space, pool: &pool
                      ) { adopt in
                        completeKernelTrfsSwapBatchMigration(
                          report: report, ledger: &ledger, adopt: adopt)
                      }
                      let swapped = space.pageSwapped(object, page: 0) == true
                      let compressed = space.pageCompressed(object, page: 0) == true
                      let poolBytes = pool.usedBytes
                      let references = ledger.referenceCount(publication.publication.slot)
                      let destroyed = space.destroy(
                        object, compressedPool: &pool, swapLedger: &ledger)
                      return Outcome(
                        report: report, migration: migration,
                        swapped: swapped, compressed: compressed,
                        poolBytes: poolBytes, references: references,
                        destroyed: destroyed, activeSlots: ledger.activeSlotCount())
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
    XCTAssertEqual(result.report.published, 1)
    XCTAssertEqual(result.migration, .complete(publications: 1))
    XCTAssertTrue(result.swapped)
    XCTAssertFalse(result.compressed)
    XCTAssertEqual(result.poolBytes, 0)
    XCTAssertEqual(result.references, 1)
    XCTAssertTrue(result.destroyed)
    XCTAssertEqual(result.activeSlots, 0)
  }


}
