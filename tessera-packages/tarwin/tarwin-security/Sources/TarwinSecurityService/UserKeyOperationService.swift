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
  _ request: SecurityServiceUserKeyUseRequest
) -> Bool {
  guard outputDisjoint(from: request.record, into: request.operation.output),
    outputDisjoint(from: request.credential, into: request.operation.output)
  else { return false }
  guard let work = request.operation.work else { return true }
  return memoryMutableBufferDisjoint(work, from: request.record)
    && memoryMutableBufferDisjoint(work, from: request.credential)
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
