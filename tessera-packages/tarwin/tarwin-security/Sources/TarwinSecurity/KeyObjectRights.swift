// Key-object capability use (Tarwin.md sections 9.2, 25.1 and 25.7). The
// object layer owns handles, generic rights and lifetime. This module owns
// the meaning of a key object's type-specific rights and enforces them at
// the keyring boundary, so a handle that may inspect or transfer a key does
// not thereby become authority to sign, unwrap, seal, transform storage or
// lend storage key material inside the kernel.
//
// Bits 16 through 31 of an object rights word are type specific. Bits 16
// through 25 are the key vocabulary below; bits 26 through 31 remain
// reserved and are refused rather than ignored. Bits 0 through 15 stay the
// object layer's generic vocabulary and are deliberately not interpreted
// here.

/// Type-specific rights of a kernel key object. A key object never has a
/// right that exports clear key material: no such right exists.
public enum KernelKeyRights {
  /// Use a derivation key as the parent of a derived key.
  public static let derive: UInt64 = 1 << 16
  /// Use a wrapping key to wrap another key.
  public static let wrap: UInt64 = 1 << 17
  /// Use a wrapping key to unwrap or unlock a wrapped key.
  public static let unwrap: UInt64 = 1 << 18
  /// Use the key itself as the source of a wrapped export. The export is
  /// still ciphertext under the wrapping key; clear bytes never leave.
  public static let exportWrapped: UInt64 = 1 << 19
  /// Compute HMAC-SHA-256 tags with an authentication key.
  public static let authenticate: UInt64 = 1 << 20
  /// Produce signatures with a signing key.
  public static let sign: UInt64 = 1 << 21
  /// Copy the public half of a signing key. The result is public evidence,
  /// not key material.
  public static let publicKey: UInt64 = 1 << 22
  /// Seal plaintext with a sealing key.
  public static let seal: UInt64 = 1 << 23
  /// Open sealed ciphertext with a sealing key.
  public static let open: UInt64 = 1 << 24
  /// Use a storage pair for kernel XTS, either through the canonical
  /// keyring operation or by lending it inside the kernel long enough for
  /// the storage transform to expand accelerated cipher schedules. The
  /// right crosses no user, service or driver boundary and never exports
  /// either key half.
  public static let storage: UInt64 = 1 << 25

  /// Every type-specific bit currently assigned to key objects.
  public static let assignedTypeMask: UInt64 =
    derive | wrap | unwrap | exportWrapped | authenticate | sign | publicKey | seal | open
    | storage
  /// All type-specific bits of the object rights word.
  public static let typeMask: UInt64 = 0xffff_0000
  /// Bits valid in an object rights word. Bits 32 through 63 are reserved.
  public static let validWordMask: UInt64 = 0xffff_ffff

  /// The type-specific operations a key class can ever perform. This is a
  /// class bound, not the maximum rights of one object: object creation may
  /// narrow it further, for example by omitting `exportWrapped` from a key
  /// that must never leave the device even in wrapped form.
  public static func validTypeRights(for keyClass: KeyringKeyClass) -> UInt64 {
    var rights = exportWrapped
    switch keyClass {
    case .derivation:
      rights |= derive
    case .wrapping:
      rights |= wrap | unwrap
    case .authentication:
      rights |= authenticate
    case .signing:
      rights |= sign | publicKey
    case .storagePair:
      rights |= storage
    case .postQuantumSigning:
      rights |= sign | publicKey
    case .sealing:
      rights |= seal | open
    }
    return rights
  }

  /// Whether a complete object rights word has only generic bits, valid key
  /// type bits and no reserved bits. The generic low sixteen bits are not
  /// interpreted here; the object layer validates their meaning and the
  /// object's maximum rights before constructing the capability.
  public static func rightsWordShapeValid(_ rights: UInt64) -> Bool {
    rights & ~validWordMask == 0 && rights & typeMask & ~assignedTypeMask == 0
  }

  /// Whether the key type rights in `rights` are a subset of what
  /// `keyClass` can ever mean. Generic bits are ignored by design.
  public static func typeRightsValid(_ rights: UInt64, for keyClass: KeyringKeyClass) -> Bool {
    let typeRights = rights & typeMask
    return typeRights & ~validTypeRights(for: keyClass) == 0
  }
}

/// One key operation whose rights are checked at the keyring boundary.
public enum KernelKeyUse: Equatable, Sendable {
  case derive
  case wrap
  case unwrap
  case exportWrapped
  case authenticate
  case signEd25519
  case readEd25519PublicKey
  case signMLDSA65
  case readMLDSA65PublicKey
  case seal
  case open
  /// Encrypt or decrypt one storage data unit, or install the same key in
  /// an accelerated kernel cipher schedule. Both directions are the same
  /// storage authority; neither exposes key bytes.
  case storageXTS

  /// The type-specific right a resolved handle must carry.
  public var requiredRight: UInt64 {
    switch self {
    case .derive: return KernelKeyRights.derive
    case .wrap: return KernelKeyRights.wrap
    case .unwrap: return KernelKeyRights.unwrap
    case .exportWrapped: return KernelKeyRights.exportWrapped
    case .authenticate: return KernelKeyRights.authenticate
    case .signEd25519, .signMLDSA65: return KernelKeyRights.sign
    case .readEd25519PublicKey, .readMLDSA65PublicKey: return KernelKeyRights.publicKey
    case .seal: return KernelKeyRights.seal
    case .open: return KernelKeyRights.open
    case .storageXTS: return KernelKeyRights.storage
    }
  }

  /// The key class the operation applies to. Wrapped export is defined for
  /// every class because wrapping binds the class into the effective wrap
  /// key and never exposes plaintext.
  public var expectedClass: KeyringKeyClass? {
    switch self {
    case .derive: return .derivation
    case .wrap, .unwrap: return .wrapping
    case .exportWrapped: return nil
    case .authenticate: return .authentication
    case .signEd25519, .readEd25519PublicKey: return .signing
    case .signMLDSA65, .readMLDSA65PublicKey: return .postQuantumSigning
    case .seal, .open: return .sealing
    case .storageXTS: return .storagePair
    }
  }
}

/// The object layer's resolved evidence for one key handle. `rights` is the
/// handle's already narrowed object-rights word; `reference` is the opaque
/// backend reference stored in the key object. Constructing this value is
/// not authority: admission revalidates the class, state, type rights and
/// live keyring generation every time it is used.
public struct KernelKeyObjectCapability: Equatable, Sendable {
  public let reference: UInt64
  public let rights: UInt64

  public init(reference: UInt64, rights: UInt64) {
    self.reference = reference
    self.rights = rights
  }
}

/// Why one capability was or was not admitted for a key operation.
public enum KernelKeyUseAdmission: Equatable, Sendable {
  case admitted
  /// The rights word carries reserved bits or key type bits outside the
  /// assigned key vocabulary.
  case malformedRights
  /// The backend reference names no live keyring entry.
  case noSuchKey
  /// The key exists but belongs to another cryptographic class.
  case wrongKeyClass
  /// The type rights are not a subset of the operations that class can
  /// ever perform, so the claimed handle cannot have come from a valid
  /// maximum-rights word.
  case rightsNotValidForClass
  /// The capability lacks the operation's type-specific right.
  case insufficientRights
  /// The key is present but locked, so no operation may use clear material.
  case lockedKey
}

/// Admit one resolved key capability for one operation. Admission is
/// repeated for every use: destruction, relocking or generation reuse after
/// the object layer resolved the handle must not let an older capability use
/// a different key. Rights and class are checked before lock state so an
/// unauthorized caller does not learn the lock state of a key it may not
/// use.
public func kernelKeyUseAdmission(
  keyring: borrowing KernelKeyring,
  capability: KernelKeyObjectCapability,
  use: KernelKeyUse
) -> KernelKeyUseAdmission {
  guard KernelKeyRights.rightsWordShapeValid(capability.rights) else {
    return .malformedRights
  }
  guard let keyClass = keyring.keyClass(of: capability.reference) else {
    return .noSuchKey
  }
  if let expected = use.expectedClass, keyClass != expected {
    return .wrongKeyClass
  }
  guard KernelKeyRights.typeRightsValid(capability.rights, for: keyClass) else {
    return .rightsNotValidForClass
  }
  guard capability.rights & use.requiredRight == use.requiredRight else {
    return .insufficientRights
  }
  guard keyring.usable(capability.reference) else { return .lockedKey }
  return .admitted
}

@inline(__always)
private func keyUseAdmitted(
  keyring: borrowing KernelKeyring,
  capability: KernelKeyObjectCapability,
  use: KernelKeyUse
) -> Bool {
  kernelKeyUseAdmission(keyring: keyring, capability: capability, use: use) == .admitted
}

extension KernelKeyring {
  /// Derive a key through a capability carrying `KernelKeyRights.derive` on
  /// the parent. The resulting keyring reference is new backend custody; the
  /// trusted object-creation composition must either mint exactly one object
  /// for it or destroy it, never both and never neither.
  public mutating func derive(
    from parent: KernelKeyObjectCapability, context: UnsafeRawBufferPointer,
    as keyClass: KeyringKeyClass
  ) -> UInt64? {
    guard keyUseAdmitted(keyring: self, capability: parent, use: .derive) else { return nil }
    return derive(from: parent.reference, context: context, as: keyClass)
  }

  /// Wrap `key` when its capability carries `exportWrapped` and the
  /// wrapping-key capability carries `wrap`. Both admissions complete before
  /// the underlying write-nothing wrap operation is entered.
  public func wrap(
    _ key: KernelKeyObjectCapability, under wrappingKey: KernelKeyObjectCapability,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard keyUseAdmitted(keyring: self, capability: key, use: .exportWrapped),
      keyUseAdmitted(keyring: self, capability: wrappingKey, use: .wrap)
    else { return false }
    return wrap(key.reference, under: wrappingKey.reference, into: output)
  }

  /// Unwrap a key using a wrapping-key capability carrying `unwrap`.
  public mutating func unwrap(
    _ wrapped: UnsafeRawBufferPointer, under wrappingKey: KernelKeyObjectCapability,
    as keyClass: KeyringKeyClass
  ) -> UInt64? {
    guard keyUseAdmitted(keyring: self, capability: wrappingKey, use: .unwrap) else {
      return nil
    }
    return unwrap(wrapped, under: wrappingKey.reference, as: keyClass)
  }

  /// Unlock a locked key with a wrapping-key capability carrying `unwrap`.
  ///
  /// `targetManageAuthorized` is the syscall provider's evidence that the
  /// target key handle carries the object layer's generic Manage right. The
  /// security package does not redefine generic rights; requiring the evidence
  /// here keeps a use capability alone from changing key custody state.
  public mutating func unlockWithCapability(
    _ key: UInt64, targetManageAuthorized: Bool,
    under wrappingKey: KernelKeyObjectCapability
  ) -> Bool {
    guard targetManageAuthorized,
      keyUseAdmitted(keyring: self, capability: wrappingKey, use: .unwrap)
    else { return false }
    return unlock(key, under: wrappingKey.reference)
  }

  /// Relock a key when the target handle's generic Manage right has been
  /// proved by the object layer. The keyring operation erases clear bytes;
  /// object state without this backend proof is not a locked key.
  public mutating func lockWithCapability(_ key: UInt64, targetManageAuthorized: Bool) -> Bool {
    guard targetManageAuthorized else { return false }
    return lock(key)
  }

  /// Rewrap a locked key when the target handle's generic Manage right has
  /// been proved, the current wrapping capability carries `unwrap` and the
  /// replacement wrapping capability carries `wrap`. The target needs no
  /// type-specific operation right because rewrapping is custody migration,
  /// not cryptographic use of the target key. The keyring primitive keeps it
  /// locked throughout and preserves write-nothing failure behavior.
  public mutating func rewrapLockedWithCapability(
    _ key: UInt64, targetManageAuthorized: Bool,
    from currentWrappingKey: KernelKeyObjectCapability,
    under newWrappingKey: KernelKeyObjectCapability,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard targetManageAuthorized,
      keyUseAdmitted(keyring: self, capability: currentWrappingKey, use: .unwrap),
      keyUseAdmitted(keyring: self, capability: newWrappingKey, use: .wrap)
    else { return false }
    return rewrapLocked(
      key,
      from: currentWrappingKey.reference,
      under: newWrappingKey.reference,
      into: output)
  }

  /// Destroy a key when the target handle's generic Delete right has been
  /// proved by the object layer. Successful destruction erases both clear
  /// and wrapped backend bytes and changes the keyring generation so no
  /// stale capability can name a later key.
  public mutating func destroyWithCapability(_ key: UInt64, deleteAuthorized: Bool) -> Bool {
    guard deleteAuthorized else { return false }
    return destroy(key)
  }

  /// Capability-checked form of HMAC-SHA-256 authentication.
  public func authenticate(
    _ message: UnsafeRawBufferPointer, with key: KernelKeyObjectCapability,
    into tag: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard keyUseAdmitted(keyring: self, capability: key, use: .authenticate) else {
      return false
    }
    return authenticate(message, with: key.reference, into: tag)
  }

  /// Capability-checked form of HMAC-SHA-256 verification. Generation and
  /// verification are the same authentication authority: a holder that may
  /// produce a tag can already test any candidate by producing the tag of the
  /// same message, so verification does not widen the capability.
  public func verifyAuthentication(
    _ message: UnsafeRawBufferPointer, tag expectedTag: UnsafeRawBufferPointer,
    with key: KernelKeyObjectCapability, into verdict: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard keyUseAdmitted(keyring: self, capability: key, use: .authenticate) else {
      return false
    }
    return verifyAuthentication(
      message, tag: expectedTag, with: key.reference, into: verdict)
  }

  /// Capability-checked form of Ed25519 signing.
  public func sign(
    _ message: UnsafeRawBufferPointer, with key: KernelKeyObjectCapability,
    into signature: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard keyUseAdmitted(keyring: self, capability: key, use: .signEd25519) else {
      return false
    }
    return sign(message, with: key.reference, into: signature)
  }

  /// Capability-checked form of Ed25519 public-key extraction.
  public func copyPublicKey(
    of key: KernelKeyObjectCapability, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard keyUseAdmitted(keyring: self, capability: key, use: .readEd25519PublicKey)
    else { return false }
    return copyPublicKey(of: key.reference, into: output)
  }

  /// Capability-checked form of canonical DICE evidence issuance.
  ///
  /// The evidence writer signs exactly once with the leaf key after its own
  /// shape, isolation and write-nothing proofs. Admission is repeated at this
  /// boundary so a trusted attestation composition never has to weaken a
  /// generation-checked object capability into a bare keyring reference before
  /// the signing operation.
  public func writeDiceEvidence(
    key: KernelKeyObjectCapability, certificates: UnsafeRawBufferPointer,
    transcript: UnsafeRawBufferPointer, into evidence: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard keyUseAdmitted(keyring: self, capability: key, use: .signEd25519)
    else { return nil }
    return writeDiceEvidence(
      key: key.reference, certificates: certificates, transcript: transcript,
      into: evidence)
  }

  /// Capability-checked form of ML-DSA-65 signing.
  public func signPostQuantum(
    _ message: UnsafeRawBufferPointer, context: UnsafeRawBufferPointer,
    with key: KernelKeyObjectCapability, random: UnsafeRawBufferPointer,
    into signature: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>
  ) -> Bool {
    guard keyUseAdmitted(keyring: self, capability: key, use: .signMLDSA65) else {
      return false
    }
    return signPostQuantum(
      message, context: context, with: key.reference, random: random,
      into: signature, work: work)
  }

  /// Capability-checked form of ML-DSA-65 public-key extraction.
  public func copyPostQuantumPublicKey(
    of key: KernelKeyObjectCapability, into output: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>
  ) -> Bool {
    guard keyUseAdmitted(keyring: self, capability: key, use: .readMLDSA65PublicKey)
    else { return false }
    return copyPostQuantumPublicKey(of: key.reference, into: output, work: work)
  }

  /// Capability-checked AES-256-XTS over one data unit. This is the storage
  /// transform's direct kernel operation: plaintext or ciphertext may cross
  /// the storage boundary, key material never does. Admission is repeated
  /// before the primitive so destruction, relocking or generation reuse
  /// cannot leave an older capability operating on a replacement key.
  public func storageCrypt(
    _ input: UnsafeRawBufferPointer, with key: KernelKeyObjectCapability,
    tweak: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer,
    decrypt: Bool
  ) -> Bool {
    guard keyUseAdmitted(keyring: self, capability: key, use: .storageXTS) else {
      return false
    }
    return storageCrypt(
      input, with: key.reference, tweak: tweak, into: output, decrypt: decrypt)
  }

  /// Capability-checked storage-pair lending. This operation remains kernel
  /// internal: the right authorizes the storage transform's schedule
  /// expansion and is never a user-visible export of either half.
  public func withStoragePair<Result>(
    _ key: KernelKeyObjectCapability,
    _ body: (_ tweakKey: UnsafeRawBufferPointer, _ dataKey: UnsafeRawBufferPointer) -> Result
  ) -> Result? {
    guard keyUseAdmitted(keyring: self, capability: key, use: .storageXTS) else {
      return nil
    }
    return withStoragePair(key.reference, body)
  }

  /// Capability-checked form of sealed-storage encryption.
  public func seal(
    _ plaintext: UnsafeRawBufferPointer, with key: KernelKeyObjectCapability,
    nonce: UnsafeRawBufferPointer, context: UnsafeRawBufferPointer,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard keyUseAdmitted(keyring: self, capability: key, use: .seal) else { return false }
    return seal(plaintext, with: key.reference, nonce: nonce, context: context, into: output)
  }

  /// Capability-checked form of sealed-storage opening. Authentication and
  /// context validation still complete before one plaintext byte is written.
  public func open(
    _ sealed: UnsafeRawBufferPointer, with key: KernelKeyObjectCapability,
    nonce: UnsafeRawBufferPointer, context: UnsafeRawBufferPointer,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard keyUseAdmitted(keyring: self, capability: key, use: .open) else { return false }
    return open(sealed, with: key.reference, nonce: nonce, context: context, into: output)
  }
}
