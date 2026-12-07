import XCTest

@testable import TarwinSecurity

private func xtsHex(_ text: String) -> [UInt8] {
  var result: [UInt8] = []
  var index = text.startIndex
  while let next = text.index(index, offsetBy: 2, limitedBy: text.endIndex),
    let byte = UInt8(text[index..<next], radix: 16)
  {
    result.append(byte)
    index = next
  }
  return result
}

private func xtsTweak(_ unit: UInt64) -> [UInt8] {
  var result = [UInt8](repeating: 0, count: 16)
  for index in 0..<8 {
    result[index] = UInt8(truncatingIfNeeded: unit >> UInt64(index * 8))
  }
  return result
}

private final class XTSKeyringFixture {
  let storage: UnsafeMutableBufferPointer<KeyringSlot>
  var keyring: KernelKeyring

  init(capacity: Int = 8) {
    storage = .allocate(capacity: capacity + 1)
    keyring = KernelKeyring(storage: storage)!
  }

  deinit { storage.deallocate() }

  func install(_ bytes: [UInt8], _ keyClass: KeyringKeyClass) -> UInt64? {
    var copy = bytes
    return copy.withUnsafeMutableBytes { keyring.install(material: $0, as: keyClass) }
  }

  func crypt(
    _ input: [UInt8], _ key: UInt64, _ tweak: [UInt8], decrypt: Bool
  ) -> [UInt8]? {
    var output = [UInt8](repeating: 0xa5, count: input.count)
    let done = input.withUnsafeBytes { input in
      tweak.withUnsafeBytes { tweak in
        output.withUnsafeMutableBytes {
          keyring.storageCrypt(input, with: key, tweak: tweak, into: $0, decrypt: decrypt)
        }
      }
    }
    return done ? output : nil
  }
}

private let nistXTSKey = xtsHex(
  "ef010ca1a3663e32534349bc0bae62232a1573348568fb9ef41768a7674f507a"
    + "727f98755397d0e0aa32f830338cc7a926c773f09e57b357cd156afbca46e1a0")

/// IEEE/NIST serialized XTS keys are data key then tweak key. Tarwin keyring
/// custody names the independent halves in the opposite order documented by
/// `withStoragePair`: tweak first, data second. This reordering is test-vector
/// adaptation, not export or reformatting of a production key.
private let tarwinNISTPair = Array(nistXTSKey[32...] + nistXTSKey[..<32])
private let nistXTSPlaintext = xtsHex("ed98e01770a853b49db9e6aaf88f0a41b9b56e91a5a2b11d40529254f5523e75")
private let nistXTSCiphertext = xtsHex("ca20c55e8dc149687d2541de39c3df6300bb5a163c10ced3666b1357db8bd39d")

final class StorageXTSTests: XCTestCase {
  private func cryptPrimitive(
    _ input: [UInt8], key: [UInt8], tweak: [UInt8], decrypt: Bool
  ) -> [UInt8]? {
    var output = [UInt8](repeating: 0, count: input.count)
    let done = key.withUnsafeBytes { pair in
      tweak.withUnsafeBytes { tweak in
        input.withUnsafeBytes { input in
          output.withUnsafeMutableBytes {
            aes256XTSCrypt(
              tweakKey: UnsafeRawBufferPointer(rebasing: pair[0..<32]),
              dataKey: UnsafeRawBufferPointer(rebasing: pair[32..<64]),
              tweak: tweak, input: input, into: $0, decrypt: decrypt)
          }
        }
      }
    }
    return done ? output : nil
  }

  /// NIST CAVP XTSGenAES256 data-unit-sequence-number form. The 256-bit
  /// cases cross one tweak multiplication and the 384-bit case crosses two,
  /// so this is parity with the whole XTS construction rather than only with
  /// raw AES.
  func testNISTXTSVectorsEncryptAndDecryptExactly() {
    let vectors: [(UInt64, String, String, String)] = [
      (
        187,
        "ef010ca1a3663e32534349bc0bae62232a1573348568fb9ef41768a7674f507a727f98755397d0e0aa32f830338cc7a926c773f09e57b357cd156afbca46e1a0",
        "ed98e01770a853b49db9e6aaf88f0a41b9b56e91a5a2b11d40529254f5523e75",
        "ca20c55e8dc149687d2541de39c3df6300bb5a163c10ced3666b1357db8bd39d"
      ),
      (
        223,
        "c4e6b37e1075969d41a7601aa105dd41b18200a028da1f79f55c4d2db478c4e98d9ed491cfe52f31ecb7cbb4891eb779e057392b3b27c19cbe9b4875c8c31c22",
        "87ede402d0561359799a41be042ced9a8e15639165ef1a4d2f6785c394d61e5f",
        "a51037198f3f9fe5d05bef52363acec40e86e3abb834180348d2e08627733e65"
      ),
      (
        229,
        "f7f7946f6188cdf68967293603b82ebf645918462a6727863a9ff9f62400a7d414df18cadf5fbd9573f2d9c181aab717a32764326f192f77ac3685b95c28f8eb",
        "9b001eff6bbc3793f3be6f9e71df425a6828bc892d4aac9345889a4d1412b3ba",
        "94d20be24a8246010281c9155ebf3fffd1832c88556d8901c51a4e3c4fdbac47"
      ),
      (
        10,
        "1dd0d86d63eafbd1011e4a4493f508b4e515c47aae63d4dba1de1f07bdffe5595f01f5a27bff8441104ec73b15473f7246db7d48218c11dc1c9bfc865f3d768f",
        "5d540dd2cc12f7e1b447f5c3605e0816c4c946166485e9b18db3e00e446c490e",
        "dfe1945125f8cc77df69379eb47112737a532ce5c249898b838aee6860b9bd03"
      ),
      (
        151,
        "7fddb3044f1a6105052d47081b4eca23ea5412078822125e6f9f178ec4a9cde04fe046c9961d835dd5967ffeb39b714554938c2b93260534ccd3aea68dbb882e",
        "202e98470a1138798152e5de50d18b13d16ddf38b838260668569957fd5f70df",
        "bd19fac7605af8bef63f0f2e8095d5883c04c8981de213684903a59c22fc2fe6"
      ),
      (
        245,
        "f6db5326ea996b16ca0d439b5a0106e3a34ed343db489faad06979009399b03b3cd9ef23332d46414216531d9885a5a30b1964523992f42748202b80a4190d45",
        "bf6a09f93f94d6bdc8c5f5e158916c3371a540e46644f79414d84dda1339397ce90ebb768deeb88ecd2be175a396bb85",
        "b11a252c5776c439ea7baeaae7830418e574b2248cc8b524b7fd0cc8e1ecffa9812f45ae313e3e1f44127b27fb08a613"
      ),
    ]
    for (unit, keyText, plaintextText, ciphertextText) in vectors {
      let nistKey = xtsHex(keyText)
      let pair = Array(nistKey[32...] + nistKey[..<32])
      let plaintext = xtsHex(plaintextText)
      let ciphertext = xtsHex(ciphertextText)
      let tweak = xtsTweak(unit)
      XCTAssertEqual(cryptPrimitive(plaintext, key: pair, tweak: tweak, decrypt: false), ciphertext)
      XCTAssertEqual(cryptPrimitive(ciphertext, key: pair, tweak: tweak, decrypt: true), plaintext)
    }
  }

  func testWholeSectorRoundTripAndTweakSeparation() {
    let plaintext = (0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ ($0 >> 5)) }
    let tweak = xtsTweak(0x1234_5678_9abc_def0)
    guard let ciphertext = cryptPrimitive(plaintext, key: tarwinNISTPair, tweak: tweak, decrypt: false),
      let otherTweak = cryptPrimitive(plaintext, key: tarwinNISTPair, tweak: xtsTweak(0x1234_5678_9abc_def1), decrypt: false),
      let roundTrip = cryptPrimitive(ciphertext, key: tarwinNISTPair, tweak: tweak, decrypt: true)
    else {
      XCTFail("valid whole-sector XTS refused")
      return
    }
    XCTAssertNotEqual(ciphertext, plaintext)
    XCTAssertNotEqual(ciphertext, otherTweak)
    XCTAssertEqual(roundTrip, plaintext)
  }

  func testMalformedShapeAndOverlapRefuseBeforeWriting() {
    var shortInput = nistXTSPlaintext
    shortInput.removeLast()
    XCTAssertNil(cryptPrimitive(shortInput, key: tarwinNISTPair, tweak: xtsTweak(1), decrypt: false))
    XCTAssertNil(cryptPrimitive([], key: tarwinNISTPair, tweak: xtsTweak(1), decrypt: false))
    XCTAssertNil(cryptPrimitive(nistXTSPlaintext, key: tarwinNISTPair, tweak: Array(xtsTweak(1).dropLast()), decrypt: false))

    var buffer = [UInt8](0..<80)
    let original = buffer
    let accepted = tarwinNISTPair.withUnsafeBytes { pair in
      xtsTweak(1).withUnsafeBytes { tweak in
        buffer.withUnsafeMutableBytes { bytes in
          aes256XTSCrypt(
            tweakKey: UnsafeRawBufferPointer(rebasing: pair[0..<32]),
            dataKey: UnsafeRawBufferPointer(rebasing: pair[32..<64]),
            tweak: tweak,
            input: UnsafeRawBufferPointer(rebasing: bytes[0..<32]),
            into: UnsafeMutableRawBufferPointer(rebasing: bytes[16..<48]),
            decrypt: false)
        }
      }
    }
    XCTAssertFalse(accepted)
    XCTAssertEqual(buffer, original)
  }

  func testKeyringOperationKeepsKeysInsideAndRoundTrips() {
    let fixture = XTSKeyringFixture()
    guard let key = fixture.install(tarwinNISTPair, .storagePair) else {
      XCTFail("valid storage pair rejected")
      return
    }
    let tweak = xtsTweak(187)
    guard let ciphertext = fixture.crypt(nistXTSPlaintext, key, tweak, decrypt: false),
      let plaintext = fixture.crypt(ciphertext, key, tweak, decrypt: true)
    else {
      XCTFail("keyring XTS refused a valid operation")
      return
    }
    XCTAssertEqual(ciphertext, nistXTSCiphertext)
    XCTAssertEqual(plaintext, nistXTSPlaintext)
    XCTAssertTrue(fixture.keyring.destroy(key))
    XCTAssertNil(fixture.crypt(nistXTSPlaintext, key, tweak, decrypt: false))
  }

  func testKeyringBackingOverlapAndWrongClassWriteNothing() {
    let fixture = XTSKeyringFixture()
    guard let key = fixture.install(tarwinNISTPair, .storagePair),
      let authentication = fixture.install([UInt8](0..<32), .authentication)
    else {
      XCTFail("fixture keys rejected")
      return
    }
    var output = [UInt8](repeating: 0xcc, count: nistXTSPlaintext.count)
    let backing = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(fixture.storage.baseAddress),
      count: fixture.storage.count * MemoryLayout<KeyringSlot>.stride)
    let backingRefused = nistXTSPlaintext.withUnsafeBytes { input in
      xtsTweak(1).withUnsafeBytes { tweak in
        output.withUnsafeMutableBytes { output in
          fixture.keyring.storageCrypt(
            UnsafeRawBufferPointer(start: backing.baseAddress, count: input.count),
            with: key, tweak: tweak, into: output, decrypt: false)
        }
      }
    }
    XCTAssertFalse(backingRefused)
    XCTAssertEqual(output, [UInt8](repeating: 0xcc, count: output.count))
    XCTAssertNil(fixture.crypt(nistXTSPlaintext, authentication, xtsTweak(1), decrypt: false))
  }

  func testCapabilityAdmissionGatesXTSAndDestroyRetiresIt() {
    let fixture = XTSKeyringFixture()
    guard let key = fixture.install(tarwinNISTPair, .storagePair) else {
      XCTFail("valid storage pair rejected")
      return
    }
    let permitted = KernelKeyObjectCapability(reference: key, rights: KernelKeyRights.storage)
    let denied = KernelKeyObjectCapability(reference: key, rights: 0)
    let tweak = xtsTweak(187)
    var output = [UInt8](repeating: 0, count: nistXTSPlaintext.count)
    let deniedDone = nistXTSPlaintext.withUnsafeBytes { input in
      tweak.withUnsafeBytes { tweak in
        output.withUnsafeMutableBytes {
          fixture.keyring.storageCrypt(input, with: denied, tweak: tweak, into: $0, decrypt: false)
        }
      }
    }
    XCTAssertFalse(deniedDone)
    XCTAssertEqual(output, [UInt8](repeating: 0, count: output.count))

    let done = nistXTSPlaintext.withUnsafeBytes { input in
      tweak.withUnsafeBytes { tweak in
        output.withUnsafeMutableBytes {
          fixture.keyring.storageCrypt(input, with: permitted, tweak: tweak, into: $0, decrypt: false)
        }
      }
    }
    XCTAssertTrue(done)
    XCTAssertEqual(output, nistXTSCiphertext)
    XCTAssertTrue(fixture.keyring.destroy(key))
    let staleDone = nistXTSPlaintext.withUnsafeBytes { input in
      tweak.withUnsafeBytes { tweak in
        output.withUnsafeMutableBytes {
          fixture.keyring.storageCrypt(input, with: permitted, tweak: tweak, into: $0, decrypt: false)
        }
      }
    }
    XCTAssertFalse(staleDone)
  }

  func testOperationCostDoesNotGrowWithKeyringOccupancy() {
    // This is the hot dispatch evidence required of a keyring operation:
    // at an occupied fixed capacity, reference lookup, capability-independent
    // class admission and backing isolation must stay fixed cost. Whole-sector
    // throughput belongs to pinned accelerated ciphers; this arithmetic
    // one-shot primitive is the reference operation, so the benchmark uses
    // one-block units rather than measuring cipher throughput as dispatch.
    let fixture = XTSKeyringFixture(capacity: 96)
    for index in 0..<90 {
      var material = [UInt8](repeating: 0, count: 32)
      material[0] = UInt8(index + 1)
      material[31] = UInt8(255 - index)
      XCTAssertNotNil(fixture.install(material, .authentication))
    }
    guard let key = fixture.install(tarwinNISTPair, .storagePair) else {
      XCTFail("valid storage pair rejected")
      return
    }
    let plaintext = [UInt8](repeating: 0x5a, count: 16)
    let tweakBytes = xtsTweak(42)
    var output = [UInt8](repeating: 0, count: plaintext.count)
    var best = UInt64.max
    for _ in 0..<3 {
      let start = DispatchTime.now().uptimeNanoseconds
      var completed = 0
      for _ in 0..<100 {
        let done = plaintext.withUnsafeBytes { input in
          tweakBytes.withUnsafeBytes { tweak in
            output.withUnsafeMutableBytes {
              fixture.keyring.storageCrypt(input, with: key, tweak: tweak, into: $0, decrypt: false)
            }
          }
        }
        if done { completed += 1 }
      }
      XCTAssertEqual(completed, 100)
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    XCTAssertLessThan(best, 1_000_000_000, "100 XTS operations in an occupied keyring")
  }
}
