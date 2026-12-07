import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

private final class KeyLifecycleFixture {
  let storage: UnsafeMutableBufferPointer<KeyringSlot>
  var keyring: KernelKeyring

  init(capacity: Int = 12) {
    storage = .allocate(capacity: capacity + 1)
    keyring = KernelKeyring(storage: storage)!
  }

  deinit { storage.deallocate() }

  func install(_ bytes: [UInt8], _ keyClass: KeyringKeyClass) -> UInt64? {
    var copy = bytes
    return copy.withUnsafeMutableBytes { keyring.install(material: $0, as: keyClass) }
  }

  func capability(_ reference: UInt64, _ typeRights: UInt64) -> KernelKeyObjectCapability {
    KernelKeyObjectCapability(reference: reference, rights: typeRights)
  }
}

private final class KeyLifecycleRandom {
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

private func runLifecycle(
  keyring: inout KernelKeyring,
  operation: SecurityServiceKeyLifecycleOperation,
  securityResourceAuthorized: Bool = true,
  caller: SecurityOperationCaller = .securityService,
  random: (UnsafeMutableRawBufferPointer) -> Bool
) -> SecurityServiceKeyLifecycleOutcome {
  performSecurityServiceKeyLifecycleOperation(
    keyring: &keyring,
    operation: operation,
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller,
    random: random)
}

private func lifecycleGeneratedReference(
  _ outcome: SecurityServiceKeyLifecycleOutcome, file: StaticString = #filePath, line: UInt = #line
) -> UInt64? {
  switch outcome {
  case .generated(let reference), .derived(let reference), .importedWrapped(let reference),
    .installedLocked(let reference):
    return reference
  default:
    XCTFail("expected key-creating lifecycle success, got \(outcome)", file: file, line: line)
    return nil
  }
}

final class KeyLifecycleServiceTests: XCTestCase {
  private let derivationBytes = [UInt8](0..<32)
  private let wrappingBytes = [UInt8](32..<64)
  private let authBytes = [UInt8](64..<96)

  func testGenerateCreatesUsableKeyAndRandomFailureLeavesNoCustody() {
    let fixture = KeyLifecycleFixture()
    let random = KeyLifecycleRandom()
    let outcome = runLifecycle(
      keyring: &fixture.keyring, operation: .generate(.authentication), random: random.fill)
    guard let key = lifecycleGeneratedReference(outcome) else { return }

    XCTAssertEqual(fixture.keyring.liveCount, 1)
    XCTAssertTrue(fixture.keyring.usable(key))
    var tag = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(
      [UInt8](repeating: 4, count: 9).withUnsafeBytes { message in
        tag.withUnsafeMutableBytes { fixture.keyring.authenticate(message, with: key, into: $0) }
      })

    let failingFixture = KeyLifecycleFixture()
    let failingRandom = KeyLifecycleRandom(failing: true)
    let failure = runLifecycle(
      keyring: &failingFixture.keyring, operation: .generate(.authentication),
      random: failingRandom.fill)
    XCTAssertEqual(failure, .failed(.randomUnavailable))
    XCTAssertEqual(failingFixture.keyring.liveCount, 0)
  }

  func testDeriveMatchesIndependentKeyringDerivationParity() {
    let serviceFixture = KeyLifecycleFixture()
    let referenceFixture = KeyLifecycleFixture()
    let serviceParent = serviceFixture.install(derivationBytes, .derivation)!
    let referenceParent = referenceFixture.install(derivationBytes, .derivation)!
    let capability = serviceFixture.capability(serviceParent, KernelKeyRights.derive)
    let context: [UInt8] = [7, 3, 1]
    let random = KeyLifecycleRandom()

    let outcome = context.withUnsafeBytes { context in
      runLifecycle(
        keyring: &serviceFixture.keyring,
        operation: .derive(parent: capability, context: context, as: .authentication),
        random: random.fill)
    }
    guard let serviceKey = lifecycleGeneratedReference(outcome) else { return }
    let referenceKey = context.withUnsafeBytes {
      referenceFixture.keyring.derive(from: referenceParent, context: $0, as: .authentication)
    }!

    let message: [UInt8] = [1, 2, 3, 4]
    var serviceTag = [UInt8](repeating: 0, count: 32)
    var referenceTag = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(
      message.withUnsafeBytes { message in
        serviceTag.withUnsafeMutableBytes {
          serviceFixture.keyring.authenticate(message, with: serviceKey, into: $0)
        }
      })
    XCTAssertTrue(
      message.withUnsafeBytes { message in
        referenceTag.withUnsafeMutableBytes {
          referenceFixture.keyring.authenticate(message, with: referenceKey, into: $0)
        }
      })
    XCTAssertEqual(serviceTag, referenceTag)
    XCTAssertEqual(random.calls, 0, "derivation consumes no machine randomness")
  }

  func testDeriveRightsFailureLeavesKeyringUnchanged() {
    let fixture = KeyLifecycleFixture()
    let parent = fixture.install(derivationBytes, .derivation)!
    let capability = fixture.capability(parent, 0)
    let live = fixture.keyring.liveCount
    let random = KeyLifecycleRandom()
    let outcome = [UInt8]([1]).withUnsafeBytes { context in
      runLifecycle(
        keyring: &fixture.keyring,
        operation: .derive(parent: capability, context: context, as: .authentication),
        random: random.fill)
    }
    XCTAssertEqual(outcome, .failed(.insufficientRights))
    XCTAssertEqual(fixture.keyring.liveCount, live)
    XCTAssertEqual(random.calls, 0)
  }

  func testWrappedExportImportRoundTripPreservesKeyBehavior() {
    let fixture = KeyLifecycleFixture()
    let wrapping = fixture.install(wrappingBytes, .wrapping)!
    let source = fixture.install(authBytes, .authentication)!
    let wrappingCapability = fixture.capability(
      wrapping, KernelKeyRights.wrap | KernelKeyRights.unwrap)
    let sourceCapability = fixture.capability(source, KernelKeyRights.exportWrapped)
    let random = KeyLifecycleRandom()
    var wrapped = [UInt8](
      repeating: 0, count: KernelKeyring.wrappedByteCount(.authentication))

    let export = wrapped.withUnsafeMutableBytes {
      runLifecycle(
        keyring: &fixture.keyring,
        operation: .exportWrapped(
          key: sourceCapability, under: wrappingCapability, into: $0),
        random: random.fill)
    }
    XCTAssertEqual(export, .exportedWrapped(byteCount: wrapped.count))
    XCTAssertNotEqual(wrapped, [UInt8](repeating: 0, count: wrapped.count))

    let importedOutcome = wrapped.withUnsafeBytes {
      runLifecycle(
        keyring: &fixture.keyring,
        operation: .importWrapped(
          wrapped: $0, under: wrappingCapability, as: .authentication),
        random: random.fill)
    }
    guard let imported = lifecycleGeneratedReference(importedOutcome) else { return }

    let message: [UInt8] = [9, 8, 7]
    var sourceTag = [UInt8](repeating: 0, count: 32)
    var importedTag = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(
      message.withUnsafeBytes { message in
        sourceTag.withUnsafeMutableBytes {
          fixture.keyring.authenticate(message, with: source, into: $0)
        }
      })
    XCTAssertTrue(
      message.withUnsafeBytes { message in
        importedTag.withUnsafeMutableBytes {
          fixture.keyring.authenticate(message, with: imported, into: $0)
        }
      })
    XCTAssertEqual(importedTag, sourceTag)
  }

  func testTamperedWrappedImportFailsWithoutNewCustody() {
    let fixture = KeyLifecycleFixture()
    let wrapping = fixture.install(wrappingBytes, .wrapping)!
    let source = fixture.install(authBytes, .authentication)!
    let wrappingCapability = fixture.capability(
      wrapping, KernelKeyRights.wrap | KernelKeyRights.unwrap)
    var wrapped = [UInt8](
      repeating: 0, count: KernelKeyring.wrappedByteCount(.authentication))
    XCTAssertTrue(
      wrapped.withUnsafeMutableBytes {
        fixture.keyring.wrap(source, under: wrapping, into: $0)
      })
    wrapped[3] ^= 1
    let live = fixture.keyring.liveCount
    let random = KeyLifecycleRandom()

    let outcome = wrapped.withUnsafeBytes {
      runLifecycle(
        keyring: &fixture.keyring,
        operation: .importWrapped(
          wrapped: $0, under: wrappingCapability, as: .authentication),
        random: random.fill)
    }
    XCTAssertEqual(outcome, .failed(.operationFailed))
    XCTAssertEqual(fixture.keyring.liveCount, live)
  }

  func testLockedInstallUnlockRelockAndDestroyPreserveExactCustody() {
    let fixture = KeyLifecycleFixture()
    let wrapping = fixture.install(wrappingBytes, .wrapping)!
    let source = fixture.install(authBytes, .authentication)!
    let wrappingCapability = fixture.capability(wrapping, KernelKeyRights.unwrap)
    var wrapped = [UInt8](
      repeating: 0, count: KernelKeyring.wrappedByteCount(.authentication))
    XCTAssertTrue(
      wrapped.withUnsafeMutableBytes {
        fixture.keyring.wrap(source, under: wrapping, into: $0)
      })
    XCTAssertTrue(fixture.keyring.destroy(source))
    let random = KeyLifecycleRandom()

    let installedOutcome = wrapped.withUnsafeBytes {
      runLifecycle(
        keyring: &fixture.keyring,
        operation: .installLocked(wrapped: $0, as: .authentication),
        random: random.fill)
    }
    guard let lockedKey = lifecycleGeneratedReference(installedOutcome) else { return }
    XCTAssertNotNil(fixture.keyring.keyClass(of: lockedKey))
    XCTAssertFalse(fixture.keyring.usable(lockedKey))

    let target = fixture.capability(lockedKey, 0)
    let unlock = runLifecycle(
      keyring: &fixture.keyring,
      operation: .unlock(target: target, manageAuthorized: true, under: wrappingCapability),
      random: random.fill)
    XCTAssertEqual(unlock, .unlocked)
    XCTAssertTrue(fixture.keyring.usable(lockedKey))

    let lock = runLifecycle(
      keyring: &fixture.keyring,
      operation: .lock(target: target, manageAuthorized: true),
      random: random.fill)
    XCTAssertEqual(lock, .locked)
    XCTAssertFalse(fixture.keyring.usable(lockedKey))
    XCTAssertNotNil(fixture.keyring.keyClass(of: lockedKey), "relock preserves object identity")

    let destroy = runLifecycle(
      keyring: &fixture.keyring,
      operation: .destroy(target: target, deleteAuthorized: true),
      random: random.fill)
    XCTAssertEqual(destroy, .destroyed)
    XCTAssertNil(fixture.keyring.keyClass(of: lockedKey))
  }

  func testStateTransitionAuthorityFailuresChangeNoCustody() {
    let fixture = KeyLifecycleFixture()
    let wrapping = fixture.install(wrappingBytes, .wrapping)!
    let source = fixture.install(authBytes, .authentication)!
    var wrapped = [UInt8](
      repeating: 0, count: KernelKeyring.wrappedByteCount(.authentication))
    XCTAssertTrue(
      wrapped.withUnsafeMutableBytes {
        fixture.keyring.wrap(source, under: wrapping, into: $0)
      })
    XCTAssertTrue(fixture.keyring.destroy(source))
    let random = KeyLifecycleRandom()
    let installedOutcome = wrapped.withUnsafeBytes {
      runLifecycle(
        keyring: &fixture.keyring,
        operation: .installLocked(wrapped: $0, as: .authentication), random: random.fill)
    }
    guard let lockedKey = lifecycleGeneratedReference(installedOutcome) else { return }
    let target = fixture.capability(lockedKey, 0)
    let wrappingCapability = fixture.capability(wrapping, KernelKeyRights.unwrap)

    let unlockWithoutManage = runLifecycle(
      keyring: &fixture.keyring,
      operation: .unlock(target: target, manageAuthorized: false, under: wrappingCapability),
      random: random.fill)
    XCTAssertEqual(unlockWithoutManage, .failed(.missingManageRight))
    XCTAssertFalse(fixture.keyring.usable(lockedKey))

    let lockWithoutManage = runLifecycle(
      keyring: &fixture.keyring,
      operation: .lock(target: target, manageAuthorized: false), random: random.fill)
    XCTAssertEqual(lockWithoutManage, .failed(.missingManageRight))
    XCTAssertNotNil(fixture.keyring.keyClass(of: lockedKey))

    let destroyWithoutDelete = runLifecycle(
      keyring: &fixture.keyring,
      operation: .destroy(target: target, deleteAuthorized: false), random: random.fill)
    XCTAssertEqual(destroyWithoutDelete, .failed(.missingDeleteRight))
    XCTAssertNotNil(fixture.keyring.keyClass(of: lockedKey))

    let malformedTarget = fixture.capability(lockedKey, UInt64(1) << 26)
    let malformed = runLifecycle(
      keyring: &fixture.keyring,
      operation: .destroy(target: malformedTarget, deleteAuthorized: false), random: random.fill)
    XCTAssertEqual(malformed, .failed(.malformedRights))
  }

  func testServiceAuthorityIsRequiredBeforeEntropyOrCustody() {
    let fixture = KeyLifecycleFixture()
    let random = KeyLifecycleRandom()

    let application = runLifecycle(
      keyring: &fixture.keyring, operation: .generate(.authentication),
      caller: .application, random: random.fill)
    XCTAssertEqual(application, .failed(.applicationCaller))
    let missingResource = runLifecycle(
      keyring: &fixture.keyring, operation: .generate(.authentication),
      securityResourceAuthorized: false, random: random.fill)
    XCTAssertEqual(missingResource, .failed(.missingSecurityResource))
    let wrongService = runLifecycle(
      keyring: &fixture.keyring, operation: .generate(.authentication),
      caller: .otherSystemService, random: random.fill)
    XCTAssertEqual(wrongService, .failed(.wrongService))
    XCTAssertEqual(random.calls, 0)
    XCTAssertEqual(fixture.keyring.liveCount, 0)
  }

  func testExportShapeAndRightsFailuresWriteNothing() {
    let fixture = KeyLifecycleFixture()
    let wrapping = fixture.install(wrappingBytes, .wrapping)!
    let source = fixture.install(authBytes, .authentication)!
    let sourceCapability = fixture.capability(source, KernelKeyRights.exportWrapped)
    let wrappingCapability = fixture.capability(wrapping, KernelKeyRights.wrap)
    let random = KeyLifecycleRandom()

    var short = [UInt8](repeating: 0x55, count: 39)
    let malformed = short.withUnsafeMutableBytes {
      runLifecycle(
        keyring: &fixture.keyring,
        operation: .exportWrapped(
          key: sourceCapability, under: wrappingCapability, into: $0),
        random: random.fill)
    }
    XCTAssertEqual(malformed, .failed(.malformedRequest))
    XCTAssertEqual(short, [UInt8](repeating: 0x55, count: short.count))

    var output = [UInt8](
      repeating: 0x55, count: KernelKeyring.wrappedByteCount(.authentication))
    let noExport = fixture.capability(source, 0)
    let sourceFailure = output.withUnsafeMutableBytes {
      runLifecycle(
        keyring: &fixture.keyring,
        operation: .exportWrapped(key: noExport, under: wrappingCapability, into: $0),
        random: random.fill)
    }
    XCTAssertEqual(sourceFailure, .failed(.insufficientRights))
    XCTAssertEqual(output, [UInt8](repeating: 0x55, count: output.count))

    let noWrap = fixture.capability(wrapping, KernelKeyRights.unwrap)
    let wrappingFailure = output.withUnsafeMutableBytes {
      runLifecycle(
        keyring: &fixture.keyring,
        operation: .exportWrapped(key: sourceCapability, under: noWrap, into: $0),
        random: random.fill)
    }
    XCTAssertEqual(wrappingFailure, .failed(.insufficientRights))
    XCTAssertEqual(output, [UInt8](repeating: 0x55, count: output.count))
  }

  func testTargetExistenceIsNotRevealedBeforeGenericLifecycleAuthority() {
    let fixture = KeyLifecycleFixture()
    let wrapping = fixture.install(wrappingBytes, .wrapping)!
    let wrappingCapability = fixture.capability(wrapping, KernelKeyRights.unwrap)
    let absent = fixture.capability(UInt64.max, 0)
    let random = KeyLifecycleRandom()

    let withoutManage = runLifecycle(
      keyring: &fixture.keyring,
      operation: .unlock(target: absent, manageAuthorized: false, under: wrappingCapability),
      random: random.fill)
    XCTAssertEqual(withoutManage, .failed(.missingManageRight))

    let withManage = runLifecycle(
      keyring: &fixture.keyring,
      operation: .unlock(target: absent, manageAuthorized: true, under: wrappingCapability),
      random: random.fill)
    XCTAssertEqual(withManage, .failed(.noSuchKey))
  }

  func testBackingOverlapIsMalformedBeforeDerivationCapabilityOrSlotUse() {
    let fixture = KeyLifecycleFixture()
    let parent = fixture.install(derivationBytes, .derivation)!
    let capability = fixture.capability(parent, KernelKeyRights.derive)
    let backing = UnsafeRawBufferPointer(
      start: UnsafeRawPointer(fixture.storage.baseAddress!), count: 1)
    let live = fixture.keyring.liveCount
    let random = KeyLifecycleRandom()

    let outcome = runLifecycle(
      keyring: &fixture.keyring,
      operation: .derive(parent: capability, context: backing, as: .authentication),
      random: random.fill)
    XCTAssertEqual(outcome, .failed(.malformedRequest))
    XCTAssertEqual(fixture.keyring.liveCount, live)
    XCTAssertEqual(random.calls, 0)
  }

  func testClassDependentExportLengthIsProvedBeforeWrappingCapabilityAdmission() {
    let fixture = KeyLifecycleFixture()
    let wrapping = fixture.install(wrappingBytes, .wrapping)!
    let storageBytes = [UInt8](0..<64)
    let storagePair = fixture.install(storageBytes, .storagePair)!
    let sourceCapability = fixture.capability(storagePair, KernelKeyRights.exportWrapped)
    let wrappingWithoutWrap = fixture.capability(wrapping, 0)
    let random = KeyLifecycleRandom()

    var shortOutput = [UInt8](
      repeating: 0x66, count: KernelKeyring.wrappedByteCount(.authentication))
    let malformed = shortOutput.withUnsafeMutableBytes {
      runLifecycle(
        keyring: &fixture.keyring,
        operation: .exportWrapped(
          key: sourceCapability, under: wrappingWithoutWrap, into: $0),
        random: random.fill)
    }
    XCTAssertEqual(malformed, .failed(.malformedRequest))
    XCTAssertEqual(shortOutput, [UInt8](repeating: 0x66, count: shortOutput.count))

    var exactOutput = [UInt8](
      repeating: 0x66, count: KernelKeyring.wrappedByteCount(.storagePair))
    let rightsFailure = exactOutput.withUnsafeMutableBytes {
      runLifecycle(
        keyring: &fixture.keyring,
        operation: .exportWrapped(
          key: sourceCapability, under: wrappingWithoutWrap, into: $0),
        random: random.fill)
    }
    XCTAssertEqual(rightsFailure, .failed(.insufficientRights))
    XCTAssertEqual(exactOutput, [UInt8](repeating: 0x66, count: exactOutput.count))
  }

  /// Generic lifecycle rewrapping composes target Manage evidence with the
  /// two independent wrapping rights. It moves the same locked object to the
  /// replacement wrapping key without consuming randomness.
  func testRewrapLockedLifecycleMovesLockedKeyUnderReplacementWrapping() {
    let fixture = KeyLifecycleFixture()
    let current = fixture.install(wrappingBytes, .wrapping)!
    let replacement = fixture.install([UInt8](96..<128), .wrapping)!
    let original = fixture.install(authBytes, .authentication)!
    var initial = [UInt8](
      repeating: 0, count: KernelKeyring.wrappedByteCount(.authentication))
    XCTAssertTrue(
      initial.withUnsafeMutableBytes {
        fixture.keyring.wrap(original, under: current, into: $0)
      })
    let target = initial.withUnsafeBytes {
      fixture.keyring.installLocked(wrapped: $0, as: .authentication)
    }!
    let random = KeyLifecycleRandom()
    var output = [UInt8](repeating: 0xd7, count: initial.count)

    let outcome = output.withUnsafeMutableBytes {
      runLifecycle(
        keyring: &fixture.keyring,
        operation: .rewrapLocked(
          target: fixture.capability(target, 0),
          manageAuthorized: true,
          from: fixture.capability(current, KernelKeyRights.unwrap),
          under: fixture.capability(replacement, KernelKeyRights.wrap),
          into: $0),
        random: random.fill)
    }
    XCTAssertEqual(outcome, .rewrapped(byteCount: initial.count))
    XCTAssertEqual(random.calls, 0)
    XCTAssertFalse(fixture.keyring.usable(target))
    XCTAssertFalse(fixture.keyring.unlock(target, under: current))
    XCTAssertTrue(fixture.keyring.unlock(target, under: replacement))
    var tag = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(
      [UInt8](repeating: 8, count: 5).withUnsafeBytes { message in
        tag.withUnsafeMutableBytes { fixture.keyring.authenticate(message, with: target, into: $0) }
      })
    var originalTag = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(
      [UInt8](repeating: 8, count: 5).withUnsafeBytes { message in
        originalTag.withUnsafeMutableBytes {
          fixture.keyring.authenticate(message, with: original, into: $0)
        }
      })
    XCTAssertEqual(tag, originalTag)
  }

  /// Both wrapping capabilities are independent authorities. Losing either
  /// the old `unwrap` or new `wrap` right is an exact write-nothing failure.
  func testRewrapLockedLifecycleRequiresBothWrappingRightsBeforeWriting() {
    let fixture = KeyLifecycleFixture()
    let current = fixture.install(wrappingBytes, .wrapping)!
    let replacement = fixture.install([UInt8](96..<128), .wrapping)!
    let original = fixture.install(authBytes, .authentication)!
    var initial = [UInt8](
      repeating: 0, count: KernelKeyring.wrappedByteCount(.authentication))
    XCTAssertTrue(
      initial.withUnsafeMutableBytes {
        fixture.keyring.wrap(original, under: current, into: $0)
      })
    let target = initial.withUnsafeBytes {
      fixture.keyring.installLocked(wrapped: $0, as: .authentication)
    }!
    let random = KeyLifecycleRandom()
    var output = [UInt8](repeating: 0x44, count: initial.count)

    for (currentRights, replacementRights) in [
      (UInt64(0), KernelKeyRights.wrap), (KernelKeyRights.unwrap, UInt64(0)),
    ] {
      let outcome = output.withUnsafeMutableBytes {
        runLifecycle(
          keyring: &fixture.keyring,
          operation: .rewrapLocked(
            target: fixture.capability(target, 0),
            manageAuthorized: true,
            from: fixture.capability(current, currentRights),
            under: fixture.capability(replacement, replacementRights),
            into: $0),
          random: random.fill)
      }
      XCTAssertEqual(outcome, .failed(.insufficientRights))
    }
    XCTAssertEqual(output, [UInt8](repeating: 0x44, count: output.count))
    XCTAssertTrue(fixture.keyring.unlock(target, under: current))
  }

  func testFullKeyringRefusesCreationBeforeEntropy() {
    let fixture = KeyLifecycleFixture(capacity: 1)
    XCTAssertNotNil(fixture.install(authBytes, .authentication))
    let random = KeyLifecycleRandom()
    let outcome = runLifecycle(
      keyring: &fixture.keyring, operation: .generate(.authentication), random: random.fill)
    XCTAssertEqual(outcome, .failed(.keyringFull))
    XCTAssertEqual(random.calls, 0)
    XCTAssertEqual(fixture.keyring.liveCount, 1)
  }
}

private func lifecycleBestOf(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
  var best = UInt64.max
  for _ in 0..<repetitions {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    let cost = DispatchTime.now().uptimeNanoseconds - start
    if cost < best { best = cost }
  }
  return best
}

final class KeyLifecycleServiceScaleTests: XCTestCase {
  /// Lifecycle admission resolves references by their generation-checked slot
  /// index. It must not walk the live keyring even when a dense keyring holds
  /// thousands of keys. The export shape and source admission are still real;
  /// the wrapping capability omits `wrap` so the repeated probe stops after the
  /// admission path instead of measuring the fixed AES wrap payload.
  func testWrappedExportAdmissionDoesNotScanLiveKeys() {
    let capacity = 2048
    let fixture = KeyLifecycleFixture(capacity: capacity)
    let wrapping = fixture.install([UInt8](32..<64), .wrapping)!
    var source: UInt64 = 0
    for index in 0..<(capacity - 1) {
      var material = [UInt8](repeating: 0, count: 32)
      material[0] = UInt8(truncatingIfNeeded: index)
      material[1] = UInt8(truncatingIfNeeded: index >> 8)
      source = fixture.install(material, .authentication) ?? 0
      XCTAssertNotEqual(source, 0)
    }
    let sourceCapability = fixture.capability(source, KernelKeyRights.exportWrapped)
    let wrappingWithoutWrap = fixture.capability(wrapping, 0)
    let random = KeyLifecycleRandom()
    var output = [UInt8](
      repeating: 0, count: KernelKeyring.wrappedByteCount(.authentication))

    let best = output.withUnsafeMutableBytes { output in
      lifecycleBestOf(3) {
        for _ in 0..<10_000 {
          let outcome = runLifecycle(
            keyring: &fixture.keyring,
            operation: .exportWrapped(
              key: sourceCapability, under: wrappingWithoutWrap, into: output),
            random: random.fill)
          XCTAssertEqual(outcome, .failed(.insufficientRights))
        }
      }
    }
    XCTAssertLessThan(best, 1_000_000_000, "10k lifecycle export admissions at 2048 live keys")
  }
}
