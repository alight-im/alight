/// Mutable durable state of one normal Tarwin boot slot.
///
/// The caller authenticates both slot records and persists a changed selection
/// atomically before entry. Recovery is independently verified, never a shell.
/// A state is structurally valid only while `tries` is in `0...3`; confirmation
/// means the image in this slot previously completed its boot-success proof and
/// may be selected without spending another try.
public struct SlotState: Equatable, Sendable {
  /// Unspent attempts remaining for an unconfirmed slot.
  ///
  /// Selection decrements this value before entry. Confirmed slots retain their
  /// counter as evidence but do not consume it while they remain confirmed.
  public var tries: UInt8
  /// Whether this slot's image has completed the boot-success confirmation proof.
  public var confirmed: Bool

  /// Construct one slot record.
  ///
  /// The initializer stores the fields exactly as supplied; protected-slot
  /// encoding and selection validate the `0...3` attempt-counter invariant.
  ///
  /// - Parameters:
  ///   - tries: Unspent attempts remaining for an unconfirmed slot.
  ///   - confirmed: Whether the slot completed boot-success confirmation.
  public init(tries: UInt8, confirmed: Bool) {
    self.tries = tries
    self.confirmed = confirmed
  }
}

/// The boot target and state transition chosen from protected slot state.
///
/// This value is a decision record only. The caller still owns the protected
/// store and must atomically persist the transition when `persist` is true
/// before entering the selected image.
public struct BootSelection {
  /// Selected boot target: 0 or 1 for normal slots, or 2 for recovery.
  public internal(set) var slot: UInt8
  /// Attempts that must remain recorded for the selected normal slot.
  ///
  /// Recovery selections always report zero because they carry no retry counter.
  public internal(set) var remaining: UInt8
  /// Whether protected state must change before the selected image may boot.
  ///
  /// Persistence is required when a try is spent or when selection falls over
  /// to the other normal slot. An uncertain write means the image must not boot.
  public internal(set) var persist: Bool
}

func hasAttempt(_ state: SlotState) -> Bool {
  return state.tries <= 3 && (state.confirmed || state.tries != 0)
}

/// Choose the next boot target from authenticated protected slot state.
///
/// A transient or persistent recovery request, an invalid active slot, or an
/// impossible attempt counter selects recovery immediately. Otherwise the
/// active slot is preferred, falling back to the other normal slot when the
/// active one is unconfirmed and exhausted. Confirmed slots boot without
/// spending a try; unconfirmed slots spend exactly one try in the returned
/// transition, and an exhausted pair also selects recovery. Recovery is an
/// independently verified boot image, not a shell or downgrade path.
///
/// The function performs no I/O and does not mutate `a` or `b`. When the result
/// has `persist` set, the caller must commit that exact state atomically and
/// read it back before transferring control.
///
/// - Parameters:
///   - active: Currently preferred normal slot, 0 or 1.
///   - a: Authenticated state of slot A.
///   - b: Authenticated state of slot B.
///   - recover: Whether recovery was requested for this boot.
public func chooseSlot(_ active: UInt8, a: SlotState, b: SlotState, recover: Bool) -> BootSelection
{
  if recover || active > 1 || a.tries > 3 || b.tries > 3 {
    return BootSelection(slot: 2, remaining: 0, persist: false)
  }
  var selected = active
  if (selected == 0 && !hasAttempt(a)) || (selected == 1 && !hasAttempt(b)) {
    selected = UInt8(1) - selected
  }
  let tries = selected == 0 ? a.tries : b.tries
  let confirmed = selected == 0 ? a.confirmed : b.confirmed
  if confirmed {
    return BootSelection(slot: selected, remaining: tries, persist: selected != active)
  }
  if tries == 0 { return BootSelection(slot: 2, remaining: 0, persist: false) }
  return BootSelection(slot: selected, remaining: tries - 1, persist: true)
}

/// Return the boot-set refusal code for authentication and rollback policy.
///
/// Only a verified image supplies a trustworthy security version. Apply this
/// floor to recovery and soft reboots as well as normal slot selection. The
/// return values are the boot protocol's exact evidence codes: 1
/// (`TARWIN-B0001`) when authentication failed, 2 (`TARWIN-B0002`) when an
/// authenticated image is below the floor, and 0 when the image is admissible.
///
/// - Parameters:
///   - authenticated: Whether the complete boot set authenticated successfully.
///   - version: Security version proven by the authenticated image.
///   - floor: Minimum security version currently permitted.
public func bootSetError(_ authenticated: Bool, version: UInt64, floor: UInt64) -> UInt32 {
  if !authenticated { return 1 }  // TARWIN-B0001
  if version < floor { return 2 }  // TARWIN-B0002
  return 0
}

/// Advance the durable rollback floor after a confirmed successful boot.
///
/// The floor moves forward only when the image both authenticated and belongs
/// to a slot that later confirmed boot success. It never decreases and never
/// advances on merely selecting, starting or decrypting an image. The result
/// is the value the caller must persist through its authenticated rollback
/// protection mechanism; this function itself performs no storage transaction.
///
/// - Parameters:
///   - current: Currently persisted rollback floor.
///   - version: Security version proven by the authenticated image.
///   - authenticated: Whether the complete boot set authenticated successfully.
///   - confirmed: Whether the booting slot completed boot-success confirmation.
/// - Returns: `version` when it is a newly confirmed higher floor, otherwise
///   `current`.
public func confirmedFloor(_ current: UInt64, version: UInt64, authenticated: Bool, confirmed: Bool)
  -> UInt64
{
  if authenticated && confirmed && version > current { return version }
  return current
}
