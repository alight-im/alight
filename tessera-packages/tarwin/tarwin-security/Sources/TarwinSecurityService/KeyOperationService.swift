import TarwinSecurity

// The security service's capability-checked key operation plane (Tarwin.md
// sections 25.1 and 25.7). A call provider copies client input into pinned
// memory, resolves the client's object handle into `KernelKeyObjectCapability`
// evidence and invokes this boundary exactly once. The service never trusts a
// rights word supplied by the client as authority by itself: the object layer
// must have narrowed it from the handle's maximum rights, and this plane
// repeats the complete keyring admission before entropy or output is consumed.

/// The key operations a security-service client can request.
///
/// Lifecycle operations are deliberately absent. Object creation, destruction,
/// locking and unlocking are object/state transitions owned by their providers;
/// this plane is the cryptographic-use surface whose results, never key bytes,
/// may leave the kernel.
public enum SecurityServiceKeyOperation: Equatable, Sendable {
  /// HMAC-SHA-256 `input` and write the 32-byte tag.
  case authenticate
  /// Verify the exact 32-byte HMAC-SHA-256 tag in `context` over `input` and
  /// write the one-byte verdict: 1 for a match and 0 for a mismatch.
  case verifyAuthentication
  /// Ed25519-sign `input` and write the 64-byte signature.
  case signEd25519
  /// Copy the 32-byte Ed25519 public key.
  case copyEd25519PublicKey
  /// ML-DSA-65-sign `input` under `context` and write the 3,309-byte signature.
  case signMLDSA65
  /// Copy the 1,952-byte ML-DSA-65 public key.
  case copyMLDSA65PublicKey
  /// Seal `input` under `context` with a service-generated nonce.
  case seal
  /// Open the sealed bytes in `input` when `context` exactly matches.
  case open
}

/// Why one security-service key operation did not produce its result.
///
/// The capability refusal cases intentionally mirror keyring admission rather
/// than collapsing them into one permission error: a call provider can log or
/// answer exactly while clients still receive no partial output.
public enum SecurityServiceKeyOperationFailure: Equatable, Sendable {
  /// An application reached the direct service operation boundary.
  case applicationCaller
  /// The caller did not prove the boot-time singleton Security resource.
  case missingSecurityResource
  /// A system service other than the security service attempted the operation.
  case wrongService
  /// Output length, context shape, work-area shape, unused fields or byte
  /// isolation do not form one canonical operation request.
  case malformedRequest
  /// The rights word carries reserved or unassigned key type bits.
  case malformedRights
  /// The backend reference names no live keyring entry.
  case noSuchKey
  /// The key exists but belongs to another cryptographic class.
  case wrongKeyClass
  /// The claimed type rights cannot belong to this class's maximum rights.
  case rightsNotValidForClass
  /// The capability does not carry this operation's type-specific right.
  case insufficientRights
  /// The key exists but is locked.
  case lockedKey
  /// The machine random source did not produce the complete fresh input.
  case randomUnavailable
  /// A lifecycle operation that must create keyring custody found no free
  /// non-sacrificial slot. This is reported before entropy is consumed.
  case keyringFull
  /// An object-first lifecycle operation that must create key-object payload
  /// custody found the fixed object table full. This is reported before
  /// entropy or a keyring slot is consumed.
  case objectTableFull
  /// A target key lifecycle transition did not carry the provider's generic
  /// Manage evidence.
  case missingManageRight
  /// A key destruction transition did not carry the provider's generic
  /// Delete evidence.
  case missingDeleteRight
  /// Admission and shape passed, but the cryptographic operation itself did
  /// not complete, authentication of sealed input failed, wrapped bytes did
  /// not authenticate or a state transition could not be completed without
  /// changing custody.
  case operationFailed
}

/// One copied, pinned key-operation request.
///
/// `key` is trusted object-layer evidence for the resolved handle. `input`,
/// `context`, `output` and optional `work` are kernel-owned or service-owned
/// memory for the duration of the call; they are not user pointers. Fields an
/// operation does not use must be empty or nil so a provider cannot silently
/// ignore bytes that change the meaning of a later implementation.
public struct SecurityServiceKeyOperationRequest {
  public let operation: SecurityServiceKeyOperation
  public let key: KernelKeyObjectCapability
  public let input: UnsafeRawBufferPointer
  public let context: UnsafeRawBufferPointer
  public let output: UnsafeMutableRawBufferPointer
  public let work: UnsafeMutableBufferPointer<Int32>?

  public init(
    operation: SecurityServiceKeyOperation,
    key: KernelKeyObjectCapability,
    input: UnsafeRawBufferPointer,
    context: UnsafeRawBufferPointer,
    output: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>? = nil
  ) {
    self.operation = operation
    self.key = key
    self.input = input
    self.context = context
    self.output = output
    self.work = work
  }
}

func securityOperationAdmissionFailure(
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

func securityOperationUse(
  _ operation: SecurityServiceKeyOperation
) -> KernelKeyUse {
  switch operation {
  case .authenticate, .verifyAuthentication: return .authenticate
  case .signEd25519: return .signEd25519
  case .copyEd25519PublicKey: return .readEd25519PublicKey
  case .signMLDSA65: return .signMLDSA65
  case .copyMLDSA65PublicKey: return .readMLDSA65PublicKey
  case .seal: return .seal
  case .open: return .open
  }
}

func securityOperationServiceClass(
  _ operation: SecurityServiceKeyOperation
) -> SecurityServiceOperation {
  switch operation {
  case .authenticate, .verifyAuthentication, .signEd25519, .copyEd25519PublicKey,
    .signMLDSA65, .copyMLDSA65PublicKey:
    return .cryptographicUse
  case .seal, .open:
    return .sealedStorage
  }
}

func securityOperationServiceAdmissionFailure(
  _ admission: SecurityOperationAdmission
) -> SecurityServiceKeyOperationFailure? {
  switch admission {
  case .admitted: return nil
  case .applicationCaller: return .applicationCaller
  case .missingSecurityResource: return .missingSecurityResource
  case .wrongService: return .wrongService
  }
}

private func securityOperationWorkDisjoint(
  _ work: UnsafeMutableBufferPointer<Int32>, from bytes: UnsafeRawBufferPointer
) -> Bool {
  memoryMutableBufferDisjoint(work, from: bytes)
}


private func securityOperationFixedOutputCount(
  operation: SecurityServiceKeyOperation, inputBytes: Int, contextBytes: Int
) -> Int? {
  switch operation {
  case .authenticate, .copyEd25519PublicKey: return 32
  case .verifyAuthentication: return 1
  case .signEd25519: return 64
  case .signMLDSA65: return mldsa65SignatureByteCount
  case .copyMLDSA65PublicKey: return mldsa65PublicKeyByteCount
  case .seal:
    return sealedStorageByteCount(payloadBytes: inputBytes, contextBytes: contextBytes)
  case .open:
    // The payload length is authenticated input data. The keyring's canonical
    // blob parser is the only correct judge of the exact output length.
    return nil
  }
}

func securityOperationCanonicalShape(
  operation: SecurityServiceKeyOperation,
  input: UnsafeRawBufferPointer,
  context: UnsafeRawBufferPointer,
  output: UnsafeMutableRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>?,
  keyring: borrowing KernelKeyring
) -> Bool {
  let usesMLDSAWork: Bool
  let requiredWorkWords: Int
  let contextAllowed: Bool
  let inputUsed: Bool
  switch operation {
  case .authenticate, .signEd25519:
    usesMLDSAWork = false
    requiredWorkWords = 0
    contextAllowed = false
    inputUsed = true
  case .verifyAuthentication:
    usesMLDSAWork = false
    requiredWorkWords = 0
    contextAllowed = true
    inputUsed = true
  case .copyEd25519PublicKey:
    usesMLDSAWork = false
    requiredWorkWords = 0
    contextAllowed = false
    inputUsed = false
  case .signMLDSA65:
    usesMLDSAWork = true
    requiredWorkWords = mldsa65SeedSigningWorkCount
    contextAllowed = true
    inputUsed = true
  case .copyMLDSA65PublicKey:
    usesMLDSAWork = true
    requiredWorkWords = mldsa65SigningWorkCount
    contextAllowed = false
    inputUsed = false
  case .seal, .open:
    usesMLDSAWork = false
    requiredWorkWords = 0
    contextAllowed = true
    inputUsed = true
  }

  guard inputUsed || input.isEmpty else { return false }
  guard contextAllowed || context.isEmpty else { return false }
  if operation == .verifyAuthentication, context.count != 32 { return false }
  if operation == .signMLDSA65, context.count > 255 { return false }
  if usesMLDSAWork {
    guard let work = work, work.count >= requiredWorkWords else { return false }
    guard securityOperationWorkDisjoint(work, from: input),
      securityOperationWorkDisjoint(work, from: context),
      securityOperationWorkDisjoint(
        work, from: UnsafeRawBufferPointer(start: output.baseAddress, count: output.count)),
      keyring.storageIsDisjoint(fromWork: work)
    else { return false }
  } else if let work = work, work.count != 0 {
    return false
  }

  if let outputCount = securityOperationFixedOutputCount(
    operation: operation, inputBytes: input.count,
    contextBytes: context.count)
  {
    guard output.count == outputCount else { return false }
  } else if operation == .seal {
    return false
  }
  return outputDisjoint(from: input, into: output)
    && outputDisjoint(from: context, into: output)
    && keyring.storageIsDisjoint(from: input)
    && keyring.storageIsDisjoint(from: context)
    && keyring.storageIsDisjoint(
      from: UnsafeRawBufferPointer(start: output.baseAddress, count: output.count))
}

func securityOperationCanonicalShape(
  _ request: SecurityServiceKeyOperationRequest, keyring: borrowing KernelKeyring
) -> Bool {
  securityOperationCanonicalShape(
    operation: request.operation, input: request.input, context: request.context,
    output: request.output, work: request.work, keyring: keyring)
}

/// Perform one copied key operation through the security service.
///
/// The exact order is part of the security contract. First the caller is
/// proved to be the security service holding the boot-time singleton Security
/// resource. Then the request is required to be canonical: output lengths are
/// exact, operations have no unused inputs, ML-DSA scratch is present and
/// every byte interval that will be read while another is written is disjoint
/// from it and from keyring backing. Only then is the object capability
/// admitted for the exact operation, and only after that admission does the
/// service consume randomness. Nil means the operation completed and
/// `request.output` is its complete result. Every failure returns before
/// writing a caller-visible output byte; ML-DSA and nonce scratch is erased
/// even when the machine random source fails.
///
/// `securityResourceAuthorized` and `caller` are trusted provider evidence,
/// not client-supplied claims. They compose the direct-operation admission of
/// `admitSecurityOperation` with this copied-request plane rather than asking
/// every future provider to remember a second check.
///
/// Randomness is internal because nonce freshness and hedged-signature input
/// are machine invariants rather than client conventions. The caller supplies
/// the service's machine-random fill callback, not bytes chosen by the client.
public func performSecurityServiceKeyOperation(
  keyring: borrowing KernelKeyring,
  request: SecurityServiceKeyOperationRequest,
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
  guard securityOperationCanonicalShape(request, keyring: keyring) else {
    return .malformedRequest
  }
  if let failure = securityOperationAdmissionFailure(
    kernelKeyUseAdmission(
      keyring: keyring, capability: request.key,
      use: securityOperationUse(request.operation)))
  {
    return failure
  }

  switch request.operation {
  case .authenticate:
    return keyring.authenticate(request.input, with: request.key, into: request.output)
      ? nil : .operationFailed
  case .verifyAuthentication:
    return keyring.verifyAuthentication(
      request.input, tag: request.context, with: request.key, into: request.output)
      ? nil : .operationFailed
  case .signEd25519:
    return keyring.sign(request.input, with: request.key, into: request.output)
      ? nil : .operationFailed
  case .copyEd25519PublicKey:
    return keyring.copyPublicKey(of: request.key, into: request.output)
      ? nil : .operationFailed
  case .signMLDSA65:
    guard let work = request.work else { return .malformedRequest }
    var randomness = InlineArray<32, UInt8>(repeating: 0)
    let filled = withUnsafeMutableBytes(of: &randomness) { randomBytes in
      random(randomBytes)
    }
    guard filled else {
      withUnsafeMutableBytes(of: &randomness) { eraseSecurityOperationBytes($0) }
      return .randomUnavailable
    }
    let signed = withUnsafeBytes(of: &randomness) { randomBytes in
      keyring.signPostQuantum(
        request.input, context: request.context, with: request.key,
        random: randomBytes, into: request.output, work: work)
    }
    withUnsafeMutableBytes(of: &randomness) { eraseSecurityOperationBytes($0) }
    return signed ? nil : .operationFailed
  case .copyMLDSA65PublicKey:
    guard let work = request.work else { return .malformedRequest }
    return keyring.copyPostQuantumPublicKey(
      of: request.key, into: request.output, work: work)
      ? nil : .operationFailed
  case .seal:
    var nonce = InlineArray<16, UInt8>(repeating: 0)
    let filled = withUnsafeMutableBytes(of: &nonce) { nonceBytes in
      random(nonceBytes)
    }
    guard filled else {
      withUnsafeMutableBytes(of: &nonce) { eraseSecurityOperationBytes($0) }
      return .randomUnavailable
    }
    let sealed = withUnsafeBytes(of: &nonce) { nonceBytes in
      sealStorage(
        keyring: keyring, key: request.key, context: request.context,
        plaintext: request.input, nonce: nonceBytes, into: request.output)
    }
    withUnsafeMutableBytes(of: &nonce) { eraseSecurityOperationBytes($0) }
    return sealed ? nil : .operationFailed
  case .open:
    return openSealedStorageWithCapability(
      keyring: keyring, key: request.key, context: request.context,
      sealed: request.input, into: request.output)
      ? nil : .operationFailed
  }
}
