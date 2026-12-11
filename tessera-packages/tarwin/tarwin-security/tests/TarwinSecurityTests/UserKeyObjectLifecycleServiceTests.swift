import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

private final class UserKeyObjectFixture {
  let keyStorage: UnsafeMutableBufferPointer<KeyringSlot>
  let referenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>
  let objectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>
  let ownerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>
  var keyring: KernelKeyring
  var objects: KernelKeyObjectTable

  init?(objectCapacity: Int, keyringCapacity: Int) {
    guard objectCapacity > 0, keyringCapacity > 0 else { return nil }
    keyStorage = .allocate(capacity: keyringCapacity + 1)
    referenceStorage = .allocate(capacity: objectCapacity + 1)
    objectStorage = .allocate(capacity: objectCapacity + 1)
    ownerStorage = .allocate(capacity: keyringCapacity + 1)
    guard let keyring = KernelKeyring(storage: keyStorage),
      let objects = KernelKeyObjectTable(
        referenceStorage: referenceStorage, objectStorage: objectStorage,
        backendOwnerStorage: ownerStorage, keyringCapacity: keyringCapacity)
    else {
      keyStorage.deallocate()
      referenceStorage.deallocate()
      objectStorage.deallocate()
      ownerStorage.deallocate()
      return nil
    }
    self.keyring = keyring
    self.objects = objects
  }

  deinit {
    keyStorage.deallocate()
    referenceStorage.deallocate()
    objectStorage.deallocate()
    ownerStorage.deallocate()
  }

  func installBackend(_ keyClass: KeyringKeyClass, seed: UInt8) -> UInt64? {
    var bytes = [UInt8](repeating: seed, count: keyClass.byteCount)
    if keyClass == .storagePair { bytes[33] ^= 0xff }
    return bytes.withUnsafeMutableBytes { keyring.install(material: $0, as: keyClass) }
  }
}

private final class UserKeyObjectRandom {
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

private func enrolledUserObject(
  _ outcome: SecurityServiceUserKeyObjectOutcome
) -> UInt64? {
  guard case .enrolled(let objectReference) = outcome else { return nil }
  return objectReference
}

private func runUserKeyObjectOperation(
  fixture: UserKeyObjectFixture,
  operation: SecurityServiceUserKeyObjectOperation,
  securityResourceAuthorized: Bool = true,
  caller: SecurityOperationCaller = .securityService,
  random: (UnsafeMutableRawBufferPointer) -> Bool
) -> SecurityServiceUserKeyObjectOutcome {
  performSecurityServiceUserKeyObjectOperation(
    keyring: &fixture.keyring,
    objects: &fixture.objects,
    operation: operation,
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller,
    random: random)
}

private func enrollUserObject(
  fixture: UserKeyObjectFixture,
  credential: [UInt8],
  iterations: UInt32 = 1000,
  maximumTypeRights: UInt64 = KernelKeyRights.authenticate,
  record: inout [UInt8],
  random: UserKeyObjectRandom,
  securityResourceAuthorized: Bool = true,
  caller: SecurityOperationCaller = .securityService
) -> SecurityServiceUserKeyObjectOutcome {
  credential.withUnsafeBytes { credential in
    record.withUnsafeMutableBytes { output in
      runUserKeyObjectOperation(
        fixture: fixture,
        operation: .enrollGenerated(
          keyClass: .authentication,
          maximumTypeRights: maximumTypeRights,
          credential: credential,
          iterations: iterations,
          into: output),
        securityResourceAuthorized: securityResourceAuthorized,
        caller: caller,
        random: random.fill)
    }
  }
}

private func unlockUserObject(
  fixture: UserKeyObjectFixture,
  object: UInt64,
  record: [UInt8],
  credential: [UInt8],
  manageAuthorized: Bool = true,
  random: UserKeyObjectRandom
) -> SecurityServiceUserKeyObjectOutcome {
  record.withUnsafeBytes { record in
    credential.withUnsafeBytes { credential in
      runUserKeyObjectOperation(
        fixture: fixture,
        operation: .unlock(
          objectReference: object,
          rights: KernelKeyRights.authenticate,
          manageAuthorized: manageAuthorized,
          record: record,
          credential: credential),
        random: random.fill)
    }
  }
}

final class UserKeyObjectLifecycleServiceTests: XCTestCase {
  private let credential: [UInt8] = [9, 8, 7, 6, 5]
  private let replacementCredential: [UInt8] = [1, 2, 3, 4, 5, 6]

  func testEnrollmentMintsOneReadyUserObjectBeforePublishingRecord() throws {
    let fixture = try XCTUnwrap(UserKeyObjectFixture(objectCapacity: 2, keyringCapacity: 4))
    let random = UserKeyObjectRandom()
    var record = [UInt8](
      repeating: 0xee, count: userKeyEnrollmentByteCount(.authentication))

    let outcome = enrollUserObject(
      fixture: fixture, credential: credential, record: &record, random: random)
    let object = try XCTUnwrap(enrolledUserObject(outcome))

    XCTAssertEqual(random.calls, 2, "one salt draw and one key-generation draw")
    XCTAssertEqual(fixture.keyring.liveCount, 1)
    XCTAssertEqual(fixture.objects.liveCount, 1)
    let snapshot = try XCTUnwrap(fixture.objects.snapshot(of: object, keyring: fixture.keyring))
    XCTAssertEqual(snapshot.kind, .user)
    XCTAssertEqual(snapshot.keyClass, .authentication)
    XCTAssertEqual(snapshot.maximumTypeRights, KernelKeyRights.authenticate)
    XCTAssertEqual(snapshot.backendState, .ready)
    XCTAssertNotNil(record.withUnsafeBytes { userKeyEnrollmentFacts($0) })

    let capability = try XCTUnwrap(fixture.objects.capability(
      objectReference: object, rights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    var tag = [UInt8](repeating: 0, count: 32)
    let authenticated = [UInt8](repeating: 7, count: 11).withUnsafeBytes { message in
      tag.withUnsafeMutableBytes {
        fixture.keyring.authenticate(message, with: capability, into: $0)
      }
    }
    XCTAssertTrue(authenticated)
    XCTAssertNotEqual(tag, [UInt8](repeating: 0, count: 32))
  }

  func testEnrollmentCapacityAndRightsPreflightConsumeNoEntropyAndWriteNothing() throws {
    let fullObjects = try XCTUnwrap(UserKeyObjectFixture(objectCapacity: 1, keyringCapacity: 4))
    let occupiedBackend = try XCTUnwrap(fullObjects.installBackend(.authentication, seed: 0x41))
    _ = try XCTUnwrap(fullObjects.objects.install(
      kind: .user, backendReference: occupiedBackend,
      maximumTypeRights: KernelKeyRights.authenticate,
      keyring: fullObjects.keyring))
    let fullRandom = UserKeyObjectRandom()
    var fullRecord = [UInt8](
      repeating: 0x77, count: userKeyEnrollmentByteCount(.authentication))
    let full = enrollUserObject(
      fixture: fullObjects, credential: credential,
      record: &fullRecord, random: fullRandom)
    XCTAssertEqual(full, .failed(.objectTableFull))
    XCTAssertEqual(fullRandom.calls, 0)
    XCTAssertEqual(fullRecord, [UInt8](repeating: 0x77, count: fullRecord.count))
    XCTAssertEqual(fullObjects.keyring.liveCount, 1)
    XCTAssertEqual(fullObjects.objects.liveCount, 1)

    let fullKeyring = try XCTUnwrap(UserKeyObjectFixture(objectCapacity: 1, keyringCapacity: 1))
    let keyringRandom = UserKeyObjectRandom()
    var keyringRecord = [UInt8](
      repeating: 0x66, count: userKeyEnrollmentByteCount(.authentication))
    let keyringFull = enrollUserObject(
      fixture: fullKeyring, credential: credential,
      record: &keyringRecord, random: keyringRandom)
    XCTAssertEqual(keyringFull, .failed(.keyringFull))
    XCTAssertEqual(keyringRandom.calls, 0)
    XCTAssertEqual(keyringRecord, [UInt8](repeating: 0x66, count: keyringRecord.count))

    let invalidRights = try XCTUnwrap(UserKeyObjectFixture(objectCapacity: 1, keyringCapacity: 4))
    let invalidRandom = UserKeyObjectRandom()
    var invalidRecord = [UInt8](
      repeating: 0x55, count: userKeyEnrollmentByteCount(.authentication))
    let invalid = enrollUserObject(
      fixture: invalidRights, credential: credential,
      maximumTypeRights: 0,
      record: &invalidRecord, random: invalidRandom)
    XCTAssertEqual(invalid, .failed(.malformedRequest))
    XCTAssertEqual(invalidRandom.calls, 0)
    XCTAssertEqual(invalidRecord, [UInt8](repeating: 0x55, count: invalidRecord.count))
    XCTAssertEqual(invalidRights.keyring.liveCount, 0)
    XCTAssertEqual(invalidRights.objects.liveCount, 0)
  }

  func testEnrollmentRandomFailureLeavesNeitherKeyCustodyNorRecordOutput() throws {
    let fixture = try XCTUnwrap(UserKeyObjectFixture(objectCapacity: 1, keyringCapacity: 4))
    let random = UserKeyObjectRandom(failing: true)
    var record = [UInt8](
      repeating: 0x44, count: userKeyEnrollmentByteCount(.authentication))

    let outcome = enrollUserObject(
      fixture: fixture, credential: credential, record: &record, random: random)
    XCTAssertEqual(outcome, .failed(.randomUnavailable))
    XCTAssertEqual(random.calls, 1)
    XCTAssertEqual(record, [UInt8](repeating: 0x44, count: record.count))
    XCTAssertEqual(fixture.keyring.liveCount, 0)
    XCTAssertEqual(fixture.objects.liveCount, 0)
  }

  func testUnlockResolvesUserProvenanceAndWrongCredentialLeavesObjectLocked() throws {
    let fixture = try XCTUnwrap(UserKeyObjectFixture(objectCapacity: 3, keyringCapacity: 6))
    let random = UserKeyObjectRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    let enrolled = enrollUserObject(
      fixture: fixture, credential: credential, record: &record, random: random)
    let object = try XCTUnwrap(enrolledUserObject(enrolled))
    XCTAssertTrue(fixture.objects.lockUserObject(object, keyring: &fixture.keyring))
    XCTAssertEqual(
      fixture.objects.snapshot(of: object, keyring: fixture.keyring)?.backendState,
      .locked)

    let missingManage = unlockUserObject(
      fixture: fixture, object: UInt64.max, record: record,
      credential: credential, manageAuthorized: false, random: random)
    XCTAssertEqual(missingManage, .failed(.missingManageRight))

    let wrong = unlockUserObject(
      fixture: fixture, object: object, record: record,
      credential: [1, 1, 1], random: random)
    XCTAssertEqual(wrong, .failed(.operationFailed))
    XCTAssertEqual(
      fixture.objects.snapshot(of: object, keyring: fixture.keyring)?.backendState,
      .locked)

    let unlocked = unlockUserObject(
      fixture: fixture, object: object, record: record,
      credential: credential, random: random)
    XCTAssertEqual(unlocked, .unlocked)
    XCTAssertEqual(
      fixture.objects.snapshot(of: object, keyring: fixture.keyring)?.backendState,
      .ready)
    XCTAssertEqual(random.calls, 2, "unlock consumes no machine randomness")

    let filesystemBackend = try XCTUnwrap(fixture.installBackend(.authentication, seed: 0x42))
    let filesystemObject = try XCTUnwrap(fixture.objects.install(
      kind: .filesystem, backendReference: filesystemBackend,
      maximumTypeRights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    let wrongKind = unlockUserObject(
      fixture: fixture, object: filesystemObject, record: record,
      credential: credential, random: random)
    XCTAssertEqual(wrongKind, .failed(.malformedRequest))
  }

  func testCredentialRotationPreservesObjectIdentityAndNeverUnlocksTarget() throws {
    let fixture = try XCTUnwrap(UserKeyObjectFixture(objectCapacity: 2, keyringCapacity: 6))
    let random = UserKeyObjectRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    let enrolled = enrollUserObject(
      fixture: fixture, credential: credential, record: &record, random: random)
    let object = try XCTUnwrap(enrolledUserObject(enrolled))
    let before = try XCTUnwrap(fixture.objects.capability(
      objectReference: object, rights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))

    var replacement = [UInt8](
      repeating: 0x33, count: userKeyEnrollmentByteCount(.authentication))
    let readyRotation = record.withUnsafeBytes { recordBytes in
      credential.withUnsafeBytes { current in
        replacementCredential.withUnsafeBytes { new in
          replacement.withUnsafeMutableBytes { output in
            runUserKeyObjectOperation(
              fixture: fixture,
              operation: .changeCredential(
                objectReference: object,
                rights: KernelKeyRights.authenticate,
                manageAuthorized: true,
                record: recordBytes,
                currentCredential: current,
                newCredential: new,
                newIterations: 1000,
                into: output),
              random: random.fill)
          }
        }
      }
    }
    XCTAssertEqual(readyRotation, .failed(.operationFailed))
    XCTAssertEqual(random.calls, 2, "a ready target refuses rotation before the salt draw")
    XCTAssertEqual(replacement, [UInt8](repeating: 0x33, count: replacement.count))

    XCTAssertTrue(fixture.objects.lockUserObject(object, keyring: &fixture.keyring))
    let rotated = record.withUnsafeBytes { recordBytes in
      credential.withUnsafeBytes { current in
        replacementCredential.withUnsafeBytes { new in
          replacement.withUnsafeMutableBytes { output in
            runUserKeyObjectOperation(
              fixture: fixture,
              operation: .changeCredential(
                objectReference: object,
                rights: KernelKeyRights.authenticate,
                manageAuthorized: true,
                record: recordBytes,
                currentCredential: current,
                newCredential: new,
                newIterations: 1000,
                into: output),
              random: random.fill)
          }
        }
      }
    }
    XCTAssertEqual(rotated, .changedCredential)
    XCTAssertEqual(random.calls, 3, "rotation draws exactly one replacement salt")
    XCTAssertNotEqual(replacement, record)
    XCTAssertNotNil(replacement.withUnsafeBytes { userKeyEnrollmentFacts($0) })
    XCTAssertEqual(
      fixture.objects.snapshot(of: object, keyring: fixture.keyring)?.backendState,
      .locked)
    let after = try XCTUnwrap(fixture.objects.capability(
      objectReference: object, rights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    XCTAssertEqual(after.reference, before.reference)

    let oldCredential = unlockUserObject(
      fixture: fixture, object: object, record: replacement,
      credential: credential, random: random)
    XCTAssertEqual(oldCredential, .failed(.operationFailed))
    XCTAssertEqual(
      fixture.objects.snapshot(of: object, keyring: fixture.keyring)?.backendState,
      .locked)
    let newCredential = unlockUserObject(
      fixture: fixture, object: object, record: replacement,
      credential: replacementCredential, random: random)
    XCTAssertEqual(newCredential, .unlocked)
    XCTAssertEqual(
      fixture.objects.snapshot(of: object, keyring: fixture.keyring)?.backendState,
      .ready)
  }

  func testServiceAuthorityIsProvedBeforeObjectOrCredentialShape() throws {
    let fixture = try XCTUnwrap(UserKeyObjectFixture(objectCapacity: 1, keyringCapacity: 4))
    let random = UserKeyObjectRandom()
    let outcome = [UInt8]().withUnsafeBytes { record in
      credential.withUnsafeBytes { credential in
        runUserKeyObjectOperation(
          fixture: fixture,
          operation: .unlock(
            objectReference: UInt64.max,
            rights: UInt64.max,
            manageAuthorized: false,
            record: record,
            credential: credential),
          caller: .application,
          random: random.fill)
      }
    }
    XCTAssertEqual(outcome, .failed(.applicationCaller))
    XCTAssertEqual(random.calls, 0)
    XCTAssertEqual(fixture.objects.liveCount, 0)
    XCTAssertEqual(fixture.keyring.liveCount, 0)
  }
}
