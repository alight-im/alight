import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

private final class KeyObjectTableFixture {
  let keyStorage: UnsafeMutableBufferPointer<KeyringSlot>
  let referenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>
  let objectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>
  let ownerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>
  var keyring: KernelKeyring
  var table: KernelKeyObjectTable

  init?(objectCapacity: Int, keyringCapacity: Int) {
    guard objectCapacity > 0, keyringCapacity >= objectCapacity else { return nil }
    keyStorage = .allocate(capacity: keyringCapacity + 1)
    referenceStorage = .allocate(capacity: objectCapacity + 1)
    objectStorage = .allocate(capacity: objectCapacity + 1)
    ownerStorage = .allocate(capacity: keyringCapacity + 1)
    guard let keyring = KernelKeyring(storage: keyStorage),
      let table = KernelKeyObjectTable(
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
    self.table = table
  }

  deinit {
    keyStorage.deallocate()
    referenceStorage.deallocate()
    objectStorage.deallocate()
    ownerStorage.deallocate()
  }

  func installKey(_ keyClass: KeyringKeyClass, seed: UInt8) -> UInt64? {
    var bytes = [UInt8](repeating: seed, count: keyClass.byteCount)
    if keyClass == .storagePair { bytes[33] ^= 0xff }
    return bytes.withUnsafeMutableBytes { keyring.install(material: $0, as: keyClass) }
  }
}

private func objectTableMeasurements(_ seed: UInt64) -> BootMeasurements {
  func measurement(_ addition: UInt64) -> Measurement256 {
    Measurement256(w0: seed + addition, w1: seed + addition + 1, w2: 0, w3: 0)
  }
  return BootMeasurements(
    bootSet: measurement(0), bootConfiguration: measurement(10),
    earlyProcesses: measurement(20), systemSnapshot: measurement(30),
    softRebootBootSet: measurement(40))
}

private func emptyObjectOperationBytes() -> UnsafeRawBufferPointer {
  UnsafeRawBufferPointer(start: nil, count: 0)
}

private final class KeyObjectLifecycleRandom {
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

private func generatedKeyObjectReference(
  _ outcome: SecurityServiceKeyObjectLifecycleOutcome
) -> UInt64? {
  guard case .generated(let objectReference) = outcome else { return nil }
  return objectReference
}

private func createdKeyObjectReference(
  _ outcome: SecurityServiceKeyObjectLifecycleOutcome
) -> UInt64? {
  switch outcome {
  case .generated(let objectReference), .derived(let objectReference),
    .importedWrapped(let objectReference), .installedLocked(let objectReference):
    return objectReference
  case .exportedWrapped, .unlocked, .locked, .rewrapped, .destroyed, .failed:
    return nil
  }
}

private func keyObjectTableShapeAccepted(
  referenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>,
  objectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>,
  ownerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>,
  keyringCapacity: Int
) -> Bool {
  guard
    let table = KernelKeyObjectTable(
      referenceStorage: referenceStorage, objectStorage: objectStorage,
      backendOwnerStorage: ownerStorage, keyringCapacity: keyringCapacity)
  else { return false }
  _ = consume table
  return true
}

final class KeyObjectTableTests: XCTestCase {
  func testInitializationRejectsMismatchedPinnedStorageWithoutUsingIt() {
    var references = [SpeculationSafeReferenceSlot](repeating: .init(), count: 3)
    var objects = [KernelKeyObjectSlot](repeating: .init(), count: 3)
    var shortObjects = [KernelKeyObjectSlot](repeating: .init(), count: 2)
    var owners = [KernelKeyObjectBackendOwner](repeating: .init(), count: 4)
    var shortOwners = [KernelKeyObjectBackendOwner](repeating: .init(), count: 3)

    references.withUnsafeMutableBufferPointer { referenceStorage in
      objects.withUnsafeMutableBufferPointer { objectStorage in
        owners.withUnsafeMutableBufferPointer { ownerStorage in
          XCTAssertTrue(keyObjectTableShapeAccepted(
            referenceStorage: referenceStorage, objectStorage: objectStorage,
            ownerStorage: ownerStorage, keyringCapacity: 3))
          shortOwners.withUnsafeMutableBufferPointer { shortOwnerStorage in
            XCTAssertFalse(keyObjectTableShapeAccepted(
              referenceStorage: referenceStorage, objectStorage: objectStorage,
              ownerStorage: shortOwnerStorage, keyringCapacity: 3))
          }
          XCTAssertFalse(keyObjectTableShapeAccepted(
            referenceStorage: referenceStorage, objectStorage: objectStorage,
            ownerStorage: ownerStorage, keyringCapacity: 0))
        }
      }
      shortObjects.withUnsafeMutableBufferPointer { shortObjectStorage in
        owners.withUnsafeMutableBufferPointer { ownerStorage in
          XCTAssertFalse(keyObjectTableShapeAccepted(
            referenceStorage: referenceStorage, objectStorage: shortObjectStorage,
            ownerStorage: ownerStorage, keyringCapacity: 3))
        }
      }
    }
  }

  func testInitializationRejectsOverlappingPinnedStorageWithoutUsingIt() {
    let byteCount = max(
      4 * MemoryLayout<SpeculationSafeReferenceSlot>.stride,
      4 * MemoryLayout<KernelKeyObjectSlot>.stride)
    let overlapping = UnsafeMutableRawBufferPointer.allocate(
      byteCount: byteCount, alignment: 16)
    defer { overlapping.deallocate() }
    for index in overlapping.indices { overlapping[index] = 0 }
    let before = Array(UnsafeRawBufferPointer(overlapping))
    var owners = [KernelKeyObjectBackendOwner](repeating: .init(), count: 5)

    let referenceStorage = UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>(
      start: overlapping.baseAddress!.assumingMemoryBound(to: SpeculationSafeReferenceSlot.self),
      count: 4)
    let objectStorage = UnsafeMutableBufferPointer<KernelKeyObjectSlot>(
      start: overlapping.baseAddress!.assumingMemoryBound(to: KernelKeyObjectSlot.self),
      count: 4)
    owners.withUnsafeMutableBufferPointer { ownerStorage in
      XCTAssertFalse(keyObjectTableShapeAccepted(
        referenceStorage: referenceStorage, objectStorage: objectStorage,
        ownerStorage: ownerStorage, keyringCapacity: 4))
    }
    XCTAssertEqual(Array(UnsafeRawBufferPointer(overlapping)), before)
  }

  func testInstallResolveAndAdmissionUseExactBackendAndNarrowedRights() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 3, keyringCapacity: 4))
    let backend = try XCTUnwrap(fixture.installKey(.authentication, seed: 0x41))
    let object = try XCTUnwrap(fixture.table.install(
      kind: .user, backendReference: backend,
      maximumTypeRights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))

    XCTAssertEqual(fixture.table.capacity, 3)
    XCTAssertEqual(fixture.table.liveCount, 1)
    let snapshot = try XCTUnwrap(fixture.table.snapshot(of: object, keyring: fixture.keyring))
    XCTAssertEqual(snapshot.kind, .user)
    XCTAssertEqual(snapshot.keyClass, .authentication)
    XCTAssertEqual(snapshot.maximumTypeRights, KernelKeyRights.authenticate)
    XCTAssertEqual(snapshot.bootMeasurements, nil)
    XCTAssertEqual(snapshot.backendState, .ready)

    let rights = (1 << 9) | KernelKeyRights.authenticate
    let capability = try XCTUnwrap(fixture.table.capability(
      objectReference: object, rights: rights, keyring: fixture.keyring))
    XCTAssertEqual(capability.reference, backend)
    XCTAssertEqual(capability.rights, rights)
    XCTAssertEqual(
      fixture.table.admission(
        objectReference: object, rights: rights, use: .authenticate,
        keyring: fixture.keyring),
      .admitted)

    let escaped = rights | KernelKeyRights.exportWrapped
    XCTAssertNil(fixture.table.capability(
      objectReference: object, rights: escaped, keyring: fixture.keyring))
    XCTAssertEqual(
      fixture.table.admission(
        objectReference: object, rights: escaped, use: .authenticate,
        keyring: fixture.keyring),
      .rightsNotValidForClass)
    XCTAssertEqual(
      fixture.table.admission(
        objectReference: object, rights: 1 << 63, use: .authenticate,
        keyring: fixture.keyring),
      .malformedRights)
  }

  func testServiceOperationComposesObjectResolutionAfterAuthorityAndShape() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 2, keyringCapacity: 3))
    let backend = try XCTUnwrap(fixture.installKey(.authentication, seed: 0x41))
    let object = try XCTUnwrap(fixture.table.install(
      kind: .user, backendReference: backend,
      maximumTypeRights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    let message = [UInt8](repeating: 0x5a, count: 97)
    var direct = [UInt8](repeating: 0, count: 32)
    var service = [UInt8](repeating: 0xaa, count: 32)

    let directDone = message.withUnsafeBytes { messageBytes in
      direct.withUnsafeMutableBytes {
        fixture.keyring.authenticate(messageBytes, with: backend, into: $0)
      }
    }
    let failure = message.withUnsafeBytes { messageBytes in
      service.withUnsafeMutableBytes { output in
        performSecurityServiceKeyObjectOperation(
          keyring: fixture.keyring, objects: fixture.table,
          objectReference: object, rights: KernelKeyRights.authenticate,
          operation: .authenticate, input: messageBytes,
          context: emptyObjectOperationBytes(), output: output,
          securityResourceAuthorized: true, caller: .securityService,
          random: { _ in true })
      }
    }
    XCTAssertTrue(directDone)
    XCTAssertNil(failure)
    XCTAssertEqual(service, direct)

    let bogusObject = UInt64.max
    let unauthorized = message.withUnsafeBytes { messageBytes in
      service.withUnsafeMutableBytes { output in
        performSecurityServiceKeyObjectOperation(
          keyring: fixture.keyring, objects: fixture.table,
          objectReference: bogusObject, rights: KernelKeyRights.authenticate,
          operation: .authenticate, input: messageBytes,
          context: emptyObjectOperationBytes(), output: output,
          securityResourceAuthorized: true, caller: .application,
          random: { _ in true })
      }
    }
    XCTAssertEqual(unauthorized, .applicationCaller)

    var shortOutput = [UInt8](repeating: 0, count: 31)
    let malformed = message.withUnsafeBytes { messageBytes in
      shortOutput.withUnsafeMutableBytes { output in
        performSecurityServiceKeyObjectOperation(
          keyring: fixture.keyring, objects: fixture.table,
          objectReference: bogusObject, rights: KernelKeyRights.authenticate,
          operation: .authenticate, input: messageBytes,
          context: emptyObjectOperationBytes(), output: output,
          securityResourceAuthorized: true, caller: .securityService,
          random: { _ in true })
      }
    }
    XCTAssertEqual(malformed, .malformedRequest)
  }

  func testObjectGenerationAndDestructionNeverExposeBackendCustody() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 1, keyringCapacity: 2))
    let random = KeyObjectLifecycleRandom()
    let generated = performSecurityServiceKeyObjectGeneration(
      keyring: &fixture.keyring, objects: &fixture.table,
      kind: .user, keyClass: .authentication,
      maximumTypeRights: KernelKeyRights.authenticate,
      securityResourceAuthorized: true, caller: .securityService,
      random: random.fill)
    let object = try XCTUnwrap(generatedKeyObjectReference(generated))
    XCTAssertEqual(random.calls, 1)
    XCTAssertEqual(fixture.keyring.liveCount, 1)
    XCTAssertEqual(fixture.table.liveCount, 1)
    let snapshot = try XCTUnwrap(fixture.table.snapshot(of: object, keyring: fixture.keyring))
    XCTAssertEqual(snapshot.kind, .user)
    XCTAssertEqual(snapshot.keyClass, .authentication)
    XCTAssertEqual(snapshot.backendState, .ready)

    let full = performSecurityServiceKeyObjectGeneration(
      keyring: &fixture.keyring, objects: &fixture.table,
      kind: .user, keyClass: .authentication,
      maximumTypeRights: KernelKeyRights.authenticate,
      securityResourceAuthorized: true, caller: .securityService,
      random: random.fill)
    XCTAssertEqual(full, .failed(.objectTableFull))
    XCTAssertEqual(random.calls, 1, "object-table exhaustion is proved before entropy")

    let unauthorized = performSecurityServiceKeyObjectDestruction(
      keyring: &fixture.keyring, objects: &fixture.table,
      objectReference: UInt64.max, deleteAuthorized: true,
      securityResourceAuthorized: true, caller: .application)
    XCTAssertEqual(unauthorized, .failed(.applicationCaller))
    let missingDelete = performSecurityServiceKeyObjectDestruction(
      keyring: &fixture.keyring, objects: &fixture.table,
      objectReference: object, deleteAuthorized: false,
      securityResourceAuthorized: true, caller: .securityService)
    XCTAssertEqual(missingDelete, .failed(.missingDeleteRight))
    XCTAssertEqual(fixture.table.liveCount, 1)

    let destroyed = performSecurityServiceKeyObjectDestruction(
      keyring: &fixture.keyring, objects: &fixture.table,
      objectReference: object, deleteAuthorized: true,
      securityResourceAuthorized: true, caller: .securityService)
    XCTAssertEqual(destroyed, .destroyed)
    XCTAssertEqual(fixture.table.liveCount, 0)
    XCTAssertEqual(fixture.keyring.liveCount, 0)
  }

  func testInvalidObjectGenerationShapeAndRandomFailureLeaveNoCustody() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 1, keyringCapacity: 1))
    let random = KeyObjectLifecycleRandom(failing: true)
    let unprovedBootSeal = performSecurityServiceKeyObjectGeneration(
      keyring: &fixture.keyring, objects: &fixture.table,
      kind: .sealedBoot, keyClass: .sealing,
      maximumTypeRights: KernelKeyRights.seal,
      sealedTo: objectTableMeasurements(9),
      securityResourceAuthorized: true, caller: .securityService,
      random: random.fill)
    XCTAssertEqual(unprovedBootSeal, .failed(.malformedRequest))
    XCTAssertEqual(random.calls, 0, "unproved measured-boot generation consumes no entropy")

    let invalid = performSecurityServiceKeyObjectGeneration(
      keyring: &fixture.keyring, objects: &fixture.table,
      kind: .hardwareRoot, keyClass: .authentication,
      maximumTypeRights: KernelKeyRights.authenticate,
      securityResourceAuthorized: true, caller: .securityService,
      random: random.fill)
    XCTAssertEqual(invalid, .failed(.malformedRequest))
    XCTAssertEqual(random.calls, 0, "unproved hardware-root generation consumes no entropy")

    let failed = performSecurityServiceKeyObjectGeneration(
      keyring: &fixture.keyring, objects: &fixture.table,
      kind: .user, keyClass: .authentication,
      maximumTypeRights: KernelKeyRights.authenticate,
      securityResourceAuthorized: true, caller: .securityService,
      random: random.fill)
    XCTAssertEqual(failed, .failed(.randomUnavailable))
    XCTAssertEqual(random.calls, 1)
    XCTAssertEqual(fixture.keyring.liveCount, 0)
    XCTAssertEqual(fixture.table.liveCount, 0)
  }

  func testDuplicateBackendAndInvalidMaximumRightsWriteNoObjectState() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 2, keyringCapacity: 3))
    let backend = try XCTUnwrap(fixture.installKey(.authentication, seed: 0x52))
    let object = try XCTUnwrap(fixture.table.install(
      kind: .user, backendReference: backend,
      maximumTypeRights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    XCTAssertEqual(fixture.table.liveCount, 1)

    XCTAssertNil(fixture.table.install(
      kind: .user, backendReference: backend,
      maximumTypeRights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    XCTAssertNil(fixture.table.install(
      kind: .user, backendReference: backend, maximumTypeRights: 0,
      keyring: fixture.keyring))
    XCTAssertNil(fixture.table.install(
      kind: .user, backendReference: backend,
      maximumTypeRights: KernelKeyRights.sign,
      keyring: fixture.keyring))
    XCTAssertNil(fixture.table.install(
      kind: .user, backendReference: backend,
      maximumTypeRights: KernelKeyRights.authenticate | (1 << 26),
      keyring: fixture.keyring))
    XCTAssertNil(fixture.table.install(
      kind: .user, backendReference: backend,
      maximumTypeRights: KernelKeyRights.authenticate | (1 << 9),
      keyring: fixture.keyring))

    XCTAssertEqual(fixture.table.liveCount, 1)
    XCTAssertNotNil(fixture.table.snapshot(of: object, keyring: fixture.keyring))
  }

  func testMeasuredBootBindingShapeIsExactBeforeAllocation() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 3, keyringCapacity: 4))
    let backend = try XCTUnwrap(fixture.installKey(.sealing, seed: 0x63))
    let measurements = objectTableMeasurements(7)

    XCTAssertNil(fixture.table.install(
      kind: .sealedBoot, backendReference: backend,
      maximumTypeRights: KernelKeyRights.seal,
      keyring: fixture.keyring))
    XCTAssertNil(fixture.table.install(
      kind: .hardwareRoot, backendReference: backend,
      maximumTypeRights: KernelKeyRights.seal,
      keyring: fixture.keyring, sealedTo: measurements))
    XCTAssertEqual(fixture.table.liveCount, 0)

    let object = try XCTUnwrap(fixture.table.install(
      kind: .sealedBoot, backendReference: backend,
      maximumTypeRights: KernelKeyRights.seal,
      keyring: fixture.keyring, sealedTo: measurements))
    let snapshot = try XCTUnwrap(fixture.table.snapshot(of: object, keyring: fixture.keyring))
    XCTAssertEqual(snapshot.kind, .sealedBoot)
    XCTAssertEqual(snapshot.bootMeasurements, measurements)
    XCTAssertEqual(
      fixture.table.admission(
        objectReference: object, rights: KernelKeyRights.seal,
        use: .open, keyring: fixture.keyring),
      .insufficientRights)
    XCTAssertEqual(
      fixture.table.admission(
        objectReference: object, rights: KernelKeyRights.open,
        use: .open, keyring: fixture.keyring),
      .rightsNotValidForClass)

    let rootBackend = try XCTUnwrap(fixture.installKey(.sealing, seed: 0x64))
    XCTAssertNil(fixture.table.install(
      kind: .hardwareRoot, backendReference: rootBackend,
      maximumTypeRights: KernelKeyRights.seal | KernelKeyRights.exportWrapped,
      keyring: fixture.keyring))
    let rootObject = try XCTUnwrap(fixture.table.install(
      kind: .hardwareRoot, backendReference: rootBackend,
      maximumTypeRights: KernelKeyRights.seal,
      keyring: fixture.keyring))
    XCTAssertEqual(
      fixture.table.snapshot(of: rootObject, keyring: fixture.keyring)?.kind,
      .hardwareRoot)
  }

  func testLockedUserKeyResolvesButAdmissionReportsLockedUntilUnlock() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 2, keyringCapacity: 4))
    let wrapping = try XCTUnwrap(fixture.installKey(.wrapping, seed: 0x71))
    let clear = try XCTUnwrap(fixture.installKey(.authentication, seed: 0x72))
    var wrapped = [UInt8](
      repeating: 0, count: KernelKeyring.wrappedByteCount(.authentication))
    XCTAssertTrue(wrapped.withUnsafeMutableBytes { output in
      fixture.keyring.wrap(clear, under: wrapping, into: output)
    })
    XCTAssertTrue(fixture.keyring.destroy(clear))
    let locked = try XCTUnwrap(wrapped.withUnsafeBytes { bytes in
      fixture.keyring.installLocked(wrapped: bytes, as: .authentication)
    })

    let clearSealing = try XCTUnwrap(fixture.installKey(.sealing, seed: 0x74))
    var sealedWrapped = [UInt8](
      repeating: 0, count: KernelKeyring.wrappedByteCount(.sealing))
    XCTAssertTrue(sealedWrapped.withUnsafeMutableBytes { output in
      fixture.keyring.wrap(clearSealing, under: wrapping, into: output)
    })
    XCTAssertTrue(fixture.keyring.destroy(clearSealing))
    let lockedSealing = try XCTUnwrap(sealedWrapped.withUnsafeBytes { bytes in
      fixture.keyring.installLocked(wrapped: bytes, as: .sealing)
    })
    XCTAssertNil(fixture.table.install(
      kind: .sealedBoot, backendReference: lockedSealing,
      maximumTypeRights: KernelKeyRights.seal,
      keyring: fixture.keyring, sealedTo: objectTableMeasurements(8)))

    let object = try XCTUnwrap(fixture.table.install(
      kind: .user, backendReference: locked,
      maximumTypeRights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    XCTAssertEqual(
      fixture.table.snapshot(of: object, keyring: fixture.keyring)?.backendState,
      .locked)
    XCTAssertEqual(
      fixture.table.admission(
        objectReference: object, rights: KernelKeyRights.authenticate,
        use: .authenticate, keyring: fixture.keyring),
      .lockedKey)

    XCTAssertTrue(fixture.table.unlockUserObject(
      object, under: wrapping, keyring: &fixture.keyring))
    XCTAssertEqual(
      fixture.table.snapshot(of: object, keyring: fixture.keyring)?.backendState,
      .ready)
    XCTAssertEqual(
      fixture.table.admission(
        objectReference: object, rights: KernelKeyRights.authenticate,
        use: .authenticate, keyring: fixture.keyring),
      .admitted)
    XCTAssertTrue(fixture.table.lockUserObject(object, keyring: &fixture.keyring))
    XCTAssertEqual(
      fixture.table.admission(
        objectReference: object, rights: KernelKeyRights.authenticate,
        use: .authenticate, keyring: fixture.keyring),
      .lockedKey)

    let newWrapping = try XCTUnwrap(fixture.installKey(.wrapping, seed: 0x73))
    var replacement = [UInt8](
      repeating: 0, count: KernelKeyring.wrappedByteCount(.authentication))
    XCTAssertTrue(replacement.withUnsafeMutableBytes { output in
      fixture.table.rewrapLockedUserObject(
        object, from: wrapping, under: newWrapping, into: output,
        keyring: &fixture.keyring)
    })
    XCTAssertFalse(fixture.table.unlockUserObject(
      object, under: wrapping, keyring: &fixture.keyring))
    XCTAssertTrue(fixture.table.unlockUserObject(
      object, under: newWrapping, keyring: &fixture.keyring))
    XCTAssertEqual(
      fixture.table.snapshot(of: object, keyring: fixture.keyring)?.backendState,
      .ready)
    XCTAssertTrue(fixture.keyring.destroy(wrapping))
    XCTAssertTrue(fixture.keyring.destroy(newWrapping))
  }

  func testObjectCapacityExhaustionWritesNothingAndRetirementReusesExactly() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 1, keyringCapacity: 2))
    let firstBackend = try XCTUnwrap(fixture.installKey(.authentication, seed: 0x91))
    let first = try XCTUnwrap(fixture.table.install(
      kind: .user, backendReference: firstBackend,
      maximumTypeRights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    let secondBackend = try XCTUnwrap(fixture.installKey(.authentication, seed: 0x92))
    XCTAssertNil(fixture.table.install(
      kind: .user, backendReference: secondBackend,
      maximumTypeRights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    XCTAssertEqual(fixture.table.liveCount, 1)

    XCTAssertEqual(fixture.table.retire(first, keyring: &fixture.keyring)?.complete, true)
    let second = try XCTUnwrap(fixture.table.install(
      kind: .user, backendReference: secondBackend,
      maximumTypeRights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    XCTAssertNotEqual(second, first)
    XCTAssertEqual(fixture.table.liveCount, 1)
  }

  func testRetirementDestroysBackendAndClearsReverseOwnershipForReuse() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 2, keyringCapacity: 3))
    let backend = try XCTUnwrap(fixture.installKey(.authentication, seed: 0x81))
    let object = try XCTUnwrap(fixture.table.install(
      kind: .user, backendReference: backend,
      maximumTypeRights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))

    let retirement = try XCTUnwrap(fixture.table.retire(object, keyring: &fixture.keyring))
    XCTAssertTrue(retirement.complete)
    XCTAssertTrue(retirement.backendDestroyed)
    XCTAssertTrue(retirement.objectReferenceRetired)
    XCTAssertNil(fixture.keyring.keyClass(of: backend))
    XCTAssertNil(fixture.table.snapshot(of: object, keyring: fixture.keyring))
    XCTAssertNil(fixture.table.capability(
      objectReference: object, rights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    XCTAssertEqual(
      fixture.table.admission(
        objectReference: object, rights: KernelKeyRights.authenticate,
        use: .authenticate, keyring: fixture.keyring),
      .noSuchKey)
    XCTAssertNil(fixture.table.retire(object, keyring: &fixture.keyring))

    let replacementBackend = try XCTUnwrap(fixture.installKey(.authentication, seed: 0x82))
    let replacementObject = try XCTUnwrap(fixture.table.install(
      kind: .user, backendReference: replacementBackend,
      maximumTypeRights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    XCTAssertNotEqual(replacementObject, object)
    XCTAssertEqual(fixture.table.liveCount, 1)
    XCTAssertEqual(
      fixture.table.capability(
        objectReference: replacementObject, rights: KernelKeyRights.authenticate,
        keyring: fixture.keyring)?.reference,
      replacementBackend)
  }

  func testServiceObjectOperationCostDoesNotGrowWithObjectPopulation() throws {
    func measure(objectCapacity: Int) throws -> UInt64 {
      let fixture = try XCTUnwrap(
        KeyObjectTableFixture(objectCapacity: objectCapacity, keyringCapacity: objectCapacity))
      var objects: [UInt64] = []
      for index in 0..<objectCapacity {
        let backend = try XCTUnwrap(
          fixture.installKey(.authentication, seed: UInt8(truncatingIfNeeded: index + 1)))
        objects.append(try XCTUnwrap(fixture.table.install(
          kind: .user, backendReference: backend,
          maximumTypeRights: KernelKeyRights.authenticate,
          keyring: fixture.keyring)))
      }
      let object = objects[objects.count / 2]
      let message = [UInt8](repeating: 0x5a, count: 97)
      var output = [UInt8](repeating: 0, count: 32)
      let rounds = 200
      var completed = 0
      let elapsed = message.withUnsafeBytes { input in
        output.withUnsafeMutableBytes { outputBytes in
          let start = DispatchTime.now().uptimeNanoseconds
          for _ in 0..<rounds {
            if performSecurityServiceKeyObjectOperation(
              keyring: fixture.keyring, objects: fixture.table,
              objectReference: object, rights: KernelKeyRights.authenticate,
              operation: .authenticate, input: input,
              context: emptyObjectOperationBytes(), output: outputBytes,
              securityResourceAuthorized: true, caller: .securityService,
              random: { _ in true }) == nil
            {
              completed += 1
            }
          }
          return DispatchTime.now().uptimeNanoseconds - start
        }
      }
      XCTAssertEqual(completed, rounds)
      return elapsed
    }

    let small = try measure(objectCapacity: 8)
    let large = try measure(objectCapacity: 1024)
    print("key object service capacity8=\(small)ns capacity1024=\(large)ns")
    XCTAssertLessThan(large, max(small * 4, 200_000))
  }

  func testResolutionCostDoesNotGrowWithObjectPopulation() throws {
    func measure(objectCapacity: Int) throws -> UInt64 {
      let fixture = try XCTUnwrap(
        KeyObjectTableFixture(objectCapacity: objectCapacity, keyringCapacity: objectCapacity))
      var objects: [UInt64] = []
      for index in 0..<objectCapacity {
        let backend = try XCTUnwrap(
          fixture.installKey(.authentication, seed: UInt8(truncatingIfNeeded: index + 1)))
        let object = try XCTUnwrap(fixture.table.install(
          kind: .user, backendReference: backend,
          maximumTypeRights: KernelKeyRights.authenticate,
          keyring: fixture.keyring))
        objects.append(object)
      }
      let middle = objects[objects.count / 2]
      let rounds = 1000
      var resolved = 0
      let start = DispatchTime.now().uptimeNanoseconds
      for _ in 0..<rounds {
        if fixture.table.capability(
          objectReference: middle, rights: KernelKeyRights.authenticate,
          keyring: fixture.keyring) != nil
        {
          resolved += 1
        }
      }
      XCTAssertEqual(resolved, rounds)
      return DispatchTime.now().uptimeNanoseconds - start
    }

    let small = try measure(objectCapacity: 8)
    let large = try measure(objectCapacity: 1024)
    print("key object resolution capacity8=\(small)ns capacity1024=\(large)ns")
    XCTAssertLessThan(large, max(small * 4, 50_000))
  }

  func testObjectDerivationMintsFilesystemObjectWithIndependentByteParity() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 3, keyringCapacity: 5))
    let parentBackend = try XCTUnwrap(fixture.installKey(.derivation, seed: 0x21))
    let parentObject = try XCTUnwrap(fixture.table.install(
      kind: .hardwareRoot, backendReference: parentBackend,
      maximumTypeRights: KernelKeyRights.derive,
      keyring: fixture.keyring))
    let context: [UInt8] = [7, 3, 1]

    let outcome = context.withUnsafeBytes { context in
      performSecurityServiceKeyObjectDerivation(
        keyring: &fixture.keyring, objects: &fixture.table,
        parentObjectReference: parentObject,
        parentRights: KernelKeyRights.derive,
        context: context,
        kind: .filesystem, keyClass: .authentication,
        maximumTypeRights: KernelKeyRights.authenticate,
        securityResourceAuthorized: true, caller: .securityService)
    }
    let childObject = try XCTUnwrap(createdKeyObjectReference(outcome))
    let snapshot = try XCTUnwrap(fixture.table.snapshot(of: childObject, keyring: fixture.keyring))
    XCTAssertEqual(snapshot.kind, .filesystem)
    XCTAssertEqual(snapshot.keyClass, .authentication)
    XCTAssertEqual(snapshot.backendState, .ready)
    XCTAssertEqual(fixture.keyring.liveCount, 2)
    XCTAssertEqual(fixture.table.liveCount, 2)

    let referenceFixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 1, keyringCapacity: 3))
    let referenceParent = try XCTUnwrap(referenceFixture.installKey(.derivation, seed: 0x21))
    let referenceChild = try XCTUnwrap(context.withUnsafeBytes {
      referenceFixture.keyring.derive(from: referenceParent, context: $0, as: .authentication)
    })
    let childCapability = try XCTUnwrap(fixture.table.capability(
      objectReference: childObject, rights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    let message: [UInt8] = [1, 2, 3, 4]
    var serviceTag = [UInt8](repeating: 0, count: 32)
    var referenceTag = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(message.withUnsafeBytes { message in
      serviceTag.withUnsafeMutableBytes {
        fixture.keyring.authenticate(message, with: childCapability, into: $0)
      }
    })
    XCTAssertTrue(message.withUnsafeBytes { message in
      referenceTag.withUnsafeMutableBytes {
        referenceFixture.keyring.authenticate(message, with: referenceChild, into: $0)
      }
    })
    XCTAssertEqual(serviceTag, referenceTag)

    let unproved = context.withUnsafeBytes { context in
      performSecurityServiceKeyObjectDerivation(
        keyring: &fixture.keyring, objects: &fixture.table,
        parentObjectReference: parentObject,
        parentRights: KernelKeyRights.derive,
        context: context,
        kind: .hardwareRoot, keyClass: .authentication,
        maximumTypeRights: KernelKeyRights.authenticate,
        securityResourceAuthorized: true, caller: .securityService)
    }
    XCTAssertEqual(unproved, .failed(.malformedRequest))
    let insufficient = context.withUnsafeBytes { context in
      performSecurityServiceKeyObjectDerivation(
        keyring: &fixture.keyring, objects: &fixture.table,
        parentObjectReference: parentObject,
        parentRights: 0,
        context: context,
        kind: .filesystem, keyClass: .authentication,
        maximumTypeRights: KernelKeyRights.authenticate,
        securityResourceAuthorized: true, caller: .securityService)
    }
    XCTAssertEqual(insufficient, .failed(.insufficientRights))
    XCTAssertEqual(fixture.keyring.liveCount, 2)
    XCTAssertEqual(fixture.table.liveCount, 2)
  }

  func testObjectWrappedImportResolvesWrappingObjectAndMintedCustody() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 4, keyringCapacity: 7))
    let wrappingBackend = try XCTUnwrap(fixture.installKey(.wrapping, seed: 0x32))
    let wrappingObject = try XCTUnwrap(fixture.table.install(
      kind: .user, backendReference: wrappingBackend,
      maximumTypeRights: KernelKeyRights.wrap | KernelKeyRights.unwrap,
      keyring: fixture.keyring))
    let sourceBackend = try XCTUnwrap(fixture.installKey(.authentication, seed: 0x41))
    let message: [UInt8] = [9, 8, 7]
    var sourceTag = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(message.withUnsafeBytes { message in
      sourceTag.withUnsafeMutableBytes {
        fixture.keyring.authenticate(message, with: sourceBackend, into: $0)
      }
    })
    var wrapped = [UInt8](
      repeating: 0, count: KernelKeyring.wrappedByteCount(.authentication))
    XCTAssertTrue(wrapped.withUnsafeMutableBytes {
      fixture.keyring.wrap(sourceBackend, under: wrappingBackend, into: $0)
    })
    XCTAssertTrue(fixture.keyring.destroy(sourceBackend))
    let liveBeforeImport = fixture.keyring.liveCount

    let outcome = wrapped.withUnsafeBytes { wrapped in
      performSecurityServiceKeyObjectImportWrapped(
        keyring: &fixture.keyring, objects: &fixture.table,
        wrappingObjectReference: wrappingObject,
        wrappingRights: KernelKeyRights.wrap | KernelKeyRights.unwrap,
        wrapped: wrapped,
        kind: .filesystem, keyClass: .authentication,
        maximumTypeRights: KernelKeyRights.authenticate,
        securityResourceAuthorized: true, caller: .securityService)
    }
    let importedObject = try XCTUnwrap(createdKeyObjectReference(outcome))
    let snapshot = try XCTUnwrap(
      fixture.table.snapshot(of: importedObject, keyring: fixture.keyring))
    XCTAssertEqual(snapshot.kind, .filesystem)
    XCTAssertEqual(snapshot.backendState, .ready)
    let importedCapability = try XCTUnwrap(fixture.table.capability(
      objectReference: importedObject, rights: KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    var importedTag = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(message.withUnsafeBytes { message in
      importedTag.withUnsafeMutableBytes {
        fixture.keyring.authenticate(message, with: importedCapability, into: $0)
      }
    })
    XCTAssertEqual(importedTag, sourceTag)

    let insufficient = wrapped.withUnsafeBytes { wrapped in
      performSecurityServiceKeyObjectImportWrapped(
        keyring: &fixture.keyring, objects: &fixture.table,
        wrappingObjectReference: wrappingObject,
        wrappingRights: KernelKeyRights.wrap,
        wrapped: wrapped,
        kind: .filesystem, keyClass: .authentication,
        maximumTypeRights: KernelKeyRights.authenticate,
        securityResourceAuthorized: true, caller: .securityService)
    }
    XCTAssertEqual(insufficient, .failed(.insufficientRights))
    var tampered = wrapped
    tampered[3] ^= 1
    let failed = tampered.withUnsafeBytes { tampered in
      performSecurityServiceKeyObjectImportWrapped(
        keyring: &fixture.keyring, objects: &fixture.table,
        wrappingObjectReference: wrappingObject,
        wrappingRights: KernelKeyRights.wrap | KernelKeyRights.unwrap,
        wrapped: tampered,
        kind: .filesystem, keyClass: .authentication,
        maximumTypeRights: KernelKeyRights.authenticate,
        securityResourceAuthorized: true, caller: .securityService)
    }
    XCTAssertEqual(failed, .failed(.operationFailed))
    XCTAssertEqual(fixture.keyring.liveCount, liveBeforeImport + 1)
    XCTAssertEqual(fixture.table.liveCount, 2)
  }

  func testObjectLockedInstallationMintsLockedUserObjectForExactUnlock() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 3, keyringCapacity: 6))
    let wrappingBackend = try XCTUnwrap(fixture.installKey(.wrapping, seed: 0x52))
    let wrappingObject = try XCTUnwrap(fixture.table.install(
      kind: .user, backendReference: wrappingBackend,
      maximumTypeRights: KernelKeyRights.wrap | KernelKeyRights.unwrap,
      keyring: fixture.keyring))
    let sourceBackend = try XCTUnwrap(fixture.installKey(.authentication, seed: 0x61))
    var wrapped = [UInt8](
      repeating: 0, count: KernelKeyring.wrappedByteCount(.authentication))
    XCTAssertTrue(wrapped.withUnsafeMutableBytes {
      fixture.keyring.wrap(sourceBackend, under: wrappingBackend, into: $0)
    })
    XCTAssertTrue(fixture.keyring.destroy(sourceBackend))

    let outcome = wrapped.withUnsafeBytes { wrapped in
      performSecurityServiceKeyObjectLockedInstallation(
        keyring: &fixture.keyring, objects: &fixture.table,
        wrapped: wrapped, keyClass: .authentication,
        maximumTypeRights: KernelKeyRights.authenticate,
        securityResourceAuthorized: true, caller: .securityService)
    }
    let object = try XCTUnwrap(createdKeyObjectReference(outcome))
    let snapshot = try XCTUnwrap(fixture.table.snapshot(of: object, keyring: fixture.keyring))
    XCTAssertEqual(snapshot.kind, .user)
    XCTAssertEqual(snapshot.backendState, .locked)
    XCTAssertEqual(
      fixture.table.admission(
        objectReference: object, rights: KernelKeyRights.authenticate,
        use: .authenticate, keyring: fixture.keyring),
      .lockedKey)

    let missingManage = performSecurityServiceKeyObjectUnlock(
      keyring: &fixture.keyring, objects: fixture.table,
      targetObjectReference: UInt64.max,
      targetRights: KernelKeyRights.authenticate,
      manageAuthorized: false,
      wrappingObjectReference: wrappingObject,
      wrappingRights: KernelKeyRights.unwrap,
      securityResourceAuthorized: true, caller: .securityService)
    XCTAssertEqual(missingManage, .failed(.missingManageRight))
    let insufficient = performSecurityServiceKeyObjectUnlock(
      keyring: &fixture.keyring, objects: fixture.table,
      targetObjectReference: object,
      targetRights: KernelKeyRights.authenticate,
      manageAuthorized: true,
      wrappingObjectReference: wrappingObject,
      wrappingRights: KernelKeyRights.wrap,
      securityResourceAuthorized: true, caller: .securityService)
    XCTAssertEqual(insufficient, .failed(.insufficientRights))
    XCTAssertEqual(
      fixture.table.snapshot(of: object, keyring: fixture.keyring)?.backendState,
      .locked)

    let unlocked = performSecurityServiceKeyObjectUnlock(
      keyring: &fixture.keyring, objects: fixture.table,
      targetObjectReference: object,
      targetRights: KernelKeyRights.authenticate,
      manageAuthorized: true,
      wrappingObjectReference: wrappingObject,
      wrappingRights: KernelKeyRights.unwrap,
      securityResourceAuthorized: true, caller: .securityService)
    XCTAssertEqual(unlocked, .unlocked)
    XCTAssertEqual(
      fixture.table.snapshot(of: object, keyring: fixture.keyring)?.backendState,
      .ready)

    let locked = performSecurityServiceKeyObjectLock(
      keyring: &fixture.keyring, objects: fixture.table,
      targetObjectReference: object,
      targetRights: KernelKeyRights.authenticate,
      manageAuthorized: true,
      securityResourceAuthorized: true, caller: .securityService)
    XCTAssertEqual(locked, .locked)
    XCTAssertEqual(
      fixture.table.snapshot(of: object, keyring: fixture.keyring)?.backendState,
      .locked)
  }

  func testObjectWrappedExportUsesIndependentObjectRightsAndMatchesKeyringBytes() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 3, keyringCapacity: 6))
    let wrappingBackend = try XCTUnwrap(fixture.installKey(.wrapping, seed: 0x32))
    let wrappingObject = try XCTUnwrap(fixture.table.install(
      kind: .user, backendReference: wrappingBackend,
      maximumTypeRights: KernelKeyRights.wrap | KernelKeyRights.unwrap,
      keyring: fixture.keyring))
    let sourceBackend = try XCTUnwrap(fixture.installKey(.authentication, seed: 0x41))
    let sourceObject = try XCTUnwrap(fixture.table.install(
      kind: .filesystem, backendReference: sourceBackend,
      maximumTypeRights: KernelKeyRights.exportWrapped | KernelKeyRights.authenticate,
      keyring: fixture.keyring))
    var serviceWrapped = [UInt8](
      repeating: 0xee, count: KernelKeyring.wrappedByteCount(.authentication))
    var directWrapped = [UInt8](
      repeating: 0, count: KernelKeyring.wrappedByteCount(.authentication))
    XCTAssertTrue(directWrapped.withUnsafeMutableBytes {
      fixture.keyring.wrap(sourceBackend, under: wrappingBackend, into: $0)
    })

    let export = serviceWrapped.withUnsafeMutableBytes { output in
      performSecurityServiceKeyObjectExportWrapped(
        keyring: &fixture.keyring, objects: fixture.table,
        sourceObjectReference: sourceObject,
        sourceRights: KernelKeyRights.exportWrapped,
        wrappingObjectReference: wrappingObject,
        wrappingRights: KernelKeyRights.wrap,
        output: output,
        securityResourceAuthorized: true, caller: .securityService)
    }
    XCTAssertEqual(export, .exportedWrapped(byteCount: serviceWrapped.count))
    XCTAssertEqual(serviceWrapped, directWrapped)

    var refusedOutput = [UInt8](repeating: 0x55, count: serviceWrapped.count)
    let insufficient = refusedOutput.withUnsafeMutableBytes { output in
      performSecurityServiceKeyObjectExportWrapped(
        keyring: &fixture.keyring, objects: fixture.table,
        sourceObjectReference: sourceObject,
        sourceRights: 0,
        wrappingObjectReference: wrappingObject,
        wrappingRights: KernelKeyRights.wrap,
        output: output,
        securityResourceAuthorized: true, caller: .securityService)
    }
    XCTAssertEqual(insufficient, .failed(.insufficientRights))
    XCTAssertEqual(refusedOutput, [UInt8](repeating: 0x55, count: refusedOutput.count))
  }

  func testObjectLockedRewrapPreservesTargetAndMovesExactWrappingAuthority() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 5, keyringCapacity: 8))
    let currentBackend = try XCTUnwrap(fixture.installKey(.wrapping, seed: 0x52))
    let currentObject = try XCTUnwrap(fixture.table.install(
      kind: .user, backendReference: currentBackend,
      maximumTypeRights: KernelKeyRights.wrap | KernelKeyRights.unwrap,
      keyring: fixture.keyring))
    let newBackend = try XCTUnwrap(fixture.installKey(.wrapping, seed: 0x53))
    let newObject = try XCTUnwrap(fixture.table.install(
      kind: .user, backendReference: newBackend,
      maximumTypeRights: KernelKeyRights.wrap | KernelKeyRights.unwrap,
      keyring: fixture.keyring))
    let sourceBackend = try XCTUnwrap(fixture.installKey(.authentication, seed: 0x61))
    var wrapped = [UInt8](
      repeating: 0, count: KernelKeyring.wrappedByteCount(.authentication))
    XCTAssertTrue(wrapped.withUnsafeMutableBytes {
      fixture.keyring.wrap(sourceBackend, under: currentBackend, into: $0)
    })
    XCTAssertTrue(fixture.keyring.destroy(sourceBackend))
    let installed = wrapped.withUnsafeBytes { wrapped in
      performSecurityServiceKeyObjectLockedInstallation(
        keyring: &fixture.keyring, objects: &fixture.table,
        wrapped: wrapped, keyClass: .authentication,
        maximumTypeRights: KernelKeyRights.authenticate,
        securityResourceAuthorized: true, caller: .securityService)
    }
    let target = try XCTUnwrap(createdKeyObjectReference(installed))

    var replacement = [UInt8](
      repeating: 0x55, count: KernelKeyring.wrappedByteCount(.authentication))
    let insufficient = replacement.withUnsafeMutableBytes { output in
      performSecurityServiceKeyObjectRewrapLocked(
        keyring: &fixture.keyring, objects: fixture.table,
        targetObjectReference: target,
        targetRights: KernelKeyRights.authenticate,
        manageAuthorized: true,
        currentWrappingObjectReference: currentObject,
        currentWrappingRights: KernelKeyRights.unwrap,
        newWrappingObjectReference: newObject,
        newWrappingRights: KernelKeyRights.unwrap,
        output: output,
        securityResourceAuthorized: true, caller: .securityService)
    }
    XCTAssertEqual(insufficient, .failed(.insufficientRights))
    XCTAssertEqual(replacement, [UInt8](repeating: 0x55, count: replacement.count))

    let rewrapped = replacement.withUnsafeMutableBytes { output in
      performSecurityServiceKeyObjectRewrapLocked(
        keyring: &fixture.keyring, objects: fixture.table,
        targetObjectReference: target,
        targetRights: KernelKeyRights.authenticate,
        manageAuthorized: true,
        currentWrappingObjectReference: currentObject,
        currentWrappingRights: KernelKeyRights.unwrap,
        newWrappingObjectReference: newObject,
        newWrappingRights: KernelKeyRights.wrap,
        output: output,
        securityResourceAuthorized: true, caller: .securityService)
    }
    XCTAssertEqual(rewrapped, .rewrapped(byteCount: replacement.count))
    XCTAssertNotEqual(replacement, wrapped)
    XCTAssertEqual(
      fixture.table.snapshot(of: target, keyring: fixture.keyring)?.backendState,
      .locked)

    let oldUnlock = performSecurityServiceKeyObjectUnlock(
      keyring: &fixture.keyring, objects: fixture.table,
      targetObjectReference: target,
      targetRights: KernelKeyRights.authenticate,
      manageAuthorized: true,
      wrappingObjectReference: currentObject,
      wrappingRights: KernelKeyRights.unwrap,
      securityResourceAuthorized: true, caller: .securityService)
    XCTAssertEqual(oldUnlock, .failed(.operationFailed))
    XCTAssertEqual(
      fixture.table.snapshot(of: target, keyring: fixture.keyring)?.backendState,
      .locked)
    let newUnlock = performSecurityServiceKeyObjectUnlock(
      keyring: &fixture.keyring, objects: fixture.table,
      targetObjectReference: target,
      targetRights: KernelKeyRights.authenticate,
      manageAuthorized: true,
      wrappingObjectReference: newObject,
      wrappingRights: KernelKeyRights.unwrap,
      securityResourceAuthorized: true, caller: .securityService)
    XCTAssertEqual(newUnlock, .unlocked)
    XCTAssertEqual(
      fixture.table.snapshot(of: target, keyring: fixture.keyring)?.backendState,
      .ready)
  }

  func testObjectCreationCapacityAndAuthorityPreflightLeaveCustodyUnchanged() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 1, keyringCapacity: 4))
    let parentBackend = try XCTUnwrap(fixture.installKey(.derivation, seed: 0x71))
    let parentObject = try XCTUnwrap(fixture.table.install(
      kind: .hardwareRoot, backendReference: parentBackend,
      maximumTypeRights: KernelKeyRights.derive,
      keyring: fixture.keyring))
    let context: [UInt8] = [1]

    let full = context.withUnsafeBytes { context in
      performSecurityServiceKeyObjectDerivation(
        keyring: &fixture.keyring, objects: &fixture.table,
        parentObjectReference: parentObject,
        parentRights: KernelKeyRights.derive,
        context: context,
        kind: .filesystem, keyClass: .authentication,
        maximumTypeRights: KernelKeyRights.authenticate,
        securityResourceAuthorized: true, caller: .securityService)
    }
    XCTAssertEqual(full, .failed(.objectTableFull))

    let unauthorized = context.withUnsafeBytes { context in
      performSecurityServiceKeyObjectDerivation(
        keyring: &fixture.keyring, objects: &fixture.table,
        parentObjectReference: UInt64.max,
        parentRights: KernelKeyRights.derive,
        context: context,
        kind: .filesystem, keyClass: .authentication,
        maximumTypeRights: KernelKeyRights.authenticate,
        securityResourceAuthorized: true, caller: .application)
    }
    XCTAssertEqual(unauthorized, .failed(.applicationCaller))
    XCTAssertEqual(fixture.keyring.liveCount, 1)
    XCTAssertEqual(fixture.table.liveCount, 1)
  }

  func testVolumeBoundStoragePairObjectEnforcesExactMountAndRights() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 2, keyringCapacity: 3))
    let backend = try XCTUnwrap(fixture.installKey(.storagePair, seed: 0x66))
    let identity = try XCTUnwrap(FilesystemVolumeIdentity(
      partitionLow: 0x1111, partitionHigh: 0x2222,
      firstSector: 32, sectorCount: 128, keyEpoch: 7))
    let wrongIdentity = try XCTUnwrap(FilesystemVolumeIdentity(
      partitionLow: identity.partitionLow, partitionHigh: identity.partitionHigh,
      firstSector: identity.firstSector, sectorCount: identity.sectorCount, keyEpoch: 8))

    XCTAssertNil(fixture.table.install(
      kind: .filesystem, backendReference: backend,
      maximumTypeRights: KernelKeyRights.storage, keyring: fixture.keyring))
    XCTAssertNil(fixture.table.install(
      kind: .filesystem, backendReference: backend,
      maximumTypeRights: KernelKeyRights.storage | KernelKeyRights.exportWrapped,
      keyring: fixture.keyring, volumeIdentity: identity))
    XCTAssertEqual(fixture.table.liveCount, 0)

    let object = try XCTUnwrap(fixture.table.install(
      kind: .filesystem, backendReference: backend,
      maximumTypeRights: KernelKeyRights.storage, keyring: fixture.keyring,
      volumeIdentity: identity))
    let snapshot = try XCTUnwrap(fixture.table.snapshot(of: object, keyring: fixture.keyring))
    XCTAssertEqual(snapshot.keyClass, .storagePair)
    XCTAssertEqual(snapshot.volumeIdentity, identity)

    var plaintext = [UInt8](repeating: 0, count: filesystemVolumeDataUnitBytes)
    for index in 0..<plaintext.count {
      plaintext[index] = UInt8(truncatingIfNeeded: index &* 37 &+ (index >> 8))
    }
    var ciphertext = [UInt8](repeating: 0xa5, count: plaintext.count)
    var roundTrip = [UInt8](repeating: 0x5a, count: plaintext.count)
    var refusalOutput = [UInt8](repeating: 0x3c, count: plaintext.count)
    let originalRefusalOutput = refusalOutput

    func objectCrypt(
      input: inout [UInt8], output: inout [UInt8], rights: UInt64,
      mountIdentity: FilesystemVolumeIdentity, sector: UInt64, decrypt: Bool
    ) -> Bool {
      input.withUnsafeBytes { inputBytes in
        output.withUnsafeMutableBytes { outputBytes in
          fixture.table.storageCrypt(
            inputBytes, objectReference: object, rights: rights,
            keyring: fixture.keyring, mountIdentity: mountIdentity,
            partitionRelativeSector: sector, into: outputBytes, decrypt: decrypt)
        }
      }
    }

    XCTAssertFalse(objectCrypt(
      input: &plaintext, output: &refusalOutput, rights: KernelKeyRights.storage,
      mountIdentity: wrongIdentity, sector: 17, decrypt: false))
    XCTAssertFalse(objectCrypt(
      input: &plaintext, output: &refusalOutput, rights: KernelKeyRights.storage,
      mountIdentity: identity, sector: identity.sectorCount, decrypt: false))
    XCTAssertFalse(objectCrypt(
      input: &plaintext, output: &refusalOutput, rights: 0,
      mountIdentity: identity, sector: 17, decrypt: false))
    XCTAssertEqual(refusalOutput, originalRefusalOutput)

    XCTAssertTrue(objectCrypt(
      input: &plaintext, output: &ciphertext, rights: KernelKeyRights.storage,
      mountIdentity: identity, sector: 17, decrypt: false))
    XCTAssertNotEqual(ciphertext, plaintext)
    XCTAssertTrue(objectCrypt(
      input: &ciphertext, output: &roundTrip, rights: KernelKeyRights.storage,
      mountIdentity: identity, sector: 17, decrypt: true))
    XCTAssertEqual(roundTrip, plaintext)
  }


  func testFilesystemVolumeObjectDerivationBindsIdentityAndErasesCanonicalContext() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 4, keyringCapacity: 5))
    let parentBackend = try XCTUnwrap(fixture.installKey(.derivation, seed: 0x83))
    let parentObject = try XCTUnwrap(fixture.table.install(
      kind: .hardwareRoot, backendReference: parentBackend,
      maximumTypeRights: KernelKeyRights.derive,
      keyring: fixture.keyring))
    let identity = try XCTUnwrap(FilesystemVolumeIdentity(
      partitionLow: 0xabc, partitionHigh: 0xdef,
      firstSector: 512, sectorCount: 1024, keyEpoch: 12))
    let contextBytes = filesystemVolumeKeyContextByteCount()
    var contextStorage = [UInt8](repeating: 0xcc, count: contextBytes)

    let outcome = contextStorage.withUnsafeMutableBytes { context in
      performSecurityServiceFilesystemVolumeKeyObjectDerivation(
        keyring: &fixture.keyring, objects: &fixture.table,
        parentObjectReference: parentObject,
        parentRights: KernelKeyRights.derive,
        identity: identity, maximumTypeRights: KernelKeyRights.storage,
        contextStorage: context,
        securityResourceAuthorized: true, caller: .securityService)
    }
    let volumeObject = try XCTUnwrap(createdKeyObjectReference(outcome))
    let snapshot = try XCTUnwrap(fixture.table.snapshot(of: volumeObject, keyring: fixture.keyring))
    XCTAssertEqual(snapshot.kind, .filesystem)
    XCTAssertEqual(snapshot.keyClass, .storagePair)
    XCTAssertEqual(snapshot.maximumTypeRights, KernelKeyRights.storage)
    XCTAssertEqual(snapshot.volumeIdentity, identity)
    XCTAssertEqual(contextStorage, [UInt8](repeating: 0, count: contextBytes))
    XCTAssertEqual(
      fixture.table.admission(
        objectReference: volumeObject, rights: KernelKeyRights.storage,
        use: .storageXTS, keyring: fixture.keyring), .admitted)

    contextStorage = [UInt8](repeating: 0xcc, count: contextBytes)
    let exportable = contextStorage.withUnsafeMutableBytes { context in
      performSecurityServiceFilesystemVolumeKeyObjectDerivation(
        keyring: &fixture.keyring, objects: &fixture.table,
        parentObjectReference: parentObject,
        parentRights: KernelKeyRights.derive,
        identity: identity,
        maximumTypeRights: KernelKeyRights.storage | KernelKeyRights.exportWrapped,
        contextStorage: context,
        securityResourceAuthorized: true, caller: .securityService)
    }
    XCTAssertEqual(exportable, .failed(.malformedRequest))
    XCTAssertEqual(contextStorage, [UInt8](repeating: 0xcc, count: contextBytes))
    XCTAssertEqual(fixture.keyring.liveCount, 2)
    XCTAssertEqual(fixture.table.liveCount, 2)

    let filesystemParentBackend = try XCTUnwrap(fixture.installKey(.derivation, seed: 0x84))
    let filesystemParent = try XCTUnwrap(fixture.table.install(
      kind: .filesystem, backendReference: filesystemParentBackend,
      maximumTypeRights: KernelKeyRights.derive,
      keyring: fixture.keyring))
    let forbiddenParent = contextStorage.withUnsafeMutableBytes { context in
      performSecurityServiceFilesystemVolumeKeyObjectDerivation(
        keyring: &fixture.keyring, objects: &fixture.table,
        parentObjectReference: filesystemParent,
        parentRights: KernelKeyRights.derive,
        identity: identity, maximumTypeRights: KernelKeyRights.storage,
        contextStorage: context,
        securityResourceAuthorized: true, caller: .securityService)
    }
    XCTAssertEqual(forbiddenParent, .failed(.insufficientRights))
    XCTAssertEqual(fixture.keyring.liveCount, 3)
    XCTAssertEqual(fixture.table.liveCount, 3)
  }

  func testReverseBackendResolutionNamesOnlyExactLiveObjectCustody() throws {
    let fixture = try XCTUnwrap(KeyObjectTableFixture(objectCapacity: 2, keyringCapacity: 3))
    let objectBackend = try XCTUnwrap(fixture.installKey(.authentication, seed: 0x41))
    let rawBackend = try XCTUnwrap(fixture.installKey(.authentication, seed: 0x42))

    XCTAssertNil(fixture.table.objectReference(
      owningBackend: objectBackend, keyring: fixture.keyring))
    XCTAssertNil(fixture.table.objectReference(
      owningBackend: rawBackend, keyring: fixture.keyring))
    XCTAssertNil(fixture.table.objectReference(
      owningBackend: 0, keyring: fixture.keyring))
    XCTAssertNil(fixture.table.objectReference(
      owningBackend: UInt64.max, keyring: fixture.keyring))

    let object = try XCTUnwrap(fixture.table.install(
      kind: .user, backendReference: objectBackend,
      maximumTypeRights: KernelKeyRights.authenticate, keyring: fixture.keyring))
    XCTAssertEqual(fixture.table.objectReference(
      owningBackend: objectBackend, keyring: fixture.keyring), object)
    XCTAssertNil(fixture.table.objectReference(
      owningBackend: rawBackend, keyring: fixture.keyring))

    let retirement = try XCTUnwrap(fixture.table.retire(object, keyring: &fixture.keyring))
    XCTAssertTrue(retirement.complete)
    XCTAssertNil(fixture.table.objectReference(
      owningBackend: objectBackend, keyring: fixture.keyring))

    let replacementBackend = try XCTUnwrap(fixture.installKey(.authentication, seed: 0x43))
    XCTAssertNil(fixture.table.objectReference(
      owningBackend: replacementBackend, keyring: fixture.keyring))
  }

  func testReverseBackendResolutionCostDoesNotGrowWithOccupancy() throws {
    func measure(_ occupancy: Int) throws -> UInt64 {
      let fixture = try XCTUnwrap(KeyObjectTableFixture(
        objectCapacity: occupancy, keyringCapacity: occupancy))
      var backends: [UInt64] = []
      var objects: [UInt64] = []
      for index in 0..<occupancy {
        let backend = try XCTUnwrap(fixture.installKey(
          .authentication, seed: UInt8(truncatingIfNeeded: index + 1)))
        let object = try XCTUnwrap(fixture.table.install(
          kind: .user, backendReference: backend,
          maximumTypeRights: KernelKeyRights.authenticate, keyring: fixture.keyring))
        backends.append(backend)
        objects.append(object)
      }
      // Resolve owners across the whole backing-index range so the measured
      // cost is the indexed reverse lookup, never a scan-shaped artifact of
      // one favorable slot.
      var found = 0
      var best = UInt64.max
      for _ in 0..<4 {
        let start = DispatchTime.now().uptimeNanoseconds
        for index in 0..<occupancy {
          if fixture.table.objectReference(
            owningBackend: backends[index], keyring: fixture.keyring) == objects[index]
          {
            found += 1
          }
        }
        let cost = DispatchTime.now().uptimeNanoseconds - start
        if cost < best { best = cost }
      }
      XCTAssertEqual(found, 4 * occupancy)
      return best
    }

    let small = try measure(32)
    let large = try measure(1_024)
    let perResolutionSmall = small / 32
    let perResolutionLarge = large / 1_024
    XCTAssertLessThan(
      perResolutionLarge, max(perResolutionSmall * 4, 2_000),
      "reverse backend resolution must remain indexed as object occupancy grows")
  }

}
