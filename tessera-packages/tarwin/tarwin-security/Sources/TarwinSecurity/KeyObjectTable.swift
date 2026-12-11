// Fixed kernel-key object custody (Tarwin.md sections 9.2, 25.1, 25.7 and
// 25.8). The object layer owns handles, generic rights, object lifetime and
// synchronization. This table owns the security payload those handles may
// resolve to: the key's provenance kind, its opaque keyring backend reference,
// the maximum key type rights creation admitted and, for a measured-boot key,
// the measurement binding. A handle capability still has to be narrowed and
// lifetime-checked by the object layer; this table never turns a bare integer
// into authority.

/// One caller-pinned payload slot of `KernelKeyObjectTable`.
///
/// The values are security state, not client-visible object content. The
/// table initializes and mutates them; callers supply only pinned storage and
/// never write entries directly. Slot zero remains empty forever so the
/// speculation-safe reference table's sacrificial metadata slot also has an
/// inert payload row.
public struct KernelKeyObjectSlot {
  fileprivate var backendReference: UInt64 = 0
  fileprivate var keyClass: KeyringKeyClass?
  fileprivate var kind: KernelKeyKind?
  fileprivate var maximumTypeRights: UInt64 = 0
  fileprivate var bootMeasurements: BootMeasurements?
  fileprivate var volumeIdentity: FilesystemVolumeIdentity?
  fileprivate var installed = false

  public init() {}

  fileprivate mutating func clear() {
    backendReference = 0
    keyClass = nil
    kind = nil
    maximumTypeRights = 0
    bootMeasurements = nil
    volumeIdentity = nil
    installed = false
  }
}

/// Reverse ownership evidence for one keyring backing slot.
///
/// The index of this array is the keyring's backing slot index. Entry zero is
/// never used because keyring slot zero is sacrificial. A nonzero object
/// reference means exactly one live object owns the backend key currently
/// installed at that keyring slot; this makes duplicate-object admission an
/// indexed proof rather than a scan of the object table.
public struct KernelKeyObjectBackendOwner {
  fileprivate var objectReference: UInt64 = 0

  public init() {}
}

/// Immutable facts of one resolved key object.
///
/// The backend reference is deliberately absent: it is backend custody, not
/// facts a caller may copy into another object or use as authority. Trusted
/// operation providers receive it only inside `KernelKeyObjectCapability`.
public struct KernelKeyObjectSnapshot: Equatable, Sendable {
  public let kind: KernelKeyKind
  public let keyClass: KeyringKeyClass
  public let maximumTypeRights: UInt64
  public let bootMeasurements: BootMeasurements?
  /// The exact volume whose canonical derivation context produced a storage
  /// pair. Nil for every non-storage key class.
  public let volumeIdentity: FilesystemVolumeIdentity?
  public let backendState: KernelKeyState

  public init(
    kind: KernelKeyKind, keyClass: KeyringKeyClass, maximumTypeRights: UInt64,
    bootMeasurements: BootMeasurements?, volumeIdentity: FilesystemVolumeIdentity? = nil,
    backendState: KernelKeyState
  ) {
    self.kind = kind
    self.keyClass = keyClass
    self.maximumTypeRights = maximumTypeRights
    self.bootMeasurements = bootMeasurements
    self.volumeIdentity = volumeIdentity
    self.backendState = backendState
  }
}

/// Exact-once retirement evidence of one key object.
///
/// Retirement of the object reference and destruction of the backend key are
/// distinct proofs because corrupt or incorrectly composed lower-level state
/// can separate them. In the correct composition both are true. Even when one
/// proof is false the object payload has been erased: retirement never leaves
/// a second copy of the security state usable after the terminal transition.
public struct KernelKeyObjectRetirement: Equatable, Sendable {
  /// Payload row whose state was erased.
  public let payloadIndex: Int
  /// The exact keyring generation named by the object was destroyed.
  public let backendDestroyed: Bool
  /// The generation-checked object reference was retired.
  public let objectReferenceRetired: Bool

  public init(
    payloadIndex: Int, backendDestroyed: Bool, objectReferenceRetired: Bool
  ) {
    self.payloadIndex = payloadIndex
    self.backendDestroyed = backendDestroyed
    self.objectReferenceRetired = objectReferenceRetired
  }

  /// Whether both halves of the custody transition completed exactly.
  public var complete: Bool { backendDestroyed && objectReferenceRetired }
}

@inline(__always)
private func pinnedKeyObjectBuffersDisjoint<Element, Other>(
  _ first: UnsafeMutableBufferPointer<Element>,
  _ second: UnsafeMutableBufferPointer<Other>
) -> Bool {
  let firstBytes = UnsafeMutableRawBufferPointer(first)
  let secondBytes = UnsafeMutableRawBufferPointer(second)
  return memoryRegionsDisjoint(
    UnsafeRawPointer(firstBytes.baseAddress), firstBytes.count,
    UnsafeRawPointer(secondBytes.baseAddress), secondBytes.count)
}

/// A fixed table joining generation-checked key object references to their
/// keyring backend custody.
///
/// The object layer needs a payload table whose resolution cannot fork key
/// custody. Resolving a handle must produce the exact backend reference and
/// the already narrowed rights word at every use; creating two objects for
/// one key would let retirement or locking of one object leave another object
/// able to use the same clear material. This table therefore maintains a
/// reverse owner entry indexed by the keyring backing slot. Installation is
/// admitted only for a live keyring reference whose owner entry is empty, and
/// retirement clears payload, reverse ownership and object generation as one
/// terminal transition.
///
/// All storage is caller-pinned and all operations are indexed:
///
/// - `referenceStorage` and `objectStorage` have the same count, one greater
///   than object capacity; row zero is sacrificial and never installed;
/// - `backendOwnerStorage` has `keyringCapacity + 1` entries because valid
///   keyring backing slots are one through `keyringCapacity`;
/// - allocation, duplicate proof, resolution and retirement do not scan
///   either table;
/// - user-controlled references pass through
///   `SpeculationSafeReferenceTable`, whose index masking and sacrificial
///   slot zero are part of section 25.8.
///
/// The table performs no locking. The object layer or kernel composition
/// serializes it with the same lock that serializes handle publication and
/// object lifetime. It also does not replace the keyring's own checks: every
/// resolution revalidates backend generation and class, and every operation
/// still uses `kernelKeyUseAdmission` before touching key material.
public struct KernelKeyObjectTable: ~Copyable {
  private var references: SpeculationSafeReferenceTable
  private let objects: UnsafeMutableBufferPointer<KernelKeyObjectSlot>
  private let backendOwners: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>

  /// Number of usable object positions, excluding sacrificial row zero.
  public var capacity: Int { references.capacity }

  /// Number of live object references.
  public var liveCount: Int { references.liveCount }

  static func storageShapeValid(
    referenceCount: Int,
    objectCount: Int,
    backendOwnerCount: Int,
    keyringCapacity: Int
  ) -> Bool {
    guard keyringCapacity > 0, keyringCapacity < Int.max else { return false }
    return referenceCount == objectCount
      && backendOwnerCount == keyringCapacity + 1
      && SpeculationSafeReferenceTable.storageShapeValid(count: referenceCount)
  }

  /// Initialize the three pinned backing arrays. Nil when their shapes do
  /// not match, when either object table is too small for one object, when
  /// reverse-owner storage does not describe exactly the keyring's slot
  /// population or when any two pinned regions overlap. Overlap is not an
  /// implementation detail: reference metadata, object payloads and reverse
  /// ownership are independently mutable security evidence, so aliasing them
  /// would let one indexed write corrupt another proof. Validation completes
  /// before initialization writes its first byte.
  public init?(
    referenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>,
    objectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>,
    backendOwnerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>,
    keyringCapacity: Int
  ) {
    guard KernelKeyObjectTable.storageShapeValid(
      referenceCount: referenceStorage.count,
      objectCount: objectStorage.count,
      backendOwnerCount: backendOwnerStorage.count,
      keyringCapacity: keyringCapacity),
      pinnedKeyObjectBuffersDisjoint(referenceStorage, objectStorage),
      pinnedKeyObjectBuffersDisjoint(referenceStorage, backendOwnerStorage),
      pinnedKeyObjectBuffersDisjoint(objectStorage, backendOwnerStorage),
      let references = SpeculationSafeReferenceTable(storage: referenceStorage)
    else { return nil }
    for index in objectStorage.indices {
      objectStorage[index] = KernelKeyObjectSlot()
    }
    for index in backendOwnerStorage.indices {
      backendOwnerStorage[index] = KernelKeyObjectBackendOwner()
    }
    self.references = consume references
    objects = objectStorage
    backendOwners = backendOwnerStorage
  }

  private func validatedBackend(
    _ backendReference: UInt64, keyring: borrowing KernelKeyring
  ) -> (index: Int, keyClass: KeyringKeyClass)? {
    guard backendReference != 0,
      let keyClass = keyring.keyClass(of: backendReference),
      let backendIndex = keyring.backingIndex(of: backendReference),
      backendIndex > 0, backendIndex < backendOwners.count
    else { return nil }
    return (backendIndex, keyClass)
  }

  /// Validate the rights, provenance, measurement-binding and volume-binding
  /// facts of an installation that depend neither on a particular backend key
  /// nor on remaining object capacity. Trusted creation compositions use this
  /// before capacity admission so malformed custody cannot be reported as
  /// fullness and so resource exhaustion cannot be probed with invalid rights.
  ///
  /// Every storage-pair object carries the exact volume identity whose
  /// canonical context derived its halves. Storage pairs are nonexportable in
  /// object custody: wrapped export would let a volume key leave the device in
  /// ciphertext even though the key itself is never usable without exact-mount
  /// evidence. A volume identity on any other key class is meaningless and is
  /// refused rather than stored as uninterpreted provenance.
  public func installationObjectShapeValid(
    kind: KernelKeyKind,
    keyClass: KeyringKeyClass,
    maximumTypeRights: UInt64,
    sealedTo bootMeasurements: BootMeasurements? = nil,
    volumeIdentity: FilesystemVolumeIdentity? = nil
  ) -> Bool {
    guard maximumTypeRights != 0,
      maximumTypeRights & ~KernelKeyRights.assignedTypeMask == 0,
      KernelKeyRights.typeRightsValid(maximumTypeRights, for: keyClass)
    else { return false }
    if keyClass == .storagePair {
      guard volumeIdentity != nil,
        maximumTypeRights & KernelKeyRights.exportWrapped == 0
      else { return false }
    } else {
      guard volumeIdentity == nil else { return false }
    }
    switch kind {
    case .sealedBoot:
      return bootMeasurements != nil
    case .hardwareRoot:
      return bootMeasurements == nil
        && maximumTypeRights & KernelKeyRights.exportWrapped == 0
    case .user, .filesystem:
      return bootMeasurements == nil
    }
  }

  /// Validate the object-capacity, rights, provenance and measurement-binding
  /// facts of an installation that do not depend on a particular backend key.
  /// Trusted creation compositions use this before consuming entropy or a
  /// keyring slot; `install` repeats it after the backend exists because the
  /// table performs no locking and admission must remain exact at the
  /// mutation edge.
  public func installationShapeValid(
    kind: KernelKeyKind,
    keyClass: KeyringKeyClass,
    maximumTypeRights: UInt64,
    sealedTo bootMeasurements: BootMeasurements? = nil,
    volumeIdentity: FilesystemVolumeIdentity? = nil
  ) -> Bool {
    liveCount < capacity
      && installationObjectShapeValid(
        kind: kind, keyClass: keyClass, maximumTypeRights: maximumTypeRights,
        sealedTo: bootMeasurements, volumeIdentity: volumeIdentity)
  }

  /// Install one existing keyring key as a kernel key object.
  ///
  /// `maximumTypeRights` is the key-operation ceiling of the object, not one
  /// handle's rights. It may narrow the class's valid rights, for example by
  /// omitting `exportWrapped` from a nonexportable key, but may contain no
  /// reserved or foreign-class bit and may not be empty. Generic rights are
  /// absent here because the object layer owns them in its maximum-rights
  /// word. A measured-boot object must carry its complete measurement
  /// binding; every other kind must not carry one. A hardware-root object may
  /// never carry `exportWrapped`, whatever its keyring class could otherwise
  /// do: hardware-root custody is nonexportable by kind, not merely by one
  /// service's policy.
  ///
  /// Admission proves the backend reference live in the keyring, validates
  /// its class and proves no other live object owns that backing slot before
  /// allocating object storage. Nil writes no object state. The returned
  /// 64-bit value is the generation-checked object payload reference trusted
  /// compositions attach to the object layer's handle state; it is not a
  /// user handle encoding by itself.
  public mutating func install(
    kind: KernelKeyKind,
    backendReference: UInt64,
    maximumTypeRights: UInt64,
    keyring: borrowing KernelKeyring,
    sealedTo bootMeasurements: BootMeasurements? = nil,
    volumeIdentity: FilesystemVolumeIdentity? = nil
  ) -> UInt64? {
    guard let backend = validatedBackend(backendReference, keyring: keyring),
      backendOwners[backend.index].objectReference == 0,
      installationShapeValid(
        kind: kind, keyClass: backend.keyClass,
        maximumTypeRights: maximumTypeRights, sealedTo: bootMeasurements,
        volumeIdentity: volumeIdentity)
    else { return nil }
    switch kind {
    case .sealedBoot, .hardwareRoot, .filesystem:
      guard keyring.usable(backendReference) else { return nil }
    case .user:
      break
    }

    guard let allocation = references.allocate() else { return nil }
    let index = allocation.payloadIndex
    objects[index].backendReference = backendReference
    objects[index].keyClass = backend.keyClass
    objects[index].kind = kind
    objects[index].maximumTypeRights = maximumTypeRights
    objects[index].bootMeasurements = bootMeasurements
    objects[index].volumeIdentity = volumeIdentity
    objects[index].installed = true
    backendOwners[backend.index].objectReference = allocation.reference
    return allocation.reference
  }

  private func resolvedPayload(
    _ objectReference: UInt64, keyring: borrowing KernelKeyring
  ) -> (index: Int, backendIndex: Int, keyClass: KeyringKeyClass)? {
    guard let payloadIndex = references.resolve(objectReference),
      objects[payloadIndex].installed,
      objects[payloadIndex].kind != nil,
      let backend = validatedBackend(objects[payloadIndex].backendReference, keyring: keyring),
      backend.keyClass == objects[payloadIndex].keyClass,
      backendOwners[backend.index].objectReference == objectReference
    else { return nil }
    return (payloadIndex, backend.index, backend.keyClass)
  }

  /// Resolve the live object owning one exact keyring backend reference, if
  /// any.
  ///
  /// Destruction compositions join custody recorded against a bare backend
  /// reference — a destruction-inventory binding or a hardware association —
  /// to the object custody that backend entered afterwards. Nil means no
  /// live object owns the exact generation: the backend is either unowned
  /// raw keyring custody or already stale. The reverse-owner entry is
  /// believed only when forward resolution of the object it names lands on
  /// the same backing slot and the payload names the same backend
  /// generation, so corrupt or partially erased custody evidence can never
  /// manufacture a destruction target.
  public func objectReference(
    owningBackend backendReference: UInt64, keyring: borrowing KernelKeyring
  ) -> UInt64? {
    guard let backend = validatedBackend(backendReference, keyring: keyring)
    else { return nil }
    let owner = backendOwners[backend.index].objectReference
    guard owner != 0,
      let payload = resolvedPayload(owner, keyring: keyring),
      payload.backendIndex == backend.index,
      objects[payload.index].backendReference == backendReference
    else { return nil }
    return owner
  }

  /// Resolve one object reference and narrowed rights word into the keyring
  /// capability evidence consumed by the key operation boundary.
  ///
  /// `rights` is the complete object-rights word after the object layer has
  /// applied handle narrowing. Generic bits pass through unchanged and are
  /// not interpreted by the security package. Type-specific bits must be a
  /// subset of the object's installed maximum. Backend liveness, exact class,
  /// lock state and the operation's required right are deliberately checked
  /// again by `kernelKeyUseAdmission`; resolution itself only joins object
  /// identity to backend custody.
  public func capability(
    objectReference: UInt64, rights: UInt64, keyring: borrowing KernelKeyring
  ) -> KernelKeyObjectCapability? {
    guard KernelKeyRights.rightsWordShapeValid(rights),
      let payload = resolvedPayload(objectReference, keyring: keyring)
    else { return nil }
    let typeRights = rights & KernelKeyRights.typeMask
    guard typeRights & ~objects[payload.index].maximumTypeRights == 0 else { return nil }
    return KernelKeyObjectCapability(
      reference: objects[payload.index].backendReference, rights: rights)
  }

  /// Resolve and admit one object capability for one exact key operation.
  /// This is the canonical composition of `capability` with
  /// `kernelKeyUseAdmission`: callers never inspect a backend reference to
  /// perform the check themselves.
  public func admission(
    objectReference: UInt64, rights: UInt64, use: KernelKeyUse,
    keyring: borrowing KernelKeyring
  ) -> KernelKeyUseAdmission {
    guard KernelKeyRights.rightsWordShapeValid(rights) else { return .malformedRights }
    guard let payload = resolvedPayload(objectReference, keyring: keyring) else {
      return .noSuchKey
    }
    let typeRights = rights & KernelKeyRights.typeMask
    guard typeRights & ~objects[payload.index].maximumTypeRights == 0 else {
      return .rightsNotValidForClass
    }
    let capability = KernelKeyObjectCapability(
      reference: objects[payload.index].backendReference, rights: rights)
    return kernelKeyUseAdmission(keyring: keyring, capability: capability, use: use)
  }

  /// Read immutable provenance, rights-ceiling and current backend state of
  /// one live object. Nil means the reference is malformed, stale, retired,
  /// detached from its keyring backing or otherwise not valid object custody.
  /// A locked user key is a live object in `.locked` state; keys of other
  /// kinds cannot validly be locked in the keyring.
  public func snapshot(
    of objectReference: UInt64, keyring: borrowing KernelKeyring
  ) -> KernelKeyObjectSnapshot? {
    guard let payload = resolvedPayload(objectReference, keyring: keyring),
      let kind = objects[payload.index].kind
    else { return nil }
    let backendReference = objects[payload.index].backendReference
    let state: KernelKeyState
    if keyring.usable(backendReference) {
      state = .ready
    } else {
      guard kind == .user else { return nil }
      state = .locked
    }
    return KernelKeyObjectSnapshot(
      kind: kind, keyClass: payload.keyClass,
      maximumTypeRights: objects[payload.index].maximumTypeRights,
      bootMeasurements: objects[payload.index].bootMeasurements,
      volumeIdentity: objects[payload.index].volumeIdentity,
      backendState: state)
  }

  /// Unlock the user key owned by this object through the keyring's wrapped
  /// custody transition.
  ///
  /// The object reference and provenance are validated first; the credential
  /// wrapping key itself remains backend custody and is never copied into the
  /// object table. False writes no table state. In particular it does not
  /// detach or retire the object when the credential proof is wrong: wrong
  /// proof and corrupted wrapping are indistinguishable keyring refusals, and
  /// the key remains locked.
  @discardableResult
  public func unlockUserObject(
    _ objectReference: UInt64, under wrappingKey: UInt64,
    keyring: inout KernelKeyring
  ) -> Bool {
    guard let payload = resolvedPayload(objectReference, keyring: keyring),
      objects[payload.index].kind == .user
    else { return false }
    return keyring.unlock(objects[payload.index].backendReference, under: wrappingKey)
  }

  /// Lock the user key owned by this object, returning its clear material to
  /// wrapped-only custody. False means either the reference is not a live user
  /// key object or the keyring proved the key has no wrapped form to return
  /// to; the table itself never exposes clear bytes and has no compensating
  /// state to update.
  @discardableResult
  public func lockUserObject(
    _ objectReference: UInt64, keyring: inout KernelKeyring
  ) -> Bool {
    guard let payload = resolvedPayload(objectReference, keyring: keyring),
      objects[payload.index].kind == .user
    else { return false }
    return keyring.lock(objects[payload.index].backendReference)
  }

  /// Rewrap the locked user key owned by this object without making it
  /// usable. The keyring supplies the atomic no-ready-window transition and
  /// writes the replacement at-rest form to `output` only after its own
  /// custody has changed. The object table contributes exact object/backend
  /// custody validation and provenance; it copies neither clear nor wrapped
  /// key bytes.
  @discardableResult
  public func rewrapLockedUserObject(
    _ objectReference: UInt64, from currentWrappingKey: UInt64,
    under newWrappingKey: UInt64, into output: UnsafeMutableRawBufferPointer,
    keyring: inout KernelKeyring
  ) -> Bool {
    guard let payload = resolvedPayload(objectReference, keyring: keyring),
      objects[payload.index].kind == .user
    else { return false }
    return keyring.rewrapLocked(
      objects[payload.index].backendReference, from: currentWrappingKey,
      under: newWrappingKey, into: output)
  }

  /// Encrypt or decrypt exactly one TRFS logical data unit through the
  /// volume-bound storage-pair object.
  ///
  /// All memory-shape facts independent of object state are proved before
  /// object lookup: the input and output are exactly one canonical logical
  /// data unit, they are disjoint, and neither overlaps keyring backing. The
  /// trusted mount identity's sector bound is likewise checked before the
  /// object reference can act as an existence oracle. Resolution then proves
  /// generation, reverse backend ownership, class, narrowed rights and exact
  /// `.storageXTS` admission, while the object's stored volume identity must
  /// equal the mount identity. The canonical tweak is constructed only after
  /// those proofs and the capability-checked keyring operation repeats
  /// admission immediately before the transform. False writes no output byte.
  public func storageCrypt(
    _ input: UnsafeRawBufferPointer,
    objectReference: UInt64,
    rights: UInt64,
    keyring: borrowing KernelKeyring,
    mountIdentity: FilesystemVolumeIdentity,
    partitionRelativeSector: UInt64,
    into output: UnsafeMutableRawBufferPointer,
    decrypt: Bool
  ) -> Bool {
    guard input.count == filesystemVolumeDataUnitBytes,
      output.count == filesystemVolumeDataUnitBytes,
      partitionRelativeSector < mountIdentity.sectorCount,
      outputDisjoint(from: input, into: output),
      keyring.storageIsDisjoint(from: input),
      keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(output)),
      KernelKeyRights.rightsWordShapeValid(rights),
      let payload = resolvedPayload(objectReference, keyring: keyring)
    else { return false }
    let typeRights = rights & KernelKeyRights.typeMask
    guard typeRights & ~objects[payload.index].maximumTypeRights == 0,
      objects[payload.index].volumeIdentity == mountIdentity
    else { return false }
    let capability = KernelKeyObjectCapability(
      reference: objects[payload.index].backendReference, rights: rights)
    guard kernelKeyUseAdmission(
      keyring: keyring, capability: capability, use: .storageXTS) == .admitted
    else { return false }
    var tweak = InlineArray<16, UInt8>(repeating: 0)
    return withUnsafeMutableBytes(of: &tweak) { tweakBytes in
      guard filesystemXTSTweak(
        identity: mountIdentity, partitionRelativeSector: partitionRelativeSector,
        into: tweakBytes)
      else { return false }
      return keyring.storageCrypt(
        input, with: capability, tweak: UnsafeRawBufferPointer(tweakBytes),
        into: output, decrypt: decrypt)
    }
  }

  /// Retire one exact live object generation and destroy the keyring key it
  /// owns.
  ///
  /// This is the only canonical destruction path for a key once it has been
  /// installed in the table. Directly calling `KernelKeyring.destroy` would
  /// strand the reverse ownership proof and could leave object metadata
  /// pointing at a retired backend generation. The object transition is
  /// final even if backend destruction cannot be proved: payload and reverse
  /// ownership are erased on every path, so a failure cannot leave a second
  /// usable view of the key. Nil means the reference names no live object;
  /// it retires and destroys nothing.
  @discardableResult
  public mutating func retire(
    _ objectReference: UInt64, keyring: inout KernelKeyring
  ) -> KernelKeyObjectRetirement? {
    guard let payload = resolvedPayload(objectReference, keyring: keyring) else { return nil }
    let backendReference = objects[payload.index].backendReference
    let backendDestroyed = keyring.destroy(backendReference)
    if payload.backendIndex < backendOwners.count,
      backendOwners[payload.backendIndex].objectReference == objectReference
    {
      backendOwners[payload.backendIndex].objectReference = 0
    }
    objects[payload.index].clear()
    let objectReferenceRetired = references.retire(objectReference) != nil
    return KernelKeyObjectRetirement(
      payloadIndex: payload.index, backendDestroyed: backendDestroyed,
      objectReferenceRetired: objectReferenceRetired)
  }
}
