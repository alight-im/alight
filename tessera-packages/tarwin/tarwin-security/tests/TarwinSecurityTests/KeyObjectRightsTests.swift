import XCTest

@testable import TarwinSecurity

/// A keyring over heap storage the test owns for the keyring's whole life.
private final class KeyObjectRightsFixture {
  let storage: UnsafeMutableBufferPointer<KeyringSlot>
  var keyring: KernelKeyring

  init(capacity: Int = 10) {
    storage = .allocate(capacity: capacity + 1)
    keyring = KernelKeyring(storage: storage)!
  }

  deinit { storage.deallocate() }

  func install(_ bytes: [UInt8], _ keyClass: KeyringKeyClass) -> UInt64? {
    var copy = bytes
    return copy.withUnsafeMutableBytes { keyring.install(material: $0, as: keyClass) }
  }

  func capability(
    _ reference: UInt64, typeRights: UInt64, genericRights: UInt64 = 0
  ) -> KernelKeyObjectCapability {
    KernelKeyObjectCapability(reference: reference, rights: genericRights | typeRights)
  }
}

final class KeyObjectRightsTests: XCTestCase {
  private let authBytes = [UInt8](0..<32)
  private let wrappingBytes = [UInt8](32..<64)
  private let signingBytes = [UInt8](64..<96)

  func testAuthenticationUsesCapabilityRightsAndMatchesRawOperation() {
    let fixture = KeyObjectRightsFixture()
    let key = fixture.install(authBytes, .authentication)!
    let message = [UInt8](repeating: 7, count: 129)
    var rawTag = [UInt8](repeating: 0, count: 32)
    var capabilityTag = [UInt8](repeating: 0, count: 32)

    let rawDone = message.withUnsafeBytes { message in
      rawTag.withUnsafeMutableBytes { fixture.keyring.authenticate(message, with: key, into: $0) }
    }
    let capability = fixture.capability(key, typeRights: KernelKeyRights.authenticate)
    let capabilityDone = message.withUnsafeBytes { message in
      capabilityTag.withUnsafeMutableBytes {
        fixture.keyring.authenticate(message, with: capability, into: $0)
      }
    }
    XCTAssertTrue(rawDone)
    XCTAssertTrue(capabilityDone)
    XCTAssertEqual(capabilityTag, rawTag)
  }

  func testAuthenticationVerificationUsesTheSameCapabilityRight() {
    let fixture = KeyObjectRightsFixture()
    let key = fixture.install(authBytes, .authentication)!
    let capability = fixture.capability(key, typeRights: KernelKeyRights.authenticate)
    let message = [UInt8](repeating: 7, count: 129)
    var tag = [UInt8](repeating: 0, count: 32)
    var verdict = [UInt8(0)]
    let tagged = message.withUnsafeBytes { message in
      tag.withUnsafeMutableBytes { fixture.keyring.authenticate(message, with: key, into: $0) }
    }
    let verified = message.withUnsafeBytes { message in
      tag.withUnsafeBytes { tag in
        verdict.withUnsafeMutableBytes {
          fixture.keyring.verifyAuthentication(message, tag: tag, with: capability, into: $0)
        }
      }
    }
    XCTAssertTrue(tagged && verified && verdict == [1])
  }

  func testAuthenticationVerificationRequiresAuthenticationRightBeforeWriting() {
    let fixture = KeyObjectRightsFixture()
    let key = fixture.install(authBytes, .authentication)!
    let missing = fixture.capability(key, typeRights: KernelKeyRights.exportWrapped)
    let message: [UInt8] = [1, 2, 3]
    let tag = [UInt8](repeating: 0, count: 32)
    var verdict = [UInt8(0xff)]
    let verified = message.withUnsafeBytes { message in
      tag.withUnsafeBytes { tag in
        verdict.withUnsafeMutableBytes {
          fixture.keyring.verifyAuthentication(message, tag: tag, with: missing, into: $0)
        }
      }
    }
    XCTAssertTrue(!verified && verdict == [0xff])
  }

  func testMissingMalformedAndClassInvalidRightsRefuseBeforeWriting() {
    let fixture = KeyObjectRightsFixture()
    let key = fixture.install(authBytes, .authentication)!
    let message: [UInt8] = [1, 2, 3]
    var tag = [UInt8](repeating: 0xa5, count: 32)

    let missing = fixture.capability(key, typeRights: KernelKeyRights.exportWrapped)
    XCTAssertEqual(
      kernelKeyUseAdmission(keyring: fixture.keyring, capability: missing, use: .authenticate),
      .insufficientRights)
    let missingDone = message.withUnsafeBytes { message in
      tag.withUnsafeMutableBytes { fixture.keyring.authenticate(message, with: missing, into: $0) }
    }
    XCTAssertFalse(missingDone)
    XCTAssertEqual(tag, [UInt8](repeating: 0xa5, count: 32))

    let malformed = fixture.capability(
      key, typeRights: KernelKeyRights.authenticate | (1 << 31))
    XCTAssertEqual(
      kernelKeyUseAdmission(keyring: fixture.keyring, capability: malformed, use: .authenticate),
      .malformedRights)

    let wrongForClass = fixture.capability(
      key, typeRights: KernelKeyRights.authenticate | KernelKeyRights.sign)
    XCTAssertEqual(
      kernelKeyUseAdmission(keyring: fixture.keyring, capability: wrongForClass, use: .authenticate),
      .rightsNotValidForClass)
  }

  func testWrongClassAndLockedKeyHaveDistinctAdmissionOutcomes() {
    let fixture = KeyObjectRightsFixture()
    let derivation = fixture.install(authBytes, .derivation)!
    let deriveCapability = fixture.capability(derivation, typeRights: KernelKeyRights.derive)
    XCTAssertEqual(
      kernelKeyUseAdmission(keyring: fixture.keyring, capability: deriveCapability, use: .authenticate),
      .wrongKeyClass)

    let wrapper = fixture.install(wrappingBytes, .wrapping)!
    let subject = fixture.install(signingBytes, .signing)!
    var wrapped = [UInt8](repeating: 0, count: KernelKeyring.wrappedByteCount(.signing))
    XCTAssertTrue(
      wrapped.withUnsafeMutableBytes { fixture.keyring.wrap(subject, under: wrapper, into: $0) })
    XCTAssertTrue(fixture.keyring.destroy(subject))
    let locked = wrapped.withUnsafeBytes {
      fixture.keyring.installLocked(wrapped: $0, as: .signing)
    }!
    let lockedCapability = fixture.capability(locked, typeRights: KernelKeyRights.sign)
    XCTAssertEqual(
      kernelKeyUseAdmission(keyring: fixture.keyring, capability: lockedCapability, use: .signEd25519),
      .lockedKey)
  }

  func testDerivationRequiresParentRightAndProducesUsableChild() {
    let fixture = KeyObjectRightsFixture()
    let parent = fixture.install(authBytes, .derivation)!
    let context: [UInt8] = [9, 8, 7]
    let noRight = fixture.capability(parent, typeRights: 0)
    let denied = context.withUnsafeBytes {
      fixture.keyring.derive(from: noRight, context: $0, as: .authentication)
    }
    XCTAssertNil(denied)

    let capability = fixture.capability(parent, typeRights: KernelKeyRights.derive)
    let child = context.withUnsafeBytes {
      fixture.keyring.derive(from: capability, context: $0, as: .authentication)
    }!
    let childCapability = fixture.capability(child, typeRights: KernelKeyRights.authenticate)
    var tag = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(
      [UInt8](repeating: 1, count: 4).withUnsafeBytes { message in
        tag.withUnsafeMutableBytes {
          fixture.keyring.authenticate(message, with: childCapability, into: $0)
        }
      })
  }

  func testWrapAndUnwrapRequireSeparateCapabilities() {
    let fixture = KeyObjectRightsFixture()
    let wrapping = fixture.install(wrappingBytes, .wrapping)!
    let subject = fixture.install(signingBytes, .signing)!
    var output = [UInt8](repeating: 0x5a, count: KernelKeyring.wrappedByteCount(.signing))

    let unexportable = fixture.capability(subject, typeRights: KernelKeyRights.sign)
    let wrapper = fixture.capability(
      wrapping, typeRights: KernelKeyRights.wrap | KernelKeyRights.unwrap)
    let denied = output.withUnsafeMutableBytes {
      fixture.keyring.wrap(unexportable, under: wrapper, into: $0)
    }
    XCTAssertFalse(denied)
    XCTAssertEqual(output, [UInt8](repeating: 0x5a, count: output.count))

    let exportable = fixture.capability(
      subject, typeRights: KernelKeyRights.sign | KernelKeyRights.exportWrapped)
    let wrappedDone = output.withUnsafeMutableBytes {
      fixture.keyring.wrap(exportable, under: wrapper, into: $0)
    }
    XCTAssertTrue(wrappedDone)

    let noUnwrap = fixture.capability(wrapping, typeRights: KernelKeyRights.wrap)
    XCTAssertNil(
      output.withUnsafeBytes { fixture.keyring.unwrap($0, under: noUnwrap, as: .signing) })
    let unwrapped = output.withUnsafeBytes {
      fixture.keyring.unwrap($0, under: wrapper, as: .signing)
    }
    XCTAssertNotNil(unwrapped)
  }

  func testPublicAndPrivateSigningUsesAreSeparateRights() {
    let fixture = KeyObjectRightsFixture()
    let key = fixture.install(signingBytes, .signing)!
    let publicOnly = fixture.capability(key, typeRights: KernelKeyRights.publicKey)
    let message: [UInt8] = [4, 5, 6]
    var signature = [UInt8](repeating: 0xc3, count: 64)
    let signDone = message.withUnsafeBytes { message in
      signature.withUnsafeMutableBytes { fixture.keyring.sign(message, with: publicOnly, into: $0) }
    }
    XCTAssertFalse(signDone)
    XCTAssertEqual(signature, [UInt8](repeating: 0xc3, count: 64))

    var publicKey = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(
      publicKey.withUnsafeMutableBytes { fixture.keyring.copyPublicKey(of: publicOnly, into: $0) })
    XCTAssertNotEqual(publicKey, [UInt8](repeating: 0, count: 32))
  }

  func testStoragePairLendingRequiresStorageRight() {
    let fixture = KeyObjectRightsFixture()
    let key = fixture.install([UInt8](0..<64), .storagePair)!
    let noRight = fixture.capability(key, typeRights: 0)
    XCTAssertNil(fixture.keyring.withStoragePair(noRight) { _, _ in true })

    let capability = fixture.capability(key, typeRights: KernelKeyRights.storage)
    let pair = fixture.keyring.withStoragePair(capability) { tweak, data in
      [UInt8](tweak) + [UInt8](data)
    }
    XCTAssertEqual(pair, [UInt8](0..<64))
  }

  func testSealingAndOpeningUseIndependentRights() {
    let fixture = KeyObjectRightsFixture()
    let key = fixture.install(authBytes, .sealing)!
    let plaintext: [UInt8] = [10, 11, 12, 13]
    let context: [UInt8] = [42]
    let nonce = [UInt8](1...16)
    let total = sealedStorageByteCount(payloadBytes: plaintext.count, contextBytes: context.count)!
    var sealed = [UInt8](repeating: 0, count: total)

    let sealOnly = fixture.capability(key, typeRights: KernelKeyRights.seal)
    let sealedDone = context.withUnsafeBytes { context in
      plaintext.withUnsafeBytes { plaintext in
        nonce.withUnsafeBytes { nonce in
          sealed.withUnsafeMutableBytes {
            sealStorage(
              keyring: fixture.keyring, key: sealOnly, context: context,
              plaintext: plaintext, nonce: nonce, into: $0)
          }
        }
      }
    }
    XCTAssertTrue(sealedDone)

    var opened = [UInt8](repeating: 0, count: plaintext.count)
    let openDenied = context.withUnsafeBytes { context in
      sealed.withUnsafeBytes { sealedBytes in
        opened.withUnsafeMutableBytes {
          unsealStorage(
            keyring: fixture.keyring, key: sealOnly, context: context,
            sealed: sealedBytes, into: $0)
        }
      }
    }
    XCTAssertFalse(openDenied)
    XCTAssertEqual(opened, [UInt8](repeating: 0, count: plaintext.count))

    let openOnly = fixture.capability(key, typeRights: KernelKeyRights.open)
    let openDone = context.withUnsafeBytes { context in
      sealed.withUnsafeBytes { sealedBytes in
        opened.withUnsafeMutableBytes {
          unsealStorage(
            keyring: fixture.keyring, key: openOnly, context: context,
            sealed: sealedBytes, into: $0)
        }
      }
    }
    XCTAssertTrue(openDone)
    XCTAssertEqual(opened, plaintext)
  }

  func testStaleCapabilityNeverNamesReusedSlot() {
    let fixture = KeyObjectRightsFixture()
    let first = fixture.install(authBytes, .authentication)!
    let stale = fixture.capability(first, typeRights: KernelKeyRights.authenticate)
    XCTAssertTrue(fixture.keyring.destroy(first))
    let replacement = fixture.install(wrappingBytes, .authentication)!
    XCTAssertEqual(replacement & 0xffff_ffff, first & 0xffff_ffff)

    var tag = [UInt8](repeating: 0x11, count: 32)
    let done = [UInt8](repeating: 2, count: 3).withUnsafeBytes { message in
      tag.withUnsafeMutableBytes { fixture.keyring.authenticate(message, with: stale, into: $0) }
    }
    XCTAssertFalse(done)
    XCTAssertEqual(tag, [UInt8](repeating: 0x11, count: 32))
  }

  func testLifecycleOperationsRequireObjectLayerEvidence() {
    let fixture = KeyObjectRightsFixture()
    let wrapper = fixture.install(wrappingBytes, .wrapping)!
    let subject = fixture.install(signingBytes, .signing)!
    var wrapped = [UInt8](repeating: 0, count: KernelKeyring.wrappedByteCount(.signing))
    XCTAssertTrue(
      wrapped.withUnsafeMutableBytes { fixture.keyring.wrap(subject, under: wrapper, into: $0) })
    XCTAssertTrue(fixture.keyring.destroy(subject))
    let locked = wrapped.withUnsafeBytes {
      fixture.keyring.installLocked(wrapped: $0, as: .signing)
    }!

    XCTAssertFalse(fixture.keyring.lockWithCapability(locked, targetManageAuthorized: false))
    XCTAssertTrue(fixture.keyring.lockWithCapability(locked, targetManageAuthorized: true))
    XCTAssertFalse(fixture.keyring.usable(locked))
    XCTAssertFalse(fixture.keyring.destroyWithCapability(locked, deleteAuthorized: false))
    XCTAssertNotNil(fixture.keyring.keyClass(of: locked))
    XCTAssertTrue(fixture.keyring.destroyWithCapability(locked, deleteAuthorized: true))
    XCTAssertNil(fixture.keyring.keyClass(of: locked))
  }
}
