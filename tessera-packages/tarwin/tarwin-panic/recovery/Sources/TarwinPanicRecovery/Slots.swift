import TarwinBoot
import TarwinPanic
import TarwinUpdate

// Tarwin §30.3: "The recovery boot set (section 6.5) can repair or reinstall
// both slots." `RecoverySession` decides whether an operation may run; this
// is the operation: what is read to produce the session's evidence, and what
// is written when it agrees.

/// A slot's system volume as repair inspects it.
public protocol SlotSystemInspector {
  /// Whether `slot`'s volume publishes the system snapshot `root` and
  /// everything that snapshot holds reads back authenticated. Reads only.
  mutating func systemImageIntact(slot: TarwinBoot.BootSlot, root: Digest256) -> Bool
}

public enum SlotRecoveryRefusal: Equatable, Sendable {
  /// The session's rules refused: the cause is its refusal.
  case session(RecoveryRefusal)
  /// The reinstallation was refused or did not complete.
  case reinstall(SlotReinstallRefusal)
  /// Protected slot state could not be written, or did not read back as
  /// written. The slot's contents were not changed by a repair.
  case slotStateUncertain
}

public enum SlotRecoveryResult: Equatable, Sendable {
  /// `slot` has a full set of tries, is not confirmed, and is the slot
  /// `tarboot` selects next. `slotStateRebuilt` is set when protected slot
  /// state was unreadable or malformed and was written anew.
  case bootsNext(slot: TarwinBoot.BootSlot, slotStateRebuilt: Bool)
  case refused(SlotRecoveryRefusal)
}

func wellFormed(_ configuration: ProtectedSlotConfiguration?) -> ProtectedSlotConfiguration?
{
  guard let configuration, configuration.active <= 1, configuration.a.tries <= 3,
    configuration.b.tries <= 3
  else { return nil }
  return configuration
}

private var outOfOrder: SlotState { SlotState(tries: 0, confirmed: false) }

/// Repair `slot`: verify what it holds and, when that is exactly what its
/// boot set signs, make it the slot to boot, unconfirmed with a full set of
/// tries. Nothing but protected slot state is written.
///
/// The boot set is read back from the slot and verified by `authority`, the
/// device's own boot-set verifier, so what passes is what `tarboot` would
/// start: signed by the platform chain, for this device, naming this slot.
/// Its security version is held to the anti-rollback floor. Then the system
/// volume is read whole under the root the boot set signs. A slot that fails
/// any of these is not repaired; it has to be reinstalled.
///
/// Protected slot state that cannot be read or is malformed is what sends a
/// device to recovery on every boot, so repair writes it anew: the repaired
/// slot as above, the other slot out of the boot order until it is repaired
/// or reinstalled itself. State that reads well keeps the other slot as it
/// is, as the fallback.
public func repairSlot<
  A: TrainAuthority, I: SlotSystemInspector, B: BootSetStore, P: ProtectedSlotStore
>(
  session: borrowing RecoverySession, slot: TarwinBoot.BootSlot,
  authority: A, images: inout I, bootSets: inout B, slots: inout P
) -> SlotRecoveryResult {
  var claims: BootSetClaims?
  _ = bootSets.read(slot: slot) {
    claims = authority.authenticateBootSet($0)
    return claims != nil
  }
  let named: TarwinPanic.BootSlot = slot == .a ? .a : .b
  // The cheap facts first: the image is read only for a boot set that may
  // be booted here at all.
  let admitted = session.repair(
    slot: named,
    found: BootSetEvidence(
      signatureValid: claims != nil, securityVersion: claims?.securityVersion ?? 0,
      rollbackFloor: authority.securityFloor(), targetMatches: claims != nil,
      systemImageMatches: claims?.slot == slot))
  let reset: SlotReset
  switch admitted {
  case .failure(let refusal): return .refused(.session(refusal))
  case .success(let value): reset = value
  }
  guard let claims, images.systemImageIntact(slot: slot, root: claims.systemRoot) else {
    return .refused(.session(.slotDamaged))
  }

  let current = wellFormed(slots.read())
  var next = current ?? ProtectedSlotConfiguration(active: slot.rawValue, a: outOfOrder, b: outOfOrder)
  next.active = slot.rawValue
  let state = SlotState(tries: reset.triesRemaining, confirmed: reset.successFlag)
  switch slot {
  case .a: next.a = state
  case .b: next.b = state
  }
  _ = slots.write(next)
  guard slots.read() == next else { return .refused(.slotStateUncertain) }
  return .bootsNext(slot: slot, slotStateRebuilt: current == nil)
}

/// Protected slot state that cannot be read or is malformed, written anew
/// with both slots out of the boot order before `slot` is written to.
/// Whether it was written; nil when the write did not read back.
///
/// This is the one write made before a train is checked. It replaces state
/// nothing could read with state that selects recovery just the same.
func rebuildUnreadableSlotState<P: ProtectedSlotStore>(
  before slot: TarwinBoot.BootSlot, _ slots: inout P
) -> Bool? {
  guard wellFormed(slots.read()) == nil else { return false }
  let fresh = ProtectedSlotConfiguration(
    active: otherSlot(slot).rawValue, a: outOfOrder, b: outOfOrder)
  _ = slots.write(fresh)
  return slots.read() == fresh ? true : nil
}

/// The session's record of a slot that now holds a verified train.
func noteInstalled<A: TrainAuthority>(
  _ session: inout RecoverySession, slot: TarwinBoot.BootSlot, bootSet: BootSetObjects,
  authority: borrowing A
) -> RecoveryRefusal? {
  let claims = authority.authenticateBootSet(bootSet)
  let noted = session.reinstall(
    slot: slot == .a ? .a : .b,
    installed: BootSetEvidence(
      signatureValid: claims != nil, securityVersion: claims?.securityVersion ?? 0,
      rollbackFloor: authority.securityFloor(), targetMatches: claims != nil,
      systemImageMatches: true))
  if case .failure(let refusal) = noted { return refusal }
  return nil
}

/// Reinstall `slot` with a train (`TarwinUpdate.reinstallSlot`, §6.5 rule 4),
/// under the session's rules.
///
/// Nothing is reinstalled in the middle of an erase. Protected slot state
/// that cannot be read or is malformed is first written anew with both slots
/// out of the boot order, since the reinstallation builds on it; if the
/// train is then refused the device still boots recovery, as it did.
/// A completed reinstallation is reported to the session, which is how a
/// device that was erased becomes repairable again.
// Invariant: the slot operation uses only buffers whose extents the authenticated objects state.
public func reinstallSlot<
  A: TrainAuthority, D: RequiredDriverInventory, S: SystemVolumeFormatter, B: BootSetStore,
  P: ProtectedSlotStore
>(
  session: inout RecoverySession, slot: TarwinBoot.BootSlot,
  manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer,
  bootSet: BootSetObjects, image: UnsafeRawBufferPointer,
  authority: A, drivers: D, snapshots: inout S, bootSets: inout B, slots: inout P
) -> SlotRecoveryResult {
  guard session.pendingEraseStep == nil else { return .refused(.session(.busy)) }
  guard let rebuilt = rebuildUnreadableSlotState(before: slot, &slots) else {
    return .refused(.slotStateUncertain)
  }
  let result = unsafe TarwinUpdate.reinstallSlot(  // Invariant: the buffer range is valid and bounded by its checked count.
    slot: slot, bootedSlot: bootInfoRecoverySlot, manifest: manifest, signature: signature,
    bootSet: bootSet, image: image, authority: authority, drivers: drivers,
    snapshots: &snapshots, bootSets: &bootSets, slots: &slots)
  switch result {
  case .refused(let refusal): return .refused(.reinstall(refusal))
  case .reinstalled: break
  }
  // What the reinstallation verified, as the session's evidence.
  if let refusal = noteInstalled(&session, slot: slot, bootSet: bootSet, authority: authority) {
    return .refused(.session(refusal))
  }
  return .bootsNext(slot: slot, slotStateRebuilt: rebuilt)
}
