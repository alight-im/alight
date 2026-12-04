import TarwinMM
import TarwinMMReclaim
import Testing

private func makeSwapFrame() -> ReclaimTestBytes {
  var frame = reclaimTestBuffer(4096)
  for i in frame.data.indices {
    frame.data[i] = i % 128 < 100 ? 0x5a : UInt8(i % 241)
  }
  return frame
}

@Test func swapSlotWindowsFollowFixedStrideGeometryExactly() {
  guard let geometry = SwapFileGeometry(stride: 128, slots: 2, ceiling: 2)
  else { Issue.record(); return }
  var backing = [UInt8](repeating: 0, count: 256)
  backing.withUnsafeMutableBufferPointer { image in
    guard let first = swapSlotWriteWindow(backing: image, geometry: geometry, slot: 0),
      let second = swapSlotWriteWindow(backing: image, geometry: geometry, slot: 1)
    else { Issue.record("windows"); return }
    #expect(first.count == 128)
    #expect(second.count == 128)
    first[0] = 1
    second[0] = 2
    #expect(image[0] == 1)
    #expect(image[128] == 2)
    #expect(swapSlotWriteWindow(backing: image, geometry: geometry, slot: 2) == nil)
  }
  backing.withUnsafeBufferPointer { immutable in
    let raw = UnsafeRawBufferPointer(immutable)
    #expect(swapSlotReadWindow(
      backing: raw, geometry: geometry, slot: 1, compressedBytes: 17)?.count == 17)
    #expect(swapSlotReadWindow(
      backing: raw, geometry: geometry, slot: 1, compressedBytes: 129) == nil)
    #expect(swapSlotReadWindow(
      backing: raw, geometry: geometry, slot: 2, compressedBytes: 17) == nil)
  }
}

@Test func swapPublicationAuthenticationAndRetirementUseOnePersistentLedger() {
  var backing = [UInt8](repeating: 0, count: 4096)
  var slotStorage = [CompressedSlot](repeating: CompressedSlot(), count: 4)
  backing.withUnsafeMutableBufferPointer { segmentStorage in
    slotStorage.withUnsafeMutableBufferPointer { segmentSlots in
      guard var segment = CompressedSegment(identity: 78, storage: segmentStorage, slots: segmentSlots)
      else { Issue.record("segment"); return }
      var table = ReclaimTestTable()
      let frame = makeSwapFrame()
      guard let compressed = segment.store(frame, tagged: false, table: &table)
      else { Issue.record("store"); return }

      var ledgerStorage = [SwapSlot](repeating: SwapSlot(), count: 1)
      ledgerStorage.withUnsafeMutableBufferPointer { ledgerBuffer in
        var ledger = SwapLedger(slots: ledgerBuffer)
        var keyBytes = [UInt8](repeating: 0, count: 32)
        for i in keyBytes.indices { keyBytes[i] = UInt8(i * 5 + 1) }
        keyBytes.withUnsafeMutableBufferPointer { keyBuffer in
          guard let key = BootSwapKey(key: keyBuffer) else { Issue.record("key"); return }
          var nonceBytes = [UInt8](repeating: 0, count: 24)
          nonceBytes.withUnsafeMutableBufferPointer { nonce in
            var scratch = [UInt8](repeating: 0, count: 4096)
            guard let geometry = SwapFileGeometry(stride: 4096, slots: 1, ceiling: 1)
            else { Issue.record("geometry"); return }
            var image = [UInt8](repeating: 0xa5, count: 4096)
            let outcome = scratch.withUnsafeMutableBufferPointer { scratchBuffer -> SwapPublicationOutcome? in
              image.withUnsafeMutableBufferPointer { imageBuffer -> SwapPublicationOutcome? in
                publishCompressedPageToSwap(
                  segment: segment, page: compressed, logicalBytes: 4096, tagged: false,
                  ledger: &ledger, key: key, scratch: scratchBuffer,
                  swapOutput: { slot in
                    swapSlotWriteWindow(
                      backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
                  },
                  nonceScratch: nonce)
              }
            }
            guard case .published(let publication)? = outcome else {
              Issue.record("publish")
              return
            }

            // Composition scratch is pinned at stride size, not reallocated to
            // each compressed length; restoration slices the exact ciphertext
            // prefix itself before authentication and decryption.
            var readScratch = [UInt8](repeating: 0, count: publication.compressedBytes + 128)
            var restored = reclaimTestBuffer(4096)
            let restoredOutcome = image.withUnsafeBufferPointer { immutable -> SwapRestoreOutcome? in
              readScratch.withUnsafeMutableBufferPointer { readBuffer -> SwapRestoreOutcome? in
                guard let input = swapSlotReadWindow(
                  backing: UnsafeRawBufferPointer(immutable), geometry: geometry,
                  slot: UInt64(publication.slot), compressedBytes: publication.compressedBytes)
                else { return nil }
                return restoreSwappedFrame(
                  ledger: ledger, key: key, slot: publication.slot, swapInput: input,
                  compressedScratch: readBuffer, logicalOutput: &restored,
                  nonceScratch: nonce)
              }
            }
            guard case .restored(let restoredMetadata)? = restoredOutcome else {
              Issue.record("restore")
              return
            }
            #expect(restoredMetadata.logicalBytes == 4096)
            #expect(restoredMetadata.tagged == false)
            #expect(restoredMetadata.codec == .lz4Reclaim)
            #expect(restored.data == frame.data)
            // Reading did not retire the only copy; successful installation's
            // second half does.
            #expect(ledger.metadata(publication.slot) != nil)
            #expect(releaseSwapSlotAfterRestore(ledger: &ledger, slot: publication.slot))
            #expect(ledger.metadata(publication.slot) == nil)

            // Reuse the same single slot for a frame with the same extent.
            // The stale publication evidence must still not be able to retire
            // it: slot numbers recycle, per-boot publication nonces never do.
            let secondOutcome = scratch.withUnsafeMutableBufferPointer { scratchBuffer -> SwapPublicationOutcome? in
              image.withUnsafeMutableBufferPointer { imageBuffer -> SwapPublicationOutcome? in
                publishCompressedPageToSwap(
                  segment: segment, page: compressed, logicalBytes: 4096, tagged: false,
                  ledger: &ledger, key: key, scratch: scratchBuffer,
                  swapOutput: { slot in
                    swapSlotWriteWindow(
                      backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
                  },
                  nonceScratch: nonce)
              }
            }
            guard case .published(let second)? = secondOutcome else {
              Issue.record("second publish")
              return
            }
            #expect(second.slot == publication.slot)
            #expect(second.compressedBytes == publication.compressedBytes)
            #expect(abandonSwapPublication(ledger: &ledger, publication: publication) == false)
            #expect(ledger.metadata(second.slot) != nil)
            #expect(abandonSwapPublication(ledger: &ledger, publication: second))
            #expect(ledger.metadata(second.slot) == nil)
          }
        }
      }
    }
  }
}

@Test func tamperedSwapCiphertextNeverReachesTheLogicalFrame() {
  var backing = [UInt8](repeating: 0, count: 4096)
  var slotStorage = [CompressedSlot](repeating: CompressedSlot(), count: 4)
  backing.withUnsafeMutableBufferPointer { segmentStorage in
    slotStorage.withUnsafeMutableBufferPointer { segmentSlots in
      guard var segment = CompressedSegment(identity: 79, storage: segmentStorage, slots: segmentSlots)
      else { Issue.record("segment"); return }
      var table = ReclaimTestTable()
      let frame = makeSwapFrame()
      guard let compressed = segment.store(frame, tagged: false, table: &table)
      else { Issue.record("store"); return }
      var ledgerStorage = [SwapSlot](repeating: SwapSlot(), count: 1)
      ledgerStorage.withUnsafeMutableBufferPointer { ledgerBuffer in
        var ledger = SwapLedger(slots: ledgerBuffer)
        var keyBytes = [UInt8](repeating: 0x91, count: 32)
        keyBytes.withUnsafeMutableBufferPointer { keyBuffer in
          guard let key = BootSwapKey(key: keyBuffer) else { Issue.record("key"); return }
          var nonceBytes = [UInt8](repeating: 0, count: 24)
          nonceBytes.withUnsafeMutableBufferPointer { nonce in
            var scratch = [UInt8](repeating: 0, count: 4096)
            guard let geometry = SwapFileGeometry(stride: 4096, slots: 1, ceiling: 1)
            else { Issue.record("geometry"); return }
            var image = [UInt8](repeating: 0, count: 4096)
            let outcome = scratch.withUnsafeMutableBufferPointer { scratchBuffer -> SwapPublicationOutcome? in
              image.withUnsafeMutableBufferPointer { imageBuffer -> SwapPublicationOutcome? in
                publishCompressedPageToSwap(
                  segment: segment, page: compressed, logicalBytes: 4096, tagged: false,
                  ledger: &ledger, key: key, scratch: scratchBuffer,
                  swapOutput: { slot in
                    swapSlotWriteWindow(
                      backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
                  },
                  nonceScratch: nonce)
              }
            }
            guard case .published(let publication)? = outcome else {
              Issue.record("publish")
              return
            }
            image[0] ^= 1
            var readScratch = [UInt8](repeating: 0, count: publication.compressedBytes)
            var restored = reclaimTestBuffer(4096, fill: 0xaa)
            let outcomeAfterTamper = image.withUnsafeBufferPointer { immutable -> SwapRestoreOutcome? in
              readScratch.withUnsafeMutableBufferPointer { readBuffer -> SwapRestoreOutcome? in
                guard let input = swapSlotReadWindow(
                  backing: UnsafeRawBufferPointer(immutable), geometry: geometry,
                  slot: UInt64(publication.slot), compressedBytes: publication.compressedBytes)
                else { return nil }
                return restoreSwappedFrame(
                  ledger: ledger, key: key, slot: publication.slot, swapInput: input,
                  compressedScratch: readBuffer, logicalOutput: &restored,
                  nonceScratch: nonce)
              }
            }
            #expect(outcomeAfterTamper == .unreadableOrTampered)
            #expect(restored.data.allSatisfy { $0 == 0xaa })
            #expect(ledger.metadata(publication.slot) != nil)
          }
        }
      }
    }
  }
}
