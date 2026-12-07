import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

private final class UserKeyUseFixture {
  let storage: UnsafeMutableBufferPointer<KeyringSlot>
  var keyring: KernelKeyring

  init(capacity: Int = 8) {
    storage = .allocate(capacity: capacity + 1)
    keyring = KernelKeyring(storage: storage)!
  }

  deinit { storage.deallocate() }
}

private final class UserKeyUseRandom {
  var byte: UInt8 = 0
  var calls = 0
  var failing = false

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

private func enrollUserKey(
  _ fixture: UserKeyUseFixture,
  keyClass: KeyringKeyClass = .authentication,
  credential: [UInt8],
  random: UserKeyUseRandom,
  record: inout [UInt8]
) -> UInt64? {
  credential.withUnsafeBytes { credential in
    record.withUnsafeMutableBytes { output in
      let outcome = performSecurityServiceUserKeyOperation(
        keyring: &fixture.keyring,
        operation: .enrollGenerated(
          keyClass: keyClass,
          credential: credential,
          iterations: 1000,
          into: output),
        securityResourceAuthorized: true,
        caller: .securityService,
        random: random.fill)
      guard case .enrolled(let reference) = outcome else { return nil }
      return reference
    }
  }
}

private func runUserKeyUse(
  keyring: inout KernelKeyring,
  key: UInt64,
  rights: UInt64,
  operation: SecurityServiceKeyOperation,
  record: [UInt8],
  credential: [UInt8],
  input: [UInt8],
  context: [UInt8] = [],
  output: inout [UInt8],
  manageAuthorized: Bool = true,
  securityResourceAuthorized: Bool = true,
  caller: SecurityOperationCaller = .securityService,
  random: UserKeyUseRandom
) -> SecurityServiceKeyOperationFailure? {
  record.withUnsafeBytes { record in
    credential.withUnsafeBytes { credential in
      input.withUnsafeBytes { input in
        context.withUnsafeBytes { context in
          output.withUnsafeMutableBytes { output in
            let keyOperation = SecurityServiceKeyOperationRequest(
              operation: operation,
              key: KernelKeyObjectCapability(reference: key, rights: rights),
              input: input,
              context: context,
              output: output)
            return performSecurityServiceUserKeyUseOperation(
              keyring: &keyring,
              request: SecurityServiceUserKeyUseRequest(
                operation: keyOperation,
                manageAuthorized: manageAuthorized,
                record: record,
                credential: credential),
              securityResourceAuthorized: securityResourceAuthorized,
              caller: caller,
              random: random.fill)
          }
        }
      }
    }
  }
}

final class UserKeyOperationServiceTests: XCTestCase {
  private let credential: [UInt8] = [9, 8, 7, 6, 5]
  private let message: [UInt8] = [1, 3, 5, 7, 9, 11]

  func testOneShotAuthenticateUsesCredentialAndRelocksBeforeAnswering() {
    let fixture = UserKeyUseFixture()
    let random = UserKeyUseRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    guard let key = enrollUserKey(
      fixture, credential: credential, random: random, record: &record)
    else { return XCTFail("enrollment failed") }

    var expected = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(
      message.withUnsafeBytes { message in
        expected.withUnsafeMutableBytes {
          fixture.keyring.authenticate(message, with: key, into: $0)
        }
      })
    XCTAssertTrue(fixture.keyring.lock(key))

    var output = [UInt8](repeating: 0xa5, count: 32)
    let failure = runUserKeyUse(
      keyring: &fixture.keyring,
      key: key,
      rights: KernelKeyRights.authenticate,
      operation: .authenticate,
      record: record,
      credential: credential,
      input: message,
      output: &output,
      random: random)

    XCTAssertNil(failure)
    XCTAssertEqual(output, expected)
    XCTAssertFalse(fixture.keyring.usable(key), "the answer leaves only locked key custody")
    XCTAssertNotNil(fixture.keyring.keyClass(of: key))
    XCTAssertEqual(random.calls, 2, "HMAC and credential custody consume no machine randomness")
  }

  func testOneShotAuthenticationVerificationUsesCredentialAndRelocks() {
    let fixture = UserKeyUseFixture()
    let random = UserKeyUseRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    guard let key = enrollUserKey(
      fixture, credential: credential, random: random, record: &record)
    else { return XCTFail("enrollment failed") }

    var tag = [UInt8](repeating: 0, count: 32)
    let tagged = message.withUnsafeBytes { message in
      tag.withUnsafeMutableBytes { fixture.keyring.authenticate(message, with: key, into: $0) }
    }
    XCTAssertTrue(tagged && fixture.keyring.lock(key))
    let randomAfterEnrollment = random.calls
    var verdict = [UInt8(0xff)]
    let failure = runUserKeyUse(
      keyring: &fixture.keyring,
      key: key,
      rights: KernelKeyRights.authenticate,
      operation: .verifyAuthentication,
      record: record,
      credential: credential,
      input: message,
      context: tag,
      output: &verdict,
      random: random)

    XCTAssertTrue(
      failure == nil && verdict == [1] && !fixture.keyring.usable(key)
        && random.calls == randomAfterEnrollment)
  }

  func testWrongCredentialWritesNothingLeavesLockedAndDoesNotConsumeRandomness() {
    let fixture = UserKeyUseFixture()
    let random = UserKeyUseRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    guard let key = enrollUserKey(
      fixture, credential: credential, random: random, record: &record)
    else { return XCTFail("enrollment failed") }
    XCTAssertTrue(fixture.keyring.lock(key))

    var output = [UInt8](repeating: 0x5a, count: 32)
    let wrong: [UInt8] = [9, 8, 7, 6, 4]
    let failure = runUserKeyUse(
      keyring: &fixture.keyring,
      key: key,
      rights: KernelKeyRights.authenticate,
      operation: .authenticate,
      record: record,
      credential: wrong,
      input: message,
      output: &output,
      random: random)

    XCTAssertEqual(failure, .operationFailed)
    XCTAssertEqual(output, [UInt8](repeating: 0x5a, count: 32))
    XCTAssertFalse(fixture.keyring.usable(key))
    XCTAssertNotNil(fixture.keyring.keyClass(of: key))
    XCTAssertEqual(random.calls, 2)

    let correct = runUserKeyUse(
      keyring: &fixture.keyring,
      key: key,
      rights: KernelKeyRights.authenticate,
      operation: .authenticate,
      record: record,
      credential: credential,
      input: message,
      output: &output,
      random: random)
    XCTAssertNil(correct)
    XCTAssertFalse(fixture.keyring.usable(key))
  }

  func testMissingManagePrecedesExistenceAndAlreadyUnlockedKeyIsRefused() {
    let fixture = UserKeyUseFixture()
    let random = UserKeyUseRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    guard let key = enrollUserKey(
      fixture, credential: credential, random: random, record: &record)
    else { return XCTFail("enrollment failed") }

    var output = [UInt8](repeating: 0x66, count: 32)
    let missingManage = runUserKeyUse(
      keyring: &fixture.keyring,
      key: 1234,
      rights: KernelKeyRights.authenticate,
      operation: .authenticate,
      record: record,
      credential: credential,
      input: message,
      output: &output,
      manageAuthorized: false,
      random: random)
    XCTAssertEqual(missingManage, .missingManageRight)
    XCTAssertEqual(output, [UInt8](repeating: 0x66, count: 32))

    // Enrollment leaves the key unlocked for first use. A one-shot operation
    // is only a transition from locked custody; it neither skips the
    // credential proof nor silently relocks another session before validation.
    let alreadyUnlocked = runUserKeyUse(
      keyring: &fixture.keyring,
      key: key,
      rights: KernelKeyRights.authenticate,
      operation: .authenticate,
      record: record,
      credential: credential,
      input: message,
      output: &output,
      random: random)
    XCTAssertEqual(alreadyUnlocked, .operationFailed)
    XCTAssertTrue(fixture.keyring.usable(key))
    XCTAssertEqual(output, [UInt8](repeating: 0x66, count: 32))
  }

  func testSealRandomFailureIsWriteNothingAndStillRelocks() {
    let fixture = UserKeyUseFixture()
    let random = UserKeyUseRandom()
    var record = [UInt8](repeating: 0, count: userKeyEnrollmentByteCount(.sealing))
    guard let key = enrollUserKey(
      fixture, keyClass: .sealing, credential: credential, random: random, record: &record)
    else { return XCTFail("enrollment failed") }
    XCTAssertTrue(fixture.keyring.lock(key))
    random.failing = true

    let context: [UInt8] = [4, 4, 4]
    let plaintext: [UInt8] = [2, 3, 5, 7]
    let outputCount = sealedStorageByteCount(
      payloadBytes: plaintext.count, contextBytes: context.count)!
    var output = [UInt8](repeating: 0x77, count: outputCount)
    let failure = runUserKeyUse(
      keyring: &fixture.keyring,
      key: key,
      rights: KernelKeyRights.seal,
      operation: .seal,
      record: record,
      credential: credential,
      input: plaintext,
      context: context,
      output: &output,
      random: random)

    XCTAssertEqual(failure, .randomUnavailable)
    XCTAssertEqual(output, [UInt8](repeating: 0x77, count: outputCount))
    XCTAssertFalse(fixture.keyring.usable(key))
    XCTAssertNotNil(fixture.keyring.keyClass(of: key))
    XCTAssertEqual(random.calls, 3, "only the failed inner seal draw follows enrollment's two draws")
  }

  func testFullKeyringRefusesBeforeCredentialStretchingAndRecoversAfterSpace() {
    let fixture = UserKeyUseFixture(capacity: 2)
    let random = UserKeyUseRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    guard let key = enrollUserKey(
      fixture, credential: credential, random: random, record: &record)
    else { return XCTFail("enrollment failed") }
    XCTAssertTrue(fixture.keyring.lock(key))

    var fillerMaterial = [UInt8](repeating: 3, count: 32)
    guard let filler = fillerMaterial.withUnsafeMutableBytes({
      fixture.keyring.install(material: $0, as: .authentication)
    }) else { return XCTFail("fixture did not fill the keyring") }

    var output = [UInt8](repeating: 0x44, count: 32)
    let full = runUserKeyUse(
      keyring: &fixture.keyring,
      key: key,
      rights: KernelKeyRights.authenticate,
      operation: .authenticate,
      record: record,
      credential: credential,
      input: message,
      output: &output,
      random: random)
    XCTAssertEqual(full, .keyringFull)
    XCTAssertEqual(output, [UInt8](repeating: 0x44, count: 32))
    XCTAssertFalse(fixture.keyring.usable(key))
    XCTAssertEqual(random.calls, 2, "full custody is proved before credential work")

    XCTAssertTrue(fixture.keyring.destroy(filler))
    let recovered = runUserKeyUse(
      keyring: &fixture.keyring,
      key: key,
      rights: KernelKeyRights.authenticate,
      operation: .authenticate,
      record: record,
      credential: credential,
      input: message,
      output: &output,
      random: random)
    XCTAssertNil(recovered)
    XCTAssertFalse(fixture.keyring.usable(key))
  }

  func testCredentialOverlappingMLDSAScratchIsMalformedBeforeCredentialUse() {
    let fixture = UserKeyUseFixture()
    let random = UserKeyUseRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.postQuantumSigning))
    guard let key = enrollUserKey(
      fixture, keyClass: .postQuantumSigning, credential: credential,
      random: random, record: &record)
    else { return XCTFail("enrollment failed") }
    XCTAssertTrue(fixture.keyring.lock(key))

    var output = [UInt8](repeating: 0x99, count: mldsa65SignatureByteCount)
    var workStorage = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    let failure = workStorage.withUnsafeMutableBufferPointer { work in
      let workBytes = UnsafeMutableRawBufferPointer(work)
      for index in 0..<credential.count { workBytes[index] = credential[index] }
      let aliasedCredential = UnsafeRawBufferPointer(
        start: workBytes.baseAddress, count: credential.count)
      return record.withUnsafeBytes { record in
        message.withUnsafeBytes { input in
          output.withUnsafeMutableBytes { output in
            let operation = SecurityServiceKeyOperationRequest(
              operation: .signMLDSA65,
              key: KernelKeyObjectCapability(
                reference: key, rights: KernelKeyRights.sign),
              input: input,
              context: UnsafeRawBufferPointer(start: nil, count: 0),
              output: output,
              work: work)
            return performSecurityServiceUserKeyUseOperation(
              keyring: &fixture.keyring,
              request: SecurityServiceUserKeyUseRequest(
                operation: operation,
                manageAuthorized: true,
                record: record,
                credential: aliasedCredential),
              securityResourceAuthorized: true,
              caller: .securityService,
              random: random.fill)
          }
        }
      }
    }

    XCTAssertEqual(failure, .malformedRequest)
    XCTAssertEqual(output, [UInt8](repeating: 0x99, count: output.count))
    XCTAssertFalse(fixture.keyring.usable(key))
    XCTAssertEqual(random.calls, 2)
  }

  func testCredentialOverlappingOutputIsMalformedBeforeCredentialUse() {
    let fixture = UserKeyUseFixture()
    let random = UserKeyUseRandom()
    var record = [UInt8](
      repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    guard let key = enrollUserKey(
      fixture, credential: credential, random: random, record: &record)
    else { return XCTFail("enrollment failed") }
    XCTAssertTrue(fixture.keyring.lock(key))

    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 1)
    defer { backing.deallocate() }
    for index in 0..<64 { backing[index] = 0xcc }
    for index in 0..<credential.count { backing[index] = credential[index] }
    let aliasedCredential = UnsafeRawBufferPointer(start: backing.baseAddress, count: credential.count)
    let aliasedOutput = UnsafeMutableRawBufferPointer(start: backing.baseAddress, count: 32)

    let failure = record.withUnsafeBytes { record in
      message.withUnsafeBytes { input in
        let operation = SecurityServiceKeyOperationRequest(
          operation: .authenticate,
          key: KernelKeyObjectCapability(
            reference: key, rights: KernelKeyRights.authenticate),
          input: input,
          context: UnsafeRawBufferPointer(start: nil, count: 0),
          output: aliasedOutput)
        return performSecurityServiceUserKeyUseOperation(
          keyring: &fixture.keyring,
          request: SecurityServiceUserKeyUseRequest(
            operation: operation,
            manageAuthorized: true,
            record: record,
            credential: aliasedCredential),
          securityResourceAuthorized: true,
          caller: .securityService,
          random: random.fill)
      }
    }

    XCTAssertEqual(failure, .malformedRequest)
    XCTAssertFalse(fixture.keyring.usable(key))
    var expectedBacking = [UInt8](repeating: 0xcc, count: 64)
    expectedBacking.replaceSubrange(0..<credential.count, with: credential)
    XCTAssertEqual(Array(UnsafeRawBufferPointer(backing)), expectedBacking)
  }
}
