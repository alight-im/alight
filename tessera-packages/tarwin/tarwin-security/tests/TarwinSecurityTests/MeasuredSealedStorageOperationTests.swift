import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

// Behavior tests of the security service's boot-measurement-bound sealed
// storage plane: trusted boot state rather than client-supplied context,
// canonical validation order, exact capability enforcement, service-owned
// nonce generation and write-nothing failure behavior.

private final class MeasuredSealedServiceFixture {
  let storage: UnsafeMutableBufferPointer<KeyringSlot>
  let referenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>
  let objectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>
  let ownerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>
  var keyring: KernelKeyring
  var objects: KernelKeyObjectTable

  init(capacity: Int = 8) {
    storage = .allocate(capacity: capacity + 1)
    referenceStorage = .allocate(capacity: capacity + 1)
    objectStorage = .allocate(capacity: capacity + 1)
    ownerStorage = .allocate(capacity: capacity + 1)
    keyring = KernelKeyring(storage: storage)!
    objects = KernelKeyObjectTable(
      referenceStorage: referenceStorage, objectStorage: objectStorage,
      backendOwnerStorage: ownerStorage, keyringCapacity: capacity)!
  }

  deinit {
    storage.deallocate()
    referenceStorage.deallocate()
    objectStorage.deallocate()
    ownerStorage.deallocate()
  }

  func install(_ seed: UInt8, as keyClass: KeyringKeyClass = .sealing) -> UInt64 {
    var material = [UInt8](repeating: seed, count: keyClass.byteCount)
    return material.withUnsafeMutableBytes {
      keyring.install(material: $0, as: keyClass)
    }!
  }
}

private final class MeasuredSealedRandom {
  var byte: UInt8
  var calls = 0
  let failing: Bool

  init(start: UInt8 = 0x70, failing: Bool = false) {
    byte = start
    self.failing = failing
  }

  func fill(_ output: UnsafeMutableRawBufferPointer) -> Bool {
    calls += 1
    guard !failing else { return false }
    for index in 0..<output.count {
      byte &+= 1
      output[index] = byte
    }
    return true
  }
}

private func measuredServiceWord(_ seed: UInt8) -> Measurement256 {
  Measurement256(
    w0: UInt64(seed) &* 0x0101_0101_0101_0101,
    w1: UInt64(seed &+ 1) &* 0x0101_0101_0101_0101,
    w2: UInt64(seed &+ 2) &* 0x0101_0101_0101_0101,
    w3: UInt64(seed &+ 3) &* 0x0101_0101_0101_0101)
}

private func measuredServiceState(_ seed: UInt8) -> BootMeasurements {
  BootMeasurements(
    bootSet: measuredServiceWord(seed),
    bootConfiguration: measuredServiceWord(seed &+ 4),
    earlyProcesses: measuredServiceWord(seed &+ 8),
    systemSnapshot: measuredServiceWord(seed &+ 12),
    softRebootBootSet: measuredServiceWord(seed &+ 16))
}

private func measuredServiceSeal(
  keyring: borrowing KernelKeyring,
  key: KernelKeyObjectCapability,
  measurements: BootMeasurements,
  plaintext: [UInt8],
  random: MeasuredSealedRandom,
  securityResourceAuthorized: Bool = true,
  caller: SecurityOperationCaller = .securityService,
  outputCount overrideOutputCount: Int? = nil
) -> (failure: SecurityServiceKeyOperationFailure?, output: [UInt8]) {
  let total = sealedStorageByteCount(
    payloadBytes: plaintext.count, contextBytes: bootMeasurementSealingContextBytes)!
  var output = [UInt8](repeating: 0xcc, count: overrideOutputCount ?? total)
  let failure = plaintext.withUnsafeBytes { input in
    output.withUnsafeMutableBytes { output in
      performSecurityServiceMeasuredSealedStorageOperation(
        keyring: keyring,
        request: SecurityServiceMeasuredSealedStorageRequest(
          operation: .seal, key: key, input: input, output: output),
        measurements: measurements,
        securityResourceAuthorized: securityResourceAuthorized,
        caller: caller,
        random: random.fill)
    }
  }
  return (failure, output)
}

private func measuredServiceOpen(
  keyring: borrowing KernelKeyring,
  key: KernelKeyObjectCapability,
  measurements: BootMeasurements,
  sealed: [UInt8],
  payloadBytes: Int,
  random: MeasuredSealedRandom,
  securityResourceAuthorized: Bool = true,
  caller: SecurityOperationCaller = .securityService
) -> (failure: SecurityServiceKeyOperationFailure?, output: [UInt8]) {
  var output = [UInt8](repeating: 0xaa, count: payloadBytes)
  let failure = sealed.withUnsafeBytes { input in
    output.withUnsafeMutableBytes { output in
      performSecurityServiceMeasuredSealedStorageOperation(
        keyring: keyring,
        request: SecurityServiceMeasuredSealedStorageRequest(
          operation: .open, key: key, input: input, output: output),
        measurements: measurements,
        securityResourceAuthorized: securityResourceAuthorized,
        caller: caller,
        random: random.fill)
    }
  }
  return (failure, output)
}

final class MeasuredSealedStorageOperationTests: XCTestCase {
  func testSealAndOpenRoundTripThroughTrustedBootState() {
    let fixture = MeasuredSealedServiceFixture()
    let reference = fixture.install(0x3d)
    let capability = KernelKeyObjectCapability(
      reference: reference, rights: KernelKeyRights.seal | KernelKeyRights.open)
    let state = measuredServiceState(9)
    let plaintext = [UInt8]("measurement-bound escrow payload".utf8)
    let random = MeasuredSealedRandom()

    let sealed = measuredServiceSeal(
      keyring: fixture.keyring, key: capability, measurements: state,
      plaintext: plaintext, random: random)
    XCTAssertNil(sealed.failure)
    XCTAssertEqual(random.calls, 1)

    let opened = measuredServiceOpen(
      keyring: fixture.keyring, key: capability, measurements: state,
      sealed: sealed.output, payloadBytes: plaintext.count, random: random)
    XCTAssertNil(opened.failure)
    XCTAssertEqual(opened.output, plaintext)
    XCTAssertEqual(random.calls, 1, "opening consumes no machine randomness")
  }

  func testObjectFirstSealAndOpenResolveKeyObjectWithoutExposingBackend() throws {
    let fixture = MeasuredSealedServiceFixture()
    let backend = fixture.install(0x3e)
    let state = measuredServiceState(21)
    let object = try XCTUnwrap(fixture.objects.install(
      kind: .sealedBoot, backendReference: backend,
      maximumTypeRights: KernelKeyRights.seal | KernelKeyRights.open,
      keyring: fixture.keyring, sealedTo: state))
    let plaintext = [UInt8]("object measurement escrow".utf8)
    let random = MeasuredSealedRandom()
    let sealedCount = try XCTUnwrap(sealedStorageByteCount(
      payloadBytes: plaintext.count, contextBytes: bootMeasurementSealingContextBytes))
    var sealed = [UInt8](repeating: 0xcc, count: sealedCount)

    let sealFailure = plaintext.withUnsafeBytes { input in
      sealed.withUnsafeMutableBytes { output in
        performSecurityServiceMeasuredSealedStorageObjectOperation(
          keyring: fixture.keyring, objects: fixture.objects,
          objectReference: object,
          rights: KernelKeyRights.seal | KernelKeyRights.open,
          operation: .seal, input: input, output: output,
          measurements: state,
          securityResourceAuthorized: true, caller: .securityService,
          random: random.fill)
      }
    }
    XCTAssertNil(sealFailure)
    XCTAssertEqual(random.calls, 1)
    XCTAssertEqual(fixture.objects.liveCount, 1)

    var opened = [UInt8](repeating: 0xaa, count: plaintext.count)
    let openFailure = sealed.withUnsafeBytes { input in
      opened.withUnsafeMutableBytes { output in
        performSecurityServiceMeasuredSealedStorageObjectOperation(
          keyring: fixture.keyring, objects: fixture.objects,
          objectReference: object,
          rights: KernelKeyRights.seal | KernelKeyRights.open,
          operation: .open, input: input, output: output,
          measurements: state,
          securityResourceAuthorized: true, caller: .securityService,
          random: random.fill)
      }
    }
    XCTAssertNil(openFailure)
    XCTAssertEqual(opened, plaintext)
    XCTAssertEqual(random.calls, 1, "opening consumes no machine randomness")

    var wrongOpened = [UInt8](repeating: 0xaa, count: plaintext.count)
    let wrongFailure = sealed.withUnsafeBytes { input in
      wrongOpened.withUnsafeMutableBytes { output in
        performSecurityServiceMeasuredSealedStorageObjectOperation(
          keyring: fixture.keyring, objects: fixture.objects,
          objectReference: object,
          rights: KernelKeyRights.seal | KernelKeyRights.open,
          operation: .open, input: input, output: output,
          measurements: measuredServiceState(31),
          securityResourceAuthorized: true, caller: .securityService,
          random: random.fill)
      }
    }
    XCTAssertEqual(wrongFailure, .operationFailed)
    XCTAssertEqual(wrongOpened, [UInt8](repeating: 0xaa, count: plaintext.count))

    let insufficient = plaintext.withUnsafeBytes { input in
      sealed.withUnsafeMutableBytes { output in
        performSecurityServiceMeasuredSealedStorageObjectOperation(
          keyring: fixture.keyring, objects: fixture.objects,
          objectReference: object,
          rights: KernelKeyRights.open,
          operation: .seal, input: input, output: output,
          measurements: state,
          securityResourceAuthorized: true, caller: .securityService,
          random: random.fill)
      }
    }
    XCTAssertEqual(insufficient, .insufficientRights)
    XCTAssertEqual(random.calls, 1, "insufficient object rights are proved before the nonce draw")
  }

  func testZeroLengthPlaintextRoundTripsAsACompleteEnvelope() {
    let fixture = MeasuredSealedServiceFixture()
    let reference = fixture.install(0x45)
    let capability = KernelKeyObjectCapability(
      reference: reference, rights: KernelKeyRights.seal | KernelKeyRights.open)
    let state = measuredServiceState(14)
    let random = MeasuredSealedRandom()
    let sealed = measuredServiceSeal(
      keyring: fixture.keyring, key: capability, measurements: state,
      plaintext: [], random: random)
    XCTAssertNil(sealed.failure)
    let opened = measuredServiceOpen(
      keyring: fixture.keyring, key: capability, measurements: state,
      sealed: sealed.output, payloadBytes: 0, random: random)
    XCTAssertNil(opened.failure)
    XCTAssertEqual(opened.output, [])
    XCTAssertEqual(random.calls, 1)
  }

  func testValidEnvelopeWithWrongOpenOutputLengthWritesNothing() {
    let fixture = MeasuredSealedServiceFixture()
    let reference = fixture.install(0x46)
    let capability = KernelKeyObjectCapability(
      reference: reference, rights: KernelKeyRights.seal | KernelKeyRights.open)
    let state = measuredServiceState(15)
    let plaintext = [UInt8]("exact payload".utf8)
    let random = MeasuredSealedRandom()
    let sealed = measuredServiceSeal(
      keyring: fixture.keyring, key: capability, measurements: state,
      plaintext: plaintext, random: random)
    XCTAssertNil(sealed.failure)
    let opened = measuredServiceOpen(
      keyring: fixture.keyring, key: capability, measurements: state,
      sealed: sealed.output, payloadBytes: plaintext.count - 1, random: random)
    XCTAssertEqual(opened.failure, .operationFailed)
    XCTAssertEqual(opened.output, [UInt8](repeating: 0xaa, count: plaintext.count - 1))
    XCTAssertEqual(random.calls, 1)
  }

  func testServiceSealIsByteIdenticalToCanonicalCompositionForSameNonce() {
    let fixture = MeasuredSealedServiceFixture()
    let reference = fixture.install(0x44)
    let capability = KernelKeyObjectCapability(
      reference: reference, rights: KernelKeyRights.seal)
    let state = measuredServiceState(13)
    let plaintext = [UInt8](repeating: 0x5a, count: 73)
    let random = MeasuredSealedRandom(start: 0x20)
    let service = measuredServiceSeal(
      keyring: fixture.keyring, key: capability, measurements: state,
      plaintext: plaintext, random: random)

    let nonce = (0..<16).map { UInt8(0x21 + $0) }
    var direct = [UInt8](repeating: 0, count: service.output.count)
    let directDone = plaintext.withUnsafeBytes { plaintextBytes in
      nonce.withUnsafeBytes { nonceBytes in
        direct.withUnsafeMutableBytes {
          sealStorageBoundToBootMeasurements(
            keyring: fixture.keyring, key: reference, measurements: state,
            plaintext: plaintextBytes, nonce: nonceBytes, into: $0)
        }
      }
    }
    XCTAssertTrue(directDone)
    XCTAssertNil(service.failure)
    XCTAssertEqual(service.output, direct)
  }

  func testOpenInADifferentBootStateFailsAndWritesNothing() {
    let fixture = MeasuredSealedServiceFixture()
    let reference = fixture.install(0x51)
    let capability = KernelKeyObjectCapability(
      reference: reference, rights: KernelKeyRights.seal | KernelKeyRights.open)
    let plaintext = [UInt8](repeating: 0x42, count: 48)
    let random = MeasuredSealedRandom()
    let sealed = measuredServiceSeal(
      keyring: fixture.keyring, key: capability, measurements: measuredServiceState(4),
      plaintext: plaintext, random: random)
    XCTAssertNil(sealed.failure)

    let opened = measuredServiceOpen(
      keyring: fixture.keyring, key: capability, measurements: measuredServiceState(5),
      sealed: sealed.output, payloadBytes: plaintext.count, random: random)
    XCTAssertEqual(opened.failure, .operationFailed)
    XCTAssertEqual(opened.output, [UInt8](repeating: 0xaa, count: plaintext.count))
    XCTAssertEqual(random.calls, 1)
  }

  func testApplicationCallerIsRefusedBeforeShapeOrRandomness() {
    let fixture = MeasuredSealedServiceFixture()
    let reference = fixture.install(0x61)
    let capability = KernelKeyObjectCapability(
      reference: reference, rights: KernelKeyRights.seal)
    let random = MeasuredSealedRandom()
    let result = measuredServiceSeal(
      keyring: fixture.keyring, key: capability, measurements: measuredServiceState(1),
      plaintext: [UInt8]("payload".utf8), random: random,
      caller: .application)
    let total = sealedStorageByteCount(
      payloadBytes: 7, contextBytes: bootMeasurementSealingContextBytes)!
    XCTAssertEqual(result.failure, .applicationCaller)
    XCTAssertEqual(result.output, [UInt8](repeating: 0xcc, count: total))
    XCTAssertEqual(random.calls, 0)
  }

  func testSealOutputLengthIsExactBeforeCapabilityOrRandomness() {
    let fixture = MeasuredSealedServiceFixture()
    let reference = fixture.install(0x62)
    let capability = KernelKeyObjectCapability(
      reference: reference, rights: KernelKeyRights.seal)
    let plaintext = [UInt8]("payload".utf8)
    let total = sealedStorageByteCount(
      payloadBytes: plaintext.count, contextBytes: bootMeasurementSealingContextBytes)!
    let random = MeasuredSealedRandom()
    let result = measuredServiceSeal(
      keyring: fixture.keyring, key: capability, measurements: measuredServiceState(1),
      plaintext: plaintext, random: random, outputCount: total - 1)
    XCTAssertEqual(result.failure, .malformedRequest)
    XCTAssertEqual(result.output, [UInt8](repeating: 0xcc, count: total - 1))
    XCTAssertEqual(random.calls, 0)
  }

  func testInputOverlappingOutputIsRefusedBeforeCapabilityOrRandomness() {
    let fixture = MeasuredSealedServiceFixture()
    let reference = fixture.install(0x63)
    let capability = KernelKeyObjectCapability(
      reference: reference, rights: KernelKeyRights.seal)
    let random = MeasuredSealedRandom()
    var storage = [UInt8](repeating: 0x5c, count: 128)
    let failure = storage.withUnsafeMutableBytes { storage in
      performSecurityServiceMeasuredSealedStorageOperation(
        keyring: fixture.keyring,
        request: SecurityServiceMeasuredSealedStorageRequest(
          operation: .seal, key: capability,
          input: UnsafeRawBufferPointer(rebasing: storage[0..<8]),
          output: UnsafeMutableRawBufferPointer(rebasing: storage[4..<112])),
        measurements: measuredServiceState(1),
        securityResourceAuthorized: true,
        caller: .securityService,
        random: random.fill)
    }
    XCTAssertEqual(failure, .malformedRequest)
    XCTAssertEqual(storage, [UInt8](repeating: 0x5c, count: 128))
    XCTAssertEqual(random.calls, 0)
  }

  func testKeyringBackingIsNotCallerInput() {
    let fixture = MeasuredSealedServiceFixture()
    let reference = fixture.install(0x64)
    let capability = KernelKeyObjectCapability(
      reference: reference, rights: KernelKeyRights.seal)
    let random = MeasuredSealedRandom()
    let backing = UnsafeRawBufferPointer(start: fixture.storage.baseAddress, count: 16)
    var output = [UInt8](
      repeating: 0xcc,
      count: sealedStorageByteCount(
        payloadBytes: 16, contextBytes: bootMeasurementSealingContextBytes)!)
    let failure = output.withUnsafeMutableBytes { output in
      performSecurityServiceMeasuredSealedStorageOperation(
        keyring: fixture.keyring,
        request: SecurityServiceMeasuredSealedStorageRequest(
          operation: .seal, key: capability, input: backing, output: output),
        measurements: measuredServiceState(1),
        securityResourceAuthorized: true,
        caller: .securityService,
        random: random.fill)
    }
    XCTAssertEqual(failure, .malformedRequest)
    XCTAssertEqual(random.calls, 0)
  }

  func testSealRequiresTheExactSealRightBeforeRandomness() {
    let fixture = MeasuredSealedServiceFixture()
    let reference = fixture.install(0x65)
    let capability = KernelKeyObjectCapability(
      reference: reference, rights: KernelKeyRights.open)
    let random = MeasuredSealedRandom()
    let result = measuredServiceSeal(
      keyring: fixture.keyring, key: capability, measurements: measuredServiceState(1),
      plaintext: [UInt8]("payload".utf8), random: random)
    XCTAssertEqual(result.failure, .insufficientRights)
    XCTAssertEqual(random.calls, 0)
  }

  func testWrongKeyClassAndLockedKeyHaveDistinctAdmissions() {
    let fixture = MeasuredSealedServiceFixture()
    let wrongClass = fixture.install(0x66, as: .authentication)
    let wrongCapability = KernelKeyObjectCapability(
      reference: wrongClass, rights: KernelKeyRights.authenticate)
    let random = MeasuredSealedRandom()
    let wrong = measuredServiceSeal(
      keyring: fixture.keyring, key: wrongCapability,
      measurements: measuredServiceState(1), plaintext: [UInt8]("payload".utf8),
      random: random)

    let wrapped = [UInt8](repeating: 0x77, count: KernelKeyring.wrappedByteCount(.sealing))
    let lockedReference = wrapped.withUnsafeBytes {
      fixture.keyring.installLocked(wrapped: $0, as: .sealing)
    }!
    let lockedCapability = KernelKeyObjectCapability(
      reference: lockedReference, rights: KernelKeyRights.seal)
    let locked = measuredServiceSeal(
      keyring: fixture.keyring, key: lockedCapability,
      measurements: measuredServiceState(1), plaintext: [UInt8]("payload".utf8),
      random: random)

    XCTAssertEqual(wrong.failure, .wrongKeyClass)
    XCTAssertEqual(locked.failure, .lockedKey)
    XCTAssertEqual(random.calls, 0)
  }

  func testRandomFailureProducesNoOutputAndDistinguishesTheFailure() {
    let fixture = MeasuredSealedServiceFixture()
    let reference = fixture.install(0x67)
    let capability = KernelKeyObjectCapability(
      reference: reference, rights: KernelKeyRights.seal)
    let random = MeasuredSealedRandom(failing: true)
    let plaintext = [UInt8]("payload".utf8)
    let result = measuredServiceSeal(
      keyring: fixture.keyring, key: capability, measurements: measuredServiceState(1),
      plaintext: plaintext, random: random)
    let total = sealedStorageByteCount(
      payloadBytes: plaintext.count, contextBytes: bootMeasurementSealingContextBytes)!
    XCTAssertEqual(result.failure, .randomUnavailable)
    XCTAssertEqual(result.output, [UInt8](repeating: 0xcc, count: total))
    XCTAssertEqual(random.calls, 1)
  }

  func testMalformedOpenEnvelopeWritesNothingAndConsumesNoRandomness() {
    let fixture = MeasuredSealedServiceFixture()
    let reference = fixture.install(0x68)
    let capability = KernelKeyObjectCapability(
      reference: reference, rights: KernelKeyRights.open)
    let random = MeasuredSealedRandom(failing: true)
    let malformed = [UInt8](repeating: 0xff, count: 64)
    let result = measuredServiceOpen(
      keyring: fixture.keyring, key: capability, measurements: measuredServiceState(1),
      sealed: malformed, payloadBytes: 16, random: random)
    XCTAssertEqual(result.failure, .operationFailed)
    XCTAssertEqual(result.output, [UInt8](repeating: 0xaa, count: 16))
    XCTAssertEqual(random.calls, 0)
  }

  func testCapabilityCheckedMeasurementCompositionEnforcesOpenRight() {
    let fixture = MeasuredSealedServiceFixture()
    let reference = fixture.install(0x69)
    let state = measuredServiceState(3)
    let plaintext = [UInt8]("payload".utf8)
    let nonce = [UInt8](31...46)
    guard let total = sealedStorageByteCount(
      payloadBytes: plaintext.count, contextBytes: bootMeasurementSealingContextBytes)
    else {
      XCTFail("byte count refused")
      return
    }
    var sealed = [UInt8](repeating: 0, count: total)
    let sealOnly = KernelKeyObjectCapability(
      reference: reference, rights: KernelKeyRights.seal)
    let sealedDone = plaintext.withUnsafeBytes { plaintextBytes in
      nonce.withUnsafeBytes { nonceBytes in
        sealed.withUnsafeMutableBytes {
          sealStorageBoundToBootMeasurements(
            keyring: fixture.keyring, key: sealOnly, measurements: state,
            plaintext: plaintextBytes, nonce: nonceBytes, into: $0)
        }
      }
    }
    var opened = [UInt8](repeating: 0xaa, count: plaintext.count)
    let openDone = sealed.withUnsafeBytes { sealedBytes in
      opened.withUnsafeMutableBytes {
        openStorageBoundToBootMeasurements(
          keyring: fixture.keyring, key: sealOnly, measurements: state,
          sealed: sealedBytes, into: $0)
      }
    }
    XCTAssertTrue(sealedDone)
    XCTAssertFalse(openDone)
    XCTAssertEqual(opened, [UInt8](repeating: 0xaa, count: plaintext.count))
  }
}
