import XCTest

@testable import TarwinSecurity

private func hexBytes(_ text: String) -> [UInt8] {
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

/// A keyring over heap storage the test owns for the keyring's whole life.
private final class KeyringFixture {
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

  func derive(_ parent: UInt64, _ context: [UInt8], _ keyClass: KeyringKeyClass) -> UInt64? {
    context.withUnsafeBytes { keyring.derive(from: parent, context: $0, as: keyClass) }
  }

  func tag(_ key: UInt64, _ message: [UInt8]) -> [UInt8]? {
    var tag = [UInt8](repeating: 0, count: 32)
    let done = message.withUnsafeBytes { message in
      tag.withUnsafeMutableBytes { keyring.authenticate(message, with: key, into: $0) }
    }
    return done ? tag : nil
  }

  func wrap(_ key: UInt64, under wrappingKey: UInt64) -> [UInt8]? {
    guard let keyClass = keyring.keyClass(of: key) else { return nil }
    var output = [UInt8](repeating: 0, count: KernelKeyring.wrappedByteCount(keyClass))
    let done = output.withUnsafeMutableBytes { keyring.wrap(key, under: wrappingKey, into: $0) }
    return done ? output : nil
  }

  func unwrap(_ wrapped: [UInt8], under wrappingKey: UInt64, _ keyClass: KeyringKeyClass)
    -> UInt64?
  {
    wrapped.withUnsafeBytes { keyring.unwrap($0, under: wrappingKey, as: keyClass) }
  }

  func pair(_ key: UInt64) -> [UInt8]? {
    keyring.withStoragePair(key) { tweak, data in [UInt8](tweak) + [UInt8](data) }
  }
}

private func keyringBacking(_ fixture: KeyringFixture) -> UnsafeMutableRawBufferPointer {
  UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(fixture.storage.baseAddress!),
    count: fixture.storage.count * MemoryLayout<KeyringSlot>.stride)
}

private let rootBytes = [UInt8](0..<32)

final class KeyringPrimitiveParityTests: XCTestCase {
  /// FIPS 197 appendix C.3.
  func testBlockCipherMatchesTheStandardExampleBothWays() {
    let key = [UInt8](0..<32)
    var block = hexBytes("00112233445566778899aabbccddeeff")
    XCTAssertTrue(
      key.withUnsafeBytes { key in
        block.withUnsafeMutableBytes { aes256Block(key: key, block: $0, decrypt: false) }
      })
    XCTAssertEqual(block, hexBytes("8ea2b7ca516745bfeafc49904b496089"))
    XCTAssertTrue(
      key.withUnsafeBytes { key in
        block.withUnsafeMutableBytes { aes256Block(key: key, block: $0, decrypt: true) }
      })
    XCTAssertEqual(block, hexBytes("00112233445566778899aabbccddeeff"))
  }

  /// RFC 3394 section 4.6, and a 64-byte key wrapped by pyca/cryptography.
  func testKeyWrapMatchesReferenceOutputs() {
    let wrappingKey = [UInt8](0..<32)
    let cases: [([UInt8], String)] = [
      (
        hexBytes("00112233445566778899aabbccddeeff000102030405060708090a0b0c0d0e0f"),
        "28c9f404c4b810f4cbccb35cfb87f8263f5786e2d80ed326cbc7f0e71a99f43bfb988b9b7a02dd21"
      ),
      (
        [UInt8](64..<128),
        "c3ba810ad2510dd4ad516c425d99a64579062d9f3a949cd0cdff310aa5055054bbb553560ffd133c"
          + "c20ea4e34aea4cdca5a2fcf9273725fd1581ade5f3240f19165f983117445d2a"
      ),
    ]
    for (key, expected) in cases {
      var wrapped = [UInt8](repeating: 0, count: key.count + 8)
      XCTAssertTrue(
        wrappingKey.withUnsafeBytes { wrappingKey in
          key.withUnsafeBytes { key in
            wrapped.withUnsafeMutableBytes {
              aesKeyWrap(wrappingKey: wrappingKey, key: key, into: $0)
            }
          }
        })
      XCTAssertEqual(wrapped, hexBytes(expected))
      var unwrapped = [UInt8](repeating: 0xff, count: key.count)
      XCTAssertTrue(
        wrappingKey.withUnsafeBytes { wrappingKey in
          wrapped.withUnsafeBytes { wrapped in
            unwrapped.withUnsafeMutableBytes {
              aesKeyUnwrap(wrappingKey: wrappingKey, wrapped: wrapped, into: $0)
            }
          }
        })
      XCTAssertEqual(unwrapped, key)
    }
  }

  func testUnwrapRefusesChangedBytesAndLeavesNothingBehind() {
    let wrappingKey = [UInt8](0..<32)
    let key = [UInt8](100..<132)
    var wrapped = [UInt8](repeating: 0, count: 40)
    _ = wrappingKey.withUnsafeBytes { wrappingKey in
      key.withUnsafeBytes { key in
        wrapped.withUnsafeMutableBytes { aesKeyWrap(wrappingKey: wrappingKey, key: key, into: $0) }
      }
    }
    for position in [0, 7, 8, 39] {
      var changed = wrapped
      changed[position] ^= 1
      var output = [UInt8](repeating: 0xff, count: 32)
      XCTAssertFalse(
        wrappingKey.withUnsafeBytes { wrappingKey in
          changed.withUnsafeBytes { changed in
            output.withUnsafeMutableBytes {
              aesKeyUnwrap(wrappingKey: wrappingKey, wrapped: changed, into: $0)
            }
          }
        })
      XCTAssertEqual(output, [UInt8](repeating: 0, count: 32))
    }
  }

  func testKeyWrapRefusesOverlappingKeyAndOutputBeforeWriting() {
    let wrappingKey = [UInt8](0..<32)
    var buffer = [UInt8](0..<80)
    let original = buffer
    let accepted = wrappingKey.withUnsafeBytes { wrappingKey in
      buffer.withUnsafeMutableBytes { bytes in
        aesKeyWrap(
          wrappingKey: wrappingKey,
          key: UnsafeRawBufferPointer(rebasing: bytes[0..<32]),
          into: UnsafeMutableRawBufferPointer(rebasing: bytes[8..<48]))
      }
    }
    XCTAssertEqual(accepted ? nil : buffer, original)
  }

  func testKeyUnwrapRefusesOverlappingWrappedInputAndOutputBeforeWriting() {
    let wrappingKey = [UInt8](0..<32)
    let key = [UInt8](100..<132)
    var wrapped = [UInt8](repeating: 0, count: 40)
    _ = wrappingKey.withUnsafeBytes { wrappingKey in
      key.withUnsafeBytes { key in
        wrapped.withUnsafeMutableBytes { aesKeyWrap(wrappingKey: wrappingKey, key: key, into: $0) }
      }
    }
    var buffer = [UInt8](repeating: 0, count: 80)
    buffer.replaceSubrange(0..<40, with: wrapped)
    let original = buffer
    let accepted = wrappingKey.withUnsafeBytes { wrappingKey in
      buffer.withUnsafeMutableBytes { bytes in
        aesKeyUnwrap(
          wrappingKey: wrappingKey,
          wrapped: UnsafeRawBufferPointer(rebasing: bytes[0..<40]),
          into: UnsafeMutableRawBufferPointer(rebasing: bytes[16..<48]))
      }
    }
    XCTAssertEqual(accepted ? nil : buffer, original)
  }

  func testDerivationRefusesOverlappingContextAndOutputBeforeWriting() {
    let inputKey = [UInt8](0..<32)
    var buffer = [UInt8](0..<128)
    let original = buffer
    let accepted = inputKey.withUnsafeBytes { inputKey in
      buffer.withUnsafeMutableBytes { bytes in
        hkdfSHA256(
          salt: inputKey,
          inputKey: inputKey,
          label: UnsafeRawBufferPointer(start: nil, count: 0),
          context: UnsafeRawBufferPointer(rebasing: bytes[0..<32]),
          into: UnsafeMutableRawBufferPointer(rebasing: bytes[16..<80]))
      }
    }
    XCTAssertEqual(accepted ? nil : buffer, original)
  }

  /// RFC 4231 test case 2, and a key longer than one hash block (case 6).
  func testMessageAuthenticationMatchesTheStandardExamples() {
    func tag(_ key: [UInt8], _ message: [UInt8]) -> [UInt8] {
      var tag = [UInt8](repeating: 0, count: 32)
      _ = key.withUnsafeBytes { key in
        message.withUnsafeBytes { message in
          tag.withUnsafeMutableBytes { hmacSHA256(key: key, message: message, into: $0) }
        }
      }
      return tag
    }
    XCTAssertEqual(
      tag(Array("Jefe".utf8), Array("what do ya want for nothing?".utf8)),
      hexBytes("5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"))
    XCTAssertEqual(
      tag(
        [UInt8](repeating: 0xaa, count: 131),
        Array("Test Using Larger Than Block-Size Key - Hash Key First".utf8)),
      hexBytes("60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54"))
  }

  /// RFC 5869 test case 1.
  func testDerivationMatchesTheStandardExample() {
    let salt = [UInt8](0..<13)
    let inputKey = [UInt8](repeating: 0x0b, count: 22)
    let information = [UInt8](0xf0..<0xfa)
    var output = [UInt8](repeating: 0, count: 42)
    let done = salt.withUnsafeBytes { salt in
      inputKey.withUnsafeBytes { inputKey in
        information.withUnsafeBytes { information in
          output.withUnsafeMutableBytes {
            hkdfSHA256(
              salt: salt, inputKey: inputKey,
              label: UnsafeRawBufferPointer(rebasing: information[0..<3]),
              context: UnsafeRawBufferPointer(rebasing: information[3...]), into: $0)
          }
        }
      }
    }
    XCTAssertTrue(done)
    XCTAssertEqual(
      output,
      hexBytes(
        "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"))
  }
}

final class KeyringTests: XCTestCase {
  func testInstallErasesTheCallersCopy() {
    let fixture = KeyringFixture()
    var bytes = rootBytes
    let key = bytes.withUnsafeMutableBytes {
      fixture.keyring.install(material: $0, as: .derivation)
    }
    XCTAssertNotNil(key)
    XCTAssertEqual(bytes, [UInt8](repeating: 0, count: 32))
    // A refused installation erases the caller's copy too.
    var wrongLength = [UInt8](repeating: 7, count: 31)
    XCTAssertNil(
      wrongLength.withUnsafeMutableBytes {
        fixture.keyring.install(material: $0, as: .derivation)
      })
    XCTAssertEqual(wrongLength, [UInt8](repeating: 0, count: 31))
  }

  func testDerivationIsDeterministicAndSeparatedByContextClassAndParent() {
    let fixture = KeyringFixture(capacity: 16)
    let root = fixture.install(rootBytes, .derivation)!
    let otherRoot = fixture.install([UInt8](1..<33), .derivation)!
    let message = Array("message".utf8)
    let first = fixture.derive(root, [1, 2, 3], .authentication)!
    let again = fixture.derive(root, [1, 2, 3], .authentication)!
    let otherContext = fixture.derive(root, [1, 2, 4], .authentication)!
    let otherParent = fixture.derive(otherRoot, [1, 2, 3], .authentication)!
    XCTAssertNotEqual(first, again, "each derivation is its own key object")
    XCTAssertEqual(fixture.tag(first, message), fixture.tag(again, message))
    XCTAssertNotEqual(fixture.tag(first, message), fixture.tag(otherContext, message))
    XCTAssertNotEqual(fixture.tag(first, message), fixture.tag(otherParent, message))

    // The same parent and context give unrelated keys for different classes:
    // a child derivation key's own child differs from the direct child.
    let childDeriver = fixture.derive(root, [1, 2, 3], .derivation)!
    let grandchild = fixture.derive(childDeriver, [1, 2, 3], .authentication)!
    XCTAssertNotEqual(fixture.tag(first, message), fixture.tag(grandchild, message))
  }

  func testAKeyServesOnlyItsOwnUse() {
    let fixture = KeyringFixture(capacity: 16)
    let root = fixture.install(rootBytes, .derivation)!
    let mac = fixture.derive(root, [1], .authentication)!
    let signer = fixture.derive(root, [1], .signing)!
    let wrapper = fixture.derive(root, [1], .wrapping)!
    let storage = fixture.derive(root, [1], .storagePair)!
    var signature = [UInt8](repeating: 0, count: 64)
    let message = [UInt8]([9])

    XCTAssertNil(fixture.tag(root, message))
    XCTAssertNil(fixture.tag(signer, message))
    XCTAssertNil(fixture.derive(mac, [1], .authentication))
    XCTAssertNil(fixture.derive(wrapper, [1], .authentication))
    XCTAssertNil(fixture.pair(root))
    XCTAssertNil(fixture.pair(mac))
    XCTAssertNotNil(fixture.pair(storage))
    XCTAssertNil(fixture.wrap(mac, under: root), "only a wrapping key wraps")
    XCTAssertNil(fixture.wrap(mac, under: mac))
    XCTAssertNotNil(fixture.wrap(mac, under: wrapper))
    XCTAssertFalse(
      message.withUnsafeBytes { message in
        signature.withUnsafeMutableBytes {
          fixture.keyring.sign(message, with: mac, into: $0)
        }
      })
  }

  func testSignaturesVerifyUnderTheKeysPublicHalf() {
    let fixture = KeyringFixture()
    let root = fixture.install(rootBytes, .derivation)!
    let signer = fixture.derive(root, Array("identity".utf8), .signing)!
    let message = Array("statement".utf8)
    var signature = [UInt8](repeating: 0, count: 64)
    var publicKey = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(
      message.withUnsafeBytes { message in
        signature.withUnsafeMutableBytes {
          fixture.keyring.sign(message, with: signer, into: $0)
        }
      })
    XCTAssertTrue(
      publicKey.withUnsafeMutableBytes { fixture.keyring.copyPublicKey(of: signer, into: $0) })
    func verifies(_ message: [UInt8]) -> Bool {
      publicKey.withUnsafeBytes { publicKey in
        message.withUnsafeBytes { message in
          signature.withUnsafeBytes { signature in
            ed25519Verify(publicKey: publicKey, signature: signature, message: message)
          }
        }
      }
    }
    XCTAssertTrue(verifies(message))
    XCTAssertFalse(verifies(Array("statemenT".utf8)))
  }

  func testPostQuantumSignaturesVerifyUnderTheKeysPublicHalf() {
    let fixture = KeyringFixture()
    let root = fixture.install(rootBytes, .derivation)!
    let signer = fixture.derive(root, Array("identity".utf8), .postQuantumSigning)!
    let classical = fixture.derive(root, Array("identity".utf8), .signing)!
    let message = Array("statement".utf8)
    let context = Array("use".utf8)
    var signature = [UInt8](repeating: 0, count: mldsa65SignatureByteCount)
    var publicKey = [UInt8](repeating: 0, count: mldsa65PublicKeyByteCount)
    var work = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    let random = [UInt8](repeating: 7, count: 32)
    func sign(_ key: UInt64) -> Bool {
      message.withUnsafeBytes { message in
        context.withUnsafeBytes { context in
          random.withUnsafeBytes { random in
            signature.withUnsafeMutableBytes { signature in
              work.withUnsafeMutableBufferPointer {
                fixture.keyring.signPostQuantum(
                  message, context: context, with: key, random: random, into: signature,
                  work: $0)
              }
            }
          }
        }
      }
    }
    // A key signs only under the scheme it was made for.
    XCTAssertFalse(sign(classical))
    XCTAssertFalse(sign(root))
    XCTAssertTrue(sign(signer))
    XCTAssertTrue(work.allSatisfy { $0 == 0 })
    XCTAssertTrue(
      publicKey.withUnsafeMutableBytes { publicKey in
        work.withUnsafeMutableBufferPointer {
          fixture.keyring.copyPostQuantumPublicKey(of: signer, into: publicKey, work: $0)
        }
      })
    func verifies(_ message: [UInt8]) -> Bool {
      var verifyWork = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)
      return publicKey.withUnsafeBytes { publicKey in
        message.withUnsafeBytes { message in
          context.withUnsafeBytes { context in
            signature.withUnsafeBytes { signature in
              verifyWork.withUnsafeMutableBufferPointer {
                verifyMLDSA65(
                  key: publicKey, message: message, context: context, signature: signature,
                  work: $0)
              }
            }
          }
        }
      }
    }
    XCTAssertTrue(verifies(message))
    XCTAssertFalse(verifies(Array("statemenT".utf8)))
    // The key survives wrapping only as the class it was wrapped as.
    let wrapper = fixture.derive(root, Array("wrap".utf8), .wrapping)!
    let wrapped = fixture.wrap(signer, under: wrapper)!
    XCTAssertNil(fixture.unwrap(wrapped, under: wrapper, .signing))
    let restored = fixture.unwrap(wrapped, under: wrapper, .postQuantumSigning)!
    let first = signature
    XCTAssertTrue(sign(restored))
    XCTAssertEqual(signature, first)
  }

  func testPostQuantumSigningRefusesAliasedMessageOutputAndWorkBeforeWriting() {
    let fixture = KeyringFixture(capacity: 16)
    let root = fixture.install(rootBytes, .derivation)!
    let signer = fixture.derive(root, Array("identity".utf8), .postQuantumSigning)!
    let context = Array("use".utf8)
    let random = [UInt8](repeating: 7, count: 32)
    var work = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    defer { storage.deallocate() }
    for index in 0..<storage.count { storage[index] = 0x5c }
    let before = Array(UnsafeRawBufferPointer(storage))
    let message = UnsafeRawBufferPointer(rebasing: storage[0..<64])
    let signature = UnsafeMutableRawBufferPointer(
      rebasing: storage[32..<(32 + mldsa65SignatureByteCount)])
    context.withUnsafeBytes { context in
      random.withUnsafeBytes { random in
        work.withUnsafeMutableBufferPointer { work in
          XCTAssertFalse(
            fixture.keyring.signPostQuantum(
              message, context: context, with: signer, random: random,
              into: signature, work: work))
        }
      }
    }
    XCTAssertEqual(Array(UnsafeRawBufferPointer(storage)), before)
  }

  func testPostQuantumOperationsRefuseScratchOverlappingBackingBeforeWriting() {
    let fixture = KeyringFixture(capacity: 512)
    let root = fixture.install(rootBytes, .derivation)!
    let signer = fixture.derive(root, Array("identity".utf8), .postQuantumSigning)!
    let backing = keyringBacking(fixture)
    let work = UnsafeMutableBufferPointer<Int32>(
      start: backing.baseAddress!.assumingMemoryBound(to: Int32.self),
      count: mldsa65SeedSigningWorkCount)
    let before = Array(UnsafeRawBufferPointer(backing))
    let message = Array("statement".utf8)
    let context = Array("use".utf8)
    let random = [UInt8](repeating: 7, count: 32)
    var signature = [UInt8](repeating: 0, count: mldsa65SignatureByteCount)
    var publicKey = [UInt8](repeating: 0, count: mldsa65PublicKeyByteCount)
    message.withUnsafeBytes { message in
      context.withUnsafeBytes { context in
        random.withUnsafeBytes { random in
          signature.withUnsafeMutableBytes { signature in
            XCTAssertFalse(
              fixture.keyring.signPostQuantum(
                message, context: context, with: signer, random: random,
                into: signature, work: work))
          }
        }
      }
    }
    publicKey.withUnsafeMutableBytes { publicKey in
      XCTAssertFalse(
        fixture.keyring.copyPostQuantumPublicKey(of: signer, into: publicKey, work: work))
    }
    XCTAssertEqual(Array(UnsafeRawBufferPointer(backing)), before)
  }

  func testPostQuantumSigningRefusesScratchOverlappingOutputBeforeWriting() {
    let fixture = KeyringFixture(capacity: 16)
    let root = fixture.install(rootBytes, .derivation)!
    let signer = fixture.derive(root, Array("identity".utf8), .postQuantumSigning)!
    let byteCount = mldsa65SeedSigningWorkCount * MemoryLayout<Int32>.stride
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 16)
    defer { storage.deallocate() }
    for index in 0..<storage.count { storage[index] = 0x6a }
    let before = Array(UnsafeRawBufferPointer(storage))
    let work = UnsafeMutableBufferPointer<Int32>(
      start: storage.baseAddress!.assumingMemoryBound(to: Int32.self),
      count: mldsa65SeedSigningWorkCount)
    let signature = UnsafeMutableRawBufferPointer(
      start: storage.baseAddress, count: mldsa65SignatureByteCount)
    let message = Array("statement".utf8)
    let context = Array("use".utf8)
    let random = [UInt8](repeating: 7, count: 32)
    message.withUnsafeBytes { message in
      context.withUnsafeBytes { context in
        random.withUnsafeBytes { random in
          XCTAssertFalse(
            fixture.keyring.signPostQuantum(
              message, context: context, with: signer, random: random,
              into: signature, work: work))
        }
      }
    }
    XCTAssertEqual(Array(UnsafeRawBufferPointer(storage)), before)
  }

  func testWrappedKeyReturnsOnlyUnderItsWrappingKeyAndClass() {
    let fixture = KeyringFixture(capacity: 16)
    let root = fixture.install(rootBytes, .derivation)!
    let wrapper = fixture.derive(root, [1], .wrapping)!
    let otherWrapper = fixture.derive(root, [2], .wrapping)!
    let mac = fixture.derive(root, [3], .authentication)!
    let message = Array("m".utf8)
    let wrapped = fixture.wrap(mac, under: wrapper)!

    let restored = fixture.unwrap(wrapped, under: wrapper, .authentication)
    XCTAssertNotNil(restored)
    XCTAssertEqual(fixture.tag(restored!, message), fixture.tag(mac, message))

    let live = fixture.keyring.liveCount
    XCTAssertNil(fixture.unwrap(wrapped, under: otherWrapper, .authentication))
    // Same length, another use: the wrapped bytes do not come back as a
    // signing seed or a derivation key.
    XCTAssertNil(fixture.unwrap(wrapped, under: wrapper, .signing))
    XCTAssertNil(fixture.unwrap(wrapped, under: wrapper, .derivation))
    var changed = wrapped
    changed[20] ^= 0x80
    XCTAssertNil(fixture.unwrap(changed, under: wrapper, .authentication))
    XCTAssertEqual(fixture.keyring.liveCount, live, "a refused unwrap holds no slot")
  }

  func testKeyringWrapRefusesOutputOverlappingBackingBeforeWriting() {
    let fixture = KeyringFixture()
    let root = fixture.install(rootBytes, .derivation)!
    let wrapper = fixture.derive(root, [1], .wrapping)!
    let mac = fixture.derive(root, [2], .authentication)!
    let count = KernelKeyring.wrappedByteCount(.authentication)
    let backingBytes = fixture.storage.count * MemoryLayout<KeyringSlot>.stride
    let backing = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(fixture.storage.baseAddress!), count: backingBytes)
    let output = UnsafeMutableRawBufferPointer(rebasing: backing[0..<count])
    let before = Array(UnsafeRawBufferPointer(output))
    XCTAssertFalse(fixture.keyring.wrap(mac, under: wrapper, into: output))
    XCTAssertEqual(Array(UnsafeRawBufferPointer(output)), before)
  }

  func testInstallRefusesMaterialOverlappingBackingWithoutErasingIt() {
    let fixture = KeyringFixture()
    let backing = keyringBacking(fixture)
    let source = UnsafeMutableRawBufferPointer(rebasing: backing[0..<32])
    let before = Array(UnsafeRawBufferPointer(backing))
    XCTAssertNil(fixture.keyring.install(material: source, as: .authentication))
    XCTAssertEqual(Array(UnsafeRawBufferPointer(backing)), before)
    XCTAssertEqual(fixture.keyring.liveCount, 0)
  }

  func testAuthenticationAndSigningRefuseAliasedOutputsBeforeWriting() {
    let fixture = KeyringFixture(capacity: 16)
    let root = fixture.install(rootBytes, .derivation)!
    let mac = fixture.derive(root, [1], .authentication)!
    let signer = fixture.derive(root, [2], .signing)!
    var bytes = [UInt8](repeating: 0x5a, count: 128)
    bytes.withUnsafeMutableBytes { storage in
      let message = UnsafeRawBufferPointer(rebasing: storage[0..<64])
      let tag = UnsafeMutableRawBufferPointer(rebasing: storage[32..<64])
      let signature = UnsafeMutableRawBufferPointer(rebasing: storage[32..<96])
      XCTAssertFalse(fixture.keyring.authenticate(message, with: mac, into: tag))
      XCTAssertFalse(fixture.keyring.sign(message, with: signer, into: signature))
    }
    XCTAssertEqual(bytes, [UInt8](repeating: 0x5a, count: 128))
  }

  func testOperationOutputsRefuseBackingOverlapBeforeWriting() {
    let fixture = KeyringFixture(capacity: 16)
    let root = fixture.install(rootBytes, .derivation)!
    let mac = fixture.derive(root, [1], .authentication)!
    let signer = fixture.derive(root, [2], .signing)!
    let backing = keyringBacking(fixture)
    let tag = UnsafeMutableRawBufferPointer(rebasing: backing[0..<32])
    let signature = UnsafeMutableRawBufferPointer(rebasing: backing[0..<64])
    let message = Array("message".utf8)
    let before = Array(UnsafeRawBufferPointer(backing))
    message.withUnsafeBytes { message in
      XCTAssertFalse(fixture.keyring.authenticate(message, with: mac, into: tag))
      XCTAssertFalse(fixture.keyring.sign(message, with: signer, into: signature))
    }
    XCTAssertFalse(fixture.keyring.copyPublicKey(of: signer, into: tag))
    XCTAssertEqual(Array(UnsafeRawBufferPointer(backing)), before)
  }

  func testBackingNeverServesAsOperationInput() {
    let fixture = KeyringFixture(capacity: 16)
    let root = fixture.install(rootBytes, .derivation)!
    let mac = fixture.derive(root, [1], .authentication)!
    let signer = fixture.derive(root, [2], .signing)!
    let sealer = fixture.derive(root, [3], .sealing)!
    let backing = keyringBacking(fixture)
    let input = UnsafeRawBufferPointer(rebasing: backing[0..<1])
    let wrapped = UnsafeRawBufferPointer(
      rebasing: backing[0..<KernelKeyring.wrappedByteCount(.authentication)])
    let live = fixture.keyring.liveCount
    XCTAssertNil(fixture.keyring.derive(from: root, context: input, as: .authentication))
    XCTAssertNil(fixture.keyring.installLocked(wrapped: wrapped, as: .authentication))

    var tag = [UInt8](repeating: 0, count: 32)
    var signature = [UInt8](repeating: 0, count: 64)
    XCTAssertFalse(
      tag.withUnsafeMutableBytes { fixture.keyring.authenticate(input, with: mac, into: $0) })
    XCTAssertFalse(
      signature.withUnsafeMutableBytes { fixture.keyring.sign(input, with: signer, into: $0) })

    let nonce = [UInt8](repeating: 4, count: 16)
    let context = Array("context".utf8)
    var sealed = [UInt8](repeating: 0, count: 33)
    nonce.withUnsafeBytes { nonce in
      context.withUnsafeBytes { context in
        sealed.withUnsafeMutableBytes { sealed in
          XCTAssertFalse(
            fixture.keyring.seal(input, with: sealer, nonce: nonce, context: context, into: sealed))
        }
      }
    }
    XCTAssertEqual(fixture.keyring.liveCount, live)
  }

  func testDeviceOperationsRefuseBackingOverlapBeforeFailureErasure() {
    let fixture = KeyringFixture(capacity: 512)
    let root = fixture.install(rootBytes, .derivation)!
    let classical = fixture.derive(root, [1], .signing)!
    let postQuantum = fixture.derive(root, [2], .postQuantumSigning)!
    let backing = keyringBacking(fixture)
    let before = Array(UnsafeRawBufferPointer(backing))
    let signature = UnsafeMutableRawBufferPointer(
      rebasing: backing[0..<deviceSignatureByteCount])
    let publicKey = UnsafeMutableRawBufferPointer(
      rebasing: backing[0..<devicePublicKeyByteCount])
    let message = Array("message".utf8)
    let random = [UInt8](repeating: 9, count: 32)
    var work = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    message.withUnsafeBytes { message in
      random.withUnsafeBytes { random in
        work.withUnsafeMutableBufferPointer { work in
          XCTAssertFalse(
            fixture.keyring.signAsDevice(
              message, classical: classical, postQuantum: postQuantum, random: random,
              into: signature, work: work))
          XCTAssertFalse(
            fixture.keyring.copyDevicePublicKey(
              classical: classical, postQuantum: postQuantum, into: publicKey, work: work))
        }
      }
    }
    XCTAssertEqual(Array(UnsafeRawBufferPointer(backing)), before)
  }

  func testKeyringVolumeDerivationRefusesScratchOverlappingBacking() {
    let fixture = KeyringFixture(capacity: 16)
    let root = fixture.install(rootBytes, .derivation)!
    let parent = KernelKey(id: 1, kind: .hardwareRoot, reference: root)!
    let identity = FilesystemVolumeIdentity(
      partitionLow: 1, partitionHigh: 2, firstSector: 0x40, sectorCount: 0x2000,
      keyEpoch: 7)!
    let count = filesystemVolumeKeyContextByteCount()
    let backing = keyringBacking(fixture)
    let context = UnsafeMutableRawBufferPointer(rebasing: backing[0..<count])
    let before = Array(UnsafeRawBufferPointer(backing))
    XCTAssertTrue(
      deriveFilesystemVolumeKey(
        parent: parent, identity: identity, objectID: 44, contextStorage: context,
        keyring: &fixture.keyring) == nil)
    XCTAssertEqual(Array(UnsafeRawBufferPointer(backing)), before)
  }

  func testAuthenticationAdmitsEndToStartMessageAndOutput() {
    let fixture = KeyringFixture()
    let root = fixture.install(rootBytes, .derivation)!
    let mac = fixture.derive(root, [1], .authentication)!
    var bytes = [UInt8](repeating: 0, count: 96)
    for index in 0..<64 { bytes[index] = UInt8(truncatingIfNeeded: index) }
    XCTAssertTrue(
      bytes.withUnsafeMutableBytes { storage in
        let message = UnsafeRawBufferPointer(rebasing: storage[0..<64])
        let tag = UnsafeMutableRawBufferPointer(rebasing: storage[64..<96])
        return fixture.keyring.authenticate(message, with: mac, into: tag)
      })
  }

  func testAuthenticationVerificationAcceptsTheMatchingTag() {
    let fixture = KeyringFixture()
    let root = fixture.install(rootBytes, .derivation)!
    let mac = fixture.derive(root, [1], .authentication)!
    let message = Array("verification message".utf8)
    let tag = fixture.tag(mac, message)!
    var verdict = [UInt8(0xff)]
    let completed = message.withUnsafeBytes { message in
      tag.withUnsafeBytes { tag in
        verdict.withUnsafeMutableBytes {
          fixture.keyring.verifyAuthentication(message, tag: tag, with: mac, into: $0)
        }
      }
    }
    XCTAssertEqual(completed ? verdict : [], [1])
  }

  func testAuthenticationVerificationWritesZeroForAWrongTag() {
    let fixture = KeyringFixture()
    let root = fixture.install(rootBytes, .derivation)!
    let mac = fixture.derive(root, [1], .authentication)!
    let message = Array("verification message".utf8)
    var wrong = fixture.tag(mac, message)!
    wrong[17] ^= 1
    var verdict = [UInt8(0xff)]
    let completed = message.withUnsafeBytes { message in
      wrong.withUnsafeBytes { tag in
        verdict.withUnsafeMutableBytes {
          fixture.keyring.verifyAuthentication(message, tag: tag, with: mac, into: $0)
        }
      }
    }
    XCTAssertEqual(completed ? verdict : [], [0])
  }

  func testAuthenticationVerificationRefusesAliasedVerdictBeforeWriting() {
    let fixture = KeyringFixture()
    let root = fixture.install(rootBytes, .derivation)!
    let mac = fixture.derive(root, [1], .authentication)!
    var bytes = [UInt8](repeating: 0x5c, count: 80)
    let original = bytes
    let completed = bytes.withUnsafeMutableBytes { storage in
      let message = UnsafeRawBufferPointer(rebasing: storage[0..<64])
      let tag = UnsafeRawBufferPointer(rebasing: storage[32..<64])
      let verdict = UnsafeMutableRawBufferPointer(rebasing: storage[63..<64])
      return fixture.keyring.verifyAuthentication(message, tag: tag, with: mac, into: verdict)
    }
    XCTAssertTrue(!completed && bytes == original)
  }

  func testAuthenticationVerificationRefusesMalformedTagLengthBeforeWriting() {
    let fixture = KeyringFixture()
    let root = fixture.install(rootBytes, .derivation)!
    let mac = fixture.derive(root, [1], .authentication)!
    let message = Array("message".utf8)
    let tag = [UInt8](repeating: 0, count: 31)
    var verdict = [UInt8(0xff)]
    let completed = message.withUnsafeBytes { message in
      tag.withUnsafeBytes { tag in
        verdict.withUnsafeMutableBytes {
          fixture.keyring.verifyAuthentication(message, tag: tag, with: mac, into: $0)
        }
      }
    }
    XCTAssertTrue(!completed && verdict == [0xff])
  }

  func testAuthenticationVerificationRefusesAWrongKeyClassBeforeWriting() {
    let fixture = KeyringFixture()
    let derivation = fixture.install(rootBytes, .derivation)!
    let message: [UInt8] = [1, 2, 3]
    let tag = [UInt8](repeating: 0, count: 32)
    var verdict = [UInt8(0xff)]
    let completed = message.withUnsafeBytes { message in
      tag.withUnsafeBytes { tag in
        verdict.withUnsafeMutableBytes {
          fixture.keyring.verifyAuthentication(message, tag: tag, with: derivation, into: $0)
        }
      }
    }
    XCTAssertTrue(!completed && verdict == [0xff])
  }

  func testStoragePairWrapsAndItsHalvesAreIndependent() {
    let fixture = KeyringFixture()
    let root = fixture.install(rootBytes, .derivation)!
    let wrapper = fixture.derive(root, [1], .wrapping)!
    let storage = fixture.derive(root, [2], .storagePair)!
    let pair = fixture.pair(storage)!
    XCTAssertEqual(pair.count, 64)
    XCTAssertNotEqual(Array(pair[0..<32]), Array(pair[32..<64]))
    let wrapped = fixture.wrap(storage, under: wrapper)!
    XCTAssertEqual(wrapped.count, 72)
    let restored = fixture.unwrap(wrapped, under: wrapper, .storagePair)!
    XCTAssertEqual(fixture.pair(restored), pair)

    // Equal halves are not a storage key.
    XCTAssertNil(fixture.install([UInt8](repeating: 5, count: 64), .storagePair))
  }

  func testLockedKeyWorksOnlyBetweenUnlockAndLock() {
    let fixture = KeyringFixture(capacity: 16)
    let root = fixture.install(rootBytes, .derivation)!
    let credential = fixture.derive(root, Array("right".utf8), .wrapping)!
    let wrongCredential = fixture.derive(root, Array("wrong".utf8), .wrapping)!
    let original = fixture.derive(root, [7], .authentication)!
    let message = Array("m".utf8)
    let expected = fixture.tag(original, message)!
    let wrapped = fixture.wrap(original, under: credential)!

    let userKey = wrapped.withUnsafeBytes {
      fixture.keyring.installLocked(wrapped: $0, as: .authentication)
    }!
    XCTAssertFalse(fixture.keyring.usable(userKey))
    XCTAssertNil(fixture.tag(userKey, message))
    XCTAssertNil(fixture.wrap(userKey, under: credential), "a locked key has nothing to wrap")

    XCTAssertFalse(fixture.keyring.unlock(userKey, under: wrongCredential))
    XCTAssertNil(fixture.tag(userKey, message))
    XCTAssertTrue(fixture.keyring.unlock(userKey, under: credential))
    XCTAssertEqual(fixture.tag(userKey, message), expected)

    XCTAssertTrue(fixture.keyring.lock(userKey))
    XCTAssertNil(fixture.tag(userKey, message))
    XCTAssertTrue(fixture.keyring.unlock(userKey, under: credential))
    XCTAssertEqual(fixture.tag(userKey, message), expected)

    XCTAssertFalse(fixture.keyring.lock(original), "a key with no wrapped form cannot lock")
    XCTAssertEqual(fixture.tag(original, message), expected)
  }

  /// Rewrapping is an atomic custody transition: the key never becomes
  /// usable, the output is exactly the deterministic wrapped form under the
  /// replacement key, and the old wrapping key no longer opens the entry.
  func testRewrapLockedMovesKeyToReplacementWrappingWithoutUnlocking() {
    let fixture = KeyringFixture(capacity: 16)
    let root = fixture.install(rootBytes, .derivation)!
    let current = fixture.derive(root, Array("current".utf8), .wrapping)!
    let replacement = fixture.derive(root, Array("replacement".utf8), .wrapping)!
    let created = fixture.derive(root, [7], .authentication)!
    let message = Array("rewrapped".utf8)
    let expectedTag = fixture.tag(created, message)!
    let initialWrapped = fixture.wrap(created, under: current)!
    let target = initialWrapped.withUnsafeBytes {
      fixture.keyring.installLocked(wrapped: $0, as: .authentication)
    }!
    var output = [UInt8](
      repeating: 0xa5, count: KernelKeyring.wrappedByteCount(.authentication))

    let rewrapped = output.withUnsafeMutableBytes {
      fixture.keyring.rewrapLocked(target, from: current, under: replacement, into: $0)
    }
    XCTAssertTrue(rewrapped)
    XCTAssertFalse(fixture.keyring.usable(target))
    XCTAssertFalse(fixture.keyring.unlock(target, under: current))
    XCTAssertTrue(fixture.keyring.unlock(target, under: replacement))
    XCTAssertEqual(fixture.tag(target, message), expectedTag)
    XCTAssertEqual(fixture.wrap(target, under: replacement), output)
    XCTAssertTrue(fixture.keyring.lock(target))
  }

  /// A wrong current wrapping key is indistinguishable from corruption: no
  /// output byte changes and the old wrapped form remains the key's custody.
  func testRewrapLockedWithWrongCurrentKeyWritesNothingAndPreservesOldWrapping() {
    let fixture = KeyringFixture(capacity: 16)
    let root = fixture.install(rootBytes, .derivation)!
    let current = fixture.derive(root, Array("current".utf8), .wrapping)!
    let wrong = fixture.derive(root, Array("wrong".utf8), .wrapping)!
    let replacement = fixture.derive(root, Array("replacement".utf8), .wrapping)!
    let created = fixture.derive(root, [8], .authentication)!
    let target = fixture.wrap(created, under: current)!.withUnsafeBytes {
      fixture.keyring.installLocked(wrapped: $0, as: .authentication)
    }!
    var output = [UInt8](
      repeating: 0x5a, count: KernelKeyring.wrappedByteCount(.authentication))

    let rewrapped = output.withUnsafeMutableBytes {
      fixture.keyring.rewrapLocked(target, from: wrong, under: replacement, into: $0)
    }
    XCTAssertFalse(rewrapped)
    XCTAssertEqual(
      output,
      [UInt8](repeating: 0x5a, count: KernelKeyring.wrappedByteCount(.authentication)))
    XCTAssertFalse(fixture.keyring.usable(target))
    XCTAssertTrue(fixture.keyring.unlock(target, under: current))
  }

  /// Rewrap custody migration is not a way to rewrap a ready key or bypass
  /// its unlocked state; only a locked lockable key enters the primitive.
  func testRewrapLockedRefusesAReadyKeyBeforeWriting() {
    let fixture = KeyringFixture(capacity: 8)
    let root = fixture.install(rootBytes, .derivation)!
    let current = fixture.derive(root, Array("current".utf8), .wrapping)!
    let replacement = fixture.derive(root, Array("replacement".utf8), .wrapping)!
    let ready = fixture.derive(root, [9], .authentication)!
    var output = [UInt8](
      repeating: 0x66, count: KernelKeyring.wrappedByteCount(.authentication))

    let rewrapped = output.withUnsafeMutableBytes {
      fixture.keyring.rewrapLocked(ready, from: current, under: replacement, into: $0)
    }
    XCTAssertFalse(rewrapped)
    XCTAssertEqual(
      output,
      [UInt8](repeating: 0x66, count: KernelKeyring.wrappedByteCount(.authentication)))
  }

  /// The output is caller storage, never a view into keyring backing; even
  /// the atomic internal transition is refused before touching that backing.
  func testRewrapLockedRefusesOutputOverlappingBackingBeforeWriting() {
    let fixture = KeyringFixture(capacity: 8)
    let root = fixture.install(rootBytes, .derivation)!
    let current = fixture.derive(root, Array("current".utf8), .wrapping)!
    let replacement = fixture.derive(root, Array("replacement".utf8), .wrapping)!
    let created = fixture.derive(root, [10], .authentication)!
    let target = fixture.wrap(created, under: current)!.withUnsafeBytes {
      fixture.keyring.installLocked(wrapped: $0, as: .authentication)
    }!
    let backing = keyringBacking(fixture)
    let output = UnsafeMutableRawBufferPointer(
      rebasing: backing[0..<KernelKeyring.wrappedByteCount(.authentication)])
    let before = Array(UnsafeRawBufferPointer(output))

    XCTAssertFalse(
      fixture.keyring.rewrapLocked(target, from: current, under: replacement, into: output))
    XCTAssertEqual(Array(UnsafeRawBufferPointer(output)), before)
  }

  /// Slot zero is reserved as the sacrificial target of a transiently
  /// mispredicted masked index: even after fills, destroys and reuse, no key
  /// material ever enters it.
  func testSlotZeroNeverHoldsKeyMaterial() {
    let fixture = KeyringFixture(capacity: 2)
    var material = rootBytes
    for round in 0..<8 {
      material[0] = UInt8(round + 1)
      let first = fixture.install(material, .authentication)!
      let second = fixture.install(material, .authentication)!
      XCTAssertNil(fixture.install(material, .authentication), "both usable slots are full")
      XCTAssertTrue(fixture.keyring.destroy(first))
      XCTAssertTrue(fixture.keyring.destroy(second))
    }
    for byte in 0..<64 { XCTAssertEqual(fixture.storage[0].material[byte], 0) }
    for byte in 0..<72 { XCTAssertEqual(fixture.storage[0].wrapped[byte], 0) }
    XCTAssertEqual(fixture.keyring.liveCount, 0)
    XCTAssertEqual(fixture.keyring.capacity, 2)
  }

  func testDestroyedReferenceNeverNamesALaterKey() {
    let fixture = KeyringFixture(capacity: 1)
    let first = fixture.install(rootBytes, .authentication)!
    let message = Array("m".utf8)
    XCTAssertNil(fixture.install(rootBytes, .authentication), "the keyring is full")
    XCTAssertTrue(fixture.keyring.destroy(first))
    XCTAssertFalse(fixture.keyring.destroy(first))
    XCTAssertNil(fixture.tag(first, message))

    let second = fixture.install(rootBytes, .authentication)!
    XCTAssertNotEqual(first, second)
    XCTAssertNil(fixture.tag(first, message), "the old reference stays dead in the reused slot")
    XCTAssertNotNil(fixture.tag(second, message))
    XCTAssertNil(fixture.tag(0, message))
    XCTAssertNil(fixture.tag(second &+ 1, message))
  }

  func testGenerateTakesBytesOnlyFromACompleteFill() {
    let fixture = KeyringFixture(capacity: 2)
    XCTAssertNil(fixture.keyring.generate(as: .authentication) { _ in false })
    XCTAssertEqual(fixture.keyring.liveCount, 0)
    var requested = 0
    let key = fixture.keyring.generate(as: .storagePair) { bytes in
      requested = bytes.count
      for index in 0..<bytes.count { bytes[index] = UInt8(truncatingIfNeeded: index) }
      return true
    }
    XCTAssertNotNil(key)
    XCTAssertEqual(requested, 64)
    XCTAssertEqual(fixture.pair(key!), [UInt8](0..<64))
  }

  func testKernelKeyObjectsOperateThroughTheKeyring() {
    let fixture = KeyringFixture(capacity: 16)
    let rootReference = fixture.install(rootBytes, .derivation)!
    let root = KernelKey(id: 1, kind: .hardwareRoot, reference: rootReference)!
    let identity = FilesystemVolumeIdentity(
      partitionLow: 1, partitionHigh: 2, firstSector: 0, sectorCount: 1024, keyEpoch: 3)!
    let nextEpoch = FilesystemVolumeIdentity(
      partitionLow: 1, partitionHigh: 2, firstSector: 0, sectorCount: 1024, keyEpoch: 4)!
    var context = [UInt8](repeating: 0, count: filesystemVolumeKeyContextByteCount())

    func volumePair(_ identity: FilesystemVolumeIdentity, _ id: UInt64) -> [UInt8]? {
      var result: [UInt8]? = nil
      context.withUnsafeMutableBytes { storage in
        guard
          let volume = deriveFilesystemVolumeKey(
            parent: root, identity: identity, objectID: id, contextStorage: storage,
            keyring: &fixture.keyring)
        else { return }
        result = volume.operate(forMount: identity) { fixture.pair($0) }
      }
      return result
    }
    let first = volumePair(identity, 10)
    XCTAssertNotNil(first)
    XCTAssertEqual(first, volumePair(identity, 11), "a volume's key is the same on every mount")
    XCTAssertNotEqual(first, volumePair(nextEpoch, 12))

    // A per-user key object: locked until the credential's wrapping key
    // unwraps it, and locked again with its clear bytes gone.
    let credential = fixture.derive(rootReference, Array("pin".utf8), .wrapping)!
    let created = fixture.derive(rootReference, [1], .authentication)!
    let wrapped = fixture.wrap(created, under: credential)!
    let userReference = wrapped.withUnsafeBytes {
      fixture.keyring.installLocked(wrapped: $0, as: .authentication)
    }!
    var user = KernelKey(id: 2, kind: .user, reference: userReference)!
    let message = Array("m".utf8)
    XCTAssertNil(user.operate { fixture.tag($0, message) })
    XCTAssertTrue(user.unlockUser { fixture.keyring.unlock($0, under: credential) })
    XCTAssertEqual(user.operate { fixture.tag($0, message) }, fixture.tag(created, message))
    XCTAssertTrue(user.lockUser { fixture.keyring.lock($0) })
    XCTAssertNil(user.operate { fixture.tag($0, message) })
    XCTAssertFalse(fixture.keyring.usable(userReference))
  }
}

final class KeyringScaleBenchmarkTests: XCTestCase {
  private func bestOf(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
    var best = UInt64.max
    for _ in 0..<repetitions {
      let start = DispatchTime.now().uptimeNanoseconds
      body()
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    return best
  }

  /// Key operations cost the same in a keyring holding a hundred thousand
  /// keys as in one holding a handful: each finds its key by index.
  func testOperationsDoNotSlowAsTheKeyringFills() {
    let message = [UInt8](repeating: 3, count: 256)
    func measure(liveKeys: Int) -> UInt64 {
      let fixture = KeyringFixture(capacity: liveKeys + 8)
      let root = fixture.install(rootBytes, .derivation)!
      var last: UInt64 = 0
      for index in 0..<liveKeys {
        var context = UInt64(index)
        last = withUnsafeBytes(of: &context) {
          fixture.keyring.derive(from: root, context: $0, as: .authentication)
        }!
      }
      return bestOf(5) {
        for round in 0..<500 {
          var context = UInt64(round)
          let derived = withUnsafeBytes(of: &context) {
            fixture.keyring.derive(from: root, context: $0, as: .authentication)
          }!
          XCTAssertNotNil(fixture.tag(last, message))
          XCTAssertTrue(fixture.keyring.destroy(derived))
        }
      }
    }
    let small = measure(liveKeys: 16)
    let large = measure(liveKeys: 100_000)
    print("keyring derive+tag+destroy x500: \(small) ns at 16 keys, \(large) ns at 100000 keys")
    XCTAssertLessThan(large, small * 3 + 5_000_000)
  }

  /// Atomic rewrapping looks up the target and both wrapping keys by their
  /// generation-checked slots and does fixed AES work. Unrelated keyring
  /// occupancy must not change that cost.
  func testRewrapCostDoesNotGrowWithUnrelatedKeyringOccupancy() {
    func measure(liveKeys: Int) -> UInt64 {
      let fixture = KeyringFixture(capacity: liveKeys + 8)
      let root = fixture.install(rootBytes, .derivation)!
      let current = fixture.derive(root, [1], .wrapping)!
      let replacement = fixture.derive(root, [2], .wrapping)!
      let created = fixture.derive(root, [3], .authentication)!
      let target = fixture.wrap(created, under: current)!.withUnsafeBytes {
        fixture.keyring.installLocked(wrapped: $0, as: .authentication)
      }!
      var setupFailures = 0
      for index in 0..<liveKeys {
        var context = UInt64(index)
        let derived = withUnsafeBytes(of: &context) {
          fixture.keyring.derive(from: root, context: $0, as: .authentication)
        }
        if derived == nil { setupFailures += 1 }
      }
      XCTAssertEqual(setupFailures, 0)
      var output = [UInt8](
        repeating: 0, count: KernelKeyring.wrappedByteCount(.authentication))
      var rewrapFailures = 0
      let best = output.withUnsafeMutableBytes { output in
        bestOf(3) {
          var from = current
          var under = replacement
          for _ in 0..<100 {
            if !fixture.keyring.rewrapLocked(target, from: from, under: under, into: output) {
              rewrapFailures += 1
            }
            swap(&from, &under)
          }
        }
      }
      XCTAssertEqual(rewrapFailures, 0)
      return best
    }
    let small = measure(liveKeys: 16)
    let large = measure(liveKeys: 100_000)
    print("keyring locked rewrap x100: \(small) ns at 16 keys, \(large) ns at 100000 keys")
    XCTAssertLessThan(large, small * 3 + 2_000_000)
  }

  /// Unlocking a user's key is the constant-time key unwrap; it is rare, but
  /// it sits on the path of every sign-in.
  func testUnlockCost() {
    let fixture = KeyringFixture(capacity: 8)
    let root = fixture.install(rootBytes, .derivation)!
    let credential = fixture.derive(root, [1], .wrapping)!
    let created = fixture.derive(root, [2], .storagePair)!
    let wrapped = fixture.wrap(created, under: credential)!
    let user = wrapped.withUnsafeBytes {
      fixture.keyring.installLocked(wrapped: $0, as: .storagePair)
    }!
    let best = bestOf(5) {
      XCTAssertTrue(fixture.keyring.unlock(user, under: credential))
      XCTAssertTrue(fixture.keyring.lock(user))
    }
    print("keyring unlock of a 64-byte key: \(best) ns")
    XCTAssertLessThan(best, 250_000_000)
  }
}
