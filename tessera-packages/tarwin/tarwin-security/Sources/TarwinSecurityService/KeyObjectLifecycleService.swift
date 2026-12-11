import TarwinSecurity

// Object-first key lifecycle custody (Tarwin.md sections 9.4, 25.1 and
// 25.7). The lower lifecycle plane correctly returns a backend reference for
// a trusted object-creation provider, but that handoff is exactly where a key
// can escape the object model: the provider might mint two objects, mint none,
// or fail after keyring custody exists. These compositions use the fixed
// key-object table itself as the minting edge, so no raw backend reference
// leaves the service boundary.

/// The successful outcome of one object-first lifecycle transition, or the
/// exact failure that prevented it. Creation exposes only the generation-
/// checked object payload reference; the backend keyring reference remains
/// inside the table/keyring custody pair.
public enum SecurityServiceKeyObjectLifecycleOutcome: Equatable, Sendable {
  case generated(objectReference: UInt64)
  case derived(objectReference: UInt64)
  case importedWrapped(objectReference: UInt64)
  case installedLocked(objectReference: UInt64)
  case exportedWrapped(byteCount: Int)
  case unlocked
  case locked
  case rewrapped(byteCount: Int)
  case destroyed
  case failed(SecurityServiceKeyOperationFailure)
}

private func keyObjectLifecycleFailure(
  _ failure: SecurityServiceKeyOperationFailure
) -> SecurityServiceKeyObjectLifecycleOutcome {
  .failed(failure)
}

/// Generate a key directly inside keyring storage and publish exactly one
/// kernel key object for it.
///
/// Ordering is part of the security contract. Security-service authority is
/// proved first. Object kind, measurement-binding shape, key-class rights,
/// hardware-root nonexportability, object-table capacity and keyring capacity
/// are then all proved before machine randomness is consumed. The lower
/// lifecycle plane performs the actual generation inside keyring storage;
/// this composition immediately installs the resulting backend in the object
/// table. If that theoretically impossible installation fails after the
/// preflight, the backend reference is destroyed before the failure returns,
/// so neither a raw reference nor unowned key custody escapes.
///
/// Generation mints only `.user` or `.filesystem` provenance. Merely
/// generating clear bytes in the keyring cannot prove hardware-root
/// derivation, and recording measurements is not hardware or TPM unseal
/// proof. Hardware-root and measured-boot objects enter through the
/// root-of-trust compositions that actually performed those proofs. The
/// measurement parameter remains in the object-installation shape so this
/// boundary cannot silently redefine what kind measurement evidence proves.
public func performSecurityServiceKeyObjectGeneration(
  keyring: inout KernelKeyring,
  objects: inout KernelKeyObjectTable,
  kind: KernelKeyKind,
  keyClass: KeyringKeyClass,
  maximumTypeRights: UInt64,
  sealedTo bootMeasurements: BootMeasurements? = nil,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller,
  random: (UnsafeMutableRawBufferPointer) -> Bool
) -> SecurityServiceKeyObjectLifecycleOutcome {
  if let failure = lifecycleServiceAdmissionFailure(
    admitSecurityOperation(
      .keyManagement,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return keyObjectLifecycleFailure(failure)
  }
  guard kind == .user || kind == .filesystem,
    objects.installationObjectShapeValid(
      kind: kind, keyClass: keyClass,
      maximumTypeRights: maximumTypeRights, sealedTo: bootMeasurements)
  else { return keyObjectLifecycleFailure(.malformedRequest) }
  guard objects.liveCount < objects.capacity else {
    return keyObjectLifecycleFailure(.objectTableFull)
  }

  let outcome = performSecurityServiceKeyLifecycleOperation(
    keyring: &keyring, operation: .generate(keyClass),
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller, random: random)
  guard case .generated(let backendReference) = outcome else {
    if case .failed(let failure) = outcome {
      return keyObjectLifecycleFailure(failure)
    }
    return keyObjectLifecycleFailure(.operationFailed)
  }
  guard let objectReference = objects.install(
    kind: kind, backendReference: backendReference,
    maximumTypeRights: maximumTypeRights,
    keyring: keyring, sealedTo: bootMeasurements)
  else {
    _ = keyring.destroy(backendReference)
    return keyObjectLifecycleFailure(.operationFailed)
  }
  return .generated(objectReference: objectReference)
}

private func keyObjectCreationShapeFailure(
  objects: borrowing KernelKeyObjectTable,
  kind: KernelKeyKind,
  keyClass: KeyringKeyClass,
  maximumTypeRights: UInt64,
  sealedTo bootMeasurements: BootMeasurements? = nil
) -> SecurityServiceKeyOperationFailure? {
  guard kind == .user || kind == .filesystem,
    objects.installationObjectShapeValid(
      kind: kind, keyClass: keyClass,
      maximumTypeRights: maximumTypeRights, sealedTo: bootMeasurements)
  else { return .malformedRequest }
  guard objects.liveCount < objects.capacity else { return .objectTableFull }
  return nil
}

private func installCreatedKeyObject(
  keyring: inout KernelKeyring,
  objects: inout KernelKeyObjectTable,
  kind: KernelKeyKind,
  backendReference: UInt64,
  maximumTypeRights: UInt64,
  sealedTo bootMeasurements: BootMeasurements? = nil
) -> UInt64? {
  guard
    let objectReference = objects.install(
      kind: kind, backendReference: backendReference,
      maximumTypeRights: maximumTypeRights,
      keyring: keyring, sealedTo: bootMeasurements)
  else {
    _ = keyring.destroy(backendReference)
    return nil
  }
  return objectReference
}

/// Derive one key through a parent key object and publish exactly one kernel
/// key object for the derived backend.
///
/// Service authority is proved first. Context isolation and child object
/// shape are validated before parent object resolution, so malformed memory
/// or an unauthorized caller is not a parent-existence oracle. The parent
/// object then passes the complete `.derive` object/keyring admission before
/// the lower lifecycle plane creates backend custody. The child may be
/// `.user` or `.filesystem`; derivation inside the keyring is not proof of
/// hardware-root or measured-boot provenance. If object minting unexpectedly
/// fails after derivation, the backend is destroyed rather than escaping as
/// raw custody. Derivation consumes no machine randomness.
public func performSecurityServiceKeyObjectDerivation(
  keyring: inout KernelKeyring,
  objects: inout KernelKeyObjectTable,
  parentObjectReference: UInt64,
  parentRights: UInt64,
  context: UnsafeRawBufferPointer,
  kind: KernelKeyKind,
  keyClass: KeyringKeyClass,
  maximumTypeRights: UInt64,
  sealedTo bootMeasurements: BootMeasurements? = nil,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller
) -> SecurityServiceKeyObjectLifecycleOutcome {
  if let failure = lifecycleServiceAdmissionFailure(
    admitSecurityOperation(
      .keyManagement,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return keyObjectLifecycleFailure(failure)
  }
  guard keyring.storageIsDisjoint(from: context) else {
    return keyObjectLifecycleFailure(.malformedRequest)
  }
  if let failure = keyObjectCreationShapeFailure(
    objects: objects, kind: kind, keyClass: keyClass,
    maximumTypeRights: maximumTypeRights, sealedTo: bootMeasurements)
  {
    return keyObjectLifecycleFailure(failure)
  }
  if let failure = securityOperationAdmissionFailure(
    objects.admission(
      objectReference: parentObjectReference, rights: parentRights,
      use: .derive, keyring: keyring))
  {
    return keyObjectLifecycleFailure(failure)
  }
  guard
    let parent = objects.capability(
      objectReference: parentObjectReference, rights: parentRights,
      keyring: keyring)
  else { return keyObjectLifecycleFailure(.operationFailed) }

  let outcome = performSecurityServiceKeyLifecycleOperation(
    keyring: &keyring,
    operation: .derive(parent: parent, context: context, as: keyClass),
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller,
    random: { _ in false })
  guard case .derived(let backendReference) = outcome else {
    if case .failed(let failure) = outcome {
      return keyObjectLifecycleFailure(failure)
    }
    return keyObjectLifecycleFailure(.operationFailed)
  }
  guard
    let objectReference = installCreatedKeyObject(
      keyring: &keyring, objects: &objects, kind: kind,
      backendReference: backendReference,
      maximumTypeRights: maximumTypeRights, sealedTo: bootMeasurements)
  else { return keyObjectLifecycleFailure(.operationFailed) }
  return .derived(objectReference: objectReference)
}


/// Derive one exact TRFS volume key through a parent key object and publish
/// it as one volume-bound `.filesystem` object.
///
/// This is the fixed-object production form of `deriveFilesystemVolumeKey`.
/// Service authority is proved first. Scratch capacity and keyring-backing
/// isolation are validated before object lookup, followed by the child
/// object's nonexportable `.filesystem` storage-pair shape, object-table
/// capacity and keyring backend capacity. Resource exhaustion and malformed
/// custody therefore cannot be
/// probed through parent-object existence and no canonical context is written
/// before those independent facts pass.
///
/// The parent object must pass exact `.derive` admission and must not itself
/// be `.filesystem` provenance: volume keys are leaves, never derivation
/// parents for further volume keys. Only then is the canonical volume context
/// written into caller scratch. The capability-checked keyring derivation
/// repeats parent admission immediately before deriving the AES-256-XTS pair;
/// scratch is erased on every path after it is written. Success installs
/// exactly one object carrying `identity` and returns `.derived` with only its
/// generation-checked object reference. If object minting unexpectedly fails,
/// the backend copy is destroyed rather than escaping as unowned custody.
public func performSecurityServiceFilesystemVolumeKeyObjectDerivation(
  keyring: inout KernelKeyring,
  objects: inout KernelKeyObjectTable,
  parentObjectReference: UInt64,
  parentRights: UInt64,
  identity: FilesystemVolumeIdentity,
  maximumTypeRights: UInt64,
  contextStorage: UnsafeMutableRawBufferPointer,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller
) -> SecurityServiceKeyObjectLifecycleOutcome {
  if let failure = lifecycleServiceAdmissionFailure(
    admitSecurityOperation(
      .keyManagement,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return keyObjectLifecycleFailure(failure)
  }
  let contextBytes = filesystemVolumeKeyContextByteCount()
  guard contextStorage.count >= contextBytes,
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(contextStorage))
  else { return keyObjectLifecycleFailure(.malformedRequest) }
  guard objects.installationObjectShapeValid(
    kind: .filesystem, keyClass: .storagePair,
    maximumTypeRights: maximumTypeRights, volumeIdentity: identity)
  else { return keyObjectLifecycleFailure(.malformedRequest) }
  guard objects.liveCount < objects.capacity else {
    return keyObjectLifecycleFailure(.objectTableFull)
  }
  guard keyring.liveCount < keyring.capacity else {
    return keyObjectLifecycleFailure(.keyringFull)
  }
  if let failure = securityOperationAdmissionFailure(
    objects.admission(
      objectReference: parentObjectReference, rights: parentRights,
      use: .derive, keyring: keyring))
  {
    return keyObjectLifecycleFailure(failure)
  }
  guard
    let parentSnapshot = objects.snapshot(
      of: parentObjectReference, keyring: keyring),
    parentSnapshot.kind != .filesystem,
    let parent = objects.capability(
      objectReference: parentObjectReference, rights: parentRights,
      keyring: keyring)
  else { return keyObjectLifecycleFailure(.insufficientRights) }

  guard
    let contextCount = writeFilesystemVolumeKeyContext(
      identity, into: contextStorage)
  else { return keyObjectLifecycleFailure(.malformedRequest) }
  defer {
    for index in 0..<contextCount { contextStorage[index] = 0 }
  }
  let context = UnsafeRawBufferPointer(
    start: contextStorage.baseAddress, count: contextCount)
  guard
    let backendReference = keyring.derive(
      from: parent, context: context, as: .storagePair)
  else { return keyObjectLifecycleFailure(.operationFailed) }
  guard
    let objectReference = objects.install(
      kind: .filesystem, backendReference: backendReference,
      maximumTypeRights: maximumTypeRights, keyring: keyring,
      volumeIdentity: identity)
  else {
    _ = keyring.destroy(backendReference)
    return keyObjectLifecycleFailure(.operationFailed)
  }
  return .derived(objectReference: objectReference)
}

/// Import wrapped bytes as one ready key and publish exactly one kernel key
/// object for the imported backend.
///
/// The wrapping key is itself object custody: after memory and child-object
/// shape validation its object reference and narrowed rights pass the
/// complete `.unwrap` admission. The child may be `.user` or `.filesystem`;
/// importing ciphertext does not prove hardware-root or measured-boot
/// provenance. Authentication failure creates no backend custody, while an
/// unexpected object-minting failure after a successful import destroys the
/// backend rather than exposing it.
public func performSecurityServiceKeyObjectImportWrapped(
  keyring: inout KernelKeyring,
  objects: inout KernelKeyObjectTable,
  wrappingObjectReference: UInt64,
  wrappingRights: UInt64,
  wrapped: UnsafeRawBufferPointer,
  kind: KernelKeyKind,
  keyClass: KeyringKeyClass,
  maximumTypeRights: UInt64,
  sealedTo bootMeasurements: BootMeasurements? = nil,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller
) -> SecurityServiceKeyObjectLifecycleOutcome {
  if let failure = lifecycleServiceAdmissionFailure(
    admitSecurityOperation(
      .keyManagement,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return keyObjectLifecycleFailure(failure)
  }
  guard wrapped.count == KernelKeyring.wrappedByteCount(keyClass),
    keyring.storageIsDisjoint(from: wrapped)
  else { return keyObjectLifecycleFailure(.malformedRequest) }
  if let failure = keyObjectCreationShapeFailure(
    objects: objects, kind: kind, keyClass: keyClass,
    maximumTypeRights: maximumTypeRights, sealedTo: bootMeasurements)
  {
    return keyObjectLifecycleFailure(failure)
  }
  if let failure = securityOperationAdmissionFailure(
    objects.admission(
      objectReference: wrappingObjectReference, rights: wrappingRights,
      use: .unwrap, keyring: keyring))
  {
    return keyObjectLifecycleFailure(failure)
  }
  guard
    let wrapping = objects.capability(
      objectReference: wrappingObjectReference, rights: wrappingRights,
      keyring: keyring)
  else { return keyObjectLifecycleFailure(.operationFailed) }

  let outcome = performSecurityServiceKeyLifecycleOperation(
    keyring: &keyring,
    operation: .importWrapped(wrapped: wrapped, under: wrapping, as: keyClass),
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller,
    random: { _ in false })
  guard case .importedWrapped(let backendReference) = outcome else {
    if case .failed(let failure) = outcome {
      return keyObjectLifecycleFailure(failure)
    }
    return keyObjectLifecycleFailure(.operationFailed)
  }
  guard
    let objectReference = installCreatedKeyObject(
      keyring: &keyring, objects: &objects, kind: kind,
      backendReference: backendReference,
      maximumTypeRights: maximumTypeRights, sealedTo: bootMeasurements)
  else { return keyObjectLifecycleFailure(.operationFailed) }
  return .importedWrapped(objectReference: objectReference)
}

/// Install wrapped bytes as locked per-user custody and publish exactly one
/// locked user-key object.
///
/// Only `.user` provenance is admissible: hardware-root, measured-boot and
/// filesystem keys are not validly admitted to cryptographic use while their
/// backend is locked, and the object table deliberately refuses their locked
/// installation. Wrapped bytes are opaque input, so no wrapping authority is
/// consumed at import time; a later exact unlock must prove it. Unexpected
/// object-minting failure after installation destroys the backend rather
/// than exposing raw locked custody.
public func performSecurityServiceKeyObjectLockedInstallation(
  keyring: inout KernelKeyring,
  objects: inout KernelKeyObjectTable,
  wrapped: UnsafeRawBufferPointer,
  keyClass: KeyringKeyClass,
  maximumTypeRights: UInt64,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller
) -> SecurityServiceKeyObjectLifecycleOutcome {
  if let failure = lifecycleServiceAdmissionFailure(
    admitSecurityOperation(
      .keyManagement,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return keyObjectLifecycleFailure(failure)
  }
  guard wrapped.count == KernelKeyring.wrappedByteCount(keyClass),
    keyring.storageIsDisjoint(from: wrapped)
  else { return keyObjectLifecycleFailure(.malformedRequest) }
  if let failure = keyObjectCreationShapeFailure(
    objects: objects, kind: .user, keyClass: keyClass,
    maximumTypeRights: maximumTypeRights)
  {
    return keyObjectLifecycleFailure(failure)
  }

  let outcome = performSecurityServiceKeyLifecycleOperation(
    keyring: &keyring,
    operation: .installLocked(wrapped: wrapped, as: keyClass),
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller,
    random: { _ in false })
  guard case .installedLocked(let backendReference) = outcome else {
    if case .failed(let failure) = outcome {
      return keyObjectLifecycleFailure(failure)
    }
    return keyObjectLifecycleFailure(.operationFailed)
  }
  guard
    let objectReference = installCreatedKeyObject(
      keyring: &keyring, objects: &objects, kind: .user,
      backendReference: backendReference,
      maximumTypeRights: maximumTypeRights)
  else { return keyObjectLifecycleFailure(.operationFailed) }
  return .installedLocked(objectReference: objectReference)
}

private enum SecurityServiceKeyObjectLifecycleResolution {
  case resolved(capability: KernelKeyObjectCapability, keyClass: KeyringKeyClass)
  case failed(SecurityServiceKeyOperationFailure)
}

/// Resolve one object for lifecycle custody. When `use` is present the
/// complete keyring operation admission preserves its exact refusal reason;
/// otherwise the target is resolved for a Manage/Delete custody transition,
/// where no type-specific operation bit is itself authority.
private func keyObjectLifecycleResolution(
  objects: borrowing KernelKeyObjectTable,
  objectReference: UInt64,
  rights: UInt64,
  use: KernelKeyUse?,
  keyring: borrowing KernelKeyring
) -> SecurityServiceKeyObjectLifecycleResolution {
  if let use {
    if let failure = securityOperationAdmissionFailure(
      objects.admission(
        objectReference: objectReference, rights: rights,
        use: use, keyring: keyring))
    {
      return .failed(failure)
    }
  } else {
    guard KernelKeyRights.rightsWordShapeValid(rights) else {
      return .failed(.malformedRights)
    }
  }
  guard let snapshot = objects.snapshot(of: objectReference, keyring: keyring) else {
    return .failed(.noSuchKey)
  }
  guard
    let capability = objects.capability(
      objectReference: objectReference, rights: rights, keyring: keyring)
  else { return .failed(.rightsNotValidForClass) }
  return .resolved(capability: capability, keyClass: snapshot.keyClass)
}

private func keyObjectLifecycleResolvedFailure(
  _ resolution: SecurityServiceKeyObjectLifecycleResolution
) -> SecurityServiceKeyOperationFailure {
  guard case .failed(let failure) = resolution else { return .operationFailed }
  return failure
}

/// Export one ready key object in AES-wrapped form under another key object.
///
/// Service authority and output backing isolation are proved before either
/// object is resolved. The source then passes `.exportWrapped` object/keyring
/// admission, its exact class fixes the output length, and the wrapping
/// object passes independent `.wrap` admission before the lower write-nothing
/// lifecycle plane runs. Hardware-root objects cannot reach this operation
/// with export authority because the object table refuses `exportWrapped` in
/// their maximum rights at creation.
public func performSecurityServiceKeyObjectExportWrapped(
  keyring: inout KernelKeyring,
  objects: borrowing KernelKeyObjectTable,
  sourceObjectReference: UInt64,
  sourceRights: UInt64,
  wrappingObjectReference: UInt64,
  wrappingRights: UInt64,
  output: UnsafeMutableRawBufferPointer,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller
) -> SecurityServiceKeyObjectLifecycleOutcome {
  if let failure = lifecycleServiceAdmissionFailure(
    admitSecurityOperation(
      .keyManagement,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return keyObjectLifecycleFailure(failure)
  }
  guard keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(output)) else {
    return keyObjectLifecycleFailure(.malformedRequest)
  }
  let sourceResolution = keyObjectLifecycleResolution(
    objects: objects, objectReference: sourceObjectReference,
    rights: sourceRights, use: .exportWrapped, keyring: keyring)
  guard case .resolved(let source, let sourceClass) = sourceResolution else {
    return keyObjectLifecycleFailure(
      keyObjectLifecycleResolvedFailure(sourceResolution))
  }
  guard output.count == KernelKeyring.wrappedByteCount(sourceClass) else {
    return keyObjectLifecycleFailure(.malformedRequest)
  }
  let wrappingResolution = keyObjectLifecycleResolution(
    objects: objects, objectReference: wrappingObjectReference,
    rights: wrappingRights, use: .wrap, keyring: keyring)
  guard case .resolved(let wrapping, _) = wrappingResolution else {
    return keyObjectLifecycleFailure(
      keyObjectLifecycleResolvedFailure(wrappingResolution))
  }

  let outcome = performSecurityServiceKeyLifecycleOperation(
    keyring: &keyring,
    operation: .exportWrapped(key: source, under: wrapping, into: output),
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller,
    random: { _ in false })
  guard case .exportedWrapped(let byteCount) = outcome else {
    if case .failed(let failure) = outcome {
      return keyObjectLifecycleFailure(failure)
    }
    return keyObjectLifecycleFailure(.operationFailed)
  }
  return .exportedWrapped(byteCount: byteCount)
}

/// Unlock one locked key object through a wrapping key object.
///
/// Generic Manage evidence for the target is required before target lookup.
/// The target needs no type-specific operation bit: unlocking is custody
/// migration, not cryptographic use of the target. The wrapping object must
/// independently carry `.unwrap`. The lower keyring boundary leaves the
/// target locked when authentication fails, so wrong wrapping authority and
/// corrupt wrapped bytes remain indistinguishable.
public func performSecurityServiceKeyObjectUnlock(
  keyring: inout KernelKeyring,
  objects: borrowing KernelKeyObjectTable,
  targetObjectReference: UInt64,
  targetRights: UInt64,
  manageAuthorized: Bool,
  wrappingObjectReference: UInt64,
  wrappingRights: UInt64,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller
) -> SecurityServiceKeyObjectLifecycleOutcome {
  if let failure = lifecycleServiceAdmissionFailure(
    admitSecurityOperation(
      .keyManagement,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return keyObjectLifecycleFailure(failure)
  }
  guard KernelKeyRights.rightsWordShapeValid(targetRights) else {
    return keyObjectLifecycleFailure(.malformedRights)
  }
  guard manageAuthorized else { return keyObjectLifecycleFailure(.missingManageRight) }
  let targetResolution = keyObjectLifecycleResolution(
    objects: objects, objectReference: targetObjectReference,
    rights: targetRights, use: nil, keyring: keyring)
  guard case .resolved(let target, _) = targetResolution else {
    return keyObjectLifecycleFailure(
      keyObjectLifecycleResolvedFailure(targetResolution))
  }
  let wrappingResolution = keyObjectLifecycleResolution(
    objects: objects, objectReference: wrappingObjectReference,
    rights: wrappingRights, use: .unwrap, keyring: keyring)
  guard case .resolved(let wrapping, _) = wrappingResolution else {
    return keyObjectLifecycleFailure(
      keyObjectLifecycleResolvedFailure(wrappingResolution))
  }

  let outcome = performSecurityServiceKeyLifecycleOperation(
    keyring: &keyring,
    operation: .unlock(
      target: target, manageAuthorized: manageAuthorized, under: wrapping),
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller,
    random: { _ in false })
  guard case .unlocked = outcome else {
    if case .failed(let failure) = outcome {
      return keyObjectLifecycleFailure(failure)
    }
    return keyObjectLifecycleFailure(.operationFailed)
  }
  return .unlocked
}

/// Return one lockable key object to wrapped-only custody. Generic Manage
/// evidence is required before object lookup; the backend erasure itself is
/// re-proved by the lower keyring boundary.
public func performSecurityServiceKeyObjectLock(
  keyring: inout KernelKeyring,
  objects: borrowing KernelKeyObjectTable,
  targetObjectReference: UInt64,
  targetRights: UInt64,
  manageAuthorized: Bool,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller
) -> SecurityServiceKeyObjectLifecycleOutcome {
  if let failure = lifecycleServiceAdmissionFailure(
    admitSecurityOperation(
      .keyManagement,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return keyObjectLifecycleFailure(failure)
  }
  guard KernelKeyRights.rightsWordShapeValid(targetRights) else {
    return keyObjectLifecycleFailure(.malformedRights)
  }
  guard manageAuthorized else { return keyObjectLifecycleFailure(.missingManageRight) }
  let targetResolution = keyObjectLifecycleResolution(
    objects: objects, objectReference: targetObjectReference,
    rights: targetRights, use: nil, keyring: keyring)
  guard case .resolved(let target, _) = targetResolution else {
    return keyObjectLifecycleFailure(
      keyObjectLifecycleResolvedFailure(targetResolution))
  }

  let outcome = performSecurityServiceKeyLifecycleOperation(
    keyring: &keyring,
    operation: .lock(target: target, manageAuthorized: manageAuthorized),
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller,
    random: { _ in false })
  guard case .locked = outcome else {
    if case .failed(let failure) = outcome {
      return keyObjectLifecycleFailure(failure)
    }
    return keyObjectLifecycleFailure(.operationFailed)
  }
  return .locked
}

/// Atomically replace the wrapping of one locked key object without making
/// it usable.
///
/// Generic Manage evidence and target resolution precede output length
/// validation. The current and replacement wrapping objects then pass
/// independent `.unwrap` and `.wrap` admissions. The lower keyring operation
/// performs the no-ready-window custody transition and writes the replacement
/// wrapped bytes only after its own stored form has changed.
public func performSecurityServiceKeyObjectRewrapLocked(
  keyring: inout KernelKeyring,
  objects: borrowing KernelKeyObjectTable,
  targetObjectReference: UInt64,
  targetRights: UInt64,
  manageAuthorized: Bool,
  currentWrappingObjectReference: UInt64,
  currentWrappingRights: UInt64,
  newWrappingObjectReference: UInt64,
  newWrappingRights: UInt64,
  output: UnsafeMutableRawBufferPointer,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller
) -> SecurityServiceKeyObjectLifecycleOutcome {
  if let failure = lifecycleServiceAdmissionFailure(
    admitSecurityOperation(
      .keyManagement,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return keyObjectLifecycleFailure(failure)
  }
  guard KernelKeyRights.rightsWordShapeValid(targetRights) else {
    return keyObjectLifecycleFailure(.malformedRights)
  }
  guard manageAuthorized else { return keyObjectLifecycleFailure(.missingManageRight) }
  let targetResolution = keyObjectLifecycleResolution(
    objects: objects, objectReference: targetObjectReference,
    rights: targetRights, use: nil, keyring: keyring)
  guard case .resolved(let target, let targetClass) = targetResolution else {
    return keyObjectLifecycleFailure(
      keyObjectLifecycleResolvedFailure(targetResolution))
  }
  guard keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(output)),
    output.count == KernelKeyring.wrappedByteCount(targetClass)
  else { return keyObjectLifecycleFailure(.malformedRequest) }
  let currentResolution = keyObjectLifecycleResolution(
    objects: objects, objectReference: currentWrappingObjectReference,
    rights: currentWrappingRights, use: .unwrap, keyring: keyring)
  guard case .resolved(let current, _) = currentResolution else {
    return keyObjectLifecycleFailure(
      keyObjectLifecycleResolvedFailure(currentResolution))
  }
  let newResolution = keyObjectLifecycleResolution(
    objects: objects, objectReference: newWrappingObjectReference,
    rights: newWrappingRights, use: .wrap, keyring: keyring)
  guard case .resolved(let new, _) = newResolution else {
    return keyObjectLifecycleFailure(
      keyObjectLifecycleResolvedFailure(newResolution))
  }

  let outcome = performSecurityServiceKeyLifecycleOperation(
    keyring: &keyring,
    operation: .rewrapLocked(
      target: target, manageAuthorized: manageAuthorized,
      from: current, under: new, into: output),
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller,
    random: { _ in false })
  guard case .rewrapped(let byteCount) = outcome else {
    if case .failed(let failure) = outcome {
      return keyObjectLifecycleFailure(failure)
    }
    return keyObjectLifecycleFailure(.operationFailed)
  }
  return .rewrapped(byteCount: byteCount)
}

/// Destroy exactly one live key object and its backend key.
///
/// Service authority and generic Delete evidence are required before object
/// resolution, so an unauthorized caller cannot use the answer as an object
/// existence oracle. The table performs the terminal exact-once transition:
/// payload and reverse ownership are erased even if backend destruction
/// evidence is uncertain. `.destroyed` is returned only when both the exact
/// backend generation and the object generation were retired; otherwise the
/// outcome is `.operationFailed`, never a claim that uncertain key material
/// was destroyed.
public func performSecurityServiceKeyObjectDestruction(
  keyring: inout KernelKeyring,
  objects: inout KernelKeyObjectTable,
  objectReference: UInt64,
  deleteAuthorized: Bool,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller
) -> SecurityServiceKeyObjectLifecycleOutcome {
  if let failure = lifecycleServiceAdmissionFailure(
    admitSecurityOperation(
      .keyManagement,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return keyObjectLifecycleFailure(failure)
  }
  guard deleteAuthorized else {
    return keyObjectLifecycleFailure(.missingDeleteRight)
  }
  guard let retirement = objects.retire(objectReference, keyring: &keyring)
  else { return keyObjectLifecycleFailure(.noSuchKey) }
  return retirement.complete
    ? .destroyed
    : keyObjectLifecycleFailure(.operationFailed)
}
