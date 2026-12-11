import TarwinBoot
import TarwinSecurity
import TarwinSecurityService

// TPM custody of measurement-sealed keys (Tarwin.md sections 5.2 and 25.7).
// A `TTK1` record is the portable encrypted representation of one key. This
// adapter is the transfer boundary: it loads that object under the boot
// storage parent, proves the canonical PolicyPCR measurement policy through a
// policy session, unseals exactly the keyring-class byte count, flushes the
// transient object before custody transfer and installs the clear bytes only
// into the kernel keyring. No key byte is returned through this interface.

/// The result of moving one TPM-sealed key into kernel keyring custody.
public enum TpmSealedKeyUnsealResult: Equatable, Sendable {
  /// The object unsealed, its transient copy was flushed and the keyring
  /// accepted the key under this backend reference.
  case installed(UInt64)
  /// Handle, record shape, class length or caller/keyring storage isolation
  /// was invalid before the TPM transaction. No port byte was written.
  case invalidRequest
  /// The at-rest bytes were not exactly one canonical `TTK1` record sealed
  /// to the supplied boot measurements. No port byte was written.
  case malformedRecord
  /// TPM2_Load did not produce the uniquely named transient object described
  /// by the record's public blob.
  case loadFailed
  /// TPM2_Unseal did not return exactly the keyring class's byte count. The
  /// adapter attempted to flush the loaded object before reporting failure.
  case unsealFailed
  /// Clear bytes were returned, but their transient TPM object could not be
  /// proved flushed. No keyring key was installed and every temporary clear
  /// copy was erased.
  case flushFailed
  /// The TPM transfer completed but the keyring refused installation, usually
  /// because it is full or a storage pair's halves are equal. The temporary
  /// clear copy was erased.
  case keyringRefused
}

/// The result of provisioning one TPM-sealed key into a portable `TTK1`
/// record. No clear key byte is returned through this interface.
public enum TpmSealedKeyProvisionResult: Equatable, Sendable {
  /// The TPM created the canonical child object and the output prefix holds
  /// exactly this many canonical record bytes.
  case sealed(byteCount: Int)
  /// Parent shape, scratch capacity, output capacity or memory isolation was
  /// invalid before randomness or the TPM transaction.
  case invalidRequest
  /// The machine random source did not fill the complete transfer secret.
  /// No TPM byte was written and partial secret scratch was erased.
  case randomUnavailable
  /// The TPM transaction did not produce a response. No record byte was
  /// written and command, response, port and clear-secret transfer copies
  /// were erased as far as their bounds are known.
  case createFailed
  /// A response arrived but was malformed, unsuccessful, trailing, for a
  /// substituted public object or outside the canonical bounded blob shape.
  case malformedResponse
  /// The validated blobs could not be serialized. Canonical validation makes
  /// this unreachable in a correct composition; it exists so the boundary
  /// never treats an incomplete record as success.
  case recordWriteFailed
}

@inline(never)
private func eraseTpmKeyTransferBytes(
  _ bytes: UnsafeMutableRawBufferPointer, count: Int
) {
  guard count > 0, count <= bytes.count else { return }
  for index in 0..<count { bytes[index] = 0 }
}

private func copyTpmKeyCommand<Port: TpmPort>(
  _ bytes: UnsafeMutableRawBufferPointer, count: Int, into port: inout Port
) {
  for index in 0..<count { port.putByte(UInt64(index), value: bytes[index]) }
}

private func receiveTpmKeyResponse<Port: TpmPort>(
  from port: inout Port, received: UInt64,
  into responseScratch: UnsafeMutableRawBufferPointer
) -> Int? {
  guard let count = Int(exactly: received), count >= 0,
    count <= responseScratch.count, UInt64(count) <= port.byteCount()
  else { return nil }
  for index in 0..<count { responseScratch[index] = port.byteAt(UInt64(index)) }
  return count
}

private func flushTpmKeyHandle<Port: TpmPort>(
  handle: UInt32, isPolicySession: Bool, port: inout Port,
  commandScratch: UnsafeMutableRawBufferPointer,
  responseScratch: UnsafeMutableRawBufferPointer,
  portEraseCount: inout Int, responseEraseCount: inout Int
) -> Bool {
  let encoded = isPolicySession
    ? encodeTarwinTpmFlushPolicySessionCommand(sessionHandle: handle, into: commandScratch)
    : encodeTarwinTpmFlushContextCommand(objectHandle: handle, into: commandScratch)
  guard encoded == tarwinTpmFlushContextCommandByteCount(),
    port.byteCount() >= UInt64(tarwinTpmFlushContextCommandByteCount())
  else { return false }
  copyTpmKeyCommand(
    commandScratch, count: tarwinTpmFlushContextCommandByteCount(), into: &port)
  portEraseCount = max(portEraseCount, tarwinTpmFlushContextCommandByteCount())
  let received64 = port.submit(UInt64(tarwinTpmFlushContextCommandByteCount()))
  if let reported = Int(exactly: received64) { portEraseCount = max(portEraseCount, reported) }
  guard let received = receiveTpmKeyResponse(
    from: &port, received: received64, into: responseScratch)
  else { return false }
  responseEraseCount = max(responseEraseCount, received)
  portEraseCount = max(portEraseCount, received)
  return tarwinTpmFlushContextResponseValid(
    UnsafeRawBufferPointer(start: responseScratch.baseAddress, count: received))
}

/// Provision one new key as a TPM measurement-sealed `TTK1` record.
///
/// This is the TPM counterpart of secure-element measured-key provisioning.
/// Machine randomness is drawn directly into pinned `secretScratch` after
/// parent, class, measurement-public-shape, scratch-capacity, output-capacity
/// and isolation proofs. The secret is never installed in the kernel keyring
/// and never returned: exactly one TPM2_Create transaction turns it into a
/// hierarchy-encrypted child object whose canonical public blob binds the
/// supplied five boot measurements through the PolicyPCR authPolicy. Command,
/// response, port and clear-secret transfer copies are erased on every path
/// after randomness is entered. No transient TPM object exists after
/// TPM2_Create, so no flush transaction is needed.
///
/// `output` must have `tarwinTpmSealedKeyProvisioningOutputCapacity()` bytes
/// before randomness is consumed. Success uses only the returned prefix, so
/// the fixed staging capacity never becomes part of the at-rest record.
/// Failure before serialization writes no output byte. The response is
/// accepted only when its public blob is byte-identical to the canonical
/// measurement-bound public blob sent in the command; a substituted object is
/// not evidence. `random` is trusted machine randomness supplied by the
/// security service, never client-controlled bytes.
public func provisionTpmSealedKey<Port: TpmPort>(
  port: inout Port,
  parentHandle: UInt32,
  keyClass: KeyringKeyClass,
  sealedTo bootMeasurements: BootMeasurements,
  random: (UnsafeMutableRawBufferPointer) -> Bool,
  commandScratch: UnsafeMutableRawBufferPointer,
  responseScratch: UnsafeMutableRawBufferPointer,
  secretScratch: UnsafeMutableRawBufferPointer,
  publicScratch: UnsafeMutableRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> TpmSealedKeyProvisionResult {
  let keyBytes = keyClass.byteCount
  guard tarwinTpmObjectHandleAdmitted(parentHandle),
    let commandBytes = tarwinTpmCreateCommandByteCount(secretBytes: keyBytes),
    commandScratch.count >= commandBytes,
    responseScratch.count >= 4096,
    secretScratch.count >= keyBytes,
    publicScratch.count >= tarwinTpmMeasuredSealedPublicBlobByteCount(),
    output.count >= tarwinTpmSealedKeyProvisioningOutputCapacity(),
    tarwinTpmKeyProvisioningStorageDisjoint(
      publicScratch: publicScratch, secretScratch: secretScratch,
      commandScratch: commandScratch, responseScratch: responseScratch,
      output: output),
    port.byteCount() >= 4096
  else { return .invalidRequest }

  var commandEraseCount = 0
  var responseEraseCount = 0
  var portEraseCount = 0
  defer {
    eraseTpmKeyTransferBytes(secretScratch, count: keyBytes)
    eraseTpmKeyTransferBytes(commandScratch, count: commandEraseCount)
    eraseTpmKeyTransferBytes(responseScratch, count: responseEraseCount)
    let eraseEnd = min(portEraseCount, Int(exactly: min(port.byteCount(), UInt64(Int.max))) ?? 0)
    if eraseEnd > 0 {
      for index in 0..<eraseEnd { port.putByte(UInt64(index), value: 0) }
    }
  }

  let publicStorage = UnsafeMutableRawBufferPointer(
    start: publicScratch.baseAddress,
    count: tarwinTpmMeasuredSealedPublicBlobByteCount())
  guard writeTarwinTpmMeasuredSealedPublicBlob(
    measurements: bootMeasurements, into: publicStorage)
  else { return .invalidRequest }
  let publicBlob = UnsafeRawBufferPointer(publicStorage)
  let secret = UnsafeMutableRawBufferPointer(
    start: secretScratch.baseAddress, count: keyBytes)
  guard random(secret) else { return .randomUnavailable }

  guard encodeTarwinTpmCreateCommand(
    parentHandle: parentHandle, secret: UnsafeRawBufferPointer(secret),
    publicBlob: publicBlob, into: commandScratch) == commandBytes
  else { return .createFailed }
  commandEraseCount = commandBytes
  copyTpmKeyCommand(commandScratch, count: commandBytes, into: &port)
  portEraseCount = max(portEraseCount, commandBytes)
  let received64 = port.submit(UInt64(commandBytes))
  if let reported = Int(exactly: received64) { portEraseCount = max(portEraseCount, reported) }
  guard let received = receiveTpmKeyResponse(
    from: &port, received: received64, into: responseScratch)
  else { return .createFailed }
  responseEraseCount = max(responseEraseCount, received)
  portEraseCount = max(portEraseCount, received)

  let response = UnsafeRawBufferPointer(
    start: responseScratch.baseAddress, count: received)
  guard let created = decodeTarwinTpmCreateResponse(
    response, expectedPublicBlob: publicBlob),
    let recordBytes = tarwinTpmSealedKeyRecordByteCount(
      publicBlobBytes: created.publicBlob.count,
      privateBlobBytes: created.privateBlob.count),
    recordBytes <= output.count
  else { return .malformedResponse }

  let responsePublic = UnsafeRawBufferPointer(
    start: responseScratch.baseAddress.map { $0 + created.publicBlob.lowerBound },
    count: created.publicBlob.count)
  let responsePrivate = UnsafeRawBufferPointer(
    start: responseScratch.baseAddress.map { $0 + created.privateBlob.lowerBound },
    count: created.privateBlob.count)
  let recordOutput = UnsafeMutableRawBufferPointer(
    start: output.baseAddress, count: recordBytes)
  guard writeTarwinTpmSealedKeyRecord(
    keyClass: keyClass, publicBlob: responsePublic,
    privateBlob: responsePrivate, into: recordOutput) == recordBytes
  else { return .recordWriteFailed }
  return .sealed(byteCount: recordBytes)
}

private enum TpmSealedKeyUnsealPreflight {
  case invalidRequest
  case malformedRecord
  case admitted(TarwinTpmSealedKeyRecord, Int, Int)
}

/// Validate every property of a TPM unseal transfer that can be known before
/// the first port byte. The object-table composition uses the same proof to
/// order malformed public evidence and memory shape before capacity admission;
/// the raw keyring composition repeats it at its own boundary because either
/// entry point may be reached without the other.
private func preflightTpmSealedKeyUnseal<Port: TpmPort>(
  port: borrowing Port,
  parentHandle: UInt32,
  record: UnsafeRawBufferPointer,
  nonceCaller: UnsafeRawBufferPointer,
  sealedTo bootMeasurements: BootMeasurements,
  keyring: borrowing KernelKeyring,
  commandScratch: UnsafeMutableRawBufferPointer,
  responseScratch: UnsafeMutableRawBufferPointer,
  secretScratch: UnsafeMutableRawBufferPointer
) -> TpmSealedKeyUnsealPreflight {
  guard tarwinTpmObjectHandleAdmitted(parentHandle), nonceCaller.count == 32
  else { return .invalidRequest }
  guard let parsed = parseTarwinTpmSealedKeyRecord(record) else { return .malformedRecord }
  let keyBytes = parsed.keyClass.byteCount
  let publicBlob = UnsafeRawBufferPointer(
    start: record.baseAddress.map { $0 + parsed.publicBlob.lowerBound },
    count: parsed.publicBlob.count)
  let privateBlob = UnsafeRawBufferPointer(
    start: record.baseAddress.map { $0 + parsed.privateBlob.lowerBound },
    count: parsed.privateBlob.count)
  guard tarwinTpmPublicBlobSealedToMeasurements(publicBlob, measurements: bootMeasurements)
  else { return .malformedRecord }
  guard let loadCommandBytes = tarwinTpmLoadCommandByteCount(
    publicBlobBytes: publicBlob.count, privateBlobBytes: privateBlob.count),
    secretScratch.count >= keyBytes,
    commandScratch.count >= max(
      max(loadCommandBytes, tarwinTpmPolicyUnsealCommandByteCount()),
      max(
        max(tarwinTpmPolicySessionStartCommandByteCount(), tarwinTpmPolicyPCRCommandByteCount()),
        tarwinTpmFlushContextCommandByteCount())),
    responseScratch.count >= 85 + keyBytes,
    outputDisjoint(from: nonceCaller, into: commandScratch),
    outputDisjoint(from: nonceCaller, into: responseScratch),
    outputDisjoint(from: nonceCaller, into: secretScratch),
    tarwinTpmKeyTransferStorageDisjoint(
      record: record, commandScratch: commandScratch,
      responseScratch: responseScratch, secretScratch: secretScratch),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(commandScratch)),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(responseScratch)),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(secretScratch)),
    port.byteCount() >= UInt64(loadCommandBytes)
  else { return .invalidRequest }
  return .admitted(parsed, keyBytes, loadCommandBytes)
}

/// Unseal one canonical `TTK1` TPM object into the kernel keyring.
///
/// `parentHandle` is the boot storage-primary object under which the record's
/// child was created. The record's public object is checked against the exact
/// canonical measurement-policy shape before the first port byte, including
/// its PolicyPCR digest for `bootMeasurements`; a weaker password-only object
/// or one sealed to another boot state is malformed input, not a TPM probing
/// opportunity. `nonceCaller` must be exactly 32 unpredictable bytes supplied
/// by the boot caller. It is public session transcript material, not key
/// material, but freshness binds the command and authenticated response to
/// this one transfer. `secretScratch` must hold at least the keyring class's
/// byte count and is pinned kernel memory outside the keyring backing. It is
/// erased on every path after the transfer is entered. `responseScratch` must
/// hold the complete canonical response for that class (85 bytes plus the key
/// byte count). Scratch intervals, the
/// record, the nonce and keyring backing must be disjoint as documented by
/// the storage-isolation helper.
///
/// There are exactly five serialized TPM transactions on the success path:
/// Load, StartAuthSession, PolicyPCR, Unseal and FlushContext. StartAuthSession
/// creates an unsalted unbound SHA-256 policy session; PolicyPCR advances it
/// using the canonical PCRs 8-through-12 selection and measured-boot digest;
/// Unseal consumes it with a correct session HMAC; FlushContext removes the
/// transient object. Failure before Load writes no port byte. Failure after
/// session creation best-effort flushes that session, and failure after Load
/// best-effort flushes the object. `.flushFailed` deliberately does not
/// install the key because a live second TPM object able to produce the same
/// clear bytes would remain. No key byte is returned through this interface.
public func unsealTpmSealedKeyIntoKeyring<Port: TpmPort>(
  port: inout Port,
  parentHandle: UInt32,
  record: UnsafeRawBufferPointer,
  nonceCaller: UnsafeRawBufferPointer,
  sealedTo bootMeasurements: BootMeasurements,
  keyring: inout KernelKeyring,
  commandScratch: UnsafeMutableRawBufferPointer,
  responseScratch: UnsafeMutableRawBufferPointer,
  secretScratch: UnsafeMutableRawBufferPointer
) -> TpmSealedKeyUnsealResult {
  let preflight = preflightTpmSealedKeyUnseal(
    port: port, parentHandle: parentHandle, record: record, nonceCaller: nonceCaller,
    sealedTo: bootMeasurements, keyring: keyring,
    commandScratch: commandScratch, responseScratch: responseScratch,
    secretScratch: secretScratch)
  guard case let .admitted(parsed, keyBytes, loadCommandBytes) = preflight else {
    if case .malformedRecord = preflight { return .malformedRecord }
    return .invalidRequest
  }
  let publicBlob = UnsafeRawBufferPointer(
    start: record.baseAddress.map { $0 + parsed.publicBlob.lowerBound },
    count: parsed.publicBlob.count)
  let privateBlob = UnsafeRawBufferPointer(
    start: record.baseAddress.map { $0 + parsed.privateBlob.lowerBound },
    count: parsed.privateBlob.count)

  var commandEraseCount = 0
  var responseEraseCount = 0
  var portEraseCount = 0
  defer {
    eraseTpmKeyTransferBytes(secretScratch, count: keyBytes)
    eraseTpmKeyTransferBytes(commandScratch, count: commandEraseCount)
    eraseTpmKeyTransferBytes(responseScratch, count: responseEraseCount)
    let eraseEnd = min(portEraseCount, Int(exactly: min(port.byteCount(), UInt64(Int.max))) ?? 0)
    if eraseEnd > 0 {
      for index in 0..<eraseEnd { port.putByte(UInt64(index), value: 0) }
    }
  }

  guard encodeTarwinTpmLoadCommand(
    parentHandle: parentHandle, publicBlob: publicBlob, privateBlob: privateBlob,
    into: commandScratch) == loadCommandBytes
  else { return .invalidRequest }
  commandEraseCount = loadCommandBytes
  copyTpmKeyCommand(commandScratch, count: loadCommandBytes, into: &port)
  portEraseCount = max(portEraseCount, loadCommandBytes)
  let loadReceived64 = port.submit(UInt64(loadCommandBytes))
  if let reported = Int(exactly: loadReceived64) { portEraseCount = max(portEraseCount, reported) }
  guard let loadReceived = receiveTpmKeyResponse(
    from: &port, received: loadReceived64, into: responseScratch)
  else { return .loadFailed }
  responseEraseCount = max(responseEraseCount, loadReceived)
  portEraseCount = max(portEraseCount, loadReceived)
  guard let objectHandle = decodeTarwinTpmLoadResponse(
    UnsafeRawBufferPointer(start: responseScratch.baseAddress, count: loadReceived),
    expectedPublicBlob: publicBlob)
  else { return .loadFailed }

  func failAfterLoad(_ result: TpmSealedKeyUnsealResult) -> TpmSealedKeyUnsealResult {
    _ = flushTpmKeyHandle(
      handle: objectHandle, isPolicySession: false, port: &port,
      commandScratch: commandScratch, responseScratch: responseScratch,
      portEraseCount: &portEraseCount, responseEraseCount: &responseEraseCount)
    return result
  }

  var objectName = InlineArray<34, UInt8>(repeating: 0)
  let wroteName = withUnsafeMutableBytes(of: &objectName) { name in
    writeTarwinTpmObjectName(publicBlob: publicBlob, into: name)
  }
  guard wroteName else { return failAfterLoad(.unsealFailed) }

  guard encodeTarwinTpmPolicySessionStartCommand(
    nonceCaller: nonceCaller, into: commandScratch)
      == tarwinTpmPolicySessionStartCommandByteCount(),
    port.byteCount() >= UInt64(tarwinTpmPolicySessionStartCommandByteCount())
  else { return failAfterLoad(.unsealFailed) }
  commandEraseCount = max(commandEraseCount, tarwinTpmPolicySessionStartCommandByteCount())
  copyTpmKeyCommand(
    commandScratch, count: tarwinTpmPolicySessionStartCommandByteCount(), into: &port)
  portEraseCount = max(portEraseCount, tarwinTpmPolicySessionStartCommandByteCount())
  let sessionReceived64 = port.submit(UInt64(tarwinTpmPolicySessionStartCommandByteCount()))
  if let reported = Int(exactly: sessionReceived64) { portEraseCount = max(portEraseCount, reported) }
  guard let sessionReceived = receiveTpmKeyResponse(
    from: &port, received: sessionReceived64, into: responseScratch),
    let session = decodeTarwinTpmPolicySessionStartResponse(
      UnsafeRawBufferPointer(start: responseScratch.baseAddress, count: sessionReceived))
  else { return failAfterLoad(.unsealFailed) }
  responseEraseCount = max(responseEraseCount, sessionReceived)
  portEraseCount = max(portEraseCount, sessionReceived)

  var policySessionMayExist = true
  func failWithSessionAndObject(_ result: TpmSealedKeyUnsealResult) -> TpmSealedKeyUnsealResult {
    if policySessionMayExist {
      _ = flushTpmKeyHandle(
        handle: session.handle, isPolicySession: true, port: &port,
        commandScratch: commandScratch, responseScratch: responseScratch,
        portEraseCount: &portEraseCount, responseEraseCount: &responseEraseCount)
      policySessionMayExist = false
    }
    return failAfterLoad(result)
  }

  guard encodeTarwinTpmPolicyPCRCommand(
    sessionHandle: session.handle, measurements: bootMeasurements, into: commandScratch)
      == tarwinTpmPolicyPCRCommandByteCount(),
    port.byteCount() >= UInt64(tarwinTpmPolicyPCRCommandByteCount())
  else { return failWithSessionAndObject(.unsealFailed) }
  commandEraseCount = max(commandEraseCount, tarwinTpmPolicyPCRCommandByteCount())
  copyTpmKeyCommand(commandScratch, count: tarwinTpmPolicyPCRCommandByteCount(), into: &port)
  portEraseCount = max(portEraseCount, tarwinTpmPolicyPCRCommandByteCount())
  let policyReceived64 = port.submit(UInt64(tarwinTpmPolicyPCRCommandByteCount()))
  if let reported = Int(exactly: policyReceived64) { portEraseCount = max(portEraseCount, reported) }
  guard let policyReceived = receiveTpmKeyResponse(
    from: &port, received: policyReceived64, into: responseScratch),
    tarwinTpmPolicyPCRResponseValid(
      UnsafeRawBufferPointer(start: responseScratch.baseAddress, count: policyReceived))
  else { return failWithSessionAndObject(.unsealFailed) }
  responseEraseCount = max(responseEraseCount, policyReceived)
  portEraseCount = max(portEraseCount, policyReceived)

  var unsealCommandCount: Int?
  var sessionNonce = session.nonceTPM
  withUnsafeBytes(of: &objectName) { objectNameBytes in
    withUnsafeBytes(of: &sessionNonce) { tpmNonceBytes in
      unsealCommandCount = encodeTarwinTpmPolicyUnsealCommand(
        objectHandle: objectHandle, objectName: objectNameBytes,
        sessionHandle: session.handle, nonceCaller: nonceCaller,
        nonceTPM: tpmNonceBytes, into: commandScratch)
    }
  }
  guard unsealCommandCount == tarwinTpmPolicyUnsealCommandByteCount(),
    port.byteCount() >= UInt64(tarwinTpmPolicyUnsealCommandByteCount())
  else { return failWithSessionAndObject(.unsealFailed) }
  commandEraseCount = max(commandEraseCount, tarwinTpmPolicyUnsealCommandByteCount())
  copyTpmKeyCommand(
    commandScratch, count: tarwinTpmPolicyUnsealCommandByteCount(), into: &port)
  portEraseCount = max(portEraseCount, tarwinTpmPolicyUnsealCommandByteCount())
  let unsealReceived64 = port.submit(UInt64(tarwinTpmPolicyUnsealCommandByteCount()))
  if let reported = Int(exactly: unsealReceived64) { portEraseCount = max(portEraseCount, reported) }
  guard let unsealReceived = receiveTpmKeyResponse(
    from: &port, received: unsealReceived64, into: responseScratch)
  else { return failWithSessionAndObject(.unsealFailed) }
  responseEraseCount = max(responseEraseCount, unsealReceived)
  portEraseCount = max(portEraseCount, unsealReceived)
  // A successfully decoded response has zero session attributes: the TPM
  // consumed the policy session even when its payload length is wrong for
  // the key class. If authentication decoding fails the transport state is
  // uncertain, so retaining the possibility of a live session is correct.
  let unsealedCount = decodeTarwinTpmPolicyUnsealResponse(
    UnsafeRawBufferPointer(start: responseScratch.baseAddress, count: unsealReceived),
    nonceCaller: nonceCaller, into: secretScratch)
  if unsealedCount != nil { policySessionMayExist = false }

  guard flushTpmKeyHandle(
    handle: objectHandle, isPolicySession: false, port: &port,
    commandScratch: commandScratch, responseScratch: responseScratch,
    portEraseCount: &portEraseCount, responseEraseCount: &responseEraseCount)
  else {
    if policySessionMayExist {
      _ = flushTpmKeyHandle(
        handle: session.handle, isPolicySession: true, port: &port,
        commandScratch: commandScratch, responseScratch: responseScratch,
        portEraseCount: &portEraseCount, responseEraseCount: &responseEraseCount)
    }
    return .flushFailed
  }
  if policySessionMayExist {
    _ = flushTpmKeyHandle(
      handle: session.handle, isPolicySession: true, port: &port,
      commandScratch: commandScratch, responseScratch: responseScratch,
      portEraseCount: &portEraseCount, responseEraseCount: &responseEraseCount)
    return .unsealFailed
  }

  guard unsealedCount == keyBytes else { return .unsealFailed }
  guard let reference = keyring.install(
    material: UnsafeMutableRawBufferPointer(start: secretScratch.baseAddress, count: keyBytes),
    as: parsed.keyClass)
  else { return .keyringRefused }
  return .installed(reference)
}

/// Unseal one TPM-sealed boot key and immediately mint its non-copyable
/// measurement-bound kernel key object.
///
/// The fresh kernel object identifier and 32-byte fresh caller nonce are
/// validated before the first TPM byte.
/// On hardware, malformed-record, flush or keyring failure no object exists;
/// if object minting unexpectedly fails after installation, the raw keyring
/// reference is destroyed rather than escaping this composition. A nonzero
/// result object records exactly `bootMeasurements` as its binding and starts
/// ready because the hardware unseal proof has already completed. The caller
/// must pass the measurements whose policy created the object. The transport
/// refuses records whose public authPolicy is not the canonical PolicyPCR
/// digest for exactly those measurements, so minting the kernel object cannot
/// outrun the hardware policy evidence.
public func unsealTpmSealedKeyObject<Port: TpmPort>(
  port: inout Port,
  parentHandle: UInt32,
  record: UnsafeRawBufferPointer,
  nonceCaller: UnsafeRawBufferPointer,
  keyring: inout KernelKeyring,
  objectID: UInt64,
  sealedTo bootMeasurements: BootMeasurements,
  commandScratch: UnsafeMutableRawBufferPointer,
  responseScratch: UnsafeMutableRawBufferPointer,
  secretScratch: UnsafeMutableRawBufferPointer
) -> KernelKey? {
  guard objectID != 0 else { return nil }
  let result = unsealTpmSealedKeyIntoKeyring(
    port: &port, parentHandle: parentHandle, record: record, nonceCaller: nonceCaller,
    sealedTo: bootMeasurements, keyring: &keyring,
    commandScratch: commandScratch, responseScratch: responseScratch,
    secretScratch: secretScratch)
  guard case .installed(let reference) = result else { return nil }
  guard let key = KernelKey(
    unsealedBootKey: objectID, reference: reference, sealedTo: bootMeasurements)
  else {
    _ = keyring.destroy(reference)
    return nil
  }
  return key
}

/// The result of TPM measurement-sealed unseal directly into fixed key-object
/// custody.
public enum TpmSealedKeyObjectTableUnsealResult: Equatable, Sendable {
  /// The object unsealed, its transient TPM copy was flushed, the keyring
  /// accepted the key and exactly one fixed-table object now owns it. The
  /// associated value is the generation-checked object reference; no raw
  /// keyring reference left the composition.
  case installed(objectReference: UInt64)
  /// The requested maximum key-type rights cannot describe a `.sealedBoot`
  /// object for the record's key class. No TPM byte was written.
  case malformedCustodyRequest
  /// The fixed object table has no free object row. No TPM byte was written.
  case objectTableFull
  /// The keyring has no free backend slot. No TPM byte was written.
  case keyringFull
  /// The canonical transfer did not install a key. The precise record,
  /// memory-shape, transport, policy-session, flush or keyring outcome of
  /// the lower custody boundary is preserved.
  case unsealIncomplete(TpmSealedKeyUnsealResult)
  /// The prevalidated object mint unexpectedly failed after keyring
  /// installation. The backend copy was destroyed immediately rather than
  /// escaping as unowned custody.
  case objectInstallFailed
}

/// Unseal one TPM measurement-sealed key directly into the fixed key-object
/// table as one hardware-custody boundary.
///
/// This is the object-first form of `unsealTpmSealedKeyObject` for kernels
/// whose persistent key custody is `KernelKeyObjectTable` rather than a
/// caller-held object value. Every fact independent of object capacity is
/// proved first: parent-handle shape, nonce shape, canonical `TTK1` record
/// shape, the record's exact measurement-policy binding, transfer-memory
/// capacity and isolation, keyring-backing isolation and transport capacity.
/// A malformed or wrongly sealed record therefore cannot use table or keyring
/// fullness as an oracle and never reaches the TPM. The composition then
/// proves that a `.sealedBoot` object with `maximumTypeRights` can be
/// represented and that the keyring has backend capacity, so either resource
/// exhaustion is reported before the Load transaction rather than after the
/// hardware policy has been exercised.
///
/// When the record's class is `.storagePair`, `volumeIdentity` is mandatory
/// trusted mount state because the unsealed XTS pair is a volume key. The
/// object stores that exact mount binding; non-storage classes must leave it
/// nil. The record cannot carry this fact in its current wire form, so it is
/// supplied by the trusted composition rather than decoded from request bytes.
///
/// The lower transfer still performs exactly the canonical Load,
/// StartAuthSession, PolicyPCR, Unseal and FlushContext sequence and erases
/// transport and clear-secret copies on every entered path. Success installs
/// exactly one `.sealedBoot` object whose measurement binding is the trusted
/// boot state supplied to the TPM policy proof. Object provenance is custody
/// evidence, not a replacement for the TPM's measurement enforcement. A
/// defensive object-install failure after keyring installation destroys the
/// backend copy immediately; no raw backend authority escapes on any path.
public func unsealTpmSealedKeyObject<Port: TpmPort>(
  port: inout Port,
  parentHandle: UInt32,
  record: UnsafeRawBufferPointer,
  nonceCaller: UnsafeRawBufferPointer,
  keyring: inout KernelKeyring,
  objects: inout KernelKeyObjectTable,
  maximumTypeRights: UInt64,
  sealedTo bootMeasurements: BootMeasurements,
  volumeIdentity: FilesystemVolumeIdentity? = nil,
  commandScratch: UnsafeMutableRawBufferPointer,
  responseScratch: UnsafeMutableRawBufferPointer,
  secretScratch: UnsafeMutableRawBufferPointer
) -> TpmSealedKeyObjectTableUnsealResult {
  let preflight = preflightTpmSealedKeyUnseal(
    port: port, parentHandle: parentHandle, record: record, nonceCaller: nonceCaller,
    sealedTo: bootMeasurements, keyring: keyring,
    commandScratch: commandScratch, responseScratch: responseScratch,
    secretScratch: secretScratch)
  guard case let .admitted(parsed, _, _) = preflight else {
    if case .malformedRecord = preflight {
      return .unsealIncomplete(.malformedRecord)
    }
    return .unsealIncomplete(.invalidRequest)
  }
  guard objects.installationObjectShapeValid(
    kind: .sealedBoot, keyClass: parsed.keyClass,
    maximumTypeRights: maximumTypeRights, sealedTo: bootMeasurements,
    volumeIdentity: volumeIdentity)
  else { return .malformedCustodyRequest }
  guard objects.liveCount < objects.capacity else { return .objectTableFull }
  guard keyring.liveCount < keyring.capacity else { return .keyringFull }

  let result = unsealTpmSealedKeyIntoKeyring(
    port: &port, parentHandle: parentHandle, record: record, nonceCaller: nonceCaller,
    sealedTo: bootMeasurements, keyring: &keyring,
    commandScratch: commandScratch, responseScratch: responseScratch,
    secretScratch: secretScratch)
  guard case .installed(let backendReference) = result else {
    return .unsealIncomplete(result)
  }
  guard
    let objectReference = objects.install(
      kind: .sealedBoot, backendReference: backendReference,
      maximumTypeRights: maximumTypeRights,
      keyring: keyring, sealedTo: bootMeasurements,
      volumeIdentity: volumeIdentity)
  else {
    _ = keyring.destroy(backendReference)
    return .objectInstallFailed
  }
  return .installed(objectReference: objectReference)
}
