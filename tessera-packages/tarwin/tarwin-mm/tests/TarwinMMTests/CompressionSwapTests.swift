@testable import TarwinMM
import Testing

@Test func zstdFrameRoundTripAndValidation() {
  var workspace = ZstdWorkspace()
  var zero = buffer(4096)
  var packed = buffer(4200)
  var restored = buffer(4096)
  var zstdTable = TestTable()
  let zeroResult = zstdLevel1Compress(zero, output: &packed, table: &zstdTable, workspace: &workspace)
  #expect(zeroResult.ok)
  #expect(zeroResult.count < 64)
  #expect(zstdDecompress(packed, stored: zeroResult.count, output: &restored, logical: 4096))
  #expect((0..<4096).allSatisfy { restored.byteAt(UInt64($0)) == 0 })
  zero.putByte(100, value: 5)
  zero.putByte(2000, value: 9)
  let mixedResult = zstdLevel1Compress(zero, output: &packed, table: &zstdTable, workspace: &workspace)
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
  var workspace = ZstdWorkspace()
  let empty = buffer(0)
  var packed = buffer(16)
  var restored = buffer(0)
  var table = TestTable()
  let result = zstdLevel1Compress(empty, output: &packed, table: &table, workspace: &workspace)
  #expect(result.ok)
  #expect(result.count == 9)
  #expect(zstdDecompress(packed, stored: result.count, output: &restored, logical: 0))
}

@Test func zstdCompressedBlockRoundTripCompressesRepeatedData() {
  var workspace = ZstdWorkspace()
  var repeated = buffer(4096)
  for i in repeated.data.indices { repeated.data[i] = UInt8(i % 251) }
  var packed = buffer(4200)
  var restored = buffer(4096)
  var table = TestTable()
  let result = zstdLevel1Compress(repeated, output: &packed, table: &table, workspace: &workspace)
  #expect(result.ok)
  #expect(result.count < 512)
  #expect(zstdDecompress(packed, stored: result.count, output: &restored, logical: 4096))
  #expect(restored.data == repeated.data)
}

@Test func zstdCompressedBlocksUseIndependentMatches() {
  var workspace = ZstdWorkspace()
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
  let result = zstdLevel1Compress(fragmented, output: &packed, table: &table, workspace: &workspace)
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
    #expect(ledger.slotCapacity() == 2)
    #expect(ledger.activeSlotCount() == 0)
    #expect(ledger.inactiveSlotCount() == 2)
    guard let first = ledger.publish(compressedBytes: 100, logicalBytes: 4096 + 128, tagged: true, codec: .lz4Reclaim),
      let nonceValue = ledger.nonce(first)
    else {
      Issue.record("publish")
      return
    }
    #expect(nonceValue == 1)
    #expect(ledger.activeSlotCount() == 1)
    #expect(ledger.inactiveSlotCount() == 1)
    let metadata = ledger.metadata(first)
    #expect(metadata?.compressedBytes == 100)
    #expect(metadata?.logicalBytes == 4096 + 128)
    #expect(metadata?.tagged == true)
    #expect(metadata?.codec == .lz4Reclaim)
    let retained = ledger.retainSlot(first)
    #expect(retained)
    #expect(ledger.activeSlotCount() == 1)
    let firstRetire = ledger.retire(first)
    let stillActiveAfterSharedDrop = ledger.metadata(first) != nil
    #expect(firstRetire && stillActiveAfterSharedDrop)
    #expect(ledger.activeSlotCount() == 1)
    let retired = ledger.retire(first)
    #expect(retired)
    #expect(ledger.activeSlotCount() == 0)
    #expect(ledger.inactiveSlotCount() == 2)
    let secondRetire = ledger.retire(first)
    #expect(!secondRetire)
  }

  var windowStorage = [SwapSlot](repeating: SwapSlot(), count: 4)
  windowStorage.withUnsafeMutableBufferPointer { slots in
    var ledger = SwapLedger(slots: slots, publishedSlots: 2)
    #expect(ledger.slotCapacity() == 4)
    #expect(ledger.publishedSlotCount() == 2)
    let firstWindowSlot = ledger.publish(
      compressedBytes: 100, logicalBytes: 4096, tagged: false, codec: .lz4Reclaim)
    #expect(firstWindowSlot != nil)
    let secondWindowSlot = ledger.publish(
      compressedBytes: 100, logicalBytes: 4096, tagged: false, codec: .lz4Reclaim)
    #expect(secondWindowSlot != nil)
    // Unpublished ceiling metadata is not writable file space before growth.
    let unpublishedSlot = ledger.publish(
      compressedBytes: 100, logicalBytes: 4096, tagged: false, codec: .lz4Reclaim)
    #expect(unpublishedSlot == nil)
    let oversizedGrowth = ledger.growPublishedSlots(to: 5)
    #expect(!oversizedGrowth)
    let growth = ledger.growPublishedSlots(to: 4)
    #expect(growth)
    #expect(ledger.publishedSlotCount() == 4)
    guard let grown = ledger.publish(
      compressedBytes: 100, logicalBytes: 4096, tagged: false, codec: .lz4Reclaim)
    else { Issue.record("publish after growth"); return }
    #expect(grown >= 2)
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

private func decodeHexBytes(_ hex: String) -> [UInt8]? {
  guard hex.count & 1 == 0 else { return nil }
  var output: [UInt8] = []
  output.reserveCapacity(hex.count / 2)
  var index = hex.startIndex
  while index < hex.endIndex {
    let next = hex.index(index, offsetBy: 2)
    guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
    output.append(byte)
    index = next
  }
  return output
}

@Test func xchacha20MatchesIndependentVectorAndCounterBoundary() {
  // draft-irtf-cfrg-xchacha-03, section A.3.2.2. This is an independent
  // XChaCha20 stream vector, not output recorded from Tarwin itself.
  guard let plaintext = decodeHexBytes("""
    5468652064686f6c65202870726f6e6f756e6365642022646f6c652229206973\
    20616c736f206b6e6f776e2061732074686520417369617469632077696c6420\
    646f672c2072656420646f672c20616e642077686973746c696e6720646f672e\
    2049742069732061626f7574207468652073697a65206f662061204765726d61\
    6e20736865706865726420627574206c6f6f6b73206d6f7265206c696b652061\
    206c6f6e672d6c656767656420666f782e205468697320686967686c7920656c\
    757369766520616e6420736b696c6c6564206a756d70657220697320636c6173\
    736966696564207769746820776f6c7665732c20636f796f7465732c206a6163\
    6b616c732c20616e6420666f78657320696e20746865207461786f6e6f6d6963\
    2066616d696c792043616e696461652e
    """),
    let expected = decodeHexBytes("""
    7d0a2e6b7f7c65a236542630294e063b7ab9b555a5d5149aa21e4ae1e4fbce87\
    ecc8e08a8b5e350abe622b2ffa617b202cfad72032a3037e76ffdcdc4376ee05\
    3a190d7e46ca1de04144850381b9cb29f051915386b8a710b8ac4d027b8b050f\
    7cba5854e028d564e453b8a968824173fc16488b8970cac828f11ae53cabd201\
    12f87107df24ee6183d2274fe4c8b1485534ef2c5fbc1ec24bfc3663efaa08bc\
    047d29d25043532db8391a8a3d776bf4372a6955827ccb0cdd4af403a7ce4c63\
    d595c75a43e045f0cce1f29c8b93bd65afc5974922f214a40b7c402cdb91ae73\
    c0b63615cdad0480680f16515a7ace9d39236464328a37743ffc28f4ddb324f4\
    d0f5bbdc270c65b1749a6efff1fbaa09536175ccd29fb9e6057b307320d31683\
    8a9c71f70b5b5907a66f7ea49aadc409
    """),
    plaintext.count == expected.count
  else {
    Issue.record("bad independent XChaCha20 vector")
    return
  }

  let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
  let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
  let byteMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: plaintext.count)
  defer {
    keyMemory.deallocate()
    nonceMemory.deallocate()
    byteMemory.deallocate()
  }
  for i in 0..<32 { keyMemory[i] = UInt8(0x80 + i) }
  // The vector's 24-byte IV is ASCII-ish bytes 40...58 with 57 followed by 58.
  let vectorNonce: [UInt8] = [
    0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47,
    0x48, 0x49, 0x4a, 0x4b, 0x4c, 0x4d, 0x4e, 0x4f,
    0x50, 0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x58,
  ]
  for i in 0..<24 { nonceMemory[i] = vectorNonce[i] }
  for i in plaintext.indices { byteMemory[i] = plaintext[i] }
  let key = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
  let nonce = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
  let bytes = UnsafeMutableBufferPointer(start: byteMemory, count: plaintext.count)
  guard let swapKey = BootSwapKey(key: key) else {
    Issue.record("key setup")
    return
  }
  let encrypted = swapKey.apply(bytes: bytes, nonce: nonce, counter: 1)
  #expect(encrypted)
  #expect((0..<bytes.count).allSatisfy { bytes[$0] == expected[$0] })
  let decrypted = swapKey.apply(bytes: bytes, nonce: nonce, counter: 1)
  #expect(decrypted)
  #expect((0..<bytes.count).allSatisfy { bytes[$0] == plaintext[$0] })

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

    // Authentication precedes decryption: one flipped ciphertext bit is
    // refused without touching the caller's output or retiring the only copy.
    swapImage[17] ^= 1
    for i in readBack.indices { readBack[i] = 0 }
    let tamperedRead = swapImage.withUnsafeBufferPointer { image in
      readBack.withUnsafeMutableBufferPointer { output in
        swapReadFrame(
          ledger: ledger, key: swapKey, slot: slot,
          swapInput: UnsafeRawBufferPointer(image), output: output,
          nonceScratch: nonceScratch)
      }
    }
    #expect(tamperedRead == nil)
    #expect(ledger.metadata(slot) != nil)
    #expect((0..<100).allSatisfy { readBack[$0] == 0 })
    swapImage[17] ^= 1
    let repairedRead = swapImage.withUnsafeBufferPointer { image in
      readBack.withUnsafeMutableBufferPointer { output in
        swapReadFrame(
          ledger: ledger, key: swapKey, slot: slot,
          swapInput: UnsafeRawBufferPointer(image), output: output,
          nonceScratch: nonceScratch)
      }
    }
    #expect(repairedRead != nil)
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

@Test func poly1305MatchesRFC8439Vector() {
  let keyBytes: [UInt8] = [
    0x85, 0xd6, 0xbe, 0x78, 0x57, 0x55, 0x6d, 0x33,
    0x7f, 0x44, 0x52, 0xfe, 0x42, 0xd5, 0x06, 0xa8,
    0x01, 0x03, 0x80, 0x8a, 0xfb, 0x0d, 0xb2, 0xfd,
    0x4a, 0xbf, 0xf6, 0xaf, 0x41, 0x49, 0xf5, 0x1b,
  ]
  let expected: [UInt8] = [
    0xa8, 0x06, 0x1d, 0xc1, 0x30, 0x51, 0x36, 0xc6,
    0xc2, 0x2b, 0x8b, 0xaf, 0x0c, 0x01, 0x27, 0xa9,
  ]
  var key = InlineArray<32, UInt8>(repeating: 0)
  for i in 0..<32 { key[i] = keyBytes[i] }
  var poly = Poly1305(key: key)
  var message = Array("Cryptographic Forum Research Group".utf8)
  message.withUnsafeBytes { bytes in
    poly.absorb(UnsafeRawBufferPointer(bytes))
  }
  let tag = poly.tag()
  for i in 0..<16 { #expect(tag[i] == expected[i]) }
}
