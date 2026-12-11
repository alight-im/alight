import TarwinBoot
import TarwinSecurity

// Hardware-root key derivation on a SoC secure element (Tarwin.md sections
// 5.2 and 25.7). The compound device identifier never leaves the part. The
// kernel receives only purpose-separated child keys, and those exist only in
// transient erased transfer storage and in the kernel keyring.

/// Byte count of the one canonical label sent to the secure element for a
/// hardware-root-derived kernel key. Interface version 1 accepts at most 64
/// label bytes, so the label is fixed-size: variable caller context is bound
/// by its SHA-256 digest rather than by truncation or a length-dependent
/// layout.
public let secureElementRootKeyLabelBytes = 64

private let rootKeyLabelDomain: StaticString = "Tarwin root key v1"

private func writeRootLabelU64(
  _ value: UInt64, into output: UnsafeMutableRawBufferPointer, at position: Int
) {
  for byte in 0..<8 {
    output[position + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
  }
}

/// Write the canonical 64-byte label for one hardware-root-derived key half.
///
/// Layout: ASCII `Tarwin root key v1`, the keyring class byte, the half byte,
/// four zero reserved bytes, the caller-context length as a little-endian
/// u64, and SHA-256 of the exact caller context in the final 32 bytes. Half
/// zero is the only half of every 32-byte class; a storage pair derives half
/// zero and half one as two independent secure-element outputs. False writes
/// nothing when the half cannot form part of the requested key class, the
/// output is not exactly the canonical label length or context overlaps output.
public func writeSecureElementRootKeyLabel(
  keyClass: KeyringKeyClass, half: Int, context: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  let halves = keyClass == .storagePair ? 2 : 1
  guard half >= 0, half < halves,
    output.count == secureElementRootKeyLabelBytes,
    outputDisjoint(from: context, into: output)
  else { return false }
  for index in 0..<rootKeyLabelDomain.utf8CodeUnitCount {
    output[index] = rootKeyLabelDomain.utf8Start[index]
  }
  output[18] = keyClass.rawValue
  output[19] = UInt8(truncatingIfNeeded: half)
  output[20] = 0
  output[21] = 0
  output[22] = 0
  output[23] = 0
  writeRootLabelU64(UInt64(context.count), into: output, at: 24)
  var digest = SHA256()
  digest.update(context)
  digest.finalize(into: UnsafeMutableRawBufferPointer(rebasing: output[32..<64]))
  return true
}

/// One half of a secure-element derivation, borrowed only while it is moved
/// into caller scratch. The label is canonical and its construction cannot
/// fail after admission in `installSecureElementRootKey`.
private func deriveSecureElementRootHalf<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, keyClass: KeyringKeyClass,
  half: Int, context: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  var label = InlineArray<64, UInt8>(repeating: 0)
  defer {
    withUnsafeMutableBytes(of: &label) { eraseSecureElementSecretBytes($0) }
  }
  let wrote = withUnsafeMutableBytes(of: &label) { labelBytes in
    writeSecureElementRootKeyLabel(
      keyClass: keyClass, half: half, context: context, into: labelBytes)
  }
  guard wrote else { return false }
  var derived = InlineArray<32, UInt8>(repeating: 0)
  defer {
    withUnsafeMutableBytes(of: &derived) { eraseSecureElementSecretBytes($0) }
  }
  let drew = withUnsafeBytes(of: &label) { labelBytes in
    secureElement.deriveKey(label: labelBytes, into: &derived)
  }
  guard drew else { return false }
  guard output.count >= 32 else { return false }
  withUnsafeBytes(of: &derived) { bytes in
    for index in 0..<32 { output[index] = bytes[index] }
  }
  return true
}

/// Derive one kernel key from the secure element's hardware root and install
/// it in the kernel keyring.
///
/// `context` is trusted kernel derivation context, not user input: for a
/// filesystem volume it is the canonical context of
/// `writeFilesystemVolumeKeyContext`; for another purpose it is that
/// purpose's fixed binary domain. The label binds the key class, half and a
/// collision-resistant encoding of the whole context, while the secure
/// element additionally binds the answer to everything measured into its
/// compound device identifier. A 32-byte class costs one mailbox command. A
/// storage pair costs two independently labelled commands; if either fails,
/// no half is installed and every temporary byte is erased.
///
/// `scratch` is pinned kernel memory outside the keyring's backing. Its
/// first `keyClass.byteCount` bytes are zeroed before the transfer and erased
/// on every path. A request overlapping keyring backing or whose context
/// overlaps scratch is erase-nothing as well as install-nothing, because such
/// memory is not an isolated caller staging copy. Nil means no keyring key
/// exists for this operation; the hardware root itself never leaves the secure
/// element.
public func installSecureElementRootKey<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, keyring: inout KernelKeyring,
  keyClass: KeyringKeyClass, context: UnsafeRawBufferPointer,
  scratch: UnsafeMutableRawBufferPointer
) -> UInt64? {
  let needed = keyClass.byteCount
  guard scratch.count >= needed, let base = scratch.baseAddress else { return nil }
  let secret = UnsafeMutableRawBufferPointer(start: base, count: needed)
  guard keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(secret)),
    keyring.storageIsDisjoint(from: context),
    outputDisjoint(from: context, into: secret)
  else { return nil }
  eraseSecureElementSecretBytes(secret)
  defer { eraseSecureElementSecretBytes(secret) }

  guard
    deriveSecureElementRootHalf(
      secureElement: &secureElement, keyClass: keyClass, half: 0,
      context: context, into: UnsafeMutableRawBufferPointer(rebasing: secret[0..<32]))
  else { return nil }
  if keyClass == .storagePair {
    guard
      deriveSecureElementRootHalf(
        secureElement: &secureElement, keyClass: keyClass, half: 1,
        context: context, into: UnsafeMutableRawBufferPointer(rebasing: secret[32..<64]))
    else { return nil }
  }
  return keyring.install(material: secret, as: keyClass)
}

/// Derive one hardware-root key and immediately mint its non-copyable
/// kernel key object.
///
/// This is the production object form of `installSecureElementRootKey` for a
/// key that remains a derivation or operation parent after installation. The
/// fresh kernel object identifier is validated before scratch isolation or
/// the first mailbox command, so an object-creation mistake cannot consume
/// hardware derivation or leave an unnamed key. Success starts ready with
/// kind `.hardwareRoot`; no raw keyring reference leaves the composition. If
/// object minting unexpectedly fails after installation, that reference is
/// destroyed rather than escaping as authority outside the object model.
///
/// The object boundary does not change derivation semantics: `context` is
/// still trusted purpose-separated kernel input, the hardware root and
/// compound device identifier never leave the secure element, and child key
/// material exists only in erased transfer scratch and keyring custody.
public func installSecureElementRootKeyObject<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, keyring: inout KernelKeyring,
  keyClass: KeyringKeyClass, context: UnsafeRawBufferPointer,
  scratch: UnsafeMutableRawBufferPointer, objectID: UInt64
) -> KernelKey? {
  guard objectID != 0 else { return nil }
  guard
    let reference = installSecureElementRootKey(
      secureElement: &secureElement, keyring: &keyring, keyClass: keyClass,
      context: context, scratch: scratch)
  else { return nil }
  guard let key = KernelKey(id: objectID, kind: .hardwareRoot, reference: reference)
  else {
    _ = keyring.destroy(reference)
    return nil
  }
  return key
}

/// The result of installing a hardware-root-derived key directly into fixed
/// object custody.
public enum SecureElementRootKeyObjectTableInstallResult: Equatable, Sendable {
  /// Derivation, keyring installation and object installation completed.
  /// The associated value is the generation-checked key-object reference;
  /// no raw keyring reference left the composition.
  case installed(objectReference: UInt64)
  /// Transfer memory is not isolated or the requested maximum rights are
  /// not valid nonexportable `.hardwareRoot` object rights for the class.
  /// No mailbox command was sent.
  case malformedCustodyRequest
  /// The fixed object table has no free object row. No mailbox command was
  /// sent.
  case objectTableFull
  /// The keyring has no free backend slot. No mailbox command was sent.
  case keyringFull
  /// The secure element or the keyring did not install the derived key.
  /// The lower transfer boundary erased scratch and installed no partial
  /// key.
  case keyInstallFailed
  /// The prevalidated object mint unexpectedly failed after keyring
  /// installation. The backend copy was destroyed immediately rather than
  /// escaping as unowned custody.
  case objectInstallFailed
}

/// Derive one hardware-root key directly into the fixed key-object table.
///
/// This is the object-first form of `installSecureElementRootKeyObject` for
/// kernels whose persistent key custody is the fixed table rather than a
/// caller-held object value. Transfer memory shape is validated before the
/// first mailbox command. The composition then proves that a nonexportable
/// `.hardwareRoot` object with `maximumTypeRights` can be installed for
/// `keyClass` and that the keyring has backend capacity, so table or keyring
/// fullness cannot be discovered only after secure-element derivation. The
/// lower root-key boundary still performs canonical purpose-separated
/// derivation, erases transfer scratch on every entered path and installs no
/// partial storage pair. Success installs exactly one object table row and
/// returns only its generation-checked object reference.
///
/// `context` remains trusted kernel derivation context. The hardware root
/// and compound device identifier never leave the secure element, and this
/// boundary does not reinterpret either one. A defensive object-install
/// failure after keyring installation destroys the backend copy immediately;
/// no raw backend authority escapes the composition on any path.
public func installSecureElementRootKeyObject<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, keyring: inout KernelKeyring,
  objects: inout KernelKeyObjectTable,
  keyClass: KeyringKeyClass, context: UnsafeRawBufferPointer,
  scratch: UnsafeMutableRawBufferPointer, maximumTypeRights: UInt64
) -> SecureElementRootKeyObjectTableInstallResult {
  let needed = keyClass.byteCount
  guard scratch.count >= needed, let scratchBase = scratch.baseAddress
  else { return .malformedCustodyRequest }
  let secret = UnsafeMutableRawBufferPointer(start: scratchBase, count: needed)
  guard keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(secret)),
    keyring.storageIsDisjoint(from: context),
    outputDisjoint(from: context, into: secret)
  else { return .malformedCustodyRequest }
  guard objects.installationObjectShapeValid(
    kind: .hardwareRoot, keyClass: keyClass,
    maximumTypeRights: maximumTypeRights)
  else { return .malformedCustodyRequest }
  guard objects.liveCount < objects.capacity else { return .objectTableFull }
  guard keyring.liveCount < keyring.capacity else { return .keyringFull }
  guard
    let backendReference = installSecureElementRootKey(
      secureElement: &secureElement, keyring: &keyring, keyClass: keyClass,
      context: context, scratch: scratch)
  else { return .keyInstallFailed }
  guard
    let objectReference = objects.install(
      kind: .hardwareRoot, backendReference: backendReference,
      maximumTypeRights: maximumTypeRights, keyring: keyring)
  else {
    _ = keyring.destroy(backendReference)
    return .objectInstallFailed
  }
  return .installed(objectReference: objectReference)
}

/// Derive a filesystem volume's AES-256-XTS pair directly from the secure
/// element's hardware root and install it in the kernel keyring.
///
/// The canonical volume context is constructed in caller scratch, used only
/// as the hardware-root derivation context and erased before return exactly
/// as `deriveFilesystemVolumeKey` requires. `keyScratch` receives the two
/// independent halves only long enough for keyring installation. Every
/// refusal writes neither scratch as a valid partial key: context scratch is
/// erased whenever construction was entered, and key scratch is erased by
/// the root-key transfer boundary. Nil means no volume key object exists.
public func deriveSecureElementFilesystemVolumeKey<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, keyring: inout KernelKeyring,
  identity: FilesystemVolumeIdentity, contextStorage: UnsafeMutableRawBufferPointer,
  keyScratch: UnsafeMutableRawBufferPointer
) -> UInt64? {
  guard keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(contextStorage))
  else { return nil }
  guard
    let contextCount = writeFilesystemVolumeKeyContext(identity, into: contextStorage)
  else { return nil }
  defer {
    for index in 0..<contextCount { contextStorage[index] = 0 }
  }
  let context = UnsafeRawBufferPointer(
    start: contextStorage.baseAddress, count: contextCount)
  return installSecureElementRootKey(
    secureElement: &secureElement, keyring: &keyring, keyClass: .storagePair,
    context: context, scratch: keyScratch)
}

/// Derive a filesystem volume key from the secure element and return it in
/// the one object form TRFS may use.
///
/// This is the complete hardware-backed volume-key composition rather than
/// the adapter's raw-reference half. `objectID` must be a fresh nonzero
/// kernel object identifier and is validated before the first mailbox
/// command, so a caller error cannot leave an orphaned key behind. The
/// returned non-copyable object permanently binds the keyring reference to
/// `identity`; exact-mount proof, sector bounds, capability matching and the
/// canonical XTS tweak are then enforced by
/// `FilesystemVolumeKey.storageCrypt` on every use. Nil means no usable
/// volume key object exists and the transfer scratch has been erased by the
/// same rules as `deriveSecureElementFilesystemVolumeKey`.
public func deriveSecureElementFilesystemVolumeKeyObject<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, keyring: inout KernelKeyring,
  identity: FilesystemVolumeIdentity, objectID: UInt64,
  contextStorage: UnsafeMutableRawBufferPointer,
  keyScratch: UnsafeMutableRawBufferPointer
) -> FilesystemVolumeKey? {
  guard objectID != 0 else { return nil }
  guard
    let reference = deriveSecureElementFilesystemVolumeKey(
      secureElement: &secureElement, keyring: &keyring, identity: identity,
      contextStorage: contextStorage, keyScratch: keyScratch)
  else { return nil }
  guard
    let key = filesystemVolumeKeyObject(
      id: objectID, reference: reference, identity: identity)
  else {
    // The prevalidated nonzero object identifier and nonzero keyring
    // reference make this path impossible for a conforming keyring. If a
    // corrupted composition ever reaches it, do not leave a retrievable raw
    // volume key behind merely because object minting failed.
    _ = keyring.destroy(reference)
    return nil
  }
  return key
}


/// The result of secure-element filesystem-volume derivation directly into
/// fixed key-object custody.
public enum SecureElementFilesystemVolumeObjectTableDeriveResult: Equatable, Sendable {
  /// Derivation, keyring installation and volume-bound object installation
  /// completed. The associated value is the generation-checked key-object
  /// reference; no raw keyring reference left the composition.
  case installed(objectReference: UInt64)
  /// Transfer memory is not isolated, the volume identity cannot form its
  /// canonical derivation context, or the requested maximum rights are not
  /// the nonexportable storage rights of a volume-bound object. No mailbox
  /// command was sent.
  case malformedCustodyRequest
  /// The fixed object table has no free object row. No mailbox command was
  /// sent.
  case objectTableFull
  /// The keyring has no free backend slot. No mailbox command was sent.
  case keyringFull
  /// The secure element or the keyring did not install the derived storage
  /// pair. The lower transfer boundary erased scratch and installed no
  /// partial pair.
  case keyInstallFailed
  /// The prevalidated object mint unexpectedly failed after keyring
  /// installation. The backend copy was destroyed immediately rather than
  /// escaping as unowned custody.
  case objectInstallFailed
}

/// Derive a filesystem volume's AES-256-XTS pair from the secure element
/// directly into fixed object custody.
///
/// This is the production fixed-table form of
/// `deriveSecureElementFilesystemVolumeKeyObject`. Transfer-memory shape is
/// validated first, including isolation of the exact canonical context and
/// 64-byte transfer secret. Before the first mailbox command the composition
/// then proves that a volume-bound `.filesystem` storage-pair object with
/// `maximumTypeRights` can be represented and that both object and keyring
/// capacity exist. Resource exhaustion therefore cannot consume the two
/// hardware-root derivations. Because object custody admits no exported
/// storage pair, the only valid nonzero type-rights ceiling here is exactly
/// `.storage`.
///
/// The lower secure-element boundary still derives two independent halves
/// under the canonical volume context, erases context and key transfer
/// storage on every entered path and installs no partial pair. Success
/// installs exactly one object carrying `identity` as exact-mount evidence
/// and returns only its generation-checked object reference. Object use is
/// `KernelKeyObjectTable.storageCrypt`, which repeats exact-mount, sector,
/// rights and keyring admission at every data unit. A defensive object-install
/// failure destroys the backend copy immediately; no raw backend authority
/// escapes on any path.
public func deriveSecureElementFilesystemVolumeKeyObject<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, keyring: inout KernelKeyring,
  objects: inout KernelKeyObjectTable,
  identity: FilesystemVolumeIdentity,
  maximumTypeRights: UInt64,
  contextStorage: UnsafeMutableRawBufferPointer,
  keyScratch: UnsafeMutableRawBufferPointer
) -> SecureElementFilesystemVolumeObjectTableDeriveResult {
  let contextBytes = filesystemVolumeKeyContextByteCount()
  let keyBytes = KeyringKeyClass.storagePair.byteCount
  guard contextStorage.count >= contextBytes,
    keyScratch.count >= keyBytes,
    let contextBase = contextStorage.baseAddress,
    let keyBase = keyScratch.baseAddress
  else { return .malformedCustodyRequest }
  let context = UnsafeRawBufferPointer(start: contextBase, count: contextBytes)
  let secret = UnsafeMutableRawBufferPointer(start: keyBase, count: keyBytes)
  guard keyring.storageIsDisjoint(from: context),
    keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(secret)),
    outputDisjoint(from: context, into: secret)
  else { return .malformedCustodyRequest }
  guard objects.installationObjectShapeValid(
    kind: .filesystem, keyClass: .storagePair,
    maximumTypeRights: maximumTypeRights, volumeIdentity: identity)
  else { return .malformedCustodyRequest }
  guard objects.liveCount < objects.capacity else { return .objectTableFull }
  guard keyring.liveCount < keyring.capacity else { return .keyringFull }

  guard
    let backendReference = deriveSecureElementFilesystemVolumeKey(
      secureElement: &secureElement, keyring: &keyring, identity: identity,
      contextStorage: contextStorage, keyScratch: keyScratch)
  else { return .keyInstallFailed }
  guard
    let objectReference = objects.install(
      kind: .filesystem, backendReference: backendReference,
      maximumTypeRights: maximumTypeRights, keyring: keyring,
      volumeIdentity: identity)
  else {
    _ = keyring.destroy(backendReference)
    return .objectInstallFailed
  }
  return .installed(objectReference: objectReference)
}
