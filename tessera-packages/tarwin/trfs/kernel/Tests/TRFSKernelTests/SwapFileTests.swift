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

          var ciphertextScratch = [UInt8](repeating: 0, count: 4096)
          var decryptScratch = [UInt8](repeating: 0, count: 4096)
          var restored = SwapTestFrame(data: [UInt8](repeating: 0, count: 4096))
          let restoredOutcome = ciphertextScratch.withUnsafeMutableBufferPointer { ciphertext in
            decryptScratch.withUnsafeMutableBufferPointer { decrypt in
              nonceBytes.withUnsafeMutableBufferPointer { nonce in
                restoreKernelTrfsSwapFrame(
                  volume: volume, store: backing.store, ledger: ledger, key: key,
                  slot: firstPublication.publication.slot,
                  ciphertextScratch: ciphertext, compressedScratch: decrypt,
                  logicalOutput: &restored, nonceScratch: nonce)
              }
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
      let preparation = governor.prepareWrite(ledger: &ledger) { slots, bytes in
        seenTarget = (slots, bytes)
        return kernelTrfsSwapBackingCovers(
          store: backing.store, geometry: openingGeometry, targetSlots: slots, targetBytes: bytes)
      }
      XCTAssertEqual(seenTarget?.0, 8)
      XCTAssertEqual(seenTarget?.1, 8 * 4096)
      guard case .grew(let occupancy, from: 4, to: 8) = preparation else {
        return XCTFail("growth was not adopted: \(preparation)")
      }
      XCTAssertEqual(occupancy.usedSlots, 4)
      XCTAssertEqual(occupancy.freeSlots, 4)
      XCTAssertEqual(ledger.publishedSlotCount(), 8)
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

        var exactScratch = [UInt8](repeating: 0, count: 4096)
        var tinyScratch = [UInt8](repeating: 0, count: 1)
        let readsBeforeTiny = disk.reads
        let tinyFits = tinyScratch.withUnsafeMutableBufferPointer { scratch in
          loadKernelTrfsSwapCiphertext(
            volume: volume, store: backing.store, ledger: ledger, slot: slot,
            ciphertextScratch: scratch) != nil
        }
        XCTAssertFalse(tinyFits)
        XCTAssertEqual(disk.reads, readsBeforeTiny)
        let exactCount = exactScratch.withUnsafeMutableBufferPointer { scratch -> Int? in
          guard let ciphertext = loadKernelTrfsSwapCiphertext(
            volume: volume, store: backing.store, ledger: ledger, slot: slot,
            ciphertextScratch: scratch)
          else { return nil }
          return ciphertext.count
        }
        XCTAssertEqual(exactCount, ledger.metadata(slot)?.compressedBytes)
        XCTAssertGreaterThan(disk.reads, readsBeforeTiny)

        var shortOutput = SwapTestFrame(data: [UInt8](repeating: 0, count: 4095))
        var output = SwapTestFrame(data: [UInt8](repeating: 0, count: 4096))
        var ciphertextScratch = [UInt8](repeating: 0, count: 4096)
        var compressedScratch = [UInt8](repeating: 0, count: 4096)
        let readsBeforeInvalid = disk.reads
        let invalid = ciphertextScratch.withUnsafeMutableBufferPointer { ciphertext in
          compressedScratch.withUnsafeMutableBufferPointer { compressed in
            nonceBytes.withUnsafeMutableBufferPointer { nonce in
              restoreKernelTrfsSwapFrame(
                volume: volume, store: backing.store, ledger: ledger, key: key, slot: slot,
                ciphertextScratch: ciphertext, compressedScratch: compressed,
                logicalOutput: &shortOutput, nonceScratch: nonce)
            }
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
        let tampered = ciphertextScratch.withUnsafeMutableBufferPointer { ciphertext in
          compressedScratch.withUnsafeMutableBufferPointer { compressed in
            nonceBytes.withUnsafeMutableBufferPointer { nonce in
              restoreKernelTrfsSwapFrame(
                volume: volume, store: backing.store, ledger: ledger, key: key, slot: slot,
                ciphertextScratch: ciphertext, compressedScratch: compressed,
                logicalOutput: &output, nonceScratch: nonce)
            }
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

  /// The migration half is commit ordered and cardinality exact. A completed
  /// clone-shared publication keeps one ledger reference for every owner,
  /// while a later all-or-nothing refusal abandons only its own unconsumed
  /// publication: the retained clone references and the original publication
  /// reference all leave the ledger before the slot can recur.
  func testMigrationRetainsSharedSlotsAndAbandonsUnconsumedTail() throws {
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
          ) { evidence in
            if migrationCalls == 0 { firstCallReferences = evidence.sourceReferences }
            migrationCalls += 1
            return migrationCalls == 1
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
    XCTAssertEqual(result.migration, .migrationRefused(publication: 1, completed: 1))
    XCTAssertEqual(result.migrationCalls, 2)
    XCTAssertEqual(result.firstCallReferences, 2)
    XCTAssertTrue(result.firstActive)
    XCTAssertFalse(result.secondActive)
    XCTAssertEqual(result.firstReleaseCount, 2)
    XCTAssertNotEqual(result.firstSlot, result.secondSlot)
  }

}
