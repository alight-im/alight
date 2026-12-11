import TarwinSecurity

// Object-first per-user credential-key custody (Tarwin.md sections 9.4,
// 25.1 and 25.7). The lower user-key plane correctly returns backend custody
// for a trusted object-creation provider, but enrollment is exactly the edge
// where a user key can escape the object model. These operations make the
// fixed key-object table part of the same service boundary: enrollment does
// not publish its record before object custody exists, and credential
// transitions resolve provenance and narrowed rights through the object
// table rather than trusting a caller-assembled backend capability.

/// One object-first per-user key custody operation.
///
/// Raw buffers are copied pinned service memory for the duration of the
/// operation, never user pointers. `rights` is the already narrowed complete
/// object-rights word supplied by trusted handle resolution. Generic bits are
/// not interpreted here; type-specific bits must be a subset of the object's
/// installed maximum. `manageAuthorized` is the object provider's evidence
/// that the target handle carries generic Manage.
public enum SecurityServiceUserKeyObjectOperation {
  /// Generate a user key of `keyClass`, stretch `credential` with a fresh
  /// service-drawn salt, write its canonical enrollment record and publish
  /// exactly one ready user-key object. `maximumTypeRights` is the object's
  /// key-operation ceiling, not one handle's narrowed rights.
  case enrollGenerated(
    keyClass: KeyringKeyClass,
    maximumTypeRights: UInt64,
    credential: UnsafeRawBufferPointer,
    iterations: UInt32,
    into: UnsafeMutableRawBufferPointer)
  /// Unlock the already installed locked user-key object with `credential`
  /// and its canonical enrollment record.
  case unlock(
    objectReference: UInt64,
    rights: UInt64,
    manageAuthorized: Bool,
    record: UnsafeRawBufferPointer,
    credential: UnsafeRawBufferPointer)
  /// Change the credential of the already installed locked user-key object,
  /// writing one replacement canonical `TUK1` record. The object identity
  /// and keyring generation are preserved and the key never becomes usable
  /// during the rotation.
  case changeCredential(
    objectReference: UInt64,
    rights: UInt64,
    manageAuthorized: Bool,
    record: UnsafeRawBufferPointer,
    currentCredential: UnsafeRawBufferPointer,
    newCredential: UnsafeRawBufferPointer,
    newIterations: UInt32,
    into: UnsafeMutableRawBufferPointer)
}

/// The successful outcome of one object-first per-user key operation, or the
/// exact failure that prevented it. Enrollment exposes only the generation-
/// checked object payload reference; the backend keyring reference remains
/// inside the table/keyring custody pair.
public enum SecurityServiceUserKeyObjectOutcome: Equatable, Sendable {
  case enrolled(objectReference: UInt64)
  case unlocked
  case changedCredential
  case failed(SecurityServiceKeyOperationFailure)
}

private func userKeyObjectFailure(
  _ failure: SecurityServiceKeyOperationFailure
) -> SecurityServiceUserKeyObjectOutcome {
  .failed(failure)
}

private enum SecurityServiceUserKeyObjectTarget {
  case resolved(KernelKeyObjectCapability)
  case failed(SecurityServiceKeyOperationFailure)
}

/// Resolve one user-key object for credential custody. Manage evidence is
/// evaluated by the caller before this lookup, so stale-object answers are
/// not existence oracles for callers without lifecycle authority. A non-user
/// object is a malformed service request rather than a cryptographic class
/// mismatch: credential custody is defined only for user provenance.
private func securityServiceUserKeyObjectTarget(
  keyring: borrowing KernelKeyring,
  objects: borrowing KernelKeyObjectTable,
  objectReference: UInt64,
  rights: UInt64
) -> SecurityServiceUserKeyObjectTarget {
  guard KernelKeyRights.rightsWordShapeValid(rights) else {
    return .failed(.malformedRights)
  }
  guard let snapshot = objects.snapshot(of: objectReference, keyring: keyring) else {
    return .failed(.noSuchKey)
  }
  guard snapshot.kind == .user else { return .failed(.malformedRequest) }
  guard
    let capability = objects.capability(
      objectReference: objectReference, rights: rights, keyring: keyring)
  else { return .failed(.rightsNotValidForClass) }
  return .resolved(capability)
}

/// Perform one copied object-first per-user key operation through the
/// security service.
///
/// The evaluation order is part of the contract. Service-resource authority
/// is proved before credential, record or object shape is interpreted.
/// Enrollment validates iteration count, exact output length, input/output
/// disjointness, maximum object rights, object capacity and peak keyring
/// capacity before consuming machine randomness. The canonical record is
/// produced in fixed service scratch, object custody is minted, and only
/// then is the infallible record copied to caller output; if the theoretically
/// impossible object-minting step fails, the backend key is destroyed and no
/// output byte exists. Unlock and credential rotation require generic Manage
/// evidence before object lookup, resolve exact user provenance and narrowed
/// rights through the object table, validate the canonical record before
/// password-stretching cost and prove temporary wrapping-key capacity before
/// randomness or stretching. Rotation draws its replacement salt only after
/// all of those proofs and keeps the target locked throughout.
///
/// Every failure writes no enrollment or replacement-record output and leaves
/// key custody unchanged. A wrong credential and a tampered record remain
/// indistinguishable `.operationFailed`. `.objectTableFull` and `.keyringFull`
/// are distinct pre-entropy capacity failures.
public func performSecurityServiceUserKeyObjectOperation(
  keyring: inout KernelKeyring,
  objects: inout KernelKeyObjectTable,
  operation: SecurityServiceUserKeyObjectOperation,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller,
  random: (UnsafeMutableRawBufferPointer) -> Bool
) -> SecurityServiceUserKeyObjectOutcome {
  if let failure = lifecycleServiceAdmissionFailure(
    admitSecurityOperation(
      .keyManagement,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return userKeyObjectFailure(failure)
  }

  switch operation {
  case .enrollGenerated(let keyClass, let maximumTypeRights, let credential, let iterations, let output):
    let recordBytes = userKeyEnrollmentByteCount(keyClass)
    guard !credential.isEmpty,
      userCredentialIterationsAdmissible(iterations),
      output.count == recordBytes,
      recordBytes <= 100,
      outputDisjoint(from: credential, into: output),
      keyring.storageIsDisjoint(from: credential),
      keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(output))
    else { return userKeyObjectFailure(.malformedRequest) }
    guard objects.installationObjectShapeValid(
      kind: .user, keyClass: keyClass,
      maximumTypeRights: maximumTypeRights)
    else { return userKeyObjectFailure(.malformedRequest) }
    guard objects.liveCount < objects.capacity else {
      return userKeyObjectFailure(.objectTableFull)
    }
    guard keyring.capacity - keyring.liveCount >= 2 else {
      return userKeyObjectFailure(.keyringFull)
    }

    var randomFailed = false
    var enrolledObject: UInt64?
    var unownedBackend: UInt64?
    var recordStorage = InlineArray<100, UInt8>(repeating: 0)
    withUnsafeMutableBytes(of: &recordStorage) { wholeRecord in
      let record = UnsafeMutableRawBufferPointer(rebasing: wholeRecord[0..<recordBytes])
      guard
        let backend = enrollGeneratedUserKey(
          as: keyClass,
          credential: credential,
          iterations: iterations,
          keyring: &keyring,
          random: { bytes in
            if random(bytes) { return true }
            randomFailed = true
            return false
          },
          into: record)
      else { return }
      guard
        let object = objects.install(
          kind: .user, backendReference: backend,
          maximumTypeRights: maximumTypeRights,
          keyring: keyring)
      else {
        unownedBackend = backend
        return
      }
      for byte in 0..<recordBytes { output[byte] = record[byte] }
      enrolledObject = object
    }
    if let backend = unownedBackend { _ = keyring.destroy(backend) }
    withUnsafeMutableBytes(of: &recordStorage) { eraseSecurityOperationBytes($0) }
    guard let objectReference = enrolledObject else {
      return userKeyObjectFailure(randomFailed ? .randomUnavailable : .operationFailed)
    }
    return .enrolled(objectReference: objectReference)

  case .unlock(let objectReference, let rights, let manageAuthorized, let record, let credential):
    guard KernelKeyRights.rightsWordShapeValid(rights) else {
      return userKeyObjectFailure(.malformedRights)
    }
    guard manageAuthorized else { return userKeyObjectFailure(.missingManageRight) }
    let resolved = securityServiceUserKeyObjectTarget(
      keyring: keyring, objects: objects,
      objectReference: objectReference, rights: rights)
    guard case .resolved(let target) = resolved else {
      guard case .failed(let failure) = resolved else {
        return userKeyObjectFailure(.operationFailed)
      }
      return userKeyObjectFailure(failure)
    }
    guard keyring.storageIsDisjoint(from: record),
      keyring.storageIsDisjoint(from: credential),
      let facts = userKeyEnrollmentFacts(record),
      keyring.keyClass(of: target.reference) == facts.keyClass
    else { return userKeyObjectFailure(.malformedRequest) }
    guard keyring.capacity - keyring.liveCount >= 1 else {
      return userKeyObjectFailure(.keyringFull)
    }
    guard unlockEnrolledUserKey(
      target.reference,
      record: record,
      credential: credential,
      keyring: &keyring)
    else { return userKeyObjectFailure(.operationFailed) }
    return .unlocked

  case .changeCredential(
    let objectReference, let rights, let manageAuthorized, let record,
    let currentCredential, let newCredential, let newIterations, let output):
    guard KernelKeyRights.rightsWordShapeValid(rights) else {
      return userKeyObjectFailure(.malformedRights)
    }
    guard manageAuthorized else { return userKeyObjectFailure(.missingManageRight) }
    let resolved = securityServiceUserKeyObjectTarget(
      keyring: keyring, objects: objects,
      objectReference: objectReference, rights: rights)
    guard case .resolved(let target) = resolved else {
      guard case .failed(let failure) = resolved else {
        return userKeyObjectFailure(.operationFailed)
      }
      return userKeyObjectFailure(failure)
    }
    guard keyring.storageIsDisjoint(from: record),
      keyring.storageIsDisjoint(from: currentCredential),
      keyring.storageIsDisjoint(from: newCredential),
      keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(output)),
      outputDisjoint(from: record, into: output),
      outputDisjoint(from: currentCredential, into: output),
      outputDisjoint(from: newCredential, into: output),
      !newCredential.isEmpty,
      userCredentialIterationsAdmissible(newIterations),
      let facts = userKeyEnrollmentFacts(record),
      keyring.keyClass(of: target.reference) == facts.keyClass,
      output.count == userKeyEnrollmentByteCount(facts.keyClass)
    else { return userKeyObjectFailure(.malformedRequest) }
    guard !keyring.usable(target.reference) else {
      return userKeyObjectFailure(.operationFailed)
    }
    guard keyring.capacity - keyring.liveCount >= 2 else {
      return userKeyObjectFailure(.keyringFull)
    }

    var saltStorage = InlineArray<16, UInt8>(repeating: 0)
    let saltReady = withUnsafeMutableBytes(of: &saltStorage) { salt in
      random(salt)
    }
    guard saltReady else {
      withUnsafeMutableBytes(of: &saltStorage) { eraseSecurityOperationBytes($0) }
      return userKeyObjectFailure(.randomUnavailable)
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
    guard changed else { return userKeyObjectFailure(.operationFailed) }
    return .changedCredential
  }
}
