import TarwinSecurity

// The security service's key lifecycle custody plane (Tarwin.md sections 9.4,
// 25.1 and 25.7). Key bytes enter, move and leave keyring custody only as
// generation inside a slot, derivation inside a slot, AES-wrapped ciphertext,
// or erasure. The object layer owns handles and generic rights; this boundary
// owns the exact order in which service authority, canonical shape, key
// capability, capacity, entropy and keyring mutation are evaluated.

/// One lifecycle operation on kernel key custody.
///
/// These operations are deliberately separate from
/// `SecurityServiceKeyOperation`: they change which key objects exist or
/// whether clear bytes are present, rather than producing a cryptographic
/// result directly from an already live key. References returned here are
/// backend custody for the trusted object-creation provider. That provider
/// must mint exactly one key object for each returned reference or destroy
/// the reference; a reference must never become a client-visible integer
/// capability by itself.
public enum SecurityServiceKeyLifecycleOperation {
  /// Generate a key of this class directly inside keyring storage.
  case generate(KeyringKeyClass)
  /// Derive a key of this class from a parent capability carrying
  /// `KernelKeyRights.derive`.
  case derive(
    parent: KernelKeyObjectCapability, context: UnsafeRawBufferPointer,
    as: KeyringKeyClass)
  /// Export a ready key in AES-wrapped form. The source capability carries
  /// `exportWrapped` and the wrapping-key capability carries `wrap`.
  case exportWrapped(
    key: KernelKeyObjectCapability, under: KernelKeyObjectCapability,
    into: UnsafeMutableRawBufferPointer)
  /// Import wrapped bytes as a new ready key using a wrapping-key capability
  /// carrying `unwrap`.
  case importWrapped(
    wrapped: UnsafeRawBufferPointer, under: KernelKeyObjectCapability,
    as: KeyringKeyClass)
  /// Install wrapped bytes as locked custody. No operation can use the key
  /// until a later exact unlock proves the wrapping authority.
  case installLocked(wrapped: UnsafeRawBufferPointer, as: KeyringKeyClass)
  /// Unlock an installed locked key. `manageAuthorized` is the provider's
  /// evidence that the target handle carries the object layer's generic
  /// Manage right; the wrapping capability must carry `unwrap`.
  case unlock(
    target: KernelKeyObjectCapability, manageAuthorized: Bool,
    under: KernelKeyObjectCapability)
  /// Return a lockable key to wrapped-only custody. `manageAuthorized` is
  /// the provider's generic Manage evidence for the target handle.
  case lock(target: KernelKeyObjectCapability, manageAuthorized: Bool)
  /// Atomically replace the wrapping of a locked target while it remains
  /// locked. `manageAuthorized` is generic Manage evidence for the target;
  /// the current wrapping capability must carry `unwrap` and the replacement
  /// wrapping capability must carry `wrap`. The output receives exactly the
  /// replacement wrapped bytes and may become the target's new at-rest form.
  case rewrapLocked(
    target: KernelKeyObjectCapability, manageAuthorized: Bool,
    from: KernelKeyObjectCapability, under: KernelKeyObjectCapability,
    into: UnsafeMutableRawBufferPointer)
  /// Erase clear and wrapped backend bytes and retire the backend generation.
  /// `deleteAuthorized` is the provider's generic Delete evidence.
  case destroy(target: KernelKeyObjectCapability, deleteAuthorized: Bool)
}

/// The successful outcome of one lifecycle operation, or the exact failure
/// that prevented it. Creation outcomes carry the new backend reference for
/// the trusted object-creation provider; state-transition outcomes carry no
/// key material or reusable authority.
public enum SecurityServiceKeyLifecycleOutcome: Equatable, Sendable {
  case generated(reference: UInt64)
  case derived(reference: UInt64)
  case exportedWrapped(byteCount: Int)
  case importedWrapped(reference: UInt64)
  case installedLocked(reference: UInt64)
  case unlocked
  case locked
  case rewrapped(byteCount: Int)
  case destroyed
  case failed(SecurityServiceKeyOperationFailure)
}

private func lifecycleFailure(
  _ failure: SecurityServiceKeyOperationFailure
) -> SecurityServiceKeyLifecycleOutcome {
  .failed(failure)
}

private func lifecycleCapabilityFailure(
  _ admission: KernelKeyUseAdmission
) -> SecurityServiceKeyOperationFailure? {
  switch admission {
  case .admitted: return nil
  case .malformedRights: return .malformedRights
  case .noSuchKey: return .noSuchKey
  case .wrongKeyClass: return .wrongKeyClass
  case .rightsNotValidForClass: return .rightsNotValidForClass
  case .insufficientRights: return .insufficientRights
  case .lockedKey: return .lockedKey
  }
}

private func lifecycleServiceAdmissionFailure(
  _ admission: SecurityOperationAdmission
) -> SecurityServiceKeyOperationFailure? {
  switch admission {
  case .admitted: return nil
  case .applicationCaller: return .applicationCaller
  case .missingSecurityResource: return .missingSecurityResource
  case .wrongService: return .wrongService
  }
}

private func lifecycleCapabilityAdmission(
  keyring: borrowing KernelKeyring,
  capability: KernelKeyObjectCapability,
  use: KernelKeyUse
) -> SecurityServiceKeyOperationFailure? {
  lifecycleCapabilityFailure(
    kernelKeyUseAdmission(keyring: keyring, capability: capability, use: use))
}

/// Validate the part of target object evidence that requires no keyring
/// lookup. Generic Manage/Delete evidence must be presented before the
/// keyring lookup so a caller without lifecycle authority cannot use the
/// answer as an existence oracle.
private func lifecycleTargetShapeFailure(
  target: KernelKeyObjectCapability
) -> SecurityServiceKeyOperationFailure? {
  KernelKeyRights.rightsWordShapeValid(target.rights) ? nil : .malformedRights
}

/// Validate target existence and class-valid type rights after generic
/// lifecycle evidence has already been presented. No type-specific use bit
/// is itself lifecycle authority.
private func lifecycleTargetKeyFailure(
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

private func lifecycleCapacityFailure(
  keyring: borrowing KernelKeyring
) -> SecurityServiceKeyOperationFailure? {
  keyring.liveCount >= keyring.capacity ? .keyringFull : nil
}

private func lifecycleInputShapeValid(
  keyring: borrowing KernelKeyring,
  bytes: UnsafeRawBufferPointer
) -> Bool {
  keyring.storageIsDisjoint(from: bytes)
}

private func lifecycleOutputShapeValid(
  keyring: borrowing KernelKeyring,
  output: UnsafeMutableRawBufferPointer
) -> Bool {
  keyring.storageIsDisjoint(
    from: UnsafeRawBufferPointer(start: output.baseAddress, count: output.count))
}

/// Perform one copied key lifecycle operation through the security service.
///
/// The order is part of the security contract. Trusted provider evidence
/// first proves that the direct caller is the security service holding the
/// boot-created Security resource. Input, output and target-rights shape that
/// does not depend on keyring contents is then validated. For a target state
/// transition, generic Manage/Delete evidence is required before the target
/// keyring lookup so the answer cannot be an existence oracle for a caller
/// without lifecycle authority. Exact type capabilities are revalidated for
/// derivation, wrapping, unwrapping, locked rewrapping and export use,
/// keyring capacity is proved before creation, and only then does the
/// service consume randomness or mutate keyring state. Locked rewrapping
/// requires target Manage evidence plus independent old-`unwrap` and
/// new-`wrap` authority; it mutates only locked custody and never makes the
/// target usable. Export and rewrap output length are class-dependent shape
/// facts: they are validated immediately after target existence or source
/// capability admission and before the wrapping capability or output is
/// consumed.
///
/// Every failure leaves key custody unchanged and writes no caller-visible
/// output byte. Cryptographic unwrap failure and wrong-credential unlock are
/// both `.operationFailed`, matching the keyring's rule that wrong bytes and
/// wrong authority are indistinguishable at the cryptographic boundary.
/// `.keyringFull` is reported before generation randomness is requested.
public func performSecurityServiceKeyLifecycleOperation(
  keyring: inout KernelKeyring,
  operation: SecurityServiceKeyLifecycleOperation,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller,
  random: (UnsafeMutableRawBufferPointer) -> Bool
) -> SecurityServiceKeyLifecycleOutcome {
  if let failure = lifecycleServiceAdmissionFailure(
    admitSecurityOperation(
      .keyManagement,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return lifecycleFailure(failure)
  }

  switch operation {
  case .generate(let keyClass):
    if let failure = lifecycleCapacityFailure(keyring: keyring) {
      return lifecycleFailure(failure)
    }
    var randomUnavailable = false
    let reference = keyring.generate(as: keyClass) { bytes in
      if random(bytes) { return true }
      randomUnavailable = true
      return false
    }
    guard let reference else {
      return lifecycleFailure(randomUnavailable ? .randomUnavailable : .operationFailed)
    }
    return .generated(reference: reference)

  case .derive(let parent, let context, let keyClass):
    guard lifecycleInputShapeValid(keyring: keyring, bytes: context) else {
      return lifecycleFailure(.malformedRequest)
    }
    if let failure = lifecycleCapabilityAdmission(
      keyring: keyring, capability: parent, use: .derive)
    {
      return lifecycleFailure(failure)
    }
    if let failure = lifecycleCapacityFailure(keyring: keyring) {
      return lifecycleFailure(failure)
    }
    guard let reference = keyring.derive(from: parent, context: context, as: keyClass)
    else { return lifecycleFailure(.operationFailed) }
    return .derived(reference: reference)

  case .exportWrapped(let key, let wrappingKey, let output):
    guard lifecycleOutputShapeValid(keyring: keyring, output: output)
    else { return lifecycleFailure(.malformedRequest) }
    if let failure = lifecycleCapabilityAdmission(
      keyring: keyring, capability: key, use: .exportWrapped)
    {
      return lifecycleFailure(failure)
    }
    guard let keyClass = keyring.keyClass(of: key.reference),
      output.count == KernelKeyring.wrappedByteCount(keyClass)
    else { return lifecycleFailure(.malformedRequest) }
    if let failure = lifecycleCapabilityAdmission(
      keyring: keyring, capability: wrappingKey, use: .wrap)
    {
      return lifecycleFailure(failure)
    }
    guard keyring.wrap(key, under: wrappingKey, into: output) else {
      return lifecycleFailure(.operationFailed)
    }
    return .exportedWrapped(byteCount: output.count)

  case .importWrapped(let wrapped, let wrappingKey, let keyClass):
    guard wrapped.count == KernelKeyring.wrappedByteCount(keyClass),
      lifecycleInputShapeValid(keyring: keyring, bytes: wrapped)
    else { return lifecycleFailure(.malformedRequest) }
    if let failure = lifecycleCapabilityAdmission(
      keyring: keyring, capability: wrappingKey, use: .unwrap)
    {
      return lifecycleFailure(failure)
    }
    if let failure = lifecycleCapacityFailure(keyring: keyring) {
      return lifecycleFailure(failure)
    }
    guard let reference = keyring.unwrap(wrapped, under: wrappingKey, as: keyClass)
    else { return lifecycleFailure(.operationFailed) }
    return .importedWrapped(reference: reference)

  case .installLocked(let wrapped, let keyClass):
    guard wrapped.count == KernelKeyring.wrappedByteCount(keyClass),
      lifecycleInputShapeValid(keyring: keyring, bytes: wrapped)
    else { return lifecycleFailure(.malformedRequest) }
    if let failure = lifecycleCapacityFailure(keyring: keyring) {
      return lifecycleFailure(failure)
    }
    guard let reference = keyring.installLocked(wrapped: wrapped, as: keyClass)
    else { return lifecycleFailure(.operationFailed) }
    return .installedLocked(reference: reference)

  case .unlock(let target, let manageAuthorized, let wrappingKey):
    if let failure = lifecycleTargetShapeFailure(target: target) {
      return lifecycleFailure(failure)
    }
    guard manageAuthorized else { return lifecycleFailure(.missingManageRight) }
    if let failure = lifecycleTargetKeyFailure(keyring: keyring, target: target) {
      return lifecycleFailure(failure)
    }
    if let failure = lifecycleCapabilityAdmission(
      keyring: keyring, capability: wrappingKey, use: .unwrap)
    {
      return lifecycleFailure(failure)
    }
    guard keyring.unlockWithCapability(
      target.reference, targetManageAuthorized: manageAuthorized, under: wrappingKey)
    else { return lifecycleFailure(.operationFailed) }
    return .unlocked

  case .lock(let target, let manageAuthorized):
    if let failure = lifecycleTargetShapeFailure(target: target) {
      return lifecycleFailure(failure)
    }
    guard manageAuthorized else { return lifecycleFailure(.missingManageRight) }
    if let failure = lifecycleTargetKeyFailure(keyring: keyring, target: target) {
      return lifecycleFailure(failure)
    }
    guard keyring.lockWithCapability(
      target.reference, targetManageAuthorized: manageAuthorized)
    else { return lifecycleFailure(.operationFailed) }
    return .locked

  case .rewrapLocked(let target, let manageAuthorized, let current, let new, let output):
    if let failure = lifecycleTargetShapeFailure(target: target) {
      return lifecycleFailure(failure)
    }
    guard manageAuthorized else { return lifecycleFailure(.missingManageRight) }
    if let failure = lifecycleTargetKeyFailure(keyring: keyring, target: target) {
      return lifecycleFailure(failure)
    }
    guard lifecycleOutputShapeValid(keyring: keyring, output: output),
      let targetClass = keyring.keyClass(of: target.reference),
      output.count == KernelKeyring.wrappedByteCount(targetClass)
    else { return lifecycleFailure(.malformedRequest) }
    if let failure = lifecycleCapabilityAdmission(
      keyring: keyring, capability: current, use: .unwrap)
    {
      return lifecycleFailure(failure)
    }
    if let failure = lifecycleCapabilityAdmission(
      keyring: keyring, capability: new, use: .wrap)
    {
      return lifecycleFailure(failure)
    }
    guard keyring.rewrapLockedWithCapability(
      target.reference,
      targetManageAuthorized: manageAuthorized,
      from: current,
      under: new,
      into: output)
    else { return lifecycleFailure(.operationFailed) }
    return .rewrapped(byteCount: output.count)

  case .destroy(let target, let deleteAuthorized):
    if let failure = lifecycleTargetShapeFailure(target: target) {
      return lifecycleFailure(failure)
    }
    guard deleteAuthorized else { return lifecycleFailure(.missingDeleteRight) }
    if let failure = lifecycleTargetKeyFailure(keyring: keyring, target: target) {
      return lifecycleFailure(failure)
    }
    guard keyring.destroyWithCapability(
      target.reference, deleteAuthorized: deleteAuthorized)
    else { return lifecycleFailure(.operationFailed) }
    return .destroyed
  }
}
