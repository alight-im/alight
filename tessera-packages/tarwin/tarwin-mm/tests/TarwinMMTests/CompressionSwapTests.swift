import TarwinMM
import Testing

@Test func zstdFrameRoundTripAndValidation() {
  var zero = buffer(4096)
  var packed = buffer(4200)
  var restored = buffer(4096)
  let zeroResult = zstdLevel1Compress(zero, output: &packed)
  #expect(zeroResult.ok)
  #expect(zeroResult.count < 64)
  #expect(zstdDecompress(packed, stored: zeroResult.count, output: &restored, logical: 4096))
  #expect((0..<4096).allSatisfy { restored.byteAt(UInt64($0)) == 0 })
  zero.putByte(100, value: 5)
  zero.putByte(2000, value: 9)
  let mixedResult = zstdLevel1Compress(zero, output: &packed)
  #expect(mixedResult.ok)
  for i in 0..<4096 { restored.putByte(UInt64(i), value: 0) }
  #expect(zstdDecompress(packed, stored: mixedResult.count, output: &restored, logical: 4096))
  #expect(restored.byteAt(100) == 5)
  #expect(restored.byteAt(2000) == 9)
  #expect(!zstdDecompress(packed, stored: mixedResult.count - 1, output: &restored, logical: 4096))
  packed.putByte(4, value: 0x28)
  #expect(!zstdDecompress(packed, stored: mixedResult.count, output: &restored, logical: 4096))
}

@Test func swapPolicyLedgerAndEncryption() {
  #expect(!swapAllowed(.phone))
  #expect(!swapAllowed(.tablet))
  #expect(!swapAllowed(.console))
  #expect(!swapAllowed(.homeDevice))
  #expect(swapAllowed(.laptop))
  #expect(swapAllowed(.desktop))
  #expect(swapAllowed(.server))

  var slotStorage = [SwapSlot](repeating: SwapSlot(), count: 2)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    var ledger = SwapLedger(slots: slots)
    guard let first = ledger.publish(compressedBytes: 100, logicalBytes: 4096 + 128, tagged: true, codec: .lz4Reclaim),
      let nonceValue = ledger.nonce(first)
    else {
      Issue.record("publish")
      return
    }
    #expect(nonceValue == 1)
    let metadata = ledger.metadata(first)
    #expect(metadata?.compressedBytes == 100)
    #expect(metadata?.logicalBytes == 4096 + 128)
    #expect(metadata?.tagged == true)
    #expect(metadata?.codec == .lz4Reclaim)
    let retained = ledger.retainSlot(first)
    #expect(retained)
    let firstRetire = ledger.retire(first)
    let stillActiveAfterSharedDrop = ledger.metadata(first) != nil
    #expect(firstRetire && stillActiveAfterSharedDrop)
    let retired = ledger.retire(first)
    #expect(retired)
    let secondRetire = ledger.retire(first)
    #expect(!secondRetire)
  }

  let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
  let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
  let byteMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 130)
  defer {
    keyMemory.deallocate()
    nonceMemory.deallocate()
    byteMemory.deallocate()
  }
  for i in 0..<32 { keyMemory[i] = UInt8(i &+ 1) }
  for i in 0..<130 { byteMemory[i] = UInt8((i * 7) & 255) }
  let key = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
  let nonce = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
  let bytes = UnsafeMutableBufferPointer(start: byteMemory, count: 130)
  guard swapNonceBytes(1, output: nonce), let swapKey = BootSwapKey(key: key) else {
    Issue.record("key setup")
    return
  }
  var original = [UInt8](repeating: 0, count: 130)
  for i in 0..<130 { original[i] = bytes[i] }
  let encrypted = swapKey.apply(bytes: bytes, nonce: nonce, counter: 1)
  #expect(encrypted)
  #expect(!(0..<130).allSatisfy { bytes[$0] == original[$0] })
  let decrypted = swapKey.apply(bytes: bytes, nonce: nonce, counter: 1)
  #expect(decrypted)
  #expect((0..<130).allSatisfy { bytes[$0] == original[$0] })
}

@Test func executableFileFaultsStillUseTheFilePager() {
  #expect(faultAction(.file, writable: false, executable: true) == .filePage)
  #expect(faultAction(nil, writable: false, executable: true) == .exception)
}

@Test func failedSwapBackingPublicationReleasesSlotAndNeverReusesNonce() {
  var slotStorage = [SwapSlot](repeating: SwapSlot(), count: 1)
  var keyBytes = [UInt8](repeating: 0x37, count: 32)
  var nonceBytes = [UInt8](repeating: 0, count: 24)
  let plaintext = [UInt8](repeating: 0x5a, count: 100)
  var shortImage = [UInt8](repeating: 0xa5, count: 99)
  var image = [UInt8](repeating: 0xa5, count: 120)
  keyBytes.withUnsafeMutableBufferPointer { keyBuffer in
    nonceBytes.withUnsafeMutableBufferPointer { nonce in
      slotStorage.withUnsafeMutableBufferPointer { slots in
        guard let key = BootSwapKey(key: keyBuffer) else {
          Issue.record("key")
          return
        }
        var ledger = SwapLedger(slots: slots)
        plaintext.withUnsafeBufferPointer { plain in
          let missing = swapWriteFrame(
            ledger: &ledger, key: key, compressed: UnsafeRawBufferPointer(plain),
            logicalBytes: 4096, tagged: false, codec: .lz4Reclaim,
            swapOutput: { _ in nil }, nonceScratch: nonce)
          let afterMissing = ledger.metadata(0)
          let short = shortImage.withUnsafeMutableBufferPointer { output in
            swapWriteFrame(
              ledger: &ledger, key: key, compressed: UnsafeRawBufferPointer(plain),
              logicalBytes: 4096, tagged: false, codec: .lz4Reclaim,
              swapOutput: { _ in output }, nonceScratch: nonce)
          }
          let afterShort = ledger.metadata(0)
          let written = image.withUnsafeMutableBufferPointer { output in
            swapWriteFrame(
              ledger: &ledger, key: key, compressed: UnsafeRawBufferPointer(plain),
              logicalBytes: 4096, tagged: false, codec: .lz4Reclaim,
              swapOutput: { _ in output }, nonceScratch: nonce)
          }
          let publicationNonce = ledger.nonce(0)
          #expect(missing == nil && afterMissing == nil && short == nil && afterShort == nil)
          #expect(written == 0 && publicationNonce == 3)
          #expect(shortImage.allSatisfy { $0 == 0xa5 })
          #expect(image[100..<120].allSatisfy { $0 == 0xa5 })
          #expect(!image[0..<100].elementsEqual(plaintext))
        }
      }
    }
  }
}

@Test func swapFrameWriteReadRoundTripAndValidation() {
  var slotStorage = [SwapSlot](repeating: SwapSlot(), count: 3)
  let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
  let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
  defer {
    keyMemory.deallocate()
    nonceMemory.deallocate()
  }
  for i in 0..<32 { keyMemory[i] = UInt8(i &* 5 &+ 1) }
  let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
  let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
  guard let swapKey = BootSwapKey(key: keyBuffer) else {
    Issue.record("key")
    return
  }

  slotStorage.withUnsafeMutableBufferPointer { slots in
    var ledger = SwapLedger(slots: slots)
    var plaintext = [UInt8](repeating: 0, count: 100)
    for i in 0..<100 { plaintext[i] = UInt8((i * 11) & 255) }
    var swapImage = [UInt8](repeating: 0, count: 100)
    var readBack = [UInt8](repeating: 0, count: 100)

    let written = plaintext.withUnsafeBufferPointer { plain in
      swapImage.withUnsafeMutableBufferPointer { image in
        swapWriteFrame(
          ledger: &ledger, key: swapKey, compressed: UnsafeRawBufferPointer(plain),
          logicalBytes: 4096 + 128, tagged: true, codec: .lz4Reclaim, swapOutput: { _ in image },
          nonceScratch: nonceScratch)
      }
    }
    guard let slot = written else {
      Issue.record("write")
      return
    }
    let ciphertextDiffers = !(0..<100).allSatisfy { swapImage[$0] == plaintext[$0] }
    #expect(ciphertextDiffers)

    let metadata = swapImage.withUnsafeBufferPointer { image in
      readBack.withUnsafeMutableBufferPointer { output in
        swapReadFrame(
          ledger: ledger, key: swapKey, slot: slot,
          swapInput: UnsafeRawBufferPointer(image), output: output,
          nonceScratch: nonceScratch)
      }
    }
    #expect(metadata?.logicalBytes == 4096 + 128)
    #expect(metadata?.tagged == true)
    #expect(metadata?.codec == .lz4Reclaim)
    #expect((0..<100).allSatisfy { readBack[$0] == plaintext[$0] })

    // Reading never retires: the frame survives until re-publication succeeds.
    let stillActive = ledger.metadata(slot) != nil
    let retired = ledger.retire(slot)
    let readAfterRetire = swapImage.withUnsafeBufferPointer { image in
      readBack.withUnsafeMutableBufferPointer { output in
        swapReadFrame(
          ledger: ledger, key: swapKey, slot: slot,
          swapInput: UnsafeRawBufferPointer(image), output: output,
          nonceScratch: nonceScratch)
      }
    }
    #expect(stillActive && retired && readAfterRetire == nil)

    // Identical plaintexts publish distinct ciphertext under distinct nonces.
    var imageA = [UInt8](repeating: 0, count: 100)
    var imageB = [UInt8](repeating: 0, count: 100)
    let pairWritten = plaintext.withUnsafeBufferPointer { plain in
      imageA.withUnsafeMutableBufferPointer { a in
        imageB.withUnsafeMutableBufferPointer { b in
          let first = swapWriteFrame(
            ledger: &ledger, key: swapKey, compressed: UnsafeRawBufferPointer(plain),
            logicalBytes: 4096, tagged: false, codec: .lz4Reclaim, swapOutput: { _ in a },
            nonceScratch: nonceScratch)
          let second = swapWriteFrame(
            ledger: &ledger, key: swapKey, compressed: UnsafeRawBufferPointer(plain),
            logicalBytes: 4096, tagged: false, codec: .lz4Reclaim, swapOutput: { _ in b },
            nonceScratch: nonceScratch)
          return first != nil && second != nil
        }
      }
    }
    let imagesDiffer = !(0..<100).allSatisfy { imageA[$0] == imageB[$0] }
    #expect(pairWritten && imagesDiffer)

    // Validation rejects garbage logical sizes and mismatched buffers.
    var tiny = [UInt8](repeating: 0, count: 99)
    let badLogical = plaintext.withUnsafeBufferPointer { plain in
      swapImage.withUnsafeMutableBufferPointer { image in
        swapWriteFrame(
          ledger: &ledger, key: swapKey, compressed: UnsafeRawBufferPointer(plain),
          logicalBytes: 4000, tagged: false, codec: .lz4Reclaim, swapOutput: { _ in image },
          nonceScratch: nonceScratch)
      }
    }
    let badLength = plaintext.withUnsafeBufferPointer { plain in
      tiny.withUnsafeMutableBufferPointer { image in
        swapWriteFrame(
          ledger: &ledger, key: swapKey, compressed: UnsafeRawBufferPointer(plain),
          logicalBytes: 4096, tagged: false, codec: .lz4Reclaim, swapOutput: { _ in image },
          nonceScratch: nonceScratch)
      }
    }
    #expect(badLogical == nil && badLength == nil)
  }
}
