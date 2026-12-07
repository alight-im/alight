import TarwinSecurity

/// Overwrite secret bytes. The call is never inlined, so the stores are not
/// visible to the caller's dead-store elimination as writes to a dying
/// local. The service keeps its own copy because the core's eraser is
/// internal to it.
@inline(never)
private func eraseServiceKeyBytes(_ bytes: UnsafeMutableRawBufferPointer) {
  for index in 0..<bytes.count { bytes[index] = 0 }
}

// Per-user keys through the security service (Tarwin §25.7, decision
// SE-073). A user's key lives at rest only as a canonical enrollment
// record: magic, iteration count, key class, salt and the key bytes wrapped
// under the stretched credential. The credential itself is never stored and
// never becomes a key directly; stretching it costs the full iteration
// count per guess, and a wrapped blob opened with the wrong credential is
// indistinguishable from a corrupt one — both are refused before the key
// exists anywhere.
//
// The enrollment record, little-endian throughout:
//
//   offset 0   magic `TUK1`                     4 bytes
//   offset 4   iteration count (u32)            4 bytes
//   offset 8   key class (u8)                   1 byte
//   offset 9   zero                             3 bytes
//   offset 12  salt                             16 bytes
//   offset 28  wrapped key                      class length + 8

/// The fixed bytes of one enrollment record before the wrapped key.
public let userKeyEnrollmentHeaderBytes = 28

public let userKeyEnrollmentMagic0: UInt8 = 0x54  // T
public let userKeyEnrollmentMagic1: UInt8 = 0x55  // U
public let userKeyEnrollmentMagic2: UInt8 = 0x4b  // K
public let userKeyEnrollmentMagic3: UInt8 = 0x31  // 1

private func writeEnrollmentLe32(
  _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int
) {
  for byte in 0..<4 {
    output[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt32(byte * 8))
  }
}

private func readEnrollmentLe32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
  var value: UInt32 = 0
  for byte in 0..<4 { value |= UInt32(bytes[offset + byte]) << UInt32(byte * 8) }
  return value
}

/// The total byte count of the enrollment record for a key of `keyClass`.
public func userKeyEnrollmentByteCount(_ keyClass: KeyringKeyClass) -> Int {
  userKeyEnrollmentHeaderBytes + KernelKeyring.wrappedByteCount(keyClass)
}

/// Enroll one live keyring key as a per-user key bound to `credential`.
///
/// `salt` is exactly 16 fresh random bytes drawn for this one enrollment;
/// reusing a salt across users would let one guessing effort attack both.
/// The stretch installs the credential key in the keyring only for the
/// wrap, and it is destroyed before return whether or not the wrap
/// succeeds: no path leaves a credential-derived key in the keyring.
/// `output` is exactly `userKeyEnrollmentByteCount` of the key's class and
/// disjoint from the credential and the salt. Credential, salt and output
/// are all outside the keyring's pinned storage.
/// False — with the credential key destroyed and no output byte written —
/// when the key is not usable, the salt or output is the wrong length, an
/// input overlaps the output, or the iteration count is outside the
/// platform's bounds. The wrapped key is the first output written and the
/// keyring's wrap boundary is itself write-nothing, so no refusal can leave
/// a partial record.
public func enrollUserKey(
  _ key: UInt64, credential: UnsafeRawBufferPointer, salt: UnsafeRawBufferPointer,
  iterations: UInt32, keyring: inout KernelKeyring, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard salt.count == userCredentialSaltBytes,
    userCredentialIterationsAdmissible(iterations),
    let keyClass = keyring.keyClass(of: key), keyring.usable(key),
    output.count == userKeyEnrollmentByteCount(keyClass),
    outputDisjoint(from: credential, into: output),
    outputDisjoint(from: salt, into: output),
    keyring.storageIsDisjoint(from: credential), keyring.storageIsDisjoint(from: salt),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(output))
  else { return false }
  var stretched = InlineArray<32, UInt8>(repeating: 0)
  let reference: UInt64? = withUnsafeMutableBytes(of: &stretched) { stretchedBytes in
    guard userCredentialStretch(
      credential: credential, salt: salt, iterations: iterations, into: stretchedBytes)
    else { return nil }
    return keyring.install(material: stretchedBytes, as: .wrapping)
  }
  withUnsafeMutableBytes(of: &stretched) { eraseServiceKeyBytes($0) }
  guard let wrapping = reference else { return false }
  defer { _ = keyring.destroy(wrapping) }

  guard
    keyring.wrap(
      key, under: wrapping,
      into: UnsafeMutableRawBufferPointer(
        rebasing: output[userKeyEnrollmentHeaderBytes..<output.count]))
  else { return false }

  output[0] = userKeyEnrollmentMagic0
  output[1] = userKeyEnrollmentMagic1
  output[2] = userKeyEnrollmentMagic2
  output[3] = userKeyEnrollmentMagic3
  writeEnrollmentLe32(iterations, into: output, at: 4)
  output[8] = keyClass.rawValue
  for byte in 9..<12 { output[byte] = 0 }
  for byte in 0..<userCredentialSaltBytes { output[12 + byte] = salt[byte] }
  return true
}

/// The facts a syntactically valid enrollment record carries. Parsing never
/// stretches a credential: validation of the record's shape is separate
/// from the expensive proof so a malformed record costs nothing.
public struct UserKeyEnrollmentFacts: Equatable {
  public let iterations: UInt32
  public let keyClass: KeyringKeyClass
  public let saltRange: Range<Int>
  public let wrappedRange: Range<Int>
}

/// Validate one enrollment record's shape. Nil when the magic, reserved
/// bytes, iteration bounds, class or total length are not exactly the
/// canonical form — a record that fails shape validation is never
/// stretched against.
public func userKeyEnrollmentFacts(
  _ record: UnsafeRawBufferPointer
) -> UserKeyEnrollmentFacts? {
  guard record.count > userKeyEnrollmentHeaderBytes,
    record[0] == userKeyEnrollmentMagic0, record[1] == userKeyEnrollmentMagic1,
    record[2] == userKeyEnrollmentMagic2, record[3] == userKeyEnrollmentMagic3,
    record[9] == 0, record[10] == 0, record[11] == 0,
    let keyClass = KeyringKeyClass(rawValue: record[8])
  else { return nil }
  let iterations = readEnrollmentLe32(record, at: 4)
  guard userCredentialIterationsAdmissible(iterations),
    record.count == userKeyEnrollmentByteCount(keyClass)
  else { return nil }
  return UserKeyEnrollmentFacts(
    iterations: iterations, keyClass: keyClass,
    saltRange: 12..<(12 + userCredentialSaltBytes),
    wrappedRange: userKeyEnrollmentHeaderBytes..<record.count)
}

/// Unlock the per-user key one enrollment record holds.
///
/// The credential key exists in the keyring only between the stretch and
/// the unlock attempt and is destroyed on every path. A wrong credential
/// produces a wrong wrapping key, whose unwrap failure is indistinguishable
/// from tampered record bytes: both leave no user key behind. The unlocked
/// key is a fresh locked-then-unlocked keyring entry; the original wrapped
/// bytes never enter the keyring in clear. Record and credential storage are
/// outside the keyring's pinned backing. Nil on any refusal: a malformed
/// record, an unusable record shape, a wrong credential or a full keyring.
public func unlockUserKey(
  _ record: UnsafeRawBufferPointer, credential: UnsafeRawBufferPointer,
  keyring: inout KernelKeyring
) -> UInt64? {
  guard keyring.storageIsDisjoint(from: record), keyring.storageIsDisjoint(from: credential),
    let facts = userKeyEnrollmentFacts(record)
  else { return nil }
  var stretched = InlineArray<32, UInt8>(repeating: 0)
  let reference: UInt64? = withUnsafeMutableBytes(of: &stretched) { stretchedBytes in
    guard userCredentialStretch(
      credential: credential,
      salt: UnsafeRawBufferPointer(rebasing: record[facts.saltRange]),
      iterations: facts.iterations, into: stretchedBytes)
    else { return nil }
    return keyring.install(material: stretchedBytes, as: .wrapping)
  }
  withUnsafeMutableBytes(of: &stretched) { eraseServiceKeyBytes($0) }
  guard let wrapping = reference else { return nil }
  defer { _ = keyring.destroy(wrapping) }

  guard
    let locked = keyring.installLocked(
      wrapped: UnsafeRawBufferPointer(rebasing: record[facts.wrappedRange]),
      as: facts.keyClass)
  else { return nil }
  guard keyring.unlock(locked, under: wrapping) else {
    _ = keyring.destroy(locked)
    return nil
  }
  return locked
}

/// Change the credential wrapping of an already enrolled locked user key and
/// write its replacement canonical `TUK1` record.
///
/// The target is never unlocked for use. After both credential-derived
/// wrapping keys exist temporarily in the keyring, the keyring's atomic
/// `rewrapLocked` transition authenticates the old wrapped bytes, rewraps the
/// same key under the new credential key, replaces its stored wrapped form
/// and only then produces the wrapped range of the new record. A wrong
/// current credential is therefore indistinguishable from a tampered current
/// record and neither unlocks nor exposes the user key. Both temporary
/// credential keys are destroyed on every path.
///
/// `newSalt` is exactly sixteen fresh random bytes drawn for this one record
/// and `newIterations` is the record's new stretching count; changing either
/// changes the temporary wrapping key. The complete replacement record is
/// staged in fixed storage and copied to `output` only after the keyring
/// transition has succeeded, so false writes no output byte. Output must be
/// exactly the canonical record length for the target's class and disjoint
/// from every caller input and the keyring backing. The caller's storage
/// provider must atomically replace the old record with this output before
/// treating the rotation as durable; until that commit the old credential
/// may still be the one a later boot can prove. The target stays locked
/// throughout. Its keyring entry preserves object identity and generation;
/// only the wrapping of its at-rest bytes changes.
public func rewrapEnrolledUserKey(
  _ key: UInt64,
  currentRecord: UnsafeRawBufferPointer,
  currentCredential: UnsafeRawBufferPointer,
  newCredential: UnsafeRawBufferPointer,
  newSalt: UnsafeRawBufferPointer,
  newIterations: UInt32,
  keyring: inout KernelKeyring,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard keyring.storageIsDisjoint(from: currentRecord),
    keyring.storageIsDisjoint(from: currentCredential),
    keyring.storageIsDisjoint(from: newCredential),
    keyring.storageIsDisjoint(from: newSalt),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(output)),
    !newCredential.isEmpty,
    newSalt.count == userCredentialSaltBytes,
    userCredentialIterationsAdmissible(newIterations),
    let facts = userKeyEnrollmentFacts(currentRecord),
    keyring.keyClass(of: key) == facts.keyClass
  else { return false }
  let recordBytes = userKeyEnrollmentByteCount(facts.keyClass)
  guard output.count == recordBytes, recordBytes <= 100,
    outputDisjoint(from: currentRecord, into: output),
    outputDisjoint(from: currentCredential, into: output),
    outputDisjoint(from: newCredential, into: output),
    outputDisjoint(from: newSalt, into: output)
  else { return false }

  var recordStorage = InlineArray<100, UInt8>(repeating: 0)
  var succeeded = false
  withUnsafeMutableBytes(of: &recordStorage) { wholeRecord in
    let record = UnsafeMutableRawBufferPointer(rebasing: wholeRecord[0..<recordBytes])
    let wrappedRange = userKeyEnrollmentHeaderBytes..<recordBytes

    var currentStretched = InlineArray<32, UInt8>(repeating: 0)
    let currentReference: UInt64? = withUnsafeMutableBytes(of: &currentStretched) { bytes in
      guard userCredentialStretch(
        credential: currentCredential,
        salt: UnsafeRawBufferPointer(rebasing: currentRecord[facts.saltRange]),
        iterations: facts.iterations,
        into: bytes)
      else { return nil }
      return keyring.install(material: bytes, as: .wrapping)
    }
    withUnsafeMutableBytes(of: &currentStretched) { eraseServiceKeyBytes($0) }
    guard let currentWrapping = currentReference else { return }
    defer { _ = keyring.destroy(currentWrapping) }

    var newStretched = InlineArray<32, UInt8>(repeating: 0)
    let newReference: UInt64? = withUnsafeMutableBytes(of: &newStretched) { bytes in
      guard userCredentialStretch(
        credential: newCredential,
        salt: newSalt,
        iterations: newIterations,
        into: bytes)
      else { return nil }
      return keyring.install(material: bytes, as: .wrapping)
    }
    withUnsafeMutableBytes(of: &newStretched) { eraseServiceKeyBytes($0) }
    guard let newWrapping = newReference else { return }
    defer { _ = keyring.destroy(newWrapping) }

    guard keyring.rewrapLocked(
      key,
      from: currentWrapping,
      under: newWrapping,
      into: UnsafeMutableRawBufferPointer(rebasing: record[wrappedRange]))
    else { return }

    record[0] = userKeyEnrollmentMagic0
    record[1] = userKeyEnrollmentMagic1
    record[2] = userKeyEnrollmentMagic2
    record[3] = userKeyEnrollmentMagic3
    writeEnrollmentLe32(newIterations, into: record, at: 4)
    record[8] = facts.keyClass.rawValue
    for byte in 9..<12 { record[byte] = 0 }
    for byte in 0..<userCredentialSaltBytes { record[12 + byte] = newSalt[byte] }
    for byte in 0..<recordBytes { output[byte] = record[byte] }
    succeeded = true
  }
  withUnsafeMutableBytes(of: &recordStorage) { eraseServiceKeyBytes($0) }
  return succeeded
}
