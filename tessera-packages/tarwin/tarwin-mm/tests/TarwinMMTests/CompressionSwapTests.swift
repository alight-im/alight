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
    guard let first = ledger.publish(compressedBytes: 100, logicalBytes: 4096 + 128, tagged: true),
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
