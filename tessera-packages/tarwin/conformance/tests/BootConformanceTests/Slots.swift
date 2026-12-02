import TarwinBoot
import Testing

private struct ConformanceSlotStore: ProtectedSlotStore {
  var state: ProtectedSlotConfiguration?
  var operations: [String] = []

  mutating func read() -> ProtectedSlotConfiguration? {
    operations.append("read")
    return state
  }

  mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
    operations.append("write")
    state = configuration
    return true
  }
}

@Test func abFallbackConsumesOnlyUnconfirmedAttempts() {
  let fresh = SlotState(tries: 3, confirmed: false)
  let confirmed = SlotState(tries: 0, confirmed: true)

  var store = ConformanceSlotStore(state: .init(active: 0, a: fresh, b: confirmed))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .slot(.a))
  #expect(store.state?.active == 0)
  #expect(store.state?.a.tries == 2)
  #expect(store.state?.b == confirmed)
  #expect(store.operations == ["read", "write", "read"])

  // A slot with no remaining attempts is abandoned even when it is still the
  // recorded active slot; the other slot becomes active only after its own
  // attempt decrement is durable.
  store = ConformanceSlotStore(state: .init(
    active: 0, a: SlotState(tries: 0, confirmed: false), b: fresh))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .slot(.b))
  #expect(store.state?.active == 1)
  #expect(store.state?.a.tries == 0)
  #expect(store.state?.b.tries == 2)

  // Success is not charged again: a confirmed slot remains bootable after its
  // original tries have been consumed.
  store = ConformanceSlotStore(state: .init(active: 1, a: fresh, b: confirmed))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .slot(.b))
  #expect(store.state?.b.tries == 0)
  #expect(store.operations == ["read"])

  // With no bootable normal slot there is no silent image search or shell:
  // the protected selection is recovery.
  store = ConformanceSlotStore(state: .init(
    active: 0,
    a: SlotState(tries: 0, confirmed: false),
    b: SlotState(tries: 0, confirmed: false)))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery)
}

@Test func recoverySelectionIsExplicitAndPersistentRequestsAreOneShot() {
  let state = ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 3, confirmed: false),
    b: SlotState(tries: 3, confirmed: false),
    recoveryRequested: true)
  var consumed = state
  consumed.recoveryRequested = false

  var store = ConformanceSlotStore(state: state)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery)
  #expect(store.state == consumed)
  #expect(store.operations == ["read", "write", "read"])
  #expect(store.state?.a.tries == 3 && store.state?.b.tries == 3)

  // A transient key request does not read or mutate protected slot state.
  store = ConformanceSlotStore(state: state)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: true) == .recovery)
  #expect(store.state == state)
  #expect(store.operations.isEmpty)

  // A normal-state write by update/recovery policy creates exactly one future
  // recovery selection; re-requesting is idempotent.
  store = ConformanceSlotStore(state: consumed)
  #expect(requestProtectedRecoveryBoot(&store) == .requested)
  #expect(store.state == state)
  #expect(requestProtectedRecoveryBoot(&store) == .requested)
  #expect(store.state == state)
}

@Test func inactiveSlotUpdateArmsThreeFreshAttemptsAndPreservesFallback() {
  let fallback = SlotState(tries: 1, confirmed: true)
  let initial = ProtectedSlotConfiguration(
    active: 0,
    a: fallback,
    b: SlotState(tries: 0, confirmed: false))

  var store = ConformanceSlotStore(state: initial)
  let update = VerifiedInactiveSlotUpdate(slot: .b, bootSetAndSystemSnapshotVerified: true)
  #expect(update != nil)
  #expect(armProtectedSlotUpdate(&store, update: update!) == .armed)
  #expect(store.state?.active == 1)
  #expect(store.state?.a == fallback)
  #expect(store.state?.b == SlotState(tries: 3, confirmed: false))
  #expect(store.operations == ["read", "write", "read"])

  // The active slot is never rearmed in place: success evidence belongs only
  // to the boot that produced it, and update installation must target the
  // inactive slot.
  let active = VerifiedInactiveSlotUpdate(slot: .b, bootSetAndSystemSnapshotVerified: true)!
  let before = store.state
  #expect(armProtectedSlotUpdate(&store, update: active) == .rejected)
  #expect(store.state == before)

  // Verification evidence is explicit rather than a caller convention.
  #expect(VerifiedInactiveSlotUpdate(slot: .a, bootSetAndSystemSnapshotVerified: false) == nil)
}
