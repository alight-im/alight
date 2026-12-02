import XCTest

@testable import TRFS

private func bytes(hex s: String) -> [UInt8] {
  var out = [UInt8](), i = s.startIndex
  while i < s.endIndex {
    let j = s.index(i, offsetBy: 2)
    out.append(UInt8(s[i..<j], radix: 16)!)
    i = j
  }
  return out
}

private func cipherBlock(_ input: [UInt8]) -> CipherBlock {
  precondition(input.count == 16)
  var pair = (UInt64(0), UInt64(0))
  input.withUnsafeBytes { source in
    withUnsafeMutableBytes(of: &pair) { destination in
      destination.copyMemory(from: source)
    }
  }
  return CipherBlock(low: UInt64(littleEndian: pair.0), high: UInt64(littleEndian: pair.1))
}

private func bytes(_ block: CipherBlock) -> [UInt8] {
  var pair = (block.low.littleEndian, block.high.littleEndian)
  return withUnsafeBytes(of: &pair) { Array($0) }
}

final class Aes256XtsTests: XCTestCase {
  func testFips197Aes256KnownAnswerAndDecryptInverse() throws {
    let dataKey = bytes(hex: "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
    var tweakKey = dataKey
    tweakKey[0] ^= 1
    var cipher = try dataKey.withUnsafeBytes { data in
      try tweakKey.withUnsafeBytes { tweak in
        try XCTUnwrap(TrfsAes256XtsCipher(keyObject: 9, tweakKey: tweak, dataKey: data))
      }
    }
    let plaintext = cipherBlock(bytes(hex: "00112233445566778899aabbccddeeff"))
    let ciphertext = try XCTUnwrap(cipher.data(plaintext, decrypt: false))
    XCTAssertEqual(bytes(ciphertext), bytes(hex: "8ea2b7ca516745bfeafc49904b496089"))
    XCTAssertEqual(bytes(try XCTUnwrap(cipher.data(ciphertext, decrypt: true))), bytes(plaintext))
  }

  func testRejectsMissingKeysAndIdenticalHalves() {
    let key = [UInt8](repeating: 7, count: 32)
    key.withUnsafeBytes { bytes in
      XCTAssertNil(TrfsAes256XtsCipher(keyObject: 0, tweakKey: bytes, dataKey: bytes))
      XCTAssertNil(TrfsAes256XtsCipher(keyObject: 1, tweakKey: bytes, dataKey: bytes))
      XCTAssertNil(
        TrfsAes256XtsCipher(
          keyObject: 1, tweakKey: .init(rebasing: bytes[..<31]), dataKey: bytes))
    }
  }

  func testFirstNistXtsVectorThroughXtsSector() throws {
    let key = bytes(hex: "ef010ca1a3663e32534349bc0bae62232a1573348568fb9ef41768a7674f507a727f98755397d0e0aa32f830338cc7a926c773f09e57b357cd156afbca46e1a0")
    let plaintext = bytes(hex: "ed98e01770a853b49db9e6aaf88f0a41b9b56e91a5a2b11d40529254f5523e75")
    let expected = bytes(hex: "ca20c55e8dc149687d2541de39c3df6300bb5a163c10ced3666b1357db8bd39d")
    let cacheBuffer = UnsafeMutableRawBufferPointer.allocate(byteCount: plaintext.count, alignment: 16)
    let stageBuffer = UnsafeMutableRawBufferPointer.allocate(byteCount: plaintext.count, alignment: 16)
    defer {
      cacheBuffer.deallocate()
      stageBuffer.deallocate()
    }
    plaintext.withUnsafeBytes { cacheBuffer.copyMemory(from: $0) }
    let cache = try XCTUnwrap(SectorPin(physical: 0x100000, bytes: cacheBuffer))
    let stage = try XCTUnwrap(SectorPin(physical: 0x200000, bytes: stageBuffer))
    var cipher = try key[..<32].withUnsafeBytes { dataKey in
      try key[32...].withUnsafeBytes { tweakKey in
        try XCTUnwrap(TrfsAes256XtsCipher(keyObject: 1, tweakKey: tweakKey, dataKey: dataKey))
      }
    }
    var unit = XtsSector(
      unit: .init(block: 4, tweak: 187, keyObject: 1), cache: cache, staging: stage)!
    let erase: (UnsafeMutableRawBufferPointer) -> Void = {
      $0.initializeMemory(as: UInt8.self, repeating: 0)
    }
    var written = [UInt8]()
    XCTAssertTrue(
      unit.begin(read: false, cipher: &cipher, erase: erase) { _, _, _, _ in
        written = Array(stage.bytes)
        return true
      })
    XCTAssertEqual(
      unit.finish(transferred: plaintext.count, cipher: &cipher, drain: { true }, erase: erase),
      .completed)
    XCTAssertEqual(written, expected)

    // The same production cipher decrypts the ciphertext back to the vector plaintext.
    expected.withUnsafeBytes { stageBuffer.copyMemory(from: $0) }
    var reverse = XtsSector(
      unit: .init(block: 4, tweak: 187, keyObject: 1), cache: cache, staging: stage)!
    XCTAssertTrue(
      reverse.begin(read: true, cipher: &cipher, erase: erase) { _, _, _, _ in
        expected.withUnsafeBytes { stage.bytes.copyMemory(from: $0) }
        return true
      })
    XCTAssertEqual(
      reverse.finish(transferred: expected.count, cipher: &cipher, drain: { true }, erase: erase),
      .completed)
    XCTAssertEqual(Array(cache.bytes.prefix(plaintext.count)), plaintext)
  }
  /// Full-data-unit vector independently produced by the platform OpenSSL
  /// backend through Python cryptography. The fixed SHA-256 digests keep the
  /// vector compact while exercising all 256 data blocks and the GF tweak
  /// recurrence of one complete TRFS sector.
  func testOpenSslFullSectorXtsVector() throws {
    let key = bytes(hex: "031425364758697a8b9cadbecfe0f102132435465768798a9bacbdcedff0011205223f5c7996b3d0ed0a2744617e9bb8d5f20f2c496683a0bddaf714314e6b88")
    var plaintext = [UInt8](repeating: 0, count: 4096)
    for i in 0..<plaintext.count {
      plaintext[i] = UInt8(truncatingIfNeeded: i * 37 + (i / 16) * 11 + 0x42)
    }
    let plaintextDigest = bytes(hex: "4af5d145d0abd2d7a3f292f99a28a4e30a651f249c9828e63dab6b7c452a6481")
      .withUnsafeBytes { TrfsDigest($0)! }
    let ciphertextDigest = bytes(hex: "68d045b816df0111958c204be3b91840ae403b6c9d7bd89972e7b2292fab3946")
      .withUnsafeBytes { TrfsDigest($0)! }

    let cacheBuffer = UnsafeMutableRawBufferPointer.allocate(byteCount: plaintext.count, alignment: 16)
    let stageBuffer = UnsafeMutableRawBufferPointer.allocate(byteCount: plaintext.count, alignment: 16)
    defer {
      cacheBuffer.deallocate()
      stageBuffer.deallocate()
    }
    plaintext.withUnsafeBytes { cacheBuffer.copyMemory(from: $0) }
    let cache = try XCTUnwrap(SectorPin(physical: 0x100000, bytes: cacheBuffer))
    let stage = try XCTUnwrap(SectorPin(physical: 0x200000, bytes: stageBuffer))
    var cipher = try key[..<32].withUnsafeBytes { dataKey in
      try key[32...].withUnsafeBytes { tweakKey in
        try XCTUnwrap(TrfsAes256XtsCipher(keyObject: 1, tweakKey: tweakKey, dataKey: dataKey))
      }
    }
    let erase: (UnsafeMutableRawBufferPointer) -> Void = {
      $0.initializeMemory(as: UInt8.self, repeating: 0)
    }

    var written = [UInt8]()
    var unit = XtsSector(unit: .init(block: 4, tweak: 123456789, keyObject: 1), cache: cache, staging: stage)!
    XCTAssertTrue(
      unit.begin(read: false, cipher: &cipher, erase: erase) { _, _, _, _ in
        written = Array(stage.bytes)
        return true
      })
    XCTAssertEqual(
      unit.finish(transferred: plaintext.count, cipher: &cipher, drain: { true }, erase: erase),
      .completed)
    XCTAssertEqual(written.withUnsafeBytes { TrfsSHA256.hash($0) }, ciphertextDigest)

    // Decrypting the same data unit returns every plaintext block, not only the
    // vector's first cipher block.
    var reverse = XtsSector(unit: .init(block: 4, tweak: 123456789, keyObject: 1), cache: cache, staging: stage)!
    XCTAssertTrue(
      reverse.begin(read: true, cipher: &cipher, erase: erase) { _, _, _, _ in
        written.withUnsafeBytes { stage.bytes.copyMemory(from: $0) }
        return true
      })
    XCTAssertEqual(
      reverse.finish(transferred: plaintext.count, cipher: &cipher, drain: { true }, erase: erase),
      .completed)
    XCTAssertEqual(TrfsSHA256.hash(.init(cache.bytes)), plaintextDigest)
  }

}
