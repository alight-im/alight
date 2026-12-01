/// The two normal boot slots.
public enum BootSlot: UInt8, Equatable, Sendable {
  case a = 0
  case b = 1
}

/// Complete protected slot-selection state.
public struct ProtectedSlotConfiguration: Equatable, Sendable {
  public var active: UInt8
  public var a: SlotState
  public var b: SlotState

  public init(active: UInt8, a: SlotState, b: SlotState) {
    self.active = active
    self.a = a
    self.b = b
  }
}

/// Access to authenticated, durable slot state, exclusively held for selection.
///
/// Implementations must authenticate the complete state before returning it,
/// write the complete new state atomically and durably, and read back the
/// persistent value rather than a cache. A false write result may still mean
/// that the write committed. This protocol does not define an on-media format
/// or grant authority to an unprotected firmware variable.
public protocol ProtectedSlotStore {
  mutating func read() -> ProtectedSlotConfiguration?
  mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool
}

/// A normal slot is safe to attempt only after this selection returns it.
public enum ProtectedBootSelection: Equatable, Sendable {
  case slot(BootSlot)
  case recovery
  case persistenceUncertain
}

/// Select and durably record an attempt before booting the chosen slot.
///
/// The caller holds exclusive access to the protected store throughout this
/// operation. Recovery must be independently authenticated. An uncertain
/// write or readback forbids booting the candidate; do not blindly retry the
/// decrement, since the write may already have committed.
public func selectProtectedBootSlot<S: ProtectedSlotStore>(
  _ store: inout S, recoveryRequested: Bool
) -> ProtectedBootSelection {
  if recoveryRequested { return .recovery }
  guard let current = store.read() else { return .recovery }
  let selection = chooseSlot(current.active, a: current.a, b: current.b, recover: false)
  guard let slot = BootSlot(rawValue: selection.slot) else { return .recovery }
  if selection.persist {
    var next = current
    next.active = selection.slot
    if slot == .a { next.a.tries = selection.remaining }
    else { next.b.tries = selection.remaining }
    guard store.write(next), store.read() == next else { return .persistenceUncertain }
  }
  return .slot(slot)
}

/// Result of arming a newly installed boot set in a normal slot.
public enum ProtectedBootArmResult: Equatable, Sendable {
  case armed
  case rejected
  case persistenceUncertain
}

/// Mark a completely installed, independently verified inactive-slot update as the next boot.
///
/// The update service must finish the slot's boot set and system image snapshot and authenticate
/// both before arming them here. Arming is only the protected A/B state transition: it activates
/// the slot, gives it exactly three boot attempts and clears any success bit left by the bytes
/// previously occupying that slot. The other slot is preserved byte-for-byte as the fallback.
/// Malformed current state refuses the update; an uncertain write or readback is never treated
/// as armed, since the write may already have committed.
public func armProtectedBootSlotForUpdate<S: ProtectedSlotStore>(
  _ store: inout S, slot: BootSlot
) -> ProtectedBootArmResult {
  guard let current = store.read(), current.active <= 1,
    current.a.tries <= 3, current.b.tries <= 3
  else { return .rejected }
  let armed = SlotState(tries: 3, confirmed: false)
  let target = slot == .a ? current.a : current.b
  if current.active == slot.rawValue {
    // Only an idempotent retry of a fully committed arming is valid. Rearming
    // the running slot in any other state would erase its success evidence.
    return target == armed ? .armed : .rejected
  }
  var next = current
  next.active = slot.rawValue
  switch slot {
  case .a: next.a = armed
  case .b: next.b = armed
  }
  guard store.write(next), store.read() == next else { return .persistenceUncertain }
  return .armed
}

/// Result of recording that the booted system reached its services.
public enum ProtectedBootConfirmation: Equatable, Sendable {
  case confirmed
  case rejected
  case persistenceUncertain
}

/// Mark the active slot successful after init has brought up the system services.
///
/// The caller must have selected, authenticated and booted the same active slot,
/// and must invoke this only after the required services are running. The
/// protected store is exclusively held for the operation. An already confirmed
/// matching slot needs no write. Malformed or mismatched state is rejected;
/// an uncertain write or readback is never treated as confirmed.
public func confirmProtectedBootSuccess<S: ProtectedSlotStore>(
  _ store: inout S, slot: BootSlot
) -> ProtectedBootConfirmation {
  guard let current = store.read(), current.active == slot.rawValue,
    current.a.tries <= 3, current.b.tries <= 3
  else { return .rejected }
  var next = current
  switch slot {
  case .a:
    if current.a.confirmed { return .confirmed }
    next.a.confirmed = true
  case .b:
    if current.b.confirmed { return .confirmed }
    next.b.confirmed = true
  }
  guard store.write(next), store.read() == next else { return .persistenceUncertain }
  return .confirmed
}
