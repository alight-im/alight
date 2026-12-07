import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

private final class UserKeyLifecycleFixture {
  let storage: UnsafeMutableBufferPointer<KeyringSlot>
  var keyring: KernelKeyring

  init(capacity: Int = 8) {
    storage = .allocate(capacity: capacity + 1)
    keyring = KernelKeyring(storage: storage)!
  }

  deinit { storage.deallocate() }
}

private final class UserKeyRandom {
  var byte: UInt8 = 0
  var calls = 0
  var failing: Bool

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

private func runUserKeyOperation(
  keyring: inout KernelKeyring,
  operation: SecurityServiceUserKeyOperation,
  securityResourceAuthorized: Bool = true,
  caller: SecurityOperationCaller = .securityService,
  random: (UnsafeMutableRawBufferPointer) -> Bool
) -> SecurityServiceUserKeyOutcome {
  performSecurityServiceUserKeyOperation(
    keyring: &keyring,
    operation: operation,
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller,
    random: random)
}

private func enrolledReference(
  _ outcome: SecurityServiceUserKeyOutcome,
  file: StaticString = #filePath,
  line: UInt = #line
) -> UInt64? {
  guard case .enrolled(let reference) = outcome else {
    XCTFail("expected enrollment, got \(outcome)", file: file, line: line)
    return nil
  }
  return reference
}

private func changeCredentialOutcome(
  keyring: inout KernelKeyring,
  target: UInt64,
  record: [UInt8],
  currentCredential: [UInt8],
  newCredential: [UInt8],
  newIterations: UInt32,
  output: inout [UInt8],
  manageAuthorized: Bool = true,
  random: UserKeyRandom
) -> SecurityServiceUserKeyOutcome {
  record.withUnsafeBytes { record in
    currentCredential.withUnsafeBytes { current in
      newCredential.withUnsafeBytes { new in
        output.withUnsafeMutableBytes { output in
          runUserKeyOperation(
            keyring: &keyring,
            operation: .changeCredential(
              target: KernelKeyObjectCapability(
                reference: target, rights: KernelKeyRights.authenticate),
              manageAuthorized: manageAuthorized,
              record: record,
              currentCredential: current,
              newCredential: new,
              newIterations: newIterations,
              into: output),
            random: random.fill)
        }
      }
    }
  }
}

final class UserKeyLifecycleServiceTests: XCTestCase {
  private let credential: [UInt8] = [9, 8, 7, 6, 5]

  private func enroll(
    _ fixture: UserKeyLifecycleFixture,
    random: UserKeyRandom,
    iterations: UInt32 = 1000,
    record: inout [UInt8]
  ) -> SecurityServiceUserKeyOutcome {
    credential.withUnsafeBytes { credential in
      record.withUnsafeMutableBytes { output in
        let outcome = runUserKeyOperation(
          keyring: &fixture.keyring,
          operation: .enrollGenerated(
            keyClass: .authentication,
            credential: credential,
            iterations: iterations,
            into: output),
          random: random.fill)
        return outcome
      }
    }
  }

  func testEnrollmentProducesCanonicalRecordAndLiveUnlockedKey() {
    let fixture = UserKeyLifecycleFixture()
    let random = UserKeyRandom()
    var record = [UInt8](
      repeating: 0xee, count: userKeyEnrollmentByteCount(.authentication))

    let outcome = enroll(fixture, random: random, record: &record)
    guard let key = enrolledReference(outcome) else { return }

    XCTAssertTrue(fixture.keyring.usable(key))
    XCTAssertEqual(fixture.keyring.liveCount, 1)
    XCTAssertEqual(random.calls, 2, "one salt draw and one key-generation draw")
    let facts = record.withUnsafeBytes { userKeyEnrollmentFacts($0) }
    XCTAssertEqual(facts?.keyClass, .authentication)
    XCTAssertEqual(facts?.iterations, 1000)
    XCTAssertEqual(Array(record[12..<28]), [UInt8](1...16))

    var tag = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(
      [UInt8](repeating: 7, count: 11).withUnsafeBytes { message in
        tag.withUnsafeMutableBytes {
          fixture.keyring.authenticate(message, with: key, into: $0)
        }
      })
    XCTAssertNotEqual(tag, [UInt8](repeating: 0, count: 32))
  }

  func testAuthorityAndShapeRefusalsConsumeNoRandomnessAndWriteNothing() {
    for caller in [SecurityOperationCaller.application, .otherSystemService] {
      let fixture = UserKeyLifecycleFixture()
      let random = UserKeyRandom()
      var record = [UInt8](
        repeating: 0x77, count: userKeyEnrollmentByteCount(.authentication))
      let refused = credential.withUnsafeBytes { credential in
        record.withUnsafeMutableBytes { output in
          let result = runUserKeyOperation(
            keyring: &fixture.keyring,
            operation: .enrollGenerated(
              keyClass: .authentication,
              credential: credential,
              iterations: 1000,
              into: output),
            caller: caller,
            random: random.fill)
          return result
        }
      }
      XCTAssertEqual(
        refused,
        .failed(caller == .application ? .applicationCaller : .wrongService))
      XCTAssertEqual(random.calls, 0)
      XCTAssertEqual(record, [UInt8](repeating: 0x77, count: record.count))
      XCTAssertEqual(fixture.keyring.liveCount, 0)
    }

    let fixture = UserKeyLifecycleFixture()
    let random = UserKeyRandom()
    var record = [UInt8](
      repeating: 0x66, count: userKeyEnrollmentByteCount(.authentication))
    let malformed = enroll(fixture, random: random, iterations: 1, record: &record)
    XCTAssertEqual(malformed, .failed(.malformedRequest))
    XCTAssertEqual(random.calls, 0)
    XCTAssertEqual(record, [UInt8](repeating: 0x66, count: record.count))
    XCTAssertEqual(fixture.keyring.liveCount, 0)
  }

  func testEnrollmentCapacityIsProvedBeforeRandomness() {
    let fixture = UserKeyLifecycleFixture(capacity: 1)
    let random = UserKeyRandom()
    var record = [UInt8](
      repeating: 0x55, count: userKeyEnrollmentByteCount(.authentication))

    let outcome = enroll(fixture, random: random, record: &record)
    XCTAssertEqual(outcome, .failed(.keyringFull))
    XCTAssertEqual(random.calls, 0)
    XCTAssertEqual(record, [UInt8](repeating: 0x55, count: record.count))
    XCTAssertEqual(fixture.keyring.liveCount, 0)
  }

  func testEnrollmentRandomFailureLeavesNoOutputOrCustody() {
    let fixture = UserKeyLifecycleFixture()
    let random = UserKeyRandom(failing: true)
    var record = [UInt8](
      repeating: 0x44, count: userKeyEnrollmentByteCount(.authentication))

    let outcome = enroll(fixture, random: random, record: &record)
    XCTAssertEqual(outcome, .failed(.randomUnavailable))
    XCTAssertEqual(record, [UInt8](repeating: 0x44, count: record.count))
    XCTAssertEqual(fixture.keyring.liveCount, 0)
  }

  func testUnlockUsesCredentialRecordAndPreservesObjectIdentity() {
    let fixture = UserKeyLifecycleFixture()
    let random = UserKeyRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    guard let key = enrolledReference(enroll(fixture, random: random, record: &record))
    else { return }
    XCTAssertTrue(fixture.keyring.lock(key))
    let capability = KernelKeyObjectCapability(
      reference: key, rights: KernelKeyRights.authenticate)

    let outcome = record.withUnsafeBytes { record in
      credential.withUnsafeBytes { credential in
        let result = runUserKeyOperation(
          keyring: &fixture.keyring,
          operation: .unlock(
            target: capability,
            manageAuthorized: true,
            record: record,
            credential: credential),
          random: random.fill)
        return result
      }
    }
    XCTAssertEqual(outcome, .unlocked)
    XCTAssertTrue(fixture.keyring.usable(key))
    XCTAssertEqual(random.calls, 2, "credential unlock consumes no machine randomness")

    XCTAssertTrue(fixture.keyring.lock(key))
    let wrong: [UInt8] = [9, 8, 7, 6, 4]
    let wrongOutcome = record.withUnsafeBytes { record in
      wrong.withUnsafeBytes { wrong in
        let result = runUserKeyOperation(
          keyring: &fixture.keyring,
          operation: .unlock(
            target: capability,
            manageAuthorized: true,
            record: record,
            credential: wrong),
          random: random.fill)
        return result
      }
    }
    XCTAssertEqual(wrongOutcome, .failed(.operationFailed))
    XCTAssertFalse(fixture.keyring.usable(key))
    XCTAssertNotNil(fixture.keyring.keyClass(of: key))
  }

  func testUnlockMissingManageIsNotAnExistenceOracle() {
    let fixture = UserKeyLifecycleFixture()
    let random = UserKeyRandom()
    let missing = KernelKeyObjectCapability(reference: 1234, rights: 0)
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    record[0] = userKeyEnrollmentMagic0
    record[1] = userKeyEnrollmentMagic1
    record[2] = userKeyEnrollmentMagic2
    record[3] = userKeyEnrollmentMagic3

    let outcome = record.withUnsafeBytes { record in
      credential.withUnsafeBytes { credential in
        let result = runUserKeyOperation(
          keyring: &fixture.keyring,
          operation: .unlock(
            target: missing,
            manageAuthorized: false,
            record: record,
            credential: credential),
          random: random.fill)
        return result
      }
    }
    XCTAssertEqual(outcome, .failed(.missingManageRight))
  }

  func testUnlockValidatesRecordBeforeStretchingAndFullKeyringBeforeCost() {
    let fixture = UserKeyLifecycleFixture()
    let random = UserKeyRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    guard let key = enrolledReference(enroll(fixture, random: random, record: &record))
    else { return }
    XCTAssertTrue(fixture.keyring.lock(key))
    let capability = KernelKeyObjectCapability(
      reference: key, rights: KernelKeyRights.authenticate)

    record[0] ^= 1
    let malformed = record.withUnsafeBytes { record in
      credential.withUnsafeBytes { credential in
        let result = runUserKeyOperation(
          keyring: &fixture.keyring,
          operation: .unlock(
            target: capability,
            manageAuthorized: true,
            record: record,
            credential: credential),
          random: random.fill)
        return result
      }
    }
    XCTAssertEqual(malformed, .failed(.malformedRequest))
    XCTAssertFalse(fixture.keyring.usable(key))

    let crowded = UserKeyLifecycleFixture(capacity: 1)
    let crowdedRandom = UserKeyRandom()
    var crowdedRecord = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    // Capacity one can hold the enrolled key after its temporary copies are
    // destroyed because enrollment's peak fits only when two slots are free;
    // construct that state by direct enrollment in a larger ring, then move
    // only its locked wrapped form into the one-slot ring.
    let large = UserKeyLifecycleFixture()
    guard let largeKey = enrolledReference(enroll(large, random: crowdedRandom, record: &crowdedRecord))
    else { return }
    XCTAssertTrue(large.keyring.lock(largeKey))
    let facts = crowdedRecord.withUnsafeBytes { userKeyEnrollmentFacts($0) }!
    let wrapped = Array(crowdedRecord[facts.wrappedRange])
    let crowdedKey = wrapped.withUnsafeBytes {
      crowded.keyring.installLocked(wrapped: $0, as: .authentication)
    }!
    XCTAssertEqual(crowded.keyring.liveCount, crowded.keyring.capacity)
    let crowdedCapability = KernelKeyObjectCapability(
      reference: crowdedKey, rights: KernelKeyRights.authenticate)
    let full = crowdedRecord.withUnsafeBytes { record in
      credential.withUnsafeBytes { credential in
        let result = runUserKeyOperation(
          keyring: &crowded.keyring,
          operation: .unlock(
            target: crowdedCapability,
            manageAuthorized: true,
            record: record,
            credential: credential),
          random: crowdedRandom.fill)
        return result
      }
    }
    XCTAssertEqual(full, .failed(.keyringFull))
    XCTAssertFalse(crowded.keyring.usable(crowdedKey))
  }

  /// Rotation changes only the at-rest wrapping. Backend identity, generation
  /// and key material survive, while the old record and credential stop
  /// opening the still-locked object.
  func testChangeCredentialRewrapsLockedKeyWithoutChangingKeyOrIdentity() {
    let fixture = UserKeyLifecycleFixture()
    let random = UserKeyRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    guard let key = enrolledReference(enroll(fixture, random: random, record: &record))
    else { return }
    let message: [UInt8] = [4, 5, 6, 7]
    var beforeTag = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(
      message.withUnsafeBytes { message in
        beforeTag.withUnsafeMutableBytes {
          fixture.keyring.authenticate(message, with: key, into: $0)
        }
      })
    XCTAssertTrue(fixture.keyring.lock(key))
    var replacement = [UInt8](repeating: 0xc3, count: record.count)
    let randomBefore = random.calls
    let newCredential: [UInt8] = [1, 3, 5, 7, 9]

    let outcome = changeCredentialOutcome(
      keyring: &fixture.keyring,
      target: key,
      record: record,
      currentCredential: credential,
      newCredential: newCredential,
      newIterations: 2_000,
      output: &replacement,
      random: random)
    XCTAssertEqual(outcome, .changedCredential)
    XCTAssertFalse(fixture.keyring.usable(key))
    XCTAssertEqual(random.calls, randomBefore + 1, "rotation draws only its replacement salt")
    XCTAssertNotNil(fixture.keyring.keyClass(of: key))
    let oldFacts = record.withUnsafeBytes { userKeyEnrollmentFacts($0) }!
    let newFacts = replacement.withUnsafeBytes { userKeyEnrollmentFacts($0) }!
    XCTAssertEqual(newFacts.keyClass, .authentication)
    XCTAssertEqual(newFacts.iterations, 2_000)
    XCTAssertNotEqual(
      Array(replacement[newFacts.saltRange]), Array(record[oldFacts.saltRange]))

    let oldStillOpens = record.withUnsafeBytes { record in
      credential.withUnsafeBytes { credential in
        unlockEnrolledUserKey(
          key, record: record, credential: credential, keyring: &fixture.keyring)
      }
    }
    XCTAssertFalse(oldStillOpens)
    let newOpens = replacement.withUnsafeBytes { replacement in
      newCredential.withUnsafeBytes { newCredential in
        unlockEnrolledUserKey(
          key, record: replacement, credential: newCredential, keyring: &fixture.keyring)
      }
    }
    XCTAssertTrue(newOpens)
    var afterTag = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(
      message.withUnsafeBytes { message in
        afterTag.withUnsafeMutableBytes {
          fixture.keyring.authenticate(message, with: key, into: $0)
        }
      })
    XCTAssertEqual(afterTag, beforeTag)
  }

  /// A wrong current credential pays the rotation attempt but writes no
  /// replacement record and leaves the original custody exactly usable by the
  /// real current credential.
  func testChangeCredentialWithWrongCurrentCredentialWritesNothingAndKeepsOldRecord() {
    let fixture = UserKeyLifecycleFixture()
    let random = UserKeyRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    guard let key = enrolledReference(enroll(fixture, random: random, record: &record))
    else { return }
    XCTAssertTrue(fixture.keyring.lock(key))
    var output = [UInt8](repeating: 0x3c, count: record.count)
    let originalOutput = output
    let wrong: [UInt8] = [8, 6, 4, 2]

    let outcome = changeCredentialOutcome(
      keyring: &fixture.keyring,
      target: key,
      record: record,
      currentCredential: wrong,
      newCredential: [1, 2, 3],
      newIterations: 2_000,
      output: &output,
      random: random)
    XCTAssertEqual(outcome, .failed(.operationFailed))
    XCTAssertEqual(output, originalOutput)
    XCTAssertFalse(fixture.keyring.usable(key))
    let realCurrentOpens = record.withUnsafeBytes { record in
      credential.withUnsafeBytes { credential in
        unlockEnrolledUserKey(
          key, record: record, credential: credential, keyring: &fixture.keyring)
      }
    }
    XCTAssertTrue(realCurrentOpens)
  }

  /// Shape is proved before replacement entropy. An unusable iteration count
  /// therefore costs no random draw and writes no output byte.
  func testChangeCredentialRejectsBadIterationCountBeforeEntropyOrOutput() {
    let fixture = UserKeyLifecycleFixture()
    let random = UserKeyRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    guard let key = enrolledReference(enroll(fixture, random: random, record: &record))
    else { return }
    XCTAssertTrue(fixture.keyring.lock(key))
    var output = [UInt8](repeating: 0x99, count: record.count)
    let randomBefore = random.calls

    let outcome = changeCredentialOutcome(
      keyring: &fixture.keyring,
      target: key,
      record: record,
      currentCredential: credential,
      newCredential: [1, 2, 3],
      newIterations: 999,
      output: &output,
      random: random)
    XCTAssertEqual(outcome, .failed(.malformedRequest))
    XCTAssertEqual(random.calls, randomBefore)
    XCTAssertEqual(output, [UInt8](repeating: 0x99, count: record.count))
  }

  /// Rotation is not a second unlock operation. An already usable key is
  /// refused before entropy is consumed; callers must lock it first.
  func testChangeCredentialRefusesAnUnlockedKeyBeforeEntropyOrOutput() {
    let fixture = UserKeyLifecycleFixture()
    let random = UserKeyRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    guard let key = enrolledReference(enroll(fixture, random: random, record: &record))
    else { return }
    XCTAssertTrue(fixture.keyring.usable(key))
    var output = [UInt8](repeating: 0x77, count: record.count)
    let randomBefore = random.calls

    let outcome = changeCredentialOutcome(
      keyring: &fixture.keyring,
      target: key,
      record: record,
      currentCredential: credential,
      newCredential: [1, 2, 3],
      newIterations: 2_000,
      output: &output,
      random: random)
    XCTAssertEqual(outcome, .failed(.operationFailed))
    XCTAssertEqual(random.calls, randomBefore)
    XCTAssertEqual(output, [UInt8](repeating: 0x77, count: record.count))
  }

  /// Randomness is needed only for the replacement salt. If the machine
  /// cannot supply it, rotation writes no record and does not stretch either
  /// credential or disturb the existing locked custody.
  func testChangeCredentialRandomFailureWritesNothingBeforeStretching() {
    let fixture = UserKeyLifecycleFixture()
    let random = UserKeyRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    guard let key = enrolledReference(enroll(fixture, random: random, record: &record))
    else { return }
    XCTAssertTrue(fixture.keyring.lock(key))
    random.failing = true
    var output = [UInt8](repeating: 0x2d, count: record.count)
    let randomBefore = random.calls

    let outcome = changeCredentialOutcome(
      keyring: &fixture.keyring,
      target: key,
      record: record,
      currentCredential: credential,
      newCredential: [1, 2, 3],
      newIterations: 2_000,
      output: &output,
      random: random)
    XCTAssertEqual(outcome, .failed(.randomUnavailable))
    XCTAssertEqual(random.calls, randomBefore + 1)
    XCTAssertEqual(output, [UInt8](repeating: 0x2d, count: record.count))
    XCTAssertFalse(fixture.keyring.usable(key))
    let oldStillOpens = record.withUnsafeBytes { record in
      credential.withUnsafeBytes { credential in
        unlockEnrolledUserKey(
          key, record: record, credential: credential, keyring: &fixture.keyring)
      }
    }
    XCTAssertTrue(oldStillOpens)
  }

  /// Rotation needs both credential-derived wrapping keys at once. A ring
  /// without two free slots is a distinct capacity refusal before the salt
  /// draw, not a cryptographic failure after expensive password stretching.
  func testChangeCredentialFullKeyringIsRefusedBeforeEntropyOrStretching() {
    let large = UserKeyLifecycleFixture()
    let random = UserKeyRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    guard let largeKey = enrolledReference(enroll(large, random: random, record: &record))
    else { return }
    XCTAssertTrue(large.keyring.lock(largeKey))
    let facts = record.withUnsafeBytes { userKeyEnrollmentFacts($0) }!
    let wrapped = Array(record[facts.wrappedRange])
    let crowded = UserKeyLifecycleFixture(capacity: 1)
    let key = wrapped.withUnsafeBytes {
      crowded.keyring.installLocked(wrapped: $0, as: .authentication)
    }!
    XCTAssertEqual(crowded.keyring.liveCount, crowded.keyring.capacity)
    var output = [UInt8](repeating: 0x81, count: record.count)
    let randomBefore = random.calls

    let outcome = changeCredentialOutcome(
      keyring: &crowded.keyring,
      target: key,
      record: record,
      currentCredential: credential,
      newCredential: [1, 2, 3],
      newIterations: 2_000,
      output: &output,
      random: random)
    XCTAssertEqual(outcome, .failed(.keyringFull))
    XCTAssertEqual(random.calls, randomBefore)
    XCTAssertEqual(output, [UInt8](repeating: 0x81, count: record.count))
    XCTAssertFalse(crowded.keyring.usable(key))
  }

  /// Generic Manage evidence precedes target lookup even for rotation, so a
  /// missing right reveals nothing about whether a reference exists.
  func testChangeCredentialMissingManageIsNotAnExistenceOracle() {
    let fixture = UserKeyLifecycleFixture()
    let random = UserKeyRandom()
    let record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    var output = [UInt8](repeating: 0x55, count: record.count)
    let randomBefore = random.calls

    let outcome = changeCredentialOutcome(
      keyring: &fixture.keyring,
      target: 9999,
      record: record,
      currentCredential: credential,
      newCredential: [1, 2, 3],
      newIterations: 2_000,
      output: &output,
      manageAuthorized: false,
      random: random)
    XCTAssertEqual(outcome, .failed(.missingManageRight))
    XCTAssertEqual(random.calls, randomBefore)
    XCTAssertEqual(output, [UInt8](repeating: 0x55, count: record.count))
  }
}
