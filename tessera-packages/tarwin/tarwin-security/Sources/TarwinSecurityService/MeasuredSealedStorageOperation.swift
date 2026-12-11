import TarwinSecurity

// Boot-measurement-bound sealed storage as a security-service operation
// (Tarwin.md sections 9.4 and 25.7). The generic sealed-storage plane can
// bind any caller-supplied context; measurement sealing is narrower. The
// running boot state is trusted security-service state, never request bytes,
// so a client cannot choose or reencode the measurement binding it asks the
// kernel to use.

/// One boot-measurement-bound sealed-storage operation.
public enum SecurityServiceMeasuredSealedStorageOperation: Equatable, Sendable {
  /// Seal `input` into one canonical `TSD1` envelope bound to the service's
  /// current boot measurements. The nonce is drawn inside the service.
  case seal
  /// Open the canonical envelope in `input` only when it was sealed to the
  /// service's current boot measurements.
  case open
}

/// One copied, pinned measurement-bound sealed-storage request.
///
/// `key` is trusted object-layer evidence for the resolved handle. `input`
/// and `output` are kernel-owned or service-owned memory for the duration of
/// the operation, never user memory. The boot measurements are deliberately
/// absent from this request value: accepting them here would make the
/// measurement binding client-controlled input rather than the machine state
/// section 25.7 names.
public struct SecurityServiceMeasuredSealedStorageRequest {
  public let operation: SecurityServiceMeasuredSealedStorageOperation
  public let key: KernelKeyObjectCapability
  public let input: UnsafeRawBufferPointer
  public let output: UnsafeMutableRawBufferPointer

  public init(
    operation: SecurityServiceMeasuredSealedStorageOperation,
    key: KernelKeyObjectCapability,
    input: UnsafeRawBufferPointer,
    output: UnsafeMutableRawBufferPointer
  ) {
    self.operation = operation
    self.key = key
    self.input = input
    self.output = output
  }
}

func measuredSealedStorageUse(
  _ operation: SecurityServiceMeasuredSealedStorageOperation
) -> KernelKeyUse {
  switch operation {
  case .seal: return .seal
  case .open: return .open
  }
}

func measuredSealedStorageCanonicalShape(
  operation: SecurityServiceMeasuredSealedStorageOperation,
  input: UnsafeRawBufferPointer,
  output: UnsafeMutableRawBufferPointer,
  keyring: borrowing KernelKeyring
) -> Bool {
  guard outputDisjoint(from: input, into: output),
    keyring.storageIsDisjoint(from: input),
    keyring.storageIsDisjoint(
      from: UnsafeRawBufferPointer(
        start: output.baseAddress, count: output.count))
  else { return false }

  switch operation {
  case .seal:
    guard let total = sealedStorageByteCount(
      payloadBytes: input.count,
      contextBytes: bootMeasurementSealingContextBytes)
    else { return false }
    return output.count == total
  case .open:
    // The payload length is authenticated envelope data. The canonical
    // parser is the only correct judge of the exact output length; the
    // shape preflight here proves only the memory isolation needed before
    // that parser runs.
    return true
  }
}

func measuredSealedStorageCanonicalShape(
  _ request: SecurityServiceMeasuredSealedStorageRequest,
  keyring: borrowing KernelKeyring
) -> Bool {
  measuredSealedStorageCanonicalShape(
    operation: request.operation, input: request.input,
    output: request.output, keyring: keyring)
}

/// Perform one copied boot-measurement-bound sealed-storage operation.
///
/// The evaluation order is part of the security contract. Direct service
/// authority is proved first. Request memory shape is then canonicalized:
/// input and output are disjoint from each other and from keyring backing,
/// and sealing output has the exact length of a `TSD1` envelope whose
/// context is the fixed 32-byte measurement digest. Only after that shape is
/// proved is the object capability admitted for exactly `.seal` or `.open`.
///
/// `measurements` is trusted security-service state describing the running
/// boot. It is not copied from the client request and cannot be replaced by
/// a length, digest or byte string the client supplies. Sealing derives that
/// state's canonical context, draws sixteen nonce bytes from the machine
/// random source supplied by the service and writes the complete canonical
/// envelope; opening derives the same context and admits only an envelope
/// whose stored context and authentication tag prove the same boot state.
/// Nil means success and `request.output` is the complete plaintext or
/// envelope. Every failure writes no caller-visible output byte. Randomness
/// is consumed only by sealing, after authority, shape and capability
/// admission; random scratch is erased even when the source fails.
public func performSecurityServiceMeasuredSealedStorageOperation(
  keyring: borrowing KernelKeyring,
  request: SecurityServiceMeasuredSealedStorageRequest,
  measurements: BootMeasurements,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller,
  random: (UnsafeMutableRawBufferPointer) -> Bool
) -> SecurityServiceKeyOperationFailure? {
  if let failure = securityOperationServiceAdmissionFailure(
    admitSecurityOperation(
      .sealedStorage,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return failure
  }
  guard measuredSealedStorageCanonicalShape(request, keyring: keyring) else {
    return .malformedRequest
  }
  if let failure = securityOperationAdmissionFailure(
    kernelKeyUseAdmission(
      keyring: keyring, capability: request.key,
      use: measuredSealedStorageUse(request.operation)))
  {
    return failure
  }

  switch request.operation {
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
      sealStorageBoundToBootMeasurements(
        keyring: keyring, key: request.key, measurements: measurements,
        plaintext: request.input, nonce: nonceBytes, into: request.output)
    }
    withUnsafeMutableBytes(of: &nonce) { eraseSecurityOperationBytes($0) }
    return sealed ? nil : .operationFailed
  case .open:
    return openStorageBoundToBootMeasurements(
      keyring: keyring, key: request.key, measurements: measurements,
      sealed: request.input, into: request.output)
      ? nil : .operationFailed
  }
}

/// Perform one boot-measurement-bound sealed-storage operation named by
/// key-object custody rather than by a caller-assembled backend capability.
///
/// The order matches the generic object-first key operation plane. Direct
/// service authority is proved first and the complete memory shape second,
/// so neither malformed memory nor an unauthorized caller can be used as a
/// key-existence oracle. The object reference and narrowed rights are then
/// resolved through the fixed key-object table for exactly `.seal` or
/// `.open`; the lower measured-storage plane repeats canonical admission
/// immediately before consuming randomness or output. `measurements` remains
/// trusted security-service state, never client request bytes.
///
/// The object's provenance kind is deliberately not reinterpreted here. This
/// operation binds data to the running boot state; it is not the hardware
/// unseal proof that creates a `.sealedBoot` key. Any otherwise valid
/// sealing-key object whose narrowed rights admit the operation may use it,
/// while hardware-sealed keys still enter readiness only through their root-
/// of-trust custody boundary. Nil means success and every failure writes no
/// caller-visible output byte.
public func performSecurityServiceMeasuredSealedStorageObjectOperation(
  keyring: borrowing KernelKeyring,
  objects: borrowing KernelKeyObjectTable,
  objectReference: UInt64,
  rights: UInt64,
  operation: SecurityServiceMeasuredSealedStorageOperation,
  input: UnsafeRawBufferPointer,
  output: UnsafeMutableRawBufferPointer,
  measurements: BootMeasurements,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller,
  random: (UnsafeMutableRawBufferPointer) -> Bool
) -> SecurityServiceKeyOperationFailure? {
  if let failure = securityOperationServiceAdmissionFailure(
    admitSecurityOperation(
      .sealedStorage,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return failure
  }
  guard measuredSealedStorageCanonicalShape(
    operation: operation, input: input, output: output, keyring: keyring)
  else { return .malformedRequest }
  let use = measuredSealedStorageUse(operation)
  if let failure = securityOperationAdmissionFailure(
    objects.admission(
      objectReference: objectReference, rights: rights,
      use: use, keyring: keyring))
  {
    return failure
  }
  guard
    let capability = objects.capability(
      objectReference: objectReference, rights: rights, keyring: keyring)
  else { return .operationFailed }
  let request = SecurityServiceMeasuredSealedStorageRequest(
    operation: operation, key: capability, input: input, output: output)
  return performSecurityServiceMeasuredSealedStorageOperation(
    keyring: keyring, request: request, measurements: measurements,
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller, random: random)
}
