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
