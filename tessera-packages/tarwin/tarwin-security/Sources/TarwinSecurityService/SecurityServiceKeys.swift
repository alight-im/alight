import TarwinSecurity

// Security-service custody compositions for keys and sealed storage. The
// primitives in TarwinSecurity are deliberately exact about keys, bytes and
// failure, but they leave two custody choices to the service: where fresh
// salt and nonce bytes come from, and how a credential-unlocked user key is
// returned to locked custody. These compositions make both choices canonical
// so no caller can reuse a nonce, guess a salt format incorrectly or leave
// clear user-key material behind after one operation.

/// Overwrite secret or single-use bytes. The separate no-inline boundary is
/// kept even for bytes later published in a blob header because callers must
/// be able to treat the local copy as consumed rather than shared state.
@inline(never)
func eraseSecurityOperationBytes(_ bytes: UnsafeMutableRawBufferPointer) {
  for index in 0..<bytes.count { bytes[index] = 0 }
}

private func writeSecurityOperationLe32(
  _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int
) {
  for byte in 0..<4 {
    output[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt32(byte * 8))
  }
}

/// Generate one user key, enroll it under `credential` and write its
/// canonical `TUK1` record as one custody operation.
///
/// The salt is sixteen fresh bytes drawn inside the service operation rather
/// than supplied by the caller, so two enrollments cannot accidentally share
/// password-stretching input. The key itself is generated directly into
/// keyring storage. If record production fails after generation, the new key
/// is destroyed before nil is returned: enrollment never leaves an unnamed
/// live key behind. The returned reference is the live enrolled key. It is
/// installed through the wrapped form, so it can later be relocked and the
/// same reference can be unlocked again; the bytes in `output` are its
/// at-rest recovery form for later imports. Retiring the live key does not
/// retire the record.
///
/// Nil writes no output byte. Shape, iteration, output-length, disjointness
/// and keyring-backing validation run before randomness or a keyring slot is
/// consumed. `random` must fill the whole buffer it is given and is the
/// machine random source selected by the security service, never user input.
public func enrollGeneratedUserKey(
  as keyClass: KeyringKeyClass,
  credential: UnsafeRawBufferPointer,
  iterations: UInt32,
  keyring: inout KernelKeyring,
  random: (UnsafeMutableRawBufferPointer) -> Bool,
  into output: UnsafeMutableRawBufferPointer
) -> UInt64? {
  let recordBytes = userKeyEnrollmentByteCount(keyClass)
  guard !credential.isEmpty, userCredentialIterationsAdmissible(iterations),
    output.count == recordBytes, recordBytes <= 100,
    outputDisjoint(from: credential, into: output),
    keyring.storageIsDisjoint(from: credential),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(output))
  else { return nil }

  var saltStorage = InlineArray<16, UInt8>(repeating: 0)
  let saltReady = withUnsafeMutableBytes(of: &saltStorage) { salt in
    random(salt)
  }
  guard saltReady else {
    withUnsafeMutableBytes(of: &saltStorage) { eraseSecurityOperationBytes($0) }
    return nil
  }

  guard let generated = keyring.generate(as: keyClass, fill: random) else {
    withUnsafeMutableBytes(of: &saltStorage) { eraseSecurityOperationBytes($0) }
    return nil
  }

  // The largest current record is 28 + 64 + 8 = 100 bytes. Staging it in
  // fixed storage lets every fallible keyring transition complete before one
  // caller-visible output byte exists.
  var recordStorage = InlineArray<100, UInt8>(repeating: 0)
  var enrolledKey: UInt64?
  withUnsafeMutableBytes(of: &recordStorage) { wholeRecord in
    let record = UnsafeMutableRawBufferPointer(rebasing: wholeRecord[0..<recordBytes])
    let wrappedRange = userKeyEnrollmentHeaderBytes..<recordBytes
    var stretched = InlineArray<32, UInt8>(repeating: 0)
    let wrappingReference: UInt64? = withUnsafeMutableBytes(of: &stretched) { stretchedBytes in
      let stretchedCredential = withUnsafeBytes(of: &saltStorage) { salt in
        userCredentialStretch(
          credential: credential, salt: salt, iterations: iterations, into: stretchedBytes)
      }
      guard stretchedCredential else { return nil }
      return keyring.install(material: stretchedBytes, as: .wrapping)
    }
    withUnsafeMutableBytes(of: &stretched) { eraseSecurityOperationBytes($0) }

    var generatedDestroyed = false
    if let wrapping = wrappingReference {
      let wrapped = keyring.wrap(
        generated, under: wrapping,
        into: UnsafeMutableRawBufferPointer(rebasing: record[wrappedRange]))
      if wrapped {
        record[0] = userKeyEnrollmentMagic0
        record[1] = userKeyEnrollmentMagic1
        record[2] = userKeyEnrollmentMagic2
        record[3] = userKeyEnrollmentMagic3
        writeSecurityOperationLe32(iterations, into: record, at: 4)
        record[8] = keyClass.rawValue
        for byte in 9..<12 { record[byte] = 0 }
        withUnsafeBytes(of: &saltStorage) { salt in
          for byte in 0..<userCredentialSaltBytes { record[12 + byte] = salt[byte] }
        }

        // The temporary generated copy has done its work once the wrapped
        // form exists. Destroy it before creating the enrolled object so two
        // clear copies never survive an install or unlock failure.
        _ = keyring.destroy(generated)
        generatedDestroyed = true

        if let enrolled = keyring.installLocked(
          wrapped: UnsafeRawBufferPointer(rebasing: record[wrappedRange]), as: keyClass)
        {
          if keyring.unlock(enrolled, under: wrapping) {
            for byte in 0..<recordBytes { output[byte] = record[byte] }
            enrolledKey = enrolled
          } else {
            _ = keyring.destroy(enrolled)
          }
        }
      }
      _ = keyring.destroy(wrapping)
    }
    if !generatedDestroyed { _ = keyring.destroy(generated) }
  }
  withUnsafeMutableBytes(of: &recordStorage) { eraseSecurityOperationBytes($0) }
  withUnsafeMutableBytes(of: &saltStorage) { eraseSecurityOperationBytes($0) }
  return enrolledKey
}

/// Unlock an already enrolled user keyring entry with `credential`.
///
/// `unlockUserKey` imports a record as a fresh keyring object when a boot or
/// service session first needs it. This is the different session operation:
/// `key` already names the locked keyring entry whose wrapped bytes came
/// from `record`, and the credential must unlock that same entry. The record
/// is shape-validated and its class compared before any stretching cost is
/// incurred. The stretched credential becomes a temporary wrapping key only
/// for the unlock and is destroyed on every path, exactly as in enrollment.
///
/// False means the record is malformed, the key is absent or of another
/// class, the credential or record bytes overlap keyring backing, the
/// credential is wrong, the record belongs to another key or the keyring is
/// too full for the temporary credential key. Wrong credential and wrong
/// record are indistinguishable: both leave `key` locked.
public func unlockEnrolledUserKey(
  _ key: UInt64,
  record: UnsafeRawBufferPointer,
  credential: UnsafeRawBufferPointer,
  keyring: inout KernelKeyring
) -> Bool {
  guard keyring.storageIsDisjoint(from: record), keyring.storageIsDisjoint(from: credential),
    let facts = userKeyEnrollmentFacts(record),
    keyring.keyClass(of: key) == facts.keyClass
  else { return false }

  var stretched = InlineArray<32, UInt8>(repeating: 0)
  let reference: UInt64? = withUnsafeMutableBytes(of: &stretched) { stretchedBytes in
    guard userCredentialStretch(
      credential: credential,
      salt: UnsafeRawBufferPointer(rebasing: record[facts.saltRange]),
      iterations: facts.iterations, into: stretchedBytes)
    else { return nil }
    return keyring.install(material: stretchedBytes, as: .wrapping)
  }
  withUnsafeMutableBytes(of: &stretched) { eraseSecurityOperationBytes($0) }
  guard let wrapping = reference else { return false }
  defer { _ = keyring.destroy(wrapping) }
  return keyring.unlock(key, under: wrapping)
}

/// Unlock an enrolled user key, run one trusted operation with its reference
/// and return that same key to locked custody before answering.
///
/// The operation receives a borrowing view of the keyring plus the unlocked
/// reference and must be security service or kernel code that performs
/// cryptographic use. Passing the keyring through the closure both prevents
/// Swift overlapping-access violation with the outer custody mutation and
/// keeps lifecycle mutation outside the closure: a borrowing keyring can use
/// the unlocked key but cannot destroy, lock or install custody while the
/// scoped operation is running. Whether the operation succeeds or
/// fails, the service first attempts `KernelKeyring.lock`, which erases the
/// clear bytes and leaves the wrapped form. If that custody transition does
/// not complete, the key is destroyed and nil is returned even when the
/// operation produced a value: a result accompanied by uncertain key custody
/// is not a successful security-service operation.
///
/// A malformed record, wrong credential, operation failure or custody
/// failure all produce nil. Unlike record import, this operation preserves
/// the keyring object identity: after a successful operation the caller can
/// unlock the same reference again with `unlockEnrolledUserKey` or retire it
/// through the object lifecycle.
public func withUnlockedUserKey<Result>(
  _ key: UInt64,
  record: UnsafeRawBufferPointer,
  credential: UnsafeRawBufferPointer,
  keyring: inout KernelKeyring,
  operation: (borrowing KernelKeyring, UInt64) -> Result?
) -> Result? {
  guard unlockEnrolledUserKey(key, record: record, credential: credential, keyring: &keyring)
  else { return nil }
  let result = operation(keyring, key)
  if keyring.lock(key) { return result }
  _ = keyring.destroy(key)
  return nil
}

/// Produce a canonical `TSD1` sealed blob with a nonce drawn inside the
/// security service.
///
/// Counter mode is safe only because one key never reuses a nonce. Taking
/// the nonce as caller input would make that invariant a convention every
/// client had to honor; this operation instead draws sixteen bytes from the
/// machine random source supplied by the service and only then enters the
/// capability-checked canonical writer. The key capability must carry
/// `KernelKeyRights.seal` on a sealing key.
///
/// Output shape, plaintext/context disjointness and keyring-backing
/// disjointness are proved before randomness is consumed. False writes no
/// output byte: random failure happens before the writer exists, and after a
/// successful fill `sealStorage` is itself write-nothing on every refusal.
public func sealStorageWithFreshNonce(
  keyring: borrowing KernelKeyring,
  key: KernelKeyObjectCapability,
  context: UnsafeRawBufferPointer,
  plaintext: UnsafeRawBufferPointer,
  random: (UnsafeMutableRawBufferPointer) -> Bool,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard
    let total = sealedStorageByteCount(
      payloadBytes: plaintext.count, contextBytes: context.count),
    output.count == total,
    outputDisjoint(from: plaintext, into: output),
    outputDisjoint(from: context, into: output),
    keyring.storageIsDisjoint(from: plaintext),
    keyring.storageIsDisjoint(from: context),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(output)),
    kernelKeyUseAdmission(keyring: keyring, capability: key, use: .seal) == .admitted
  else { return false }

  var nonceStorage = InlineArray<16, UInt8>(repeating: 0)
  let filled = withUnsafeMutableBytes(of: &nonceStorage) { nonce in
    random(nonce)
  }
  guard filled else {
    withUnsafeMutableBytes(of: &nonceStorage) { eraseSecurityOperationBytes($0) }
    return false
  }
  let sealed = withUnsafeBytes(of: &nonceStorage) { nonce in
    sealStorage(
      keyring: keyring, key: key, context: context, plaintext: plaintext,
      nonce: nonce, into: output)
  }
  withUnsafeMutableBytes(of: &nonceStorage) { eraseSecurityOperationBytes($0) }
  return sealed
}

/// Open a canonical `TSD1` sealed blob through a capability carrying
/// `KernelKeyRights.open`. This is the security-service counterpart of
/// `sealStorageWithFreshNonce`; opening needs no randomness and keeps the
/// canonical context equality, authentication and write-nothing rules.
public func openSealedStorageWithCapability(
  keyring: borrowing KernelKeyring,
  key: KernelKeyObjectCapability,
  context: UnsafeRawBufferPointer,
  sealed: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  unsealStorage(
    keyring: keyring, key: key, context: context, sealed: sealed, into: output)
}
