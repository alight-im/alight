import TarwinMM
import TarwinMMReclaim
import Testing

private func makeBatchFrame(_ seed: UInt8) -> ReclaimTestBytes {
  var frame = reclaimTestBuffer(4096)
  for i in frame.data.indices {
    frame.data[i] = i % 128 < 100 ? seed : UInt8(i % 241)
  }
  return frame
}

private func makeBatchKey(_ seed: UInt8) -> [UInt8] {
  var key = [UInt8](repeating: 0, count: 32)
  for i in key.indices { key[i] = seed &+ UInt8(i * 7) }
  return key
}

@Test func swapBatchPublishesDistinctColdBlocksAndKeepsCompressedCopies() {
  var backing = [UInt8](repeating: 0, count: 4096)
  var slotStorage = [CompressedSlot](repeating: CompressedSlot(), count: 8)
  backing.withUnsafeMutableBufferPointer { segmentStorage in
    slotStorage.withUnsafeMutableBufferPointer { segmentSlots in
      guard var segment = CompressedSegment(identity: 1301, storage: segmentStorage, slots: segmentSlots)
      else { Issue.record("segment"); return }
      var table = ReclaimTestTable()
      let firstFrame = makeBatchFrame(0x31)
      let secondFrame = makeBatchFrame(0x53)
      guard let first = segment.store(firstFrame, tagged: false, table: &table),
        let second = segment.store(secondFrame, tagged: false, table: &table)
      else { Issue.record("stores"); return }
      for _ in 0..<6 { segment.ageCompressedBlocks() }

      var ledgerStorage = [SwapSlot](repeating: SwapSlot(), count: 2)
      ledgerStorage.withUnsafeMutableBufferPointer { ledgerBuffer in
        var ledger = SwapLedger(slots: ledgerBuffer)
        var keyBytes = makeBatchKey(5)
        keyBytes.withUnsafeMutableBufferPointer { keyBuffer in
          guard let key = BootSwapKey(key: keyBuffer) else { Issue.record("key"); return }
          guard let geometry = SwapFileGeometry(stride: 4096, slots: 2, ceiling: 2)
          else { Issue.record("geometry"); return }
          var image = [UInt8](repeating: 0, count: 8192)
          var scratch = [UInt8](repeating: 0, count: 4096)
          var nonceBytes = [UInt8](repeating: 0, count: 24)
          let report = nonceBytes.withUnsafeMutableBufferPointer { nonce in
            scratch.withUnsafeMutableBufferPointer { scratchBuffer in
              image.withUnsafeMutableBufferPointer { imageBuffer in
                executeSwapBatch(
                  segment: segment,
                  coldThreshold: machineColdnessThresholds().coldest,
                  blocks: compactorPassBudget(),
                  metadata: { _ in SwapFrameMetadata(logicalBytes: 4096, tagged: false) },
                  ledger: &ledger, key: key, scratch: scratchBuffer,
                  swapOutput: { slot in
                    swapSlotWriteWindow(backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
                  }, nonceScratch: nonce)
              }
            }
          }

          #expect(report.attempted == 2)
          #expect(report.published == 2)
          #expect(report.skippedInvalid == 0)
          #expect(report.writeFailed == false)
          #expect(report.exhaustedCandidates == true)
          #expect(report.publicationCount == 2)
          guard let firstPublication = report.publication(0),
            let secondPublication = report.publication(1)
          else { Issue.record("publications"); return }
          #expect(firstPublication.source != secondPublication.source)
          #expect(firstPublication.sourceReferences == 1)
          #expect(secondPublication.sourceReferences == 1)
          #expect(firstPublication.publication.slot != secondPublication.publication.slot)
          #expect(
            report.ciphertextBytes
              == UInt64(firstPublication.publication.compressedBytes)
                + UInt64(secondPublication.publication.compressedBytes))
          // Publication is non-destructive: owner retargeting is what later
          // releases the compressed references, never write-out itself.
          let observedNoncopyable80 = segment.codec(first) == .lz4Reclaim
          #expect(observedNoncopyable80)
          let observedNoncopyable81 = segment.codec(second) == .lz4Reclaim
          #expect(observedNoncopyable81)

          // Authenticate, decrypt and decompress one publication end to end.
          var readScratch = [UInt8](
            repeating: 0, count: firstPublication.publication.compressedBytes + 64)
          var restored = reclaimTestBuffer(4096)
          let restoredOutcome = nonceBytes.withUnsafeMutableBufferPointer { nonce in
            readScratch.withUnsafeMutableBufferPointer { readBuffer -> SwapRestoreOutcome? in
              image.withUnsafeBufferPointer { immutable -> SwapRestoreOutcome? in
                guard let input = swapSlotReadWindow(
                  backing: UnsafeRawBufferPointer(immutable), geometry: geometry,
                  slot: UInt64(firstPublication.publication.slot),
                  compressedBytes: firstPublication.publication.compressedBytes)
                else { return nil }
                return restoreSwappedFrame(
                  ledger: ledger, key: key, slot: firstPublication.publication.slot,
                  swapInput: input, compressedScratch: readBuffer,
                  logicalOutput: &restored, nonceScratch: nonce)
              }
            }
          }
          guard case .restored? = restoredOutcome else { Issue.record("restore"); return }
          let expected = firstPublication.source == first ? firstFrame.data : secondFrame.data
          #expect(restored.data == expected)
        }
      }
    }
  }
}

@Test func swapBatchStopsWhenPassGlobalWriteOutFails() {
  var backing = [UInt8](repeating: 0, count: 4096)
  var slotStorage = [CompressedSlot](repeating: CompressedSlot(), count: 8)
  backing.withUnsafeMutableBufferPointer { segmentStorage in
    slotStorage.withUnsafeMutableBufferPointer { segmentSlots in
      guard var segment = CompressedSegment(identity: 1302, storage: segmentStorage, slots: segmentSlots)
      else { Issue.record("segment"); return }
      var table = ReclaimTestTable()
      let frame = makeBatchFrame(0x77)
      guard segment.store(frame, tagged: false, table: &table) != nil,
        segment.store(frame, tagged: false, table: &table) != nil
      else { Issue.record("stores"); return }
      for _ in 0..<6 { segment.ageCompressedBlocks() }

      var ledgerStorage = [SwapSlot](repeating: SwapSlot(), count: 1)
      ledgerStorage.withUnsafeMutableBufferPointer { ledgerBuffer in
        var ledger = SwapLedger(slots: ledgerBuffer)
        var keyBytes = makeBatchKey(9)
        keyBytes.withUnsafeMutableBufferPointer { keyBuffer in
          guard let key = BootSwapKey(key: keyBuffer) else { Issue.record("key"); return }
          guard let geometry = SwapFileGeometry(stride: 4096, slots: 1, ceiling: 1)
          else { Issue.record("geometry"); return }
          var image = [UInt8](repeating: 0, count: 4096)
          var scratch = [UInt8](repeating: 0, count: 4096)
          var nonceBytes = [UInt8](repeating: 0, count: 24)
          let report = nonceBytes.withUnsafeMutableBufferPointer { nonce in
            scratch.withUnsafeMutableBufferPointer { scratchBuffer in
              image.withUnsafeMutableBufferPointer { imageBuffer in
                executeSwapBatch(
                  segment: segment,
                  coldThreshold: machineColdnessThresholds().coldest,
                  blocks: compactorPassBudget(),
                  metadata: { _ in SwapFrameMetadata(logicalBytes: 4096, tagged: false) },
                  ledger: &ledger, key: key, scratch: scratchBuffer,
                  swapOutput: { slot in
                    swapSlotWriteWindow(backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
                  }, nonceScratch: nonce)
              }
            }
          }

          #expect(report.attempted == 2)
          #expect(report.published == 1)
          #expect(report.writeFailed == true)
          #expect(report.exhaustedCandidates == false)
          #expect(swapBatchWorkRemains(report, budget: compactorPassBudget()) == false)
          guard let published = report.publication(0) else { Issue.record("publication"); return }
          // Nothing was retargeted in this test, so abort is exact and the
          // compressed block remains the only copy throughout.
          #expect(abandonSwapPublication(ledger: &ledger, publication: published.publication))
          let observedNoncopyable161 = ledger.metadata(published.publication.slot) == nil
          #expect(observedNoncopyable161)
          let observedNoncopyable162 = segment.codec(published.source) == .lz4Reclaim
          #expect(observedNoncopyable162)
        }
      }
    }
  }
}

@Test func invalidOwnerMetadataIsSkippedWithoutBlockingLaterCandidates() {
  var backing = [UInt8](repeating: 0, count: 4096)
  var slotStorage = [CompressedSlot](repeating: CompressedSlot(), count: 8)
  backing.withUnsafeMutableBufferPointer { segmentStorage in
    slotStorage.withUnsafeMutableBufferPointer { segmentSlots in
      guard var segment = CompressedSegment(identity: 1303, storage: segmentStorage, slots: segmentSlots)
      else { Issue.record("segment"); return }
      var table = ReclaimTestTable()
      let frame = makeBatchFrame(0x27)
      guard let refused = segment.store(frame, tagged: false, table: &table),
        let wrongGeometry = segment.store(frame, tagged: false, table: &table),
        segment.store(frame, tagged: false, table: &table) != nil
      else { Issue.record("stores"); return }
      for _ in 0..<6 { segment.ageCompressedBlocks() }

      var ledgerStorage = [SwapSlot](repeating: SwapSlot(), count: 2)
      ledgerStorage.withUnsafeMutableBufferPointer { ledgerBuffer in
        var ledger = SwapLedger(slots: ledgerBuffer)
        var keyBytes = makeBatchKey(13)
        keyBytes.withUnsafeMutableBufferPointer { keyBuffer in
          guard let key = BootSwapKey(key: keyBuffer) else { Issue.record("key"); return }
          guard let geometry = SwapFileGeometry(stride: 4096, slots: 2, ceiling: 2)
          else { Issue.record("geometry"); return }
          var image = [UInt8](repeating: 0, count: 8192)
          var scratch = [UInt8](repeating: 0, count: 4096)
          var nonceBytes = [UInt8](repeating: 0, count: 24)
          let report = nonceBytes.withUnsafeMutableBufferPointer { nonce in
            scratch.withUnsafeMutableBufferPointer { scratchBuffer in
              image.withUnsafeMutableBufferPointer { imageBuffer in
                executeSwapBatch(
                  segment: segment,
                  coldThreshold: machineColdnessThresholds().coldest,
                  blocks: compactorPassBudget(),
                  metadata: { page in
                    if page == refused { return nil }
                    if page == wrongGeometry {
                      return SwapFrameMetadata(logicalBytes: 1, tagged: false)
                    }
                    return SwapFrameMetadata(logicalBytes: 4096, tagged: false)
                  },
                  ledger: &ledger, key: key, scratch: scratchBuffer,
                  swapOutput: { slot in
                    swapSlotWriteWindow(backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
                  }, nonceScratch: nonce)
              }
            }
          }
          #expect(report.attempted == 3)
          #expect(report.published == 1)
          #expect(report.skippedInvalid == 2)
          #expect(report.exhaustedCandidates == true)
          #expect(report.publication(0)?.source != refused)
          #expect(report.publication(0)?.source != wrongGeometry)
        }
      }
    }
  }
}

@Test func swapBatchWorkRemainsUsesTheClampedExecutionBudget() {
  var report = SwapBatchReport()
  report.attempted = swapBatchExecutionLimit()
  #expect(swapBatchWorkRemains(report, budget: swapBatchExecutionLimit()) == true)
  #expect(swapBatchWorkRemains(report, budget: swapBatchExecutionLimit() + 1) == true)
  report.exhaustedCandidates = true
  #expect(swapBatchWorkRemains(report, budget: swapBatchExecutionLimit()) == false)
  report.exhaustedCandidates = false
  report.writeFailed = true
  #expect(swapBatchWorkRemains(report, budget: swapBatchExecutionLimit()) == false)
}
