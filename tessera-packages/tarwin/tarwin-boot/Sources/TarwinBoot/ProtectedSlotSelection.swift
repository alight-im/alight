/// The two normal boot slots.
public enum BootSlot: UInt8, Equatable, Sendable {
  case a = 0
  case b = 1
}

/// Complete protected slot-selection state.
///
/// `recoveryRequested` is the persistent, authenticated one-shot recovery
/// request of BO-036. It is separate from the transient Ctrl-R input sample:
/// tarboot consumes this bit before booting recovery for it, while a key
/// request needs no protected-state mutation.
///
/// `developerMode` is the device's developer mode (decision BO-077): set and
/// cleared by the running system, read by tarboot on every boot, measured
/// and reported in the boot information block. No boot transition changes
/// it: selection, charging, arming and confirmation carry it over.
public struct ProtectedSlotConfiguration: Equatable, Sendable {
  public var active: UInt8
  public var a: SlotState
  public var b: SlotState
  public var recoveryRequested: Bool
  public var developerMode: Bool

  public init(
    active: UInt8, a: SlotState, b: SlotState,
    recoveryRequested: Bool = false,
    developerMode: Bool = false
  ) {
    self.active = active
    self.a = a
    self.b = b
    self.recoveryRequested = recoveryRequested
    self.developerMode = developerMode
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

  // A persistent recovery request is one-shot. Consume it before the recovery
  // set may boot; otherwise power loss or a requester mistake would select
  // recovery forever. As with update arming, an exactly committed readback is
  // already complete even when the store lost the write acknowledgement.
  if current.recoveryRequested {
    var next = current
    next.recoveryRequested = false
    _ = store.write(next)
    guard store.read() == next else { return .persistenceUncertain }
    return .recovery
  }

  let selection = chooseSlot(current.active, a: current.a, b: current.b, recover: false)
  guard let slot = BootSlot(rawValue: selection.slot) else { return .recovery }
  if selection.persist {
    var next = current
    next.active = selection.slot
    if slot == .a { next.a.tries = selection.remaining }
    else { next.b.tries = selection.remaining }
    // The decrement and any slot switch commit as one durable transition. As
    // with update arming and recovery consumption, an exactly committed
    // readback is already complete even when the store lost the write
    // acknowledgement: the readback proves the try was spent exactly once,
    // while treating the transition as uncertain would spend another try on
    // every later boot attempt of a machine whose store merely loses
    // acknowledgements.
    _ = store.write(next)
    guard store.read() == next else { return .persistenceUncertain }
  }
  return .slot(slot)
}

/// What tarboot does after the boot set of a completed selection was refused.
public enum RefusedBootSetCharge: Equatable, Sendable {
  /// The refusal is paid for in protected state: restart the machine so
  /// selection runs again. It will count the slot down, leave it for the
  /// other slot, or reach recovery; it cannot select the same state forever.
  case restart
  /// Nothing else can be selected (recovery itself was refused) or protected
  /// state is uncertain: stop. Restarting would repeat this boot unchanged.
  case stop
}

/// Charge the selected slot for a boot set that was refused after selection
/// (invalid signature, incomplete or damaged members, below the rollback
/// floor, signed for another slot, an inadmissible native image).
///
/// An unconfirmed slot paid when it was selected: its try is already spent
/// and is never restored. A confirmed slot is selected without spending
/// anything, so a refusal would otherwise repeat on every boot; it loses its
/// confirmation here and keeps two tries, exactly the state of a new slot
/// after its first failed attempt. If the refusal was transient the slot
/// boots and is confirmed again; if not, the tries run out and the other
/// slot or recovery is selected. The caller holds the store exclusively and
/// passes the selection `selectProtectedBootSlot` returned in this boot.
public func chargeRefusedBootSet<S: ProtectedSlotStore>(
  _ store: inout S, selection: ProtectedBootSelection
) -> RefusedBootSetCharge {
  guard case .slot(let slot) = selection, let current = store.read(),
    current.active == slot.rawValue, current.a.tries <= 3, current.b.tries <= 3
  else { return .stop }
  let state = slot == .a ? current.a : current.b
  guard state.confirmed else { return .restart }
  var next = current
  let charged = SlotState(tries: 2, confirmed: false)
  if slot == .a { next.a = charged } else { next.b = charged }
  _ = store.write(next)
  guard store.read() == next else { return .stop }
  return .restart
}

/// Result of recording a persistent recovery boot request.
public enum ProtectedRecoveryRequest: Equatable, Sendable {
  /// The next boot that reads this protected state must select recovery.
  case requested
  /// The persistent state is malformed. Nothing was written.
  case rejected
  /// The write or its fresh readback was uncertain. The write may have
  /// committed; policy must reread protected state rather than duplicating
  /// recovery requests or assuming either outcome.
  case persistenceUncertain
}

/// Record the authenticated one-shot recovery request of Tarwin §6.2.
///
/// The caller is recovery/update policy acting for a person or an installed
/// system; this primitive only persists the request. The bit lives in the
/// same authenticated protected object as slot state so an unauthenticated
/// firmware variable cannot repeatedly redirect boot. An already requested
/// state needs no write. Exact committed readback is accepted even when the
/// store lost its write acknowledgement, matching the other idempotent
/// protected-state transitions.
public func requestProtectedRecoveryBoot<S: ProtectedSlotStore>(
  _ store: inout S
) -> ProtectedRecoveryRequest {
  guard let current = store.read(), current.active <= 1,
    current.a.tries <= 3, current.b.tries <= 3
  else { return .rejected }
  if current.recoveryRequested { return .requested }
  var next = current
  next.recoveryRequested = true
  _ = store.write(next)
  guard store.read() == next else { return .persistenceUncertain }
  return .requested
}

/// Result of changing the device's developer mode in protected state.
public enum ProtectedDeveloperModeChange: Equatable, Sendable {
  /// The protected state holds the requested mode.
  case stored
  /// The persistent state is malformed. Nothing was written.
  case rejected
  /// The write or its fresh readback was uncertain; reread before deciding.
  case persistenceUncertain
}

/// Turn the device's developer mode on or off (section 6.6, decision BO-077).
///
/// The caller is the running system acting for the person at the device; this
/// primitive only persists the mode, beside the slot state in the same
/// authenticated object, so an unauthenticated firmware variable cannot turn
/// it on. It takes effect on the next boot, where `tarboot` measures and
/// reports it. Slot state and a pending recovery request are kept as they
/// are. A state already in the requested mode needs no write; an exact
/// committed readback is accepted even when the write's acknowledgement was
/// lost.
public func setProtectedDeveloperMode<S: ProtectedSlotStore>(
  _ store: inout S, enabled: Bool
) -> ProtectedDeveloperModeChange {
  guard let current = store.read(), current.active <= 1,
    current.a.tries <= 3, current.b.tries <= 3
  else { return .rejected }
  if current.developerMode == enabled { return .stored }
  var next = current
  next.developerMode = enabled
  _ = store.write(next)
  guard store.read() == next else { return .persistenceUncertain }
  return .stored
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

/// Evidence input for arming one inactive-slot update.
///
/// The update service is the only authority allowed to construct this value:
/// it must first finish installing the slot's boot set and system snapshot and
/// independently verify both. The boolean is explicit so an arming call cannot
/// omit that verification input; the trusted service's verification itself is
/// outside tarboot's protected-state primitive.
public struct VerifiedInactiveSlotUpdate: Equatable, Sendable {
  public let slot: BootSlot

  public init?(slot: BootSlot, bootSetAndSystemSnapshotVerified: Bool) {
    guard bootSetAndSystemSnapshotVerified else { return nil }
    self.slot = slot
  }
}

/// Result of attempting the one atomic update-activation transition.
public enum ProtectedSlotUpdateArming: Equatable, Sendable {
  /// The inactive slot is now active with three tries and no success evidence.
  case armed
  /// The request named the active slot or the persistent state is malformed.
  /// Nothing was written.
  case rejected
  /// The write or its fresh readback was uncertain. The write may have
  /// committed; recovery/update policy must reread protected state rather than
  /// blindly retrying a possibly non-idempotent transition.
  case persistenceUncertain
}

/// Arm an independently verified inactive-slot update.
///
/// This is the complete state transition of BO-014: preserve the other slot
/// byte-for-byte as fallback, activate the updated slot, reset it to three
/// tries and clear its success bit. The store protocol supplies atomicity and
/// authentication of the whole object. Rearming the active slot is always
/// rejected, including when it already carries the same three-try state,
/// because success evidence belongs only to the boot that produced it. If the
/// write result is false but a fresh readback is exactly the requested state,
/// the write did commit and the operation is already complete; anything else
/// is uncertain and never treated as armed.
public func armProtectedSlotUpdate<S: ProtectedSlotStore>(
  _ store: inout S, update: VerifiedInactiveSlotUpdate
) -> ProtectedSlotUpdateArming {
  guard let current = store.read(), current.active <= 1,
    current.a.tries <= 3, current.b.tries <= 3,
    current.active != update.slot.rawValue
  else { return .rejected }

  var next = current
  next.active = update.slot.rawValue
  switch update.slot {
  case .a: next.a = SlotState(tries: 3, confirmed: false)
  case .b: next.b = SlotState(tries: 3, confirmed: false)
  }

  _ = store.write(next)
  guard store.read() == next else { return .persistenceUncertain }
  return .armed
}
