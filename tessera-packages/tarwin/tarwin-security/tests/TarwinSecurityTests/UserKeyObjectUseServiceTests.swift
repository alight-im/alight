import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

private final class UserKeyObjectUseFixture {
  let keyStorage: UnsafeMutableBufferPointer<KeyringSlot>
  let referenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>
  let objectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>
  let ownerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>
  var keyring: KernelKeyring
  var objects: KernelKeyObjectTable

  init?(objectCapacity: Int = 3, keyringCapacity: Int = 8) {
    keyStorage = .allocate(capacity: keyringCapacity + 1)
    referenceStorage = .allocate(capacity: objectCapacity + 1)
    objectStorage = .allocate(capacity: objectCapacity + 1)
    ownerStorage = .allocate(capacity: keyringCapacity + 1)
    guard let keyring = KernelKeyring(storage: keyStorage),
      let objects = KernelKeyObjectTable(
        referenceStorage: referenceStorage,
        objectStorage: objectStorage,
        backendOwnerStorage: ownerStorage,
        keyringCapacity: keyringCapacity)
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
}

private final class UserKeyObjectUseRandom {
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

private func enrollObjectUserKey(
  fixture: UserKeyObjectUseFixture,
  keyClass: KeyringKeyClass = .authentication,
  maximumTypeRights: UInt64 = KernelKeyRights.authenticate,
  credential: [UInt8],
  record: inout [UInt8],
  random: UserKeyObjectUseRandom
) -> UInt64? {
  credential.withUnsafeBytes { credential in
    record.withUnsafeMutableBytes { output in
      let outcome = performSecurityServiceUserKeyObjectOperation(
        keyring: &fixture.keyring,
        objects: &fixture.objects,
        operation: .enrollGenerated(
          keyClass: keyClass,
          maximumTypeRights: maximumTypeRights,
          credential: credential,
          iterations: 1000,
          into: output),
        securityResourceAuthorized: true,
        caller: .securityService,
        random: random.fill)
      guard case .enrolled(let object) = outcome else { return nil }
      return object
    }
  }
}

private func runObjectUserKeyUse(
  fixture: UserKeyObjectUseFixture,
  object: UInt64,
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
  random: UserKeyObjectUseRandom
) -> SecurityServiceKeyOperationFailure? {
  record.withUnsafeBytes { record in
    credential.withUnsafeBytes { credential in
      input.withUnsafeBytes { input in
        context.withUnsafeBytes { context in
          output.withUnsafeMutableBytes { output in
            performSecurityServiceUserKeyObjectUseOperation(
              keyring: &fixture.keyring,
              objects: &fixture.objects,
              request: SecurityServiceUserKeyObjectUseRequest(
                objectReference: object,
                rights: rights,
                operation: operation,
                input: input,
                context: context,
                output: output,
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

final class UserKeyObjectUseServiceTests: XCTestCase {
  private let credential: [UInt8] = [9, 8, 7, 6, 5]
  private let message: [UInt8] = [1, 3, 5, 7, 9, 11]

  func testObjectFirstAuthenticateResolvesObjectAndRelocksBeforeAnswering() throws {
    let fixture = try XCTUnwrap(UserKeyObjectUseFixture())
    let random = UserKeyObjectUseRandom()
    var record = [UInt8](repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    let object = try XCTUnwrap(enrollObjectUserKey(
      fixture: fixture,
      credential: credential,
      record: &record,
      random: random))

    let capability = try XCTUnwrap(fixture.objects.capability(
      objectReference: object,
      rights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    var expected = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(message.withUnsafeBytes { message in
      expected.withUnsafeMutableBytes {
        fixture.keyring.authenticate(message, with: capability, into: $0)
      }
    })
    XCTAssertTrue(fixture.objects.lockUserObject(object, keyring: &fixture.keyring))
    let randomAfterEnrollment = random.calls

    var output = [UInt8](repeating: 0xa5, count: 32)
    let failure = runObjectUserKeyUse(
      fixture: fixture,
      object: object,
      rights: KernelKeyRights.authenticate,
      operation: .authenticate,
      record: record,
      credential: credential,
      input: message,
      output: &output,
      random: random)

    XCTAssertNil(failure)
    XCTAssertEqual(output, expected)
    XCTAssertEqual(
      fixture.objects.snapshot(of: object, keyring: fixture.keyring)?.backendState,
      .locked)
    XCTAssertEqual(fixture.objects.liveCount, 1)
    XCTAssertEqual(random.calls, randomAfterEnrollment)
  }

  func testWrongCredentialKeepsObjectAliveLockedAndWritesNothing() throws {
    let fixture = try XCTUnwrap(UserKeyObjectUseFixture())
    let random = UserKeyObjectUseRandom()
    var record = [UInt8](repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
    let object = try XCTUnwrap(enrollObjectUserKey(
      fixture: fixture,
      credential: credential,
      record: &record,
      random: random))
    XCTAssertTrue(fixture.objects.lockUserObject(object, keyring: &fixture.keyring))

    var output = [UInt8](repeating: 0x5a, count: 32)
    let failure = runObjectUserKeyUse(
      fixture: fixture,
      object: object,
      rights: KernelKeyRights.authenticate,
      operation: .authenticate,
      record: record,
      credential: [1, 1, 1],
      input: message,
      output: &output,
      random: random)

    XCTAssertEqual(failure, .operationFailed)
    XCTAssertEqual(output, [UInt8](repeating: 0x5a, count: 32))
    XCTAssertEqual(
      fixture.objects.snapshot(of: object, keyring: fixture.keyring)?.backendState,
      .locked)
    XCTAssertEqual(fixture.objects.liveCount, 1)
  }

  func testObjectMaximumRightsAreEnforcedBeforeSealEntropy() throws {
    let fixture = try XCTUnwrap(UserKeyObjectUseFixture())
    let random = UserKeyObjectUseRandom()
    var record = [UInt8](repeating: 0, count: userKeyEnrollmentByteCount(.sealing))
    let object = try XCTUnwrap(enrollObjectUserKey(
      fixture: fixture,
      keyClass: .sealing,
      maximumTypeRights: KernelKeyRights.open,
      credential: credential,
      record: &record,
      random: random))
    XCTAssertTrue(fixture.objects.lockUserObject(object, keyring: &fixture.keyring))
    let randomAfterEnrollment = random.calls

    let plaintext: [UInt8] = [2, 3, 5, 7]
    let context: [UInt8] = [4, 4, 4]
    let outputCount = try XCTUnwrap(sealedStorageByteCount(
      payloadBytes: plaintext.count,
      contextBytes: context.count))
    var output = [UInt8](repeating: 0x77, count: outputCount)
    let failure = runObjectUserKeyUse(
      fixture: fixture,
      object: object,
      rights: KernelKeyRights.open,
      operation: .seal,
      record: record,
      credential: credential,
      input: plaintext,
      context: context,
      output: &output,
      random: random)

    XCTAssertEqual(failure, .insufficientRights)
    XCTAssertEqual(output, [UInt8](repeating: 0x77, count: outputCount))
    XCTAssertEqual(
      fixture.objects.snapshot(of: object, keyring: fixture.keyring)?.backendState,
      .locked)
    XCTAssertEqual(random.calls, randomAfterEnrollment)
  }

  func testManageAndServiceAuthorityPrecedeObjectExistence() throws {
    let fixture = try XCTUnwrap(UserKeyObjectUseFixture())
    let random = UserKeyObjectUseRandom()
    var output = [UInt8](repeating: 0x66, count: 32)
    let missingManage = [UInt8]().withUnsafeBytes { record in
      credential.withUnsafeBytes { credential in
        message.withUnsafeBytes { input in
          output.withUnsafeMutableBytes { output in
            performSecurityServiceUserKeyObjectUseOperation(
              keyring: &fixture.keyring,
              objects: &fixture.objects,
              request: SecurityServiceUserKeyObjectUseRequest(
                objectReference: UInt64.max,
                rights: KernelKeyRights.authenticate,
                operation: .authenticate,
                input: input,
                context: UnsafeRawBufferPointer(start: nil, count: 0),
                output: output,
                manageAuthorized: false,
                record: record,
                credential: credential),
              securityResourceAuthorized: true,
              caller: .securityService,
              random: random.fill)
          }
        }
      }
    }
    XCTAssertEqual(missingManage, .missingManageRight)

    let malformedBeforeExistence = runObjectUserKeyUse(
      fixture: fixture,
      object: UInt64.max,
      rights: KernelKeyRights.authenticate,
      operation: .authenticate,
      record: [],
      credential: credential,
      input: message,
      output: &output,
      random: random)
    XCTAssertEqual(malformedBeforeExistence, .malformedRequest)

    let application = [UInt8]().withUnsafeBytes { record in
      credential.withUnsafeBytes { credential in
        message.withUnsafeBytes { input in
          output.withUnsafeMutableBytes { output in
            performSecurityServiceUserKeyObjectUseOperation(
              keyring: &fixture.keyring,
              objects: &fixture.objects,
              request: SecurityServiceUserKeyObjectUseRequest(
                objectReference: UInt64.max,
                rights: UInt64.max,
                operation: .authenticate,
                input: input,
                context: UnsafeRawBufferPointer(start: nil, count: 0),
                output: output,
                manageAuthorized: false,
                record: record,
                credential: credential),
              securityResourceAuthorized: true,
              caller: .application,
              random: random.fill)
          }
        }
      }
    }
    XCTAssertEqual(application, .applicationCaller)
    XCTAssertEqual(output, [UInt8](repeating: 0x66, count: 32))
    XCTAssertEqual(random.calls, 0)
  }
}
