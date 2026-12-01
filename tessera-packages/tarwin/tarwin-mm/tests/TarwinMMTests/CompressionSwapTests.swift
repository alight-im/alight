import TarwinMM
import Testing

@Test func zstdFrameRoundTripAndValidation() {
  var zero = buffer(4096)
  var packed = buffer(4200)
  var restored = buffer(4096)
  var zstdTable = TestTable()
  let zeroResult = zstdLevel1Compress(zero, output: &packed, table: &zstdTable)
  #expect(zeroResult.ok)
  #expect(zeroResult.count < 64)
  #expect(zstdDecompress(packed, stored: zeroResult.count, output: &restored, logical: 4096))
  #expect((0..<4096).allSatisfy { restored.byteAt(UInt64($0)) == 0 })
  zero.putByte(100, value: 5)
  zero.putByte(2000, value: 9)
  let mixedResult = zstdLevel1Compress(zero, output: &packed, table: &zstdTable)
  #expect(mixedResult.ok)
  for i in 0..<4096 { restored.putByte(UInt64(i), value: 0) }
  #expect(zstdDecompress(packed, stored: mixedResult.count, output: &restored, logical: 4096))
  #expect(restored.byteAt(100) == 5)
  #expect(restored.byteAt(2000) == 9)
  #expect(!zstdDecompress(packed, stored: mixedResult.count - 1, output: &restored, logical: 4096))
  packed.putByte(4, value: 0x28)
  #expect(!zstdDecompress(packed, stored: mixedResult.count, output: &restored, logical: 4096))
}

@Test func zstdEmptyFrameRoundTrip() {
  let empty = buffer(0)
  var packed = buffer(16)
  var restored = buffer(0)
  var table = TestTable()
  let result = zstdLevel1Compress(empty, output: &packed, table: &table)
  #expect(result.ok)
  #expect(result.count == 9)
  #expect(zstdDecompress(packed, stored: result.count, output: &restored, logical: 0))
}

@Test func zstdCompressedBlockRoundTripCompressesRepeatedData() {
  var repeated = buffer(4096)
  for i in repeated.data.indices { repeated.data[i] = UInt8(i % 251) }
  var packed = buffer(4200)
  var restored = buffer(4096)
  var table = TestTable()
  let result = zstdLevel1Compress(repeated, output: &packed, table: &table)
  #expect(result.ok)
  #expect(result.count < 512)
  #expect(zstdDecompress(packed, stored: result.count, output: &restored, logical: 4096))
  #expect(restored.data == repeated.data)
}

@Test func zstdCompressedFrameWireFormatIsStable() {
  var input = buffer(20)
  for i in input.data.indices { input.data[i] = UInt8(i % 4) }
  var packed = buffer(64)
  var restored = buffer(20)
  var table = TestTable()
  let result = zstdLevel1Compress(input, output: &packed, table: &table)
  let expected: [UInt8] = [
    0x28, 0xb5, 0x2f, 0xfd, 0x20, 0x14, 0x5c, 0x00,
    0x00, 0x20, 0x00, 0x01, 0x02, 0x03, 0x01, 0x54,
    0x04, 0x02, 0x0d, 0x07, 0x01, 0x00, 0x00,
  ]
  #expect(result.ok)
  #expect(result.count == UInt64(expected.count))
  #expect(Array(packed.data.prefix(Int(result.count))) == expected)
  #expect(zstdDecompress(packed, stored: result.count, output: &restored, logical: 20))
  #expect(restored.data == input.data)
}

@Test func zstdCompressedBlocksUseIndependentMatches() {
  var fragmented = buffer(4096)
  var x: UInt32 = 29
  for chunk in stride(from: 0, to: 4096, by: 128) {
    for i in 0..<64 {
      x ^= x << 13; x ^= x >> 17; x ^= x << 5
      let value = UInt8(truncatingIfNeeded: x)
      fragmented.data[chunk + i] = value
      fragmented.data[chunk + 64 + i] = value
    }
  }
  var packed = buffer(4200)
  var restored = buffer(4096)
  var table = TestTable()
  let result = zstdLevel1Compress(fragmented, output: &packed, table: &table)
  #expect(result.ok)
  #expect(result.count < 2600)
  #expect(zstdDecompress(packed, stored: result.count, output: &restored, logical: 4096))
  #expect(restored.data == fragmented.data)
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

@Test func xchacha20VectorAndCounterBoundary() {
  let expectedHex = "b3f5fd44d1f0b4cd44afa4b98830d98ead81604d42128e4e119af97db2184d008a7f2997cdd1525a933634d0eb00b693694af58d4b129c479dc06f90d4847661816c253c7265420165c483438a488077ad7198e2876ea21fb914fbca98efefdf4b589e0142a428b1764a402a41013839dbd8821cd051f2531b6e7adb16cd79d2dccd"
  var expected: [UInt8] = []
  var hexIndex = expectedHex.startIndex
  while hexIndex < expectedHex.endIndex {
    let next = expectedHex.index(hexIndex, offsetBy: 2)
    guard let byte = UInt8(expectedHex[hexIndex..<next], radix: 16) else {
      Issue.record("bad test vector")
      return
    }
    expected.append(byte)
    hexIndex = next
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
  let encrypted = swapKey.apply(bytes: bytes, nonce: nonce, counter: 0)
  #expect(encrypted)
  #expect((0..<130).allSatisfy { bytes[$0] == expected[$0] })
  let decrypted = swapKey.apply(bytes: bytes, nonce: nonce, counter: 0)
  #expect(decrypted)
  #expect((0..<130).allSatisfy { bytes[$0] == UInt8(($0 * 7) & 255) })

  // The counter exhausts exactly at UInt32.max: one final block may use it,
  // but a second block would wrap to zero and reuse key stream.
  for i in 0..<65 { byteMemory[i] = UInt8(0x40 &+ i) }
  let boundaryBytes = UnsafeMutableBufferPointer(start: byteMemory, count: 65)
  var original = [UInt8](repeating: 0, count: 65)
  for i in 0..<65 { original[i] = boundaryBytes[i] }
  let overflowing = swapKey.apply(bytes: boundaryBytes, nonce: nonce, counter: UInt32.max)
  #expect(!overflowing)
  #expect((0..<65).allSatisfy { boundaryBytes[$0] == original[$0] })
  let oneBlockBytes = UnsafeMutableBufferPointer(start: byteMemory, count: 64)
  let finalBlock = swapKey.apply(bytes: oneBlockBytes, nonce: nonce, counter: UInt32.max)
  #expect(finalBlock)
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
