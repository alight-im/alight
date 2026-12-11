import TarwinBoot
import TarwinSecurity

// Secure-element key-destruction inventory (Tarwin.md sections 25.7 and
// 30.3). A part can hold several measurement-sealed keys; device erase must
// retire every non-volatile copy before user data is touched. Raw slot and
// keyring integers cannot prove that they belong together, so the measured
// provisioning composition records each binding here when it is established
// and the recovery composition destroys exactly that fixed inventory.

private let secureElementBindingFree: UInt8 = 0
private let secureElementBindingLive: UInt8 = 1
private let secureElementBindingSpent: UInt8 = 2

/// One fixed-storage secure-element/keyring association.
///
/// The values are not secret, but they are security state: an incorrect
/// association can destroy the wrong kernel copy or leave a non-volatile key
/// behind. The inventory initializes and mutates these fields; callers store
/// only the backing array and never write entries directly.
public struct SecureElementKeyBinding {
  /// The secure-element slot holding the non-volatile copy.
  public internal(set) var slot: UInt32 = 0
  /// The generation-checked keyring reference of the copy unsealed into this
  /// boot, or zero when no such copy exists.
  public internal(set) var keyringReference: UInt64 = 0
  fileprivate var generation: UInt32 = 1
  fileprivate var nextFree: UInt32 = 0
  fileprivate var state: UInt8 = secureElementBindingFree

  public init() {}
}

/// A snapshot of one live binding. It carries no authority: operations still
/// require the inventory's generation-checked binding reference.
public struct SecureElementKeyBindingSnapshot: Equatable, Sendable {
  public let slot: UInt32
  public let keyringReference: UInt64

  public init(slot: UInt32, keyringReference: UInt64) {
    self.slot = slot
    self.keyringReference = keyringReference
  }
}

/// Fixed inventory of secure-element keys provisioned for destruction.
///
/// The kernel or recovery composition pins storage for the life of the
/// inventory. Entry zero is permanently spent for the same speculative-index
/// reason as the keyring's entry zero: a transiently wrong binding reference
/// may decode inert state, never a live association. Secure-element slot `s`
/// is always backing entry `s + 1`: the hardware namespace is already dense,
/// and direct placement makes recording and duplicate detection indexed rather
/// than a scan whose cost grows with the number of slots. An entry can be
/// reused after a completed destruction, with its generation incremented so a
/// stale binding reference cannot name a later key. An inventory that is to
/// cover device erase must therefore have capacity for every slot of the part,
/// not merely for the keys currently expected to exist.
public struct SecureElementKeyInventory: ~Copyable {
  fileprivate let entries: UnsafeMutableBufferPointer<SecureElementKeyBinding>
  public private(set) var liveCount = 0

  /// Take uninitialized pinned `storage` as the binding inventory. Nil for
  /// fewer than two entries or more entries than a binding reference can
  /// index. The capacity available for slots is `storage.count - 1` because
  /// entry zero is the sacrificial speculation entry.
  public init?(storage: UnsafeMutableBufferPointer<SecureElementKeyBinding>) {
    guard storage.count >= 2, storage.count < Int(UInt32.max) else { return nil }
    entries = storage
    var sentinel = SecureElementKeyBinding()
    sentinel.state = secureElementBindingSpent
    sentinel.generation = UInt32.max
    (storage.baseAddress!).initialize(to: sentinel)
    for index in 1..<storage.count {
      (storage.baseAddress! + index).initialize(to: SecureElementKeyBinding())
    }
  }

  /// The number of live bindings the inventory can hold.
  public var capacity: Int { entries.count - 1 }

  fileprivate func index(of reference: UInt64) -> Int? {
    let low = reference & 0xffff_ffff
    guard low != 0, low <= UInt64(entries.count) else { return nil }
    // The reference is caller-supplied. A mispredicted bounds check reads
    // inert entry zero, never memory past the inventory (section 25.8).
    let index = speculationSafeIndex(Int(low - 1), bound: entries.count)
    guard entries[index].state == secureElementBindingLive,
      UInt64(entries[index].generation) == reference >> 32
    else { return nil }
    return index
  }

  fileprivate func reference(_ index: Int) -> UInt64 {
    UInt64(entries[index].generation) << 32 | UInt64(index + 1)
  }

  fileprivate mutating func take(slot: UInt32, keyringReference: UInt64) -> Int? {
    guard UInt64(slot) < UInt64(capacity) else { return nil }
    let index = Int(slot) + 1
    guard entries[index].state == secureElementBindingFree else { return nil }
    entries[index].state = secureElementBindingLive
    entries[index].slot = slot
    entries[index].keyringReference = keyringReference
    liveCount += 1
    return index
  }

  fileprivate mutating func giveBack(_ index: Int) {
    entries[index].slot = 0
    entries[index].keyringReference = 0
    liveCount -= 1
    if entries[index].generation == UInt32.max {
      entries[index].state = secureElementBindingSpent
      return
    }
    entries[index].generation += 1
    entries[index].state = secureElementBindingFree
    entries[index].nextFree = 0
  }

  /// Whether one live binding already names `slot`. A slot has one
  /// non-volatile key, so duplicate destruction associations cannot represent
  /// two independent copies; they can only lose or multiply authority.
  func slotAlreadyLive(_ slot: UInt32) -> Bool {
    guard UInt64(slot) < UInt64(capacity) else { return false }
    let index = Int(slot) + 1
    return entries[index].state == secureElementBindingLive && entries[index].slot == slot
  }

  /// Record that `slot` is part of the device-destruction inventory.
  ///
  /// A new association always starts with keyring reference zero: recording
  /// is evidence that the non-volatile slot is part of the destruction
  /// inventory, never evidence that an arbitrary integer names its kernel
  /// copy. After exactly-once unseal the composition proves the copy through
  /// `bindKeyringCopy`. Admission requires interface-version-1 slot existence
  /// evidence and rejects a second live binding for the same slot. The
  /// returned integer is a generation-checked inventory reference; it is not
  /// a kernel object handle and never leaves the trusted boot/recovery
  /// composition.
  public mutating func record(
    description: SecureElementDescription, slot: UInt32
  ) -> UInt64? {
    guard secureElementEraseSlotAdmitted(description: description, slot: slot),
      !slotAlreadyLive(slot), let index = take(slot: slot, keyringReference: 0)
    else { return nil }
    return reference(index)
  }

  /// Bind the exactly-once kernel copy produced by unsealing this slot.
  ///
  /// A binding starts with keyring reference zero and may be bound once. The
  /// keyring copy must already be usable, so a stale integer cannot be made
  /// part of later device destruction. Rebinding is refused even to the same
  /// value: interface version 1 locks a slot after extraction, so a second
  /// copy in one boot is outside the custody model rather than an update.
  public mutating func bindKeyringCopy(
    _ bindingReference: UInt64, keyring: borrowing KernelKeyring, keyringReference: UInt64
  ) -> Bool {
    guard keyringReference != 0, keyring.usable(keyringReference),
      let index = index(of: bindingReference), entries[index].keyringReference == 0
    else { return false }
    entries[index].keyringReference = keyringReference
    return true
  }

  /// Read one exact live binding. Nil for a stale, malformed or retired
  /// inventory reference.
  public func binding(_ reference: UInt64) -> SecureElementKeyBindingSnapshot? {
    guard let index = index(of: reference) else { return nil }
    return SecureElementKeyBindingSnapshot(
      slot: entries[index].slot, keyringReference: entries[index].keyringReference)
  }

  /// Remove a binding after independent proof that both copies are absent.
  ///
  /// Recovery normally uses `destroySecureElementKeyInventory`, which retires
  /// entries itself. This operation exists for a provisioning composition
  /// that has already proved destruction through another complete interface
  /// and must not let a stale association destroy a later keyring copy.
  /// False means the reference names no live binding.
  public mutating func retire(_ reference: UInt64) -> Bool {
    guard let index = index(of: reference) else { return false }
    giveBack(index)
    return true
  }
}

/// The outcome of unsealing a key whose destruction inventory binding is
/// part of the same custody boundary.
public enum SecureElementInventoryUnsealResult: Equatable, Sendable {
  /// The slot was unsealed exactly once, locked, installed in the keyring
  /// and bound to its destruction-inventory association. The associated
  /// value is the keyring reference.
  case installed(UInt64)
  /// The inventory reference does not name a live association for this slot,
  /// or that association is already bound. No mailbox command was sent.
  case invalidBinding
  /// The underlying exactly-once unseal did not install a key. Its precise
  /// geometry, policy, transport, lock or keyring outcome is preserved.
  case unsealIncomplete(SecureElementKeyUnsealResult)
  /// The keyring install succeeded but the prevalidated inventory bind did
  /// not. The new keyring copy was destroyed immediately, so no untracked
  /// clear key remains; the non-volatile slot is already locked for this
  /// boot. This outcome is defensive evidence of a violated single-threaded
  /// custody invariant, not a normal full-inventory or wrong-key result.
  case inventoryBindFailed
}

/// Unseal one measurement-sealed key and bind its kernel copy to the fixed
/// destruction inventory as one composition.
///
/// Calling the lower-level unseal and inventory bind as unrelated operations
/// can leave a window in which a clear key is keyring-custodied but absent
/// from device erase. This boundary closes that window. `bindingReference`
/// must already name a live unbound inventory association for `slot`; if it
/// does not, no unseal command is sent. After the canonical exactly-once
/// unseal installs a key, the same execution binds that exact reference. A
/// defensive bind failure destroys the new keyring copy before returning,
/// because destruction inventory membership is part of the key's custody,
/// not optional bookkeeping.
///
/// The binding reference itself remains trusted-composition state. It is
/// generation-checked so a stale value cannot attach the new key to a later
/// association for a different keyring copy.
public func unsealSecureElementKeyIntoKeyringAndInventory<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, description: SecureElementDescription,
  slot: UInt32, keyClass: KeyringKeyClass, keyring: inout KernelKeyring,
  scratch: UnsafeMutableRawBufferPointer, inventory: inout SecureElementKeyInventory,
  bindingReference: UInt64
) -> SecureElementInventoryUnsealResult {
  guard let binding = inventory.binding(bindingReference), binding.slot == slot,
    binding.keyringReference == 0
  else { return .invalidBinding }
  let unsealed = unsealSecureElementKeyIntoKeyring(
    secureElement: &secureElement, description: description, slot: slot,
    keyClass: keyClass, keyring: &keyring, scratch: scratch)
  guard case .installed(let keyringReference) = unsealed else {
    return .unsealIncomplete(unsealed)
  }
  guard inventory.bindKeyringCopy(
    bindingReference, keyring: keyring, keyringReference: keyringReference)
  else {
    _ = keyring.destroy(keyringReference)
    return .inventoryBindFailed
  }
  return .installed(keyringReference)
}

/// Unseal one measurement-sealed secure-element key, bind it to the fixed
/// destruction inventory and immediately mint its non-copyable kernel key
/// object as one custody boundary.
///
/// This is the production object form of
/// `unsealSecureElementKeyIntoKeyringAndInventory`. The fresh kernel object
/// identifier is validated before inventory state or mailbox traffic is
/// consumed; the inventory composition then proves that `bindingReference`
/// names the live unbound association for `slot` before the first unseal
/// command. A successful result starts ready and records exactly
/// `bootMeasurements`, the trusted measured-boot state whose secure-element
/// measurement chain admitted the hardware unseal. No raw keyring reference
/// leaves the composition. If object minting unexpectedly fails after
/// installation, that reference is destroyed in the keyring rather than
/// escaping as untracked custody; the inventory association remains the
/// destruction evidence for the non-volatile slot.
///
/// The measurements are trusted composition input, not client evidence. The
/// hardware policy is the root enforcement of measurement binding, while the
/// object record lets later kernel custody distinguish the resulting key
/// from an ordinary generated key without reinterpreting secure-element
/// chain bytes.
public func unsealSecureElementMeasuredKeyObject<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, description: SecureElementDescription,
  slot: UInt32, keyClass: KeyringKeyClass, keyring: inout KernelKeyring,
  scratch: UnsafeMutableRawBufferPointer, inventory: inout SecureElementKeyInventory,
  bindingReference: UInt64, objectID: UInt64,
  sealedTo bootMeasurements: BootMeasurements
) -> KernelKey? {
  guard objectID != 0 else { return nil }
  let unsealed = unsealSecureElementKeyIntoKeyringAndInventory(
    secureElement: &secureElement, description: description, slot: slot,
    keyClass: keyClass, keyring: &keyring, scratch: scratch,
    inventory: &inventory, bindingReference: bindingReference)
  guard case .installed(let keyringReference) = unsealed else { return nil }
  guard
    let key = KernelKey(
      unsealedBootKey: objectID, reference: keyringReference,
      sealedTo: bootMeasurements)
  else {
    _ = keyring.destroy(keyringReference)
    return nil
  }
  return key
}

/// The result of exactly-once secure-element unseal into fixed key-object
/// custody.
public enum SecureElementMeasuredKeyObjectUnsealResult: Equatable, Sendable {
  /// The slot was unsealed exactly once, bound to device-destruction
  /// inventory and installed under this generation-checked key-object
  /// reference. No raw keyring reference left the composition.
  case installed(objectReference: UInt64)
  /// The requested object provenance or maximum key-type rights are not a
  /// valid `.sealedBoot` object shape for `keyClass`. No mailbox command was
  /// sent.
  case malformedCustodyRequest
  /// The fixed object table has no free object row. No mailbox command was
  /// sent.
  case objectTableFull
  /// The keyring has no free backend slot. No mailbox command was sent.
  case keyringFull
  /// The inventory reference does not name a live unbound association for
  /// this slot. No mailbox command was sent.
  case invalidBinding
  /// The underlying exactly-once unseal did not install a key. Its precise
  /// geometry, policy, transport, lock or keyring outcome is preserved.
  case unsealIncomplete(SecureElementKeyUnsealResult)
  /// The keyring install succeeded but the prevalidated inventory bind did
  /// not. The new keyring copy was destroyed immediately. This is defensive
  /// evidence of a violated single-threaded custody invariant.
  case inventoryBindFailed
  /// The prevalidated object mint unexpectedly failed after keyring
  /// installation. The backend copy was destroyed immediately rather than
  /// escaping as unowned custody.
  case objectInstallFailed
}

/// Unseal one measurement-sealed secure-element key directly into the fixed
/// key-object table as one hardware-custody boundary.
///
/// This is the object-first form of
/// `unsealSecureElementMeasuredKeyObject`. Before the first mailbox command,
/// the composition proves that the fixed table can represent exactly one
/// `.sealedBoot` object for `keyClass` with `maximumTypeRights` bound to
/// `bootMeasurements`, and that the keyring has a backend slot available.
/// It then uses the inventory-bound exactly-once unseal composition: the
/// inventory reference and slot match are proved before extraction, the
/// hardware slot is locked before keyring installation and the destruction
/// association is bound before success. Only after that lower custody edge
/// is closed does this function install the object table row and return its
/// generation-checked object reference.
///
/// When `keyClass` is `.storagePair`, `volumeIdentity` is mandatory trusted
/// mount state because an extracted XTS pair is a volume key and object
/// custody never separates that key from its exact mount binding. Non-storage
/// classes must leave it nil.
///
/// `bootMeasurements` is trusted composition state naming the measured boot
/// whose secure-element policy admitted extraction; it is never decoded
/// from client bytes here. The hardware remains the root of measurement
/// enforcement. The object row is provenance evidence for later custody,
/// not a second measurement proof. A defensive object-install failure after
/// keyring installation destroys the backend copy immediately; the inventory
/// association remains evidence that the still-nonvolatile secure-element
/// slot belongs to device destruction, with its keyring copy absent.
public func unsealSecureElementMeasuredKeyObject<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, description: SecureElementDescription,
  slot: UInt32, keyClass: KeyringKeyClass, keyring: inout KernelKeyring,
  objects: inout KernelKeyObjectTable,
  scratch: UnsafeMutableRawBufferPointer, inventory: inout SecureElementKeyInventory,
  bindingReference: UInt64, maximumTypeRights: UInt64,
  sealedTo bootMeasurements: BootMeasurements,
  volumeIdentity: FilesystemVolumeIdentity? = nil
) -> SecureElementMeasuredKeyObjectUnsealResult {
  guard objects.installationObjectShapeValid(
    kind: .sealedBoot, keyClass: keyClass,
    maximumTypeRights: maximumTypeRights, sealedTo: bootMeasurements,
    volumeIdentity: volumeIdentity)
  else { return .malformedCustodyRequest }
  guard objects.liveCount < objects.capacity else { return .objectTableFull }
  guard keyring.liveCount < keyring.capacity else { return .keyringFull }
  let unsealed = unsealSecureElementKeyIntoKeyringAndInventory(
    secureElement: &secureElement, description: description, slot: slot,
    keyClass: keyClass, keyring: &keyring, scratch: scratch,
    inventory: &inventory, bindingReference: bindingReference)
  switch unsealed {
  case .installed(let keyringReference):
    guard
      let objectReference = objects.install(
        kind: .sealedBoot, backendReference: keyringReference,
        maximumTypeRights: maximumTypeRights, keyring: keyring,
        sealedTo: bootMeasurements, volumeIdentity: volumeIdentity)
    else {
      _ = keyring.destroy(keyringReference)
      return .objectInstallFailed
    }
    return .installed(objectReference: objectReference)
  case .invalidBinding:
    return .invalidBinding
  case .unsealIncomplete(let incomplete):
    return .unsealIncomplete(incomplete)
  case .inventoryBindFailed:
    return .inventoryBindFailed
  }
}

/// Accounting evidence from one pass over the secure-element destruction
/// inventory.
///
/// Counts are exact audit facts, not competing success values. `complete` is
/// true only when every live association present at the start of the pass was
/// proved absent in non-volatile storage and retired from the inventory. A
/// false result is a partially destroyed device state suitable for
/// `continueErase`-style retry; no copy is ever restored.
public struct SecureElementKeyInventoryEraseReport: Equatable, Sendable {
  /// Live associations the pass found.
  public let bindingsPresent: Int
  /// Slots whose erase command returned `.done`.
  public let slotsErased: Int
  /// Slots already proved empty.
  public let slotsAlreadyEmpty: Int
  /// Live keyring copies found and destroyed during the pass.
  public let keyringCopiesDestroyed: Int
  /// Associations retired after both halves were proved absent.
  public let bindingsRetired: Int
  /// Associations whose hardware answer refused destruction or whose
  /// transport left the outcome uncertain.
  public let incomplete: Int
  /// Associations whose recorded slot is not valid destruction geometry for
  /// the described element. These enter neither hardware nor keyring
  /// destruction.
  public let invalid: Int

  public init(
    bindingsPresent: Int, slotsErased: Int, slotsAlreadyEmpty: Int,
    keyringCopiesDestroyed: Int, bindingsRetired: Int, incomplete: Int, invalid: Int
  ) {
    self.bindingsPresent = bindingsPresent
    self.slotsErased = slotsErased
    self.slotsAlreadyEmpty = slotsAlreadyEmpty
    self.keyringCopiesDestroyed = keyringCopiesDestroyed
    self.bindingsRetired = bindingsRetired
    self.incomplete = incomplete
    self.invalid = invalid
  }

  /// Whether the inventory pass leaves no live destruction association.
  /// Empty inventory is complete: it is positive evidence that every binding
  /// the composition knew about has already been retired.
  public var complete: Bool {
    incomplete == 0 && invalid == 0 && bindingsRetired == bindingsPresent
  }
}

/// Destroy every key recorded in the secure-element destruction inventory.
///
/// Entries are visited in backing-index order, the same deterministic order
/// in which the fixed inventory admits them. Each live binding uses the
/// canonical two-copy destruction primitive: the non-volatile slot erase is
/// attempted first and the exact keyring reference is retired once valid
/// slot geometry has been entered. One binding's failure does not stop later
/// bindings, because device erase must converge toward absence of every key;
/// independent failures are counted rather than hidden behind the first
/// error. Completed bindings are retired in place. Incomplete bindings stay
/// in the inventory with their original slot and now-absent or absent kernel
/// reference, so repeating the pass after reset or repair is idempotent.
///
/// This function does not authenticate the user's credential and does not
/// touch user data. Those are recovery-session steps. It is the bounded key
/// destruction phase that must complete before either credential removal or
/// data discard begins.
public func destroySecureElementKeyInventory<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, description: SecureElementDescription,
  keyring: inout KernelKeyring, inventory: inout SecureElementKeyInventory
) -> SecureElementKeyInventoryEraseReport {
  var present = 0
  var slotsErased = 0
  var slotsAlreadyEmpty = 0
  var keyringCopiesDestroyed = 0
  var retired = 0
  var incomplete = 0
  var invalid = 0

  for entryIndex in 1..<inventory.entries.count {
    guard inventory.entries[entryIndex].state == secureElementBindingLive else { continue }
    present += 1
    let slot = inventory.entries[entryIndex].slot
    let keyringReference = inventory.entries[entryIndex].keyringReference
    guard
      let destruction = destroySecureElementKey(
        secureElement: &secureElement, description: description, slot: slot,
        keyring: &keyring, reference: keyringReference)
    else {
      invalid += 1
      continue
    }
    switch destruction.slotOutcome {
    case .erased: slotsErased += 1
    case .alreadyEmpty: slotsAlreadyEmpty += 1
    case .refused, .indeterminate, .invalidRequest: incomplete += 1
    }
    if destruction.keyringCopyDestroyed { keyringCopiesDestroyed += 1 }
    if destruction.complete {
      inventory.giveBack(entryIndex)
      retired += 1
    }
  }

  return SecureElementKeyInventoryEraseReport(
    bindingsPresent: present, slotsErased: slotsErased,
    slotsAlreadyEmpty: slotsAlreadyEmpty,
    keyringCopiesDestroyed: keyringCopiesDestroyed,
    bindingsRetired: retired, incomplete: incomplete, invalid: invalid)
}

/// Accounting evidence from one object-custody pass over the secure-element
/// destruction inventory.
///
/// The counts mirror the raw-custody pass with one addition:
/// `objectCustodiesRetired` counts bindings whose kernel copy was retired
/// through the fixed key-object table's terminal transition rather than
/// destroyed as raw keyring custody. `keyringCopiesDestroyed` counts live
/// backend keys destroyed by either path. `complete` has the same meaning:
/// every live association present at the start of the pass was proved
/// absent in non-volatile storage and retired from the inventory.
public struct SecureElementKeyObjectInventoryEraseReport: Equatable, Sendable {
  /// Live associations the pass found.
  public let bindingsPresent: Int
  /// Slots whose erase command returned `.done`.
  public let slotsErased: Int
  /// Slots already proved empty.
  public let slotsAlreadyEmpty: Int
  /// Live backend keys found and destroyed during the pass, by either
  /// custody path.
  public let keyringCopiesDestroyed: Int
  /// Kernel copies retired through fixed object custody rather than raw
  /// keyring destruction.
  public let objectCustodiesRetired: Int
  /// Associations retired after both halves were proved absent.
  public let bindingsRetired: Int
  /// Associations whose hardware answer refused destruction or whose
  /// transport left the outcome uncertain.
  public let incomplete: Int
  /// Associations whose recorded slot is not valid destruction geometry for
  /// the described element. These enter neither hardware nor kernel
  /// destruction.
  public let invalid: Int

  public init(
    bindingsPresent: Int, slotsErased: Int, slotsAlreadyEmpty: Int,
    keyringCopiesDestroyed: Int, objectCustodiesRetired: Int,
    bindingsRetired: Int, incomplete: Int, invalid: Int
  ) {
    self.bindingsPresent = bindingsPresent
    self.slotsErased = slotsErased
    self.slotsAlreadyEmpty = slotsAlreadyEmpty
    self.keyringCopiesDestroyed = keyringCopiesDestroyed
    self.objectCustodiesRetired = objectCustodiesRetired
    self.bindingsRetired = bindingsRetired
    self.incomplete = incomplete
    self.invalid = invalid
  }

  /// Whether the inventory pass leaves no live destruction association.
  /// Empty inventory is complete: it is positive evidence that every binding
  /// the composition knew about has already been retired.
  public var complete: Bool {
    incomplete == 0 && invalid == 0 && bindingsRetired == bindingsPresent
  }
}

/// Destroy every key recorded in the secure-element destruction inventory
/// when kernel copies may be in fixed key-object custody.
///
/// This is the object-custody form of `destroySecureElementKeyInventory`.
/// Inventory bindings are recorded against backend references before object
/// minting, so each live binding's kernel half is retired through the fixed
/// table when a live object owns the exact backend generation and destroyed
/// as raw keyring custody when none does. Both paths are the one terminal
/// custody transition of their copy: object retirement erases payload and
/// reverse ownership even when backend destruction evidence is uncertain,
/// so an interrupted pass can never leave object metadata resolving to a
/// destroyed generation or a live backend hidden behind a retired wrapper.
///
/// Visitation order, per-binding independence, in-place retirement and
/// retry idempotence are exactly those of the raw pass: the slot erase is
/// attempted first, one binding's failure does not stop later bindings and
/// incomplete bindings keep their association so a repeated pass after
/// reset or repair converges on absence of every key.
public func destroySecureElementKeyObjectInventory<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, description: SecureElementDescription,
  keyring: inout KernelKeyring, objects: inout KernelKeyObjectTable,
  inventory: inout SecureElementKeyInventory
) -> SecureElementKeyObjectInventoryEraseReport {
  var present = 0
  var slotsErased = 0
  var slotsAlreadyEmpty = 0
  var keyringCopiesDestroyed = 0
  var objectCustodiesRetired = 0
  var retired = 0
  var incomplete = 0
  var invalid = 0

  for entryIndex in 1..<inventory.entries.count {
    guard inventory.entries[entryIndex].state == secureElementBindingLive else { continue }
    present += 1
    let slot = inventory.entries[entryIndex].slot
    let keyringReference = inventory.entries[entryIndex].keyringReference
    guard
      let destruction = destroySecureElementKeyObject(
        secureElement: &secureElement, description: description, slot: slot,
        keyring: &keyring, objects: &objects, reference: keyringReference)
    else {
      invalid += 1
      continue
    }
    switch destruction.slotOutcome {
    case .erased: slotsErased += 1
    case .alreadyEmpty: slotsAlreadyEmpty += 1
    case .refused, .indeterminate, .invalidRequest: incomplete += 1
    }
    if destruction.keyringCopyDestroyed { keyringCopiesDestroyed += 1 }
    if destruction.objectCustodyRetired { objectCustodiesRetired += 1 }
    if destruction.complete {
      inventory.giveBack(entryIndex)
      retired += 1
    }
  }

  return SecureElementKeyObjectInventoryEraseReport(
    bindingsPresent: present, slotsErased: slotsErased,
    slotsAlreadyEmpty: slotsAlreadyEmpty,
    keyringCopiesDestroyed: keyringCopiesDestroyed,
    objectCustodiesRetired: objectCustodiesRetired,
    bindingsRetired: retired, incomplete: incomplete, invalid: invalid)
}
