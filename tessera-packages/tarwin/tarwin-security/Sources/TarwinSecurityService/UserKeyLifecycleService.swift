import TarwinSecurity

// The security service's per-user credential-key plane (Tarwin.md sections
// 25.1 and 25.7). Enrollment and credential unlock are lifecycle custody
// operations rather than cryptographic results: they move a key between
// machine-random generation, canonical at-rest wrapped form, locked keyring
// custody and unlocked keyring custody. Keeping that vocabulary separate
// from the generic wrapping-key lifecycle prevents a client or provider
// from treating a password-derived temporary key as persistent keyring
// authority.

/// One per-user key custody operation.
///
/// Raw buffers are copied pinned service memory for the duration of the
/// operation, never user pointers. `credential` is read-only input and is
/// never retained. `record` is the canonical `TUK1` bytes previously
/// produced by enrollment. The enrollment output is exactly one canonical
/// record, so a successful result can be stored without a second length
/// negotiation.
public enum SecurityServiceUserKeyOperation {
  /// Generate a user key of `keyClass`, stretch `credential` with a fresh
  /// service-drawn salt, write its canonical enrollment record and leave the
  /// enrolled object unlocked for immediate first use. The operation needs
  /// two free non-sacrificial keyring slots at its peak: the generated key
  /// and the temporary credential wrapping key. Both temporary copies are
  /// destroyed inside the enrollment composition.
  case enrollGenerated(
    keyClass: KeyringKeyClass,
    credential: UnsafeRawBufferPointer,
    iterations: UInt32,
    into: UnsafeMutableRawBufferPointer)
  /// Unlock the already installed locked key `target` with `credential` and
  /// its canonical enrollment record. `manageAuthorized` is the object
  /// provider's evidence that the target handle carries generic Manage.
  case unlock(
    target: KernelKeyObjectCapability,
    manageAuthorized: Bool,
    record: UnsafeRawBufferPointer,
    credential: UnsafeRawBufferPointer)
  /// Change the credential of the already installed locked key `target` from
  /// the credential proved by `record` and `currentCredential` to
  /// `newCredential`, writing one replacement canonical `TUK1` record. The
  /// service draws the replacement salt inside the operation after shape and
  /// capacity admission; the target is atomically rewrapped while remaining
  /// locked and is never made usable for cryptographic operations.
  /// `manageAuthorized` is the provider's generic Manage evidence and the new
  /// iteration count is independently validated before any stretching cost.
  case changeCredential(
    target: KernelKeyObjectCapability,
    manageAuthorized: Bool,
    record: UnsafeRawBufferPointer,
    currentCredential: UnsafeRawBufferPointer,
    newCredential: UnsafeRawBufferPointer,
    newIterations: UInt32,
    into: UnsafeMutableRawBufferPointer)
}

/// The successful outcome of one per-user key custody operation, or the
/// exact failure that prevented it. Enrollment returns backend custody for
/// the trusted object-creation provider, never a client-visible authority
/// integer. Unlock returns no bytes.
public enum SecurityServiceUserKeyOutcome: Equatable, Sendable {
  case enrolled(reference: UInt64)
  case unlocked
  case changedCredential
  case failed(SecurityServiceKeyOperationFailure)
}

private func userKeyFailure(
  _ failure: SecurityServiceKeyOperationFailure
) -> SecurityServiceUserKeyOutcome {
  .failed(failure)
}

private func userKeyServiceAdmissionFailure(
  _ admission: SecurityOperationAdmission
) -> SecurityServiceKeyOperationFailure? {
  switch admission {
  case .admitted: return nil
  case .applicationCaller: return .applicationCaller
  case .missingSecurityResource: return .missingSecurityResource
  case .wrongService: return .wrongService
  }
}

private func userKeyTargetShapeFailure(
  _ target: KernelKeyObjectCapability
) -> SecurityServiceKeyOperationFailure? {
  KernelKeyRights.rightsWordShapeValid(target.rights) ? nil : .malformedRights
}

private func userKeyTargetKeyFailure(
  keyring: borrowing KernelKeyring,
  target: KernelKeyObjectCapability
) -> SecurityServiceKeyOperationFailure? {
  guard let keyClass = keyring.keyClass(of: target.reference) else {
    return .noSuchKey
  }
  guard KernelKeyRights.typeRightsValid(target.rights, for: keyClass) else {
    return .rightsNotValidForClass
  }
  return nil
}

private func userKeyInputIsolated(
  keyring: borrowing KernelKeyring,
  _ bytes: UnsafeRawBufferPointer
) -> Bool {
  keyring.storageIsDisjoint(from: bytes)
}

private func userKeyOutputIsolated(
  keyring: borrowing KernelKeyring,
  _ output: UnsafeMutableRawBufferPointer
) -> Bool {
  keyring.storageIsDisjoint(
    from: UnsafeRawBufferPointer(start: output.baseAddress, count: output.count))
}

private func userKeyFreeSlots(keyring: borrowing KernelKeyring) -> Int {
  keyring.capacity - keyring.liveCount
}

/// Perform one copied per-user key operation through the security service.
///
/// The evaluation order is part of the contract. Service-resource authority
/// is proved before credential or record shape is interpreted. Enrollment
/// validates iteration count, exact output length, input/output disjointness
/// and peak keyring capacity before consuming machine randomness; its fresh
/// salt and key bytes are drawn only inside the service. Unlock validates
/// target-rights shape, demands generic Manage evidence before target
/// lookup, validates the target's existence and class-valid type rights,
/// validates the complete `TUK1` record and proves one temporary wrapping
/// slot exists before password-stretching cost begins. Rotation repeats the
/// same authority, target, canonical-record and capacity ordering, validates
/// the replacement credential and iteration count independently, refuses an
/// already unlocked key and only then draws the replacement record's salt.
/// Both temporary credential keys are destroyed on every rotation path. A
/// malformed record therefore costs nothing, while a wrong credential and a
/// tampered record remain indistinguishable cryptographic failure.
///
/// Every failure writes no enrollment output and leaves key custody
/// unchanged. `.keyringFull` is distinct and is reported before entropy or
/// credential stretching is consumed. The operation records no request
/// history: cost is independent of prior enrollment, unlock or rotation
/// traffic.
public func performSecurityServiceUserKeyOperation(
  keyring: inout KernelKeyring,
  operation: SecurityServiceUserKeyOperation,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller,
  random: (UnsafeMutableRawBufferPointer) -> Bool
) -> SecurityServiceUserKeyOutcome {
  if let failure = userKeyServiceAdmissionFailure(
    admitSecurityOperation(
      .keyManagement,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return userKeyFailure(failure)
  }

  switch operation {
  case .enrollGenerated(let keyClass, let credential, let iterations, let output):
    let recordBytes = userKeyEnrollmentByteCount(keyClass)
    guard !credential.isEmpty,
      userCredentialIterationsAdmissible(iterations),
      output.count == recordBytes,
      outputDisjoint(from: credential, into: output),
      userKeyInputIsolated(keyring: keyring, credential),
      userKeyOutputIsolated(keyring: keyring, output)
    else { return userKeyFailure(.malformedRequest) }
    guard userKeyFreeSlots(keyring: keyring) >= 2 else {
      return userKeyFailure(.keyringFull)
    }

    var randomFailed = false
    let reference = enrollGeneratedUserKey(
      as: keyClass,
      credential: credential,
      iterations: iterations,
      keyring: &keyring,
      random: { bytes in
        if random(bytes) { return true }
        randomFailed = true
        return false
      },
      into: output)
    guard let reference else {
      return userKeyFailure(randomFailed ? .randomUnavailable : .operationFailed)
    }
    return .enrolled(reference: reference)

  case .unlock(let target, let manageAuthorized, let record, let credential):
    if let failure = userKeyTargetShapeFailure(target) {
      return userKeyFailure(failure)
    }
    guard manageAuthorized else { return userKeyFailure(.missingManageRight) }
    if let failure = userKeyTargetKeyFailure(keyring: keyring, target: target) {
      return userKeyFailure(failure)
    }
    guard userKeyInputIsolated(keyring: keyring, record),
      userKeyInputIsolated(keyring: keyring, credential),
      let facts = userKeyEnrollmentFacts(record),
      keyring.keyClass(of: target.reference) == facts.keyClass
    else { return userKeyFailure(.malformedRequest) }
    guard userKeyFreeSlots(keyring: keyring) >= 1 else {
      return userKeyFailure(.keyringFull)
    }
    guard unlockEnrolledUserKey(
      target.reference,
      record: record,
      credential: credential,
      keyring: &keyring)
    else { return userKeyFailure(.operationFailed) }
    return .unlocked

  case .changeCredential(
    let target, let manageAuthorized, let record, let currentCredential,
    let newCredential, let newIterations, let output):
    if let failure = userKeyTargetShapeFailure(target) {
      return userKeyFailure(failure)
    }
    guard manageAuthorized else { return userKeyFailure(.missingManageRight) }
    if let failure = userKeyTargetKeyFailure(keyring: keyring, target: target) {
      return userKeyFailure(failure)
    }
    guard userKeyInputIsolated(keyring: keyring, record),
      userKeyInputIsolated(keyring: keyring, currentCredential),
      userKeyInputIsolated(keyring: keyring, newCredential),
      userKeyOutputIsolated(keyring: keyring, output),
      outputDisjoint(from: record, into: output),
      outputDisjoint(from: currentCredential, into: output),
      outputDisjoint(from: newCredential, into: output),
      !newCredential.isEmpty,
      userCredentialIterationsAdmissible(newIterations),
      let facts = userKeyEnrollmentFacts(record),
      keyring.keyClass(of: target.reference) == facts.keyClass,
      output.count == userKeyEnrollmentByteCount(facts.keyClass)
    else { return userKeyFailure(.malformedRequest) }
    guard !keyring.usable(target.reference) else {
      return userKeyFailure(.operationFailed)
    }
    guard userKeyFreeSlots(keyring: keyring) >= 2 else {
      return userKeyFailure(.keyringFull)
    }

    var saltStorage = InlineArray<16, UInt8>(repeating: 0)
    let saltReady = withUnsafeMutableBytes(of: &saltStorage) { salt in
      random(salt)
    }
    guard saltReady else {
      withUnsafeMutableBytes(of: &saltStorage) { eraseSecurityOperationBytes($0) }
      return userKeyFailure(.randomUnavailable)
    }
    let changed = withUnsafeBytes(of: &saltStorage) { salt in
      rewrapEnrolledUserKey(
        target.reference,
        currentRecord: record,
        currentCredential: currentCredential,
        newCredential: newCredential,
        newSalt: salt,
        newIterations: newIterations,
        keyring: &keyring,
        into: output)
    }
    withUnsafeMutableBytes(of: &saltStorage) { eraseSecurityOperationBytes($0) }
    guard changed else { return userKeyFailure(.operationFailed) }
    return .changedCredential
  }
}
