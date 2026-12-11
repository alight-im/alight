import TarwinSecurity

// One-shot credential-bound key use (Tarwin.md sections 25.1 and 25.7).
// The per-user lifecycle plane can enroll or unlock a key for a session, but
// most security-service uses are single operations: prove the credential,
// use the kernel key exactly once and return the key to locked custody before
// the answer leaves the service. This plane composes those transitions rather
// than letting each provider reconstruct their ordering.

/// One copied one-shot user-key operation request.
///
/// `operation` is the complete canonical key-use request. Its key capability
/// is also the custody target; there is no second target field whose mismatch
/// a provider could forget to check. `record` is the canonical `TUK1` bytes
/// for that same key and `credential` is read-only input used only to derive
/// the temporary wrapping key. `manageAuthorized` is trusted object-provider
/// evidence that the target handle carries generic Manage. All byte storage
/// is pinned service or kernel memory for the duration of the call, never
/// user memory.
public struct SecurityServiceUserKeyUseRequest {
  public let operation: SecurityServiceKeyOperationRequest
  public let manageAuthorized: Bool
  public let record: UnsafeRawBufferPointer
  public let credential: UnsafeRawBufferPointer

  public init(
    operation: SecurityServiceKeyOperationRequest,
    manageAuthorized: Bool,
    record: UnsafeRawBufferPointer,
    credential: UnsafeRawBufferPointer
  ) {
    self.operation = operation
    self.manageAuthorized = manageAuthorized
    self.record = record
    self.credential = credential
  }
}

/// Whether the credential and enrollment evidence stay isolated from every
/// byte interval the operation can write. Inputs may share memory with one
/// another because they remain read-only; they may not share output or
/// mutable cryptographic scratch, whose writes would otherwise mutate the
/// evidence after validation or while it is being used.
private func userKeyUseMemoryCanonical(
  output: UnsafeMutableRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>?,
  record: UnsafeRawBufferPointer,
  credential: UnsafeRawBufferPointer
) -> Bool {
  guard outputDisjoint(from: record, into: output),
    outputDisjoint(from: credential, into: output)
  else { return false }
  guard let work else { return true }
  return memoryMutableBufferDisjoint(work, from: record)
    && memoryMutableBufferDisjoint(work, from: credential)
}

private func userKeyUseMemoryCanonical(
  _ request: SecurityServiceUserKeyUseRequest
) -> Bool {
  userKeyUseMemoryCanonical(
    output: request.operation.output,
    work: request.operation.work,
    record: request.record,
    credential: request.credential)
}

/// Perform one cryptographic key operation behind one credential proof and
/// return the user key to locked custody before answering.
///
/// The evaluation order is part of the security contract. Security-service
/// authority comes first. Target-rights shape and generic Manage evidence are
/// then checked before target lookup, so the plane cannot be used as a key
/// existence oracle. The complete enrollment record, target class match,
/// byte isolation and the copied key operation's canonical shape are proved
/// next, followed by the exact operation type right. Capability admission is
/// evaluated while the key is still locked: `.lockedKey` is the one admitted
/// state for this plane, while an already unlocked key is `.operationFailed`
/// because a one-shot credential operation starts only from locked custody.
/// Only after those proofs does the service prove that one temporary
/// credential-key slot exists and pay the record's password-stretching cost.
///
/// A wrong credential and a tampered enrollment record remain the same
/// cryptographic failure and produce no output. After a successful unlock the
/// ordinary security-service operation plane is entered at most once, so its
/// capability, isolation, entropy-ordering and write-nothing rules are not
/// duplicated here. The target is locked again on every path after unlock.
/// If that custody transition cannot be proved, the key is destroyed, any
/// produced output is erased and the operation fails: a result accompanied
/// by uncertain clear-key custody is never a successful security-service
/// answer. Machine randomness is consumed only by the inner operation itself;
/// credential stretching and locking consume none.
public func performSecurityServiceUserKeyUseOperation(
  keyring: inout KernelKeyring,
  request: SecurityServiceUserKeyUseRequest,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller,
  random: (UnsafeMutableRawBufferPointer) -> Bool
) -> SecurityServiceKeyOperationFailure? {
  if let failure = securityOperationServiceAdmissionFailure(
    admitSecurityOperation(
      securityOperationServiceClass(request.operation.operation),
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return failure
  }

  let target = request.operation.key
  guard KernelKeyRights.rightsWordShapeValid(target.rights) else {
    return .malformedRights
  }
  guard request.manageAuthorized else { return .missingManageRight }
  guard let keyClass = keyring.keyClass(of: target.reference) else {
    return .noSuchKey
  }
  guard KernelKeyRights.typeRightsValid(target.rights, for: keyClass) else {
    return .rightsNotValidForClass
  }
  guard keyring.storageIsDisjoint(from: request.record),
    keyring.storageIsDisjoint(from: request.credential),
    let facts = userKeyEnrollmentFacts(request.record),
    facts.keyClass == keyClass,
    userKeyUseMemoryCanonical(request),
    securityOperationCanonicalShape(request.operation, keyring: keyring)
  else { return .malformedRequest }

  let preflight = kernelKeyUseAdmission(
    keyring: keyring, capability: target,
    use: securityOperationUse(request.operation.operation))
  switch preflight {
  case .lockedKey:
    break
  case .admitted:
    // A one-shot credential operation has no credential transition to prove
    // for a key another session already unlocked. Use the ordinary key
    // operation plane for that state instead of silently changing its
    // custody or skipping the credential proof.
    return .operationFailed
  case .malformedRights, .noSuchKey, .wrongKeyClass, .rightsNotValidForClass,
    .insufficientRights:
    if let failure = securityOperationAdmissionFailure(preflight) {
      return failure
    }
  }

  guard keyring.capacity - keyring.liveCount >= 1 else { return .keyringFull }
  guard unlockEnrolledUserKey(
    target.reference,
    record: request.record,
    credential: request.credential,
    keyring: &keyring)
  else { return .operationFailed }

  let operationFailure = performSecurityServiceKeyOperation(
    keyring: keyring,
    request: request.operation,
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller,
    random: random)
  let locked = keyring.lock(target.reference)
  guard locked else {
    _ = keyring.destroy(target.reference)
    eraseSecurityOperationBytes(request.operation.output)
    return .operationFailed
  }
  return operationFailure
}

/// One copied one-shot user-key operation request named by fixed key-object
/// custody rather than by a caller-assembled backend capability.
///
/// `objectReference` is the generation-checked payload reference trusted
/// handle resolution stored in the object layer, and `rights` is that
/// handle's already narrowed complete object-rights word. The operation's
/// target and custody target are therefore the same object by construction.
/// `manageAuthorized` is trusted object-provider evidence that the target
/// handle carries generic Manage. All byte storage is pinned service or
/// kernel memory for the duration of the call, never user memory.
public struct SecurityServiceUserKeyObjectUseRequest {
  public let objectReference: UInt64
  public let rights: UInt64
  public let operation: SecurityServiceKeyOperation
  public let input: UnsafeRawBufferPointer
  public let context: UnsafeRawBufferPointer
  public let output: UnsafeMutableRawBufferPointer
  public let work: UnsafeMutableBufferPointer<Int32>?
  public let manageAuthorized: Bool
  public let record: UnsafeRawBufferPointer
  public let credential: UnsafeRawBufferPointer

  public init(
    objectReference: UInt64,
    rights: UInt64,
    operation: SecurityServiceKeyOperation,
    input: UnsafeRawBufferPointer,
    context: UnsafeRawBufferPointer,
    output: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>? = nil,
    manageAuthorized: Bool,
    record: UnsafeRawBufferPointer,
    credential: UnsafeRawBufferPointer
  ) {
    self.objectReference = objectReference
    self.rights = rights
    self.operation = operation
    self.input = input
    self.context = context
    self.output = output
    self.work = work
    self.manageAuthorized = manageAuthorized
    self.record = record
    self.credential = credential
  }
}

/// Perform one cryptographic operation behind one credential proof using
/// fixed key-object custody, then return the object to locked custody before
/// answering.
///
/// This is the object-first form of one-shot per-user key use. Service
/// authority is proved first, target-rights shape and generic Manage evidence
/// precede object lookup, and every memory-shape fact that does not depend on
/// keyring contents is validated before the object reference can act as an
/// existence oracle. The object table then proves generation, user
/// provenance, reverse backend ownership and the narrowed rights ceiling.
/// Capability admission runs while the backend is still locked: `.lockedKey`
/// is the only admitted starting state, while an already unlocked key is an
/// operation failure rather than permission to skip the credential proof.
///
/// The lower credential primitive creates and destroys only the temporary
/// wrapping key. After unlock the ordinary security-service operation plane
/// runs at most once with the object-resolved capability, so its canonical
/// shape, memory isolation, entropy ordering and write-nothing behaviour are
/// not duplicated. Relocking goes through the same object table. If that
/// custody transition cannot be proved the whole object is retired through
/// its canonical destruction path, any produced output is erased and the
/// operation fails; no result may escape with uncertain clear-key custody.
public func performSecurityServiceUserKeyObjectUseOperation(
  keyring: inout KernelKeyring,
  objects: inout KernelKeyObjectTable,
  request: SecurityServiceUserKeyObjectUseRequest,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller,
  random: (UnsafeMutableRawBufferPointer) -> Bool
) -> SecurityServiceKeyOperationFailure? {
  if let failure = securityOperationServiceAdmissionFailure(
    admitSecurityOperation(
      securityOperationServiceClass(request.operation),
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return failure
  }

  guard KernelKeyRights.rightsWordShapeValid(request.rights) else {
    return .malformedRights
  }
  guard request.manageAuthorized else { return .missingManageRight }
  guard keyring.storageIsDisjoint(from: request.record),
    keyring.storageIsDisjoint(from: request.credential),
    let facts = userKeyEnrollmentFacts(request.record),
    userKeyUseMemoryCanonical(
      output: request.output,
      work: request.work,
      record: request.record,
      credential: request.credential),
    securityOperationCanonicalShape(
      operation: request.operation,
      input: request.input,
      context: request.context,
      output: request.output,
      work: request.work,
      keyring: keyring)
  else { return .malformedRequest }

  guard let snapshot = objects.snapshot(
    of: request.objectReference, keyring: keyring)
  else { return .noSuchKey }
  guard snapshot.kind == .user, facts.keyClass == snapshot.keyClass else {
    return .malformedRequest
  }

  let preflight = objects.admission(
    objectReference: request.objectReference,
    rights: request.rights,
    use: securityOperationUse(request.operation),
    keyring: keyring)
  switch preflight {
  case .lockedKey:
    break
  case .admitted:
    // One-shot credential use is defined only as a transition from locked
    // custody. It neither skips the credential proof nor silently relocks a
    // key another session may be using.
    return .operationFailed
  case .malformedRights, .noSuchKey, .wrongKeyClass, .rightsNotValidForClass,
    .insufficientRights:
    if let failure = securityOperationAdmissionFailure(preflight) {
      return failure
    }
  }

  guard let target = objects.capability(
    objectReference: request.objectReference,
    rights: request.rights,
    keyring: keyring)
  else { return .operationFailed }
  guard keyring.capacity - keyring.liveCount >= 1 else { return .keyringFull }
  guard unlockEnrolledUserKey(
    target.reference,
    record: request.record,
    credential: request.credential,
    keyring: &keyring)
  else { return .operationFailed }

  let keyOperation = SecurityServiceKeyOperationRequest(
    operation: request.operation,
    key: target,
    input: request.input,
    context: request.context,
    output: request.output,
    work: request.work)
  let operationFailure = performSecurityServiceKeyOperation(
    keyring: keyring,
    request: keyOperation,
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller,
    random: random)
  let locked = objects.lockUserObject(request.objectReference, keyring: &keyring)
  guard locked else {
    _ = objects.retire(request.objectReference, keyring: &keyring)
    eraseSecurityOperationBytes(request.output)
    return .operationFailed
  }
  return operationFailure
}
