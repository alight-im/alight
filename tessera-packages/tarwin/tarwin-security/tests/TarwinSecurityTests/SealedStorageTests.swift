import XCTest

@testable import TarwinSecurity

// Behavior tests of sealed storage (Tarwin.md sections 9.4 and 25.7,
// decision SE-072): the round trip, the canonical blob's self-describing
// form, and the exact fail-closed refusal behavior for every way a blob,
// key, nonce or context can be wrong.

private final class SealingKeyring {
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

  func seal(
    _ key: UInt64, context: [UInt8], plaintext: [UInt8], nonce: [UInt8]
  ) -> [UInt8]? {
    guard let total = sealedStorageByteCount(
      payloadBytes: plaintext.count, contextBytes: context.count)
    else { return nil }
    var output = [UInt8](repeating: 0, count: total)
    let done = context.withUnsafeBytes { context in
      plaintext.withUnsafeBytes { plaintext in
        nonce.withUnsafeBytes { nonce in
          output.withUnsafeMutableBytes {
            sealStorage(
              keyring: keyring, key: key, context: context, plaintext: plaintext,
              nonce: nonce, into: $0)
          }
        }
      }
    }
    return done ? output : nil
  }

  func unseal(_ key: UInt64, context: [UInt8], sealed: [UInt8], payloadBytes: Int) -> [UInt8]?? {
    var output = [UInt8](repeating: 0xaa, count: payloadBytes)
    let done = context.withUnsafeBytes { context in
      sealed.withUnsafeBytes { sealed in
        output.withUnsafeMutableBytes {
          unsealStorage(keyring: keyring, key: key, context: context, sealed: sealed, into: $0)
        }
      }
    }
    return done ? .some(output) : nil
  }
}

private func sealingKeyBytes(_ seed: UInt8) -> [UInt8] {
  [UInt8](repeating: seed, count: 32)
}

private let testNonce = [UInt8](1...16)

final class SealedStorageTests: XCTestCase {
  func testRoundTripReturnsTheExactBytes() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(7), .sealing)!
    let plaintext = [UInt8]("user credential vault record".utf8)
    let context = [UInt8]("tessera.vault.user".utf8)
    guard let sealed = fixture.seal(key, context: context, plaintext: plaintext, nonce: testNonce)
    else {
      XCTFail("sealing a blob refused")
      return
    }
    XCTAssertNotEqual(
      [UInt8](sealed[36 + context.count..<(36 + context.count + plaintext.count)]), plaintext)
    let opened = fixture.unseal(key, context: context, sealed: sealed, payloadBytes: plaintext.count)
    XCTAssertEqual(opened ?? nil, plaintext)
  }

  func testEmptyPayloadRoundTrips() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(9), .sealing)!
    let context = [UInt8]("empty".utf8)
    guard let sealed = fixture.seal(key, context: context, plaintext: [], nonce: testNonce) else {
      XCTFail("sealing an empty blob refused")
      return
    }
    let opened = fixture.unseal(key, context: context, sealed: sealed, payloadBytes: 0)
    XCTAssertEqual(opened ?? nil, [])
  }

  func testTwoNoncesGiveUnrelatedCiphertexts() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(11), .sealing)!
    let plaintext = [UInt8](repeating: 0x5a, count: 64)
    let context = [UInt8]("nonce".utf8)
    let first = fixture.seal(key, context: context, plaintext: plaintext, nonce: testNonce)
    let second = fixture.seal(
      key, context: context, plaintext: plaintext, nonce: [UInt8](repeating: 9, count: 16))
    guard let first, let second else {
      XCTFail("sealing refused")
      return
    }
    XCTAssertNotEqual(first, second)
  }

  func testChangedCiphertextByteNeverOpens() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(13), .sealing)!
    let plaintext = [UInt8]("tamper target".utf8)
    let context = [UInt8]("tamper".utf8)
    guard var sealed = fixture.seal(key, context: context, plaintext: plaintext, nonce: testNonce)
    else {
      XCTFail("sealing refused")
      return
    }
    sealed[36 + context.count] ^= 1
    let opened = fixture.unseal(key, context: context, sealed: sealed, payloadBytes: plaintext.count)
    XCTAssertNil(opened ?? nil)
  }

  func testChangedTagByteNeverOpens() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(15), .sealing)!
    let plaintext = [UInt8]("tag target".utf8)
    let context = [UInt8]("tag".utf8)
    guard var sealed = fixture.seal(key, context: context, plaintext: plaintext, nonce: testNonce)
    else {
      XCTFail("sealing refused")
      return
    }
    sealed[sealed.count - 1] ^= 0x80
    let opened = fixture.unseal(key, context: context, sealed: sealed, payloadBytes: plaintext.count)
    XCTAssertNil(opened ?? nil)
  }

  func testChangedStoredNonceNeverOpens() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(17), .sealing)!
    let plaintext = [UInt8]("nonce target".utf8)
    let context = [UInt8]("n".utf8)
    guard var sealed = fixture.seal(key, context: context, plaintext: plaintext, nonce: testNonce)
    else {
      XCTFail("sealing refused")
      return
    }
    sealed[20] ^= 1
    let opened = fixture.unseal(key, context: context, sealed: sealed, payloadBytes: plaintext.count)
    XCTAssertNil(opened ?? nil)
  }

  func testAnotherContextNeverOpens() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(19), .sealing)!
    let plaintext = [UInt8]("context target".utf8)
    let context = [UInt8]("boot state A".utf8)
    guard let sealed = fixture.seal(key, context: context, plaintext: plaintext, nonce: testNonce)
    else {
      XCTFail("sealing refused")
      return
    }
    // A blob sealed into one boot state opens in no other, even of the same length.
    let other = [UInt8]("boot state B".utf8)
    let opened = fixture.unseal(key, context: other, sealed: sealed, payloadBytes: plaintext.count)
    XCTAssertNil(opened ?? nil)
  }

  func testAnotherKeyNeverOpens() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(21), .sealing)!
    let second = fixture.install(sealingKeyBytes(22), .sealing)!
    let plaintext = [UInt8]("key target".utf8)
    let context = [UInt8]("k".utf8)
    guard let sealed = fixture.seal(key, context: context, plaintext: plaintext, nonce: testNonce)
    else {
      XCTFail("sealing refused")
      return
    }
    let opened = fixture.unseal(second, context: context, sealed: sealed, payloadBytes: plaintext.count)
    XCTAssertNil(opened ?? nil)
  }

  func testDestroyedKeyNeverOpens() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(23), .sealing)!
    let plaintext = [UInt8]("destroyed".utf8)
    let context = [UInt8]("d".utf8)
    guard let sealed = fixture.seal(key, context: context, plaintext: plaintext, nonce: testNonce)
    else {
      XCTFail("sealing refused")
      return
    }
    XCTAssertTrue(fixture.keyring.destroy(key))
    let opened = fixture.unseal(key, context: context, sealed: sealed, payloadBytes: plaintext.count)
    XCTAssertNil(opened ?? nil)
  }

  func testKeyOfAnotherClassSealsNothing() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(25), .authentication)!
    let plaintext = [UInt8]("wrong class".utf8)
    let context = [UInt8]("w".utf8)
    XCTAssertNil(fixture.seal(key, context: context, plaintext: plaintext, nonce: testNonce))
  }

  func testRefusalWritesNoPlaintextByte() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(27), .sealing)!
    let plaintext = [UInt8]("sentinel".utf8)
    let context = [UInt8]("s".utf8)
    guard var sealed = fixture.seal(key, context: context, plaintext: plaintext, nonce: testNonce)
    else {
      XCTFail("sealing refused")
      return
    }
    sealed[sealed.count - 3] ^= 1
    var output = [UInt8](repeating: 0xaa, count: plaintext.count)
    let done = context.withUnsafeBytes { context in
      sealed.withUnsafeBytes { sealed in
        output.withUnsafeMutableBytes {
          unsealStorage(keyring: fixture.keyring, key: key, context: context, sealed: sealed, into: $0)
        }
      }
    }
    XCTAssertFalse(done)
    XCTAssertEqual(output, [UInt8](repeating: 0xaa, count: plaintext.count))
  }

  func testTruncatedAndExtendedBlobsNeverOpen() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(29), .sealing)!
    let plaintext = [UInt8]("length target".utf8)
    let context = [UInt8]("l".utf8)
    guard let sealed = fixture.seal(key, context: context, plaintext: plaintext, nonce: testNonce)
    else {
      XCTFail("sealing refused")
      return
    }
    XCTAssertNil(
      fixture.unseal(
        key, context: context, sealed: [UInt8](sealed.dropLast()), payloadBytes: plaintext.count)
        ?? nil)
    XCTAssertNil(
      fixture.unseal(
        key, context: context, sealed: sealed + [0], payloadBytes: plaintext.count) ?? nil)
    XCTAssertNil(
      fixture.unseal(
        key, context: context, sealed: [UInt8](sealed.prefix(20)), payloadBytes: plaintext.count)
        ?? nil)
  }

  func testWrongMagicFlagsAndLengthsNeverOpen() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(31), .sealing)!
    let plaintext = [UInt8]("header target".utf8)
    let context = [UInt8]("h".utf8)
    guard let sealed = fixture.seal(key, context: context, plaintext: plaintext, nonce: testNonce)
    else {
      XCTFail("sealing refused")
      return
    }
    var badMagic = sealed
    badMagic[0] ^= 1
    XCTAssertNil(
      fixture.unseal(key, context: context, sealed: badMagic, payloadBytes: plaintext.count) ?? nil)
    var badFlags = sealed
    badFlags[16] = 1
    XCTAssertNil(
      fixture.unseal(key, context: context, sealed: badFlags, payloadBytes: plaintext.count) ?? nil)
    var badLength = sealed
    badLength[4] &+= 1
    XCTAssertNil(
      fixture.unseal(key, context: context, sealed: badLength, payloadBytes: plaintext.count) ?? nil)
    var badContextLength = sealed
    badContextLength[12] &+= 1
    XCTAssertNil(
      fixture.unseal(key, context: context, sealed: badContextLength, payloadBytes: plaintext.count)
        ?? nil)
  }

  func testStoredContextCannotBeRewrittenToTheExpectedOne() {
    // A blob carried into a purpose it was not sealed for is refused even
    // when an attacker rewrites the stored context to the expected bytes:
    // the tag covers the original context through the keyring proof.
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(33), .sealing)!
    let plaintext = [UInt8]("binding target".utf8)
    let context = [UInt8]("purpose.x".utf8)
    guard var sealed = fixture.seal(key, context: context, plaintext: plaintext, nonce: testNonce)
    else {
      XCTFail("sealing refused")
      return
    }
    let replacement = [UInt8]("purpose.y".utf8)
    for byte in 0..<replacement.count { sealed[36 + byte] = replacement[byte] }
    let opened = fixture.unseal(
      key, context: replacement, sealed: sealed, payloadBytes: plaintext.count)
    XCTAssertNil(opened ?? nil)
  }

  func testSealingWithTruncatedNonceRefuses() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(35), .sealing)!
    let plaintext = [UInt8]("nonce length".utf8)
    let context = [UInt8]("n".utf8)
    XCTAssertNil(
      fixture.seal(key, context: context, plaintext: plaintext, nonce: [UInt8](1...15)))
  }

  /// A key refusal is part of the canonical serialization boundary too:
  /// the caller's output is not left holding a header for a blob whose
  /// cryptographic body was never produced.
  func testSealingSetupFailureWritesNothing() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(36), .authentication)!
    let plaintext = [UInt8]("unwritten sealed blob".utf8)
    let context = [UInt8]("setup".utf8)
    guard let total = sealedStorageByteCount(
      payloadBytes: plaintext.count, contextBytes: context.count)
    else {
      XCTFail("byte count refused")
      return
    }
    var output = [UInt8](repeating: 0xa5, count: total)
    let done = context.withUnsafeBytes { context in
      plaintext.withUnsafeBytes { plaintext in
        testNonce.withUnsafeBytes { nonce in
          output.withUnsafeMutableBytes {
            sealStorage(
              keyring: fixture.keyring, key: key, context: context,
              plaintext: plaintext, nonce: nonce, into: $0)
          }
        }
      }
    }
    XCTAssertFalse(done)
    XCTAssertEqual(output, [UInt8](repeating: 0xa5, count: total))
  }

  private func wrappedStorageBytes(
    of fixture: SealingKeyring, key: UInt64, count: Int
  ) -> UnsafeMutableRawBufferPointer {
    let slot = Int(key & 0xffff_ffff) - 1
    let wrappedOffset = MemoryLayout<KeyringSlot>.offset(of: \.wrapped)!
    let base = UnsafeMutableRawPointer(fixture.storage.baseAddress!)
      + slot * MemoryLayout<KeyringSlot>.stride + wrappedOffset
    return UnsafeMutableRawBufferPointer(start: base, count: count)
  }

  /// The lower-level sealing operation cannot use the keyring's own pinned
  /// wrapped-form storage as caller output: even a valid ciphertext must
  /// never overwrite the object backing that protects every key.
  func testKeyringSealRefusesOutputOverlappingBackingBeforeWriting() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(38), .sealing)!
    let plaintextBytes = [UInt8](repeating: 0xc3, count: 40)
    let contextBytes = [UInt8]("backing.seal".utf8)
    let output = wrappedStorageBytes(of: fixture, key: key, count: 72)
    let before = Array(UnsafeRawBufferPointer(output))
    let done = plaintextBytes.withUnsafeBytes { plaintext in
      contextBytes.withUnsafeBytes { context in
        testNonce.withUnsafeBytes { nonce in
          fixture.keyring.seal(
            plaintext, with: key, nonce: nonce, context: context, into: output)
        }
      }
    }
    XCTAssertFalse(done)
    XCTAssertEqual(Array(UnsafeRawBufferPointer(output)), before)
  }

  /// Opening is the same boundary in the opposite direction: even a blob
  /// whose tag proves cannot write plaintext into the keyring's backing.
  func testKeyringOpenRefusesOutputOverlappingBackingBeforeWriting() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(40), .sealing)!
    let plaintextBytes = [UInt8](repeating: 0x96, count: 40)
    let contextBytes = [UInt8]("backing.open".utf8)
    var sealedBytes = [UInt8](repeating: 0, count: 72)
    let sealed = plaintextBytes.withUnsafeBytes { plaintext in
      contextBytes.withUnsafeBytes { context in
        testNonce.withUnsafeBytes { nonce in
          sealedBytes.withUnsafeMutableBytes {
            fixture.keyring.seal(
              plaintext, with: key, nonce: nonce, context: context, into: $0)
          }
        }
      }
    }
    XCTAssertTrue(sealed)
    let output = wrappedStorageBytes(of: fixture, key: key, count: 40)
    let before = Array(UnsafeRawBufferPointer(output))
    let opened = sealedBytes.withUnsafeBytes { sealed in
      contextBytes.withUnsafeBytes { context in
        testNonce.withUnsafeBytes { nonce in
          fixture.keyring.open(
            sealed, with: key, nonce: nonce, context: context, into: output)
        }
      }
    }
    XCTAssertFalse(opened)
    XCTAssertEqual(Array(UnsafeRawBufferPointer(output)), before)
  }

  /// An output overlapping its plaintext is not partially written and then
  /// encrypted through the corruption it just caused: the overlap is a
  /// refusal before the first byte of the canonical header is written.
  func testSealingOverlappingInputAndOutputRefusesBeforeWriting() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(37), .sealing)!
    let plaintextBytes = [UInt8]("overlap plaintext".utf8)
    let context = [UInt8]("overlap".utf8)
    guard let total = sealedStorageByteCount(
      payloadBytes: plaintextBytes.count, contextBytes: context.count)
    else {
      XCTFail("byte count refused")
      return
    }
    var backing = [UInt8](repeating: 0x55, count: total + 16)
    let original = backing
    let done = context.withUnsafeBytes { context in
      testNonce.withUnsafeBytes { nonce in
        backing.withUnsafeMutableBytes { whole in
          let base = whole.baseAddress!
          return sealStorage(
            keyring: fixture.keyring, key: key,
            context: context,
            plaintext: UnsafeRawBufferPointer(start: base, count: plaintextBytes.count),
            nonce: nonce,
            into: UnsafeMutableRawBufferPointer(start: base + 8, count: total))
        }
      }
    }
    XCTAssertFalse(done)
    XCTAssertEqual(backing, original)
  }

  /// Opening into storage overlapping the sealed blob is a write-nothing
  /// refusal even though the tag would otherwise prove: plaintext must never
  /// be produced by destroying the ciphertext being read.
  func testOpeningOverlappingInputAndOutputRefusesBeforeWriting() {
    let fixture = SealingKeyring()
    let key = fixture.install(sealingKeyBytes(39), .sealing)!
    let plaintext = [UInt8]("overlap opening target".utf8)
    let context = [UInt8]("overlap.open".utf8)
    guard let sealed = fixture.seal(key, context: context, plaintext: plaintext, nonce: testNonce)
    else {
      XCTFail("sealing refused")
      return
    }
    var backing = sealed + [UInt8](repeating: 0x66, count: plaintext.count + 8)
    let original = backing
    let done = context.withUnsafeBytes { context in
      backing.withUnsafeMutableBytes { whole in
        let base = whole.baseAddress!
        return unsealStorage(
          keyring: fixture.keyring, key: key,
          context: context,
          sealed: UnsafeRawBufferPointer(start: base, count: sealed.count),
          into: UnsafeMutableRawBufferPointer(start: base + 4, count: plaintext.count))
      }
    }
    XCTAssertFalse(done)
    XCTAssertEqual(backing, original)
  }
}

final class SealedStorageScaleTests: XCTestCase {
  /// Opening costs the payload, never the keyring's population: the same
  /// blob opens in the same time whether the keyring is nearly empty or
  /// full. Best-of repetitions so a shared-machine interruption cannot fail
  /// the gate.
  func testOpenCostDoesNotGrowWithKeyringPopulation() {
    let plaintext = [UInt8](repeating: 0x37, count: 256)
    let context = [UInt8]("scale".utf8)
    func measure(capacity: Int) -> UInt64 {
      let fixture = SealingKeyring(capacity: capacity)
      var keys: [UInt64] = []
      for index in 0..<(capacity - 1) {
        if let key = fixture.install(sealingKeyBytes(UInt8(index % 200 + 1)), .sealing) {
          keys.append(key)
        }
      }
      guard let key = keys.first,
        let sealed = fixture.seal(key, context: context, plaintext: plaintext, nonce: testNonce)
      else {
        XCTFail("sealing at capacity \(capacity) refused")
        return .max
      }
      var best = UInt64.max
      for _ in 0..<3 {
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<20 {
          if fixture.unseal(key, context: context, sealed: sealed, payloadBytes: plaintext.count)
            == nil
          {
            XCTFail("opening refused")
          }
        }
        let cost = DispatchTime.now().uptimeNanoseconds - start
        if cost < best { best = cost }
      }
      return best
    }
    let small = measure(capacity: 8)
    let large = measure(capacity: 1024)
    XCTAssertLessThan(large, small &* 4 &+ 10_000_000, "open cost grew with keyring population")
  }
}
