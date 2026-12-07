import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

private final class SecurityServiceKeyFixture {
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
}

private final class SequenceRandom {
  var byte: UInt8 = 0
  var calls = 0
  let failing: Bool

  init(failing: Bool = false) { self.failing = failing }

  func fill(_ bytes: UnsafeMutableRawBufferPointer) -> Bool {
    calls += 1
    guard !failing else { return false }
    for index in 0..<bytes.count {
      byte &+= 1
      bytes[index] = byte
    }
    return true
  }
}

final class SecurityServiceKeysTests: XCTestCase {
  func testGeneratedEnrollmentProducesRelockableKeyAndValidRecord() {
    let fixture = SecurityServiceKeyFixture()
    let random = SequenceRandom()
    let credential: [UInt8] = [9, 8, 7, 6]
    var record = [UInt8](repeating: 0xee, count: userKeyEnrollmentByteCount(.authentication))
    let key = credential.withUnsafeBytes { credential in
      record.withUnsafeMutableBytes {
        enrollGeneratedUserKey(
          as: .authentication, credential: credential, iterations: 1000,
          keyring: &fixture.keyring, random: random.fill, into: $0)
      }
    }!

    XCTAssertTrue(fixture.keyring.usable(key))
    XCTAssertEqual(fixture.keyring.liveCount, 1)
    let facts = record.withUnsafeBytes { userKeyEnrollmentFacts($0) }
    XCTAssertEqual(facts?.keyClass, .authentication)

    XCTAssertTrue(fixture.keyring.lock(key))
    XCTAssertFalse(fixture.keyring.usable(key))
    let unlocked = record.withUnsafeBytes { record in
      credential.withUnsafeBytes {
        unlockEnrolledUserKey(
          key, record: record, credential: $0, keyring: &fixture.keyring)
      }
    }
    XCTAssertTrue(unlocked)
    XCTAssertTrue(fixture.keyring.usable(key))
    XCTAssertTrue(fixture.keyring.lock(key), "one-shot use starts from locked custody")

    var tag = [UInt8](repeating: 0, count: 32)
    let result: Bool? = record.withUnsafeBytes { record in
      credential.withUnsafeBytes { credential in
        withUnlockedUserKey(
          key, record: record, credential: credential, keyring: &fixture.keyring
        ) { operationKeyring, reference in
          [UInt8](repeating: 3, count: 12).withUnsafeBytes { message in
            tag.withUnsafeMutableBytes {
              operationKeyring.authenticate(message, with: reference, into: $0)
            }
          }
        }
      }
    }
    XCTAssertEqual(result, true)
    XCTAssertFalse(fixture.keyring.usable(key), "operation leaves the key locked")
    XCTAssertNotNil(fixture.keyring.keyClass(of: key), "operation preserves object identity")
  }

  func testWrongCredentialLeavesSameEnrolledKeyLocked() {
    let fixture = SecurityServiceKeyFixture()
    let random = SequenceRandom()
    let credential: [UInt8] = [1, 2, 3]
    var record = [UInt8](repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    let key = credential.withUnsafeBytes { credential in
      record.withUnsafeMutableBytes {
        enrollGeneratedUserKey(
          as: .authentication, credential: credential, iterations: 1000,
          keyring: &fixture.keyring, random: random.fill, into: $0)
      }
    }!
    XCTAssertTrue(fixture.keyring.lock(key))

    let wrong: [UInt8] = [1, 2, 4]
    let unlocked = record.withUnsafeBytes { record in
      wrong.withUnsafeBytes {
        unlockEnrolledUserKey(key, record: record, credential: $0, keyring: &fixture.keyring)
      }
    }
    XCTAssertFalse(unlocked)
    XCTAssertFalse(fixture.keyring.usable(key))
    XCTAssertNotNil(fixture.keyring.keyClass(of: key))
  }

  func testInvalidEnrollmentConsumesNoRandomnessAndWritesNothing() {
    let fixture = SecurityServiceKeyFixture()
    let random = SequenceRandom()
    let credential: [UInt8] = [1]
    var record = [UInt8](repeating: 0x77, count: userKeyEnrollmentByteCount(.authentication))
    let key = credential.withUnsafeBytes { credential in
      record.withUnsafeMutableBytes {
        enrollGeneratedUserKey(
          as: .authentication, credential: credential, iterations: 1,
          keyring: &fixture.keyring,
          random: { bytes in
            random.fill(bytes)
          },
          into: $0)
      }
    }
    XCTAssertNil(key)
    XCTAssertEqual(random.calls, 0)
    XCTAssertEqual(record, [UInt8](repeating: 0x77, count: record.count))
    XCTAssertEqual(fixture.keyring.liveCount, 0)
  }

  func testEnrollmentRejectsCredentialOverlappingKeyringBackingBeforeCost() {
    let fixture = SecurityServiceKeyFixture()
    let random = SequenceRandom()
    var record = [UInt8](repeating: 0x88, count: userKeyEnrollmentByteCount(.authentication))
    let backing = UnsafeRawBufferPointer(
      start: UnsafeRawPointer(fixture.storage.baseAddress!), count: 32)
    let key = record.withUnsafeMutableBytes {
      enrollGeneratedUserKey(
        as: .authentication, credential: backing, iterations: 1000,
        keyring: &fixture.keyring,
        random: { bytes in
          random.fill(bytes)
        },
        into: $0)
    }
    XCTAssertNil(key)
    XCTAssertEqual(random.calls, 0)
    XCTAssertEqual(record, [UInt8](repeating: 0x88, count: record.count))
  }

  func testFreshNonceSealingUsesServiceRandomnessAndCapabilityRights() {
    let fixture = SecurityServiceKeyFixture()
    let key = fixture.install([UInt8](0..<32), .sealing)!
    let capability = KernelKeyObjectCapability(
      reference: key, rights: KernelKeyRights.seal | KernelKeyRights.open)
    let plaintext: [UInt8] = [20, 21, 22]
    let context: [UInt8] = [8, 8]
    let total = sealedStorageByteCount(payloadBytes: plaintext.count, contextBytes: context.count)!
    var sealed = [UInt8](repeating: 0, count: total)
    let random = SequenceRandom()

    let done = context.withUnsafeBytes { context in
      plaintext.withUnsafeBytes { plaintext in
        sealed.withUnsafeMutableBytes {
          sealStorageWithFreshNonce(
            keyring: fixture.keyring, key: capability, context: context,
            plaintext: plaintext, random: random.fill, into: $0)
        }
      }
    }
    XCTAssertTrue(done)
    XCTAssertEqual(Array(sealed[20..<36]), [UInt8](1...16))

    var opened = [UInt8](repeating: 0, count: plaintext.count)
    let openedDone = context.withUnsafeBytes { context in
      sealed.withUnsafeBytes { sealedBytes in
        opened.withUnsafeMutableBytes {
          openSealedStorageWithCapability(
            keyring: fixture.keyring, key: capability, context: context,
            sealed: sealedBytes, into: $0)
        }
      }
    }
    XCTAssertTrue(openedDone)
    XCTAssertEqual(opened, plaintext)
  }

  func testFreshNonceSealingFailureWritesNothingAndConsumesNothing() {
    let fixture = SecurityServiceKeyFixture()
    let key = fixture.install([UInt8](0..<32), .sealing)!
    let noSeal = KernelKeyObjectCapability(reference: key, rights: KernelKeyRights.open)
    let plaintext: [UInt8] = [1]
    let context: [UInt8] = [2]
    let total = sealedStorageByteCount(payloadBytes: plaintext.count, contextBytes: context.count)!
    var sealed = [UInt8](repeating: 0x99, count: total)
    let random = SequenceRandom()

    let done = context.withUnsafeBytes { context in
      plaintext.withUnsafeBytes { plaintext in
        sealed.withUnsafeMutableBytes {
          sealStorageWithFreshNonce(
            keyring: fixture.keyring, key: noSeal, context: context,
            plaintext: plaintext,
            random: random.fill, into: $0)
        }
      }
    }
    XCTAssertFalse(done)
    XCTAssertEqual(sealed, [UInt8](repeating: 0x99, count: sealed.count))
    XCTAssertEqual(random.calls, 0, "capability refusal happens before entropy consumption")
  }

  func testFreshNonceSealingRejectsKeyringBackingOverlapBeforeEntropy() {
    let fixture = SecurityServiceKeyFixture()
    let key = fixture.install([UInt8](0..<32), .sealing)!
    let capability = KernelKeyObjectCapability(reference: key, rights: KernelKeyRights.seal)
    let plaintext: [UInt8] = [1]
    let context: [UInt8] = [2]
    let total = sealedStorageByteCount(payloadBytes: plaintext.count, contextBytes: context.count)!
    var sealed = [UInt8](repeating: 0x99, count: total)
    let random = SequenceRandom()
    let backing = UnsafeRawBufferPointer(
      start: UnsafeRawPointer(fixture.storage.baseAddress!), count: 1)

    let overlappingPlaintext = context.withUnsafeBytes { context in
      sealed.withUnsafeMutableBytes {
        sealStorageWithFreshNonce(
          keyring: fixture.keyring, key: capability, context: context,
          plaintext: backing, random: random.fill, into: $0)
      }
    }
    let overlappingContext = plaintext.withUnsafeBytes { plaintext in
      sealed.withUnsafeMutableBytes {
        sealStorageWithFreshNonce(
          keyring: fixture.keyring, key: capability, context: backing,
          plaintext: plaintext, random: random.fill, into: $0)
      }
    }

    XCTAssertFalse(overlappingPlaintext)
    XCTAssertFalse(overlappingContext)
    XCTAssertEqual(sealed, [UInt8](repeating: 0x99, count: sealed.count))
    XCTAssertEqual(random.calls, 0, "backing overlap is shape failure before entropy")
  }
}
