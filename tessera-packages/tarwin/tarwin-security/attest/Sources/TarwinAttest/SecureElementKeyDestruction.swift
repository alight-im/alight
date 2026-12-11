import TarwinBoot
import TarwinSecurity

// Secure-element key destruction (Tarwin.md sections 25.7 and 30.3). The
// mailbox primitive erases one non-volatile slot; the kernel keyring owns any
// copy already unsealed into this boot. This boundary composes the two so a
// destruction request never retires only the copy the caller happened to
// remember first.

/// The outcome of erasing one secure-element key slot.
///
/// Interface version 1 has no separate slot-state query. Its `.empty` refusal
/// is therefore positive destruction evidence in this operation: the slot has
/// no key, whether it was empty before the request or became empty earlier in
/// an interrupted destruction sequence. That is what makes destruction
/// idempotent without treating every refusal as success.
public enum SecureElementSlotEraseOutcome: Equatable, Sendable {
  /// The element confirmed the slot erase.
  case erased
  /// The element reported that the slot already held no key.
  case alreadyEmpty
  /// The element understood the command but did not prove the slot empty.
  case refused(SecureElementStatus)
  /// The mailbox gave no well-formed status answer. This is usually a
  /// transport failure, but also covers a malformed or unknown answer;
  /// whether the erase committed is unknown until inspection or retry.
  case indeterminate
  /// The request does not describe a slot of this interface-version-1 part.
  /// No erase command was sent.
  case invalidRequest

  /// Whether the outcome proves the non-volatile slot holds no key. A
  /// transport failure or refusal is never optimistically treated as absent
  /// key material: destruction is irreversible, but correctness still depends
  /// on distinguishing completed destruction from a step that must be retried.
  public var keyMaterialAbsent: Bool {
    switch self {
    case .erased, .alreadyEmpty: return true
    case .refused, .indeterminate, .invalidRequest: return false
    }
  }
}

/// Whether `slot` exists on the described interface-version-1 secure element.
/// Unlike `secureElementKeySlotAdmitted`, this is only existence evidence:
/// erasing a slot does not depend on the byte length of any particular key
/// class, and device destruction must be able to erase a slot whose class is
/// not part of the caller's current boot composition.
public func secureElementEraseSlotAdmitted(
  description: SecureElementDescription, slot: UInt32
) -> Bool {
  description.interfaceVersion == SecureElementRegister.interfaceVersion
    && slot < description.slots
}

/// Erase one secure-element key slot, or report exactly why its destruction
/// is unproven.
///
/// This is a destructive provisioning and device-erase primitive, never a
/// cleanup hint. `.erased` and `.alreadyEmpty` both prove that no key remains
/// in the slot; every other outcome means the caller's multi-key or device
/// erase operation is incomplete and may be retried. `.invalidRequest` sends
/// no command, so an out-of-range slot cannot accidentally destroy a valid
/// keyring reference through the composed boundary below.
public func eraseSecureElementKeySlot<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, description: SecureElementDescription,
  slot: UInt32
) -> SecureElementSlotEraseOutcome {
  guard secureElementEraseSlotAdmitted(description: description, slot: slot)
  else { return .invalidRequest }
  guard let status = secureElement.erase(slot: slot) else { return .indeterminate }
  switch status {
  case .done: return .erased
  case .empty: return .alreadyEmpty
  default: return .refused(status)
  }
}

/// The report of one secure-element/keyring destruction boundary.
///
/// The keyring half is total once valid slot geometry is entered: a live
/// exact reference is destroyed synchronously, while a stale or malformed
/// reference already names no key. `keyringCopyDestroyed` is therefore audit
/// evidence about whether this call found a live copy, not a completion
/// precondition. Completion is governed by the non-volatile copy, the only
/// half whose command can be refused or left uncertain by transport.
public struct SecureElementKeyDestructionReport: Equatable, Sendable {
  /// Evidence about the secure element's non-volatile copy.
  public let slotOutcome: SecureElementSlotEraseOutcome
  /// Whether this call found and destroyed a live kernel-keyring key. False
  /// means no exact copy was presented or the exact reference was already
  /// stale; it never means a live keyring copy was left behind.
  public let keyringCopyDestroyed: Bool

  public init(
    slotOutcome: SecureElementSlotEraseOutcome, keyringCopyDestroyed: Bool
  ) {
    self.slotOutcome = slotOutcome
    self.keyringCopyDestroyed = keyringCopyDestroyed
  }

  /// Whether the non-volatile slot is proved empty after the keyring half
  /// has been made absent. A false result is safe partial destruction, never
  /// a rollback: the operation intentionally does not restore either copy.
  public var complete: Bool {
    slotOutcome.keyMaterialAbsent
  }
}

/// Destroy one measurement-sealed secure-element key in both places it can
/// exist: its non-volatile slot and, when `reference` is nonzero, the kernel
/// keyring copy made by `unsealSecureElementKeyIntoKeyring`.
///
/// The secure-element erase is issued first because device erase destroys
/// keys before user data and must converge toward no long-term copy even if
/// the boot ends immediately afterwards. Once the request's slot geometry is
/// valid, the keyring reference is destroyed even when the hardware command
/// is refused or transport fails: destruction is explicitly irreversible, a
/// transport failure may already have committed the hardware erase, and
/// leaving a second clear copy in kernel memory would make interruption less
/// safe rather than more exact. A stale reference is positive already-absent
/// evidence for the exact kernel copy, so repeating the same destruction
/// request remains idempotent even though only the first attempt reports
/// `keyringCopyDestroyed`; it is never a reason to resurrect or retain
/// another copy.
///
/// `reference` is zero when no copy was unsealed into this keyring. A retry
/// may pass either zero or the original reference: both prove that the exact
/// requested kernel copy is absent after generation-checked destruction. The
/// caller owns the association between
/// slot and reference: raw integers cannot prove provenance, so this function
/// must be used only by the measured boot or recovery composition that
/// established both halves of the binding. Nil means the slot itself was not
/// valid destruction geometry and neither command nor keyring destruction was
/// entered.
public func destroySecureElementKey<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, description: SecureElementDescription,
  slot: UInt32, keyring: inout KernelKeyring, reference: UInt64
) -> SecureElementKeyDestructionReport? {
  let slotOutcome = eraseSecureElementKeySlot(
    secureElement: &secureElement, description: description, slot: slot)
  guard slotOutcome != .invalidRequest else { return nil }
  let keyringCopyDestroyed = reference != 0 && keyring.destroy(reference)
  return SecureElementKeyDestructionReport(
    slotOutcome: slotOutcome, keyringCopyDestroyed: keyringCopyDestroyed)
}

/// The report of one secure-element/key-object destruction boundary.
///
/// `keyringCopyDestroyed` is audit evidence about whether this call found a
/// live backend key, exactly as in the raw-custody form. `objectCustodyRetired`
/// is evidence about the path taken: true when the copy was in fixed object
/// custody and its terminal object transition retired the generation-checked
/// reference, false when the copy was raw keyring custody or no kernel copy
/// existed. Completion remains governed by the non-volatile copy alone: a
/// false `objectCustodyRetired` never means live object custody was left
/// behind, because the table's terminal transition erases its payload on
/// every path once entered.
public struct SecureElementKeyObjectDestructionReport: Equatable, Sendable {
  /// Evidence about the secure element's non-volatile copy.
  public let slotOutcome: SecureElementSlotEraseOutcome
  /// Whether this call found and destroyed a live kernel-keyring key.
  public let keyringCopyDestroyed: Bool
  /// Whether the destroyed copy was retired through fixed object custody
  /// rather than raw keyring destruction.
  public let objectCustodyRetired: Bool

  public init(
    slotOutcome: SecureElementSlotEraseOutcome, keyringCopyDestroyed: Bool,
    objectCustodyRetired: Bool
  ) {
    self.slotOutcome = slotOutcome
    self.keyringCopyDestroyed = keyringCopyDestroyed
    self.objectCustodyRetired = objectCustodyRetired
  }

  /// Whether the non-volatile slot is proved empty after the kernel half
  /// has been made absent. A false result is safe partial destruction, never
  /// a rollback: the operation intentionally does not restore either copy.
  public var complete: Bool {
    slotOutcome.keyMaterialAbsent
  }
}

/// Destroy one measurement-sealed secure-element key in both places it can
/// exist when its kernel copy may be in fixed key-object custody: its
/// non-volatile slot and, when `reference` is nonzero, the kernel copy made
/// by this boot's exactly-once unseal.
///
/// This is the object-custody form of `destroySecureElementKey`. The
/// destruction-inventory binding established before object minting names the
/// backend reference, so the composition first asks the fixed table whether
/// a live object owns that exact backend generation. When one does, the
/// table's terminal retirement is the kernel half of destruction: backend
/// destruction, payload erasure and object-generation retirement are one
/// transition, so the destruction can never strand reverse ownership or
/// leave object metadata resolving to a retired backend. When no object
/// owns the backend the copy is raw keyring custody and is destroyed
/// directly, exactly as in the raw composition.
///
/// All ordering and idempotence rules of the raw form are preserved: the
/// slot erase is issued first, the kernel copy is retired even when the
/// hardware command is refused or transport fails, a stale reference is
/// positive already-absent evidence and nil means the slot itself was not
/// valid destruction geometry. Retirement is entered at most once per exact
/// object generation; repeating the destruction with the original reference
/// after a completed first attempt finds no live object and no live backend,
/// which is the same already-absent evidence as in the raw form.
public func destroySecureElementKeyObject<R: SecureElementRegisters>(
  secureElement: inout SecureElementMailbox<R>, description: SecureElementDescription,
  slot: UInt32, keyring: inout KernelKeyring, objects: inout KernelKeyObjectTable,
  reference: UInt64
) -> SecureElementKeyObjectDestructionReport? {
  let slotOutcome = eraseSecureElementKeySlot(
    secureElement: &secureElement, description: description, slot: slot)
  guard slotOutcome != .invalidRequest else { return nil }
  var keyringCopyDestroyed = false
  var objectCustodyRetired = false
  if reference != 0 {
    if let objectReference = objects.objectReference(
      owningBackend: reference, keyring: keyring)
    {
      if let retirement = objects.retire(objectReference, keyring: &keyring) {
        keyringCopyDestroyed = retirement.backendDestroyed
        objectCustodyRetired = retirement.objectReferenceRetired
      }
    } else {
      keyringCopyDestroyed = keyring.destroy(reference)
    }
  }
  return SecureElementKeyObjectDestructionReport(
    slotOutcome: slotOutcome, keyringCopyDestroyed: keyringCopyDestroyed,
    objectCustodyRetired: objectCustodyRetired)
}
