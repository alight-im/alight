import Tarboot
import Testing

struct TestSlotStore: ProtectedSlotStore {
  var state: ProtectedSlotConfiguration?
  var writesSucceed = true
  var commitWrite = true
  var readback: ProtectedSlotConfiguration?
  var loseReadback = false
  var operations: [String] = []

  mutating func read() -> ProtectedSlotConfiguration? {
    operations.append("read")
    if operations.count > 1 && loseReadback { return nil }
    return operations.count > 1 && readback != nil ? readback : state
  }

  mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
    operations.append("write")
    if commitWrite { state = configuration }
    return writesSucceed
  }
}

@Test func slotAttemptRequiresDurableConfirmedReadback() {
  let unconfirmed = SlotState(tries: 3, confirmed: false)
  let confirmed = SlotState(tries: 0, confirmed: true)
  let initial = ProtectedSlotConfiguration(active: 0, a: unconfirmed, b: confirmed)
  var store = TestSlotStore(state: initial)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .slot(.a))
  #expect(store.operations == ["read", "write", "read"])
  #expect(store.state?.active == 0 && store.state?.a.tries == 2 && store.state?.b == confirmed)

  let exhausted = ProtectedSlotConfiguration(
    active: 0, a: SlotState(tries: 0, confirmed: false), b: unconfirmed)
  store = TestSlotStore(state: exhausted)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .slot(.b))
  #expect(store.state?.active == 1 && store.state?.b.tries == 2)
  #expect(store.state?.a == exhausted.a)

  store = TestSlotStore(state: .init(active: 1, a: unconfirmed, b: confirmed))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .slot(.b))
  #expect(store.operations == ["read"])

  store = TestSlotStore(state: initial, writesSucceed: false)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .persistenceUncertain)
  #expect(store.operations == ["read", "write"] && store.state?.a.tries == 2)
  store = TestSlotStore(state: initial, commitWrite: false)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"] && store.state == initial)
  store = TestSlotStore(state: initial, readback: .init(active: 1, a: unconfirmed, b: confirmed))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"])
  store = TestSlotStore(state: initial, loseReadback: true)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"] && store.state?.a.tries == 2)

  store = TestSlotStore(state: nil)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery)
  #expect(store.operations == ["read"])
  store = TestSlotStore(state: .init(active: 2, a: unconfirmed, b: confirmed))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery)
  #expect(store.operations == ["read"])
  store = TestSlotStore(state: .init(active: 0, a: .init(tries: 4, confirmed: true), b: confirmed))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery)
  #expect(store.operations == ["read"])
  store = TestSlotStore(state: initial)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: true) == .recovery)
  #expect(store.operations.isEmpty)
}

@Test func persistentRecoveryRequestIsConsumedBeforeRecoveryBoot() {
  let slotA = SlotState(tries: 3, confirmed: false)
  let slotB = SlotState(tries: 2, confirmed: true)
  let requested = ProtectedSlotConfiguration(
    active: 0, a: slotA, b: slotB, recoveryRequested: true)
  let consumed = ProtectedSlotConfiguration(
    active: 0, a: slotA, b: slotB, recoveryRequested: false)

  var store = TestSlotStore(state: requested)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery)
  #expect(store.operations == ["read", "write", "read"])
  #expect(store.state == consumed)

  // The consumed request does not decrement either slot's tries: no normal
  // slot was attempted, and recovery must not turn a requested repair boot
  // into fallback accounting.
  #expect(store.state?.a.tries == 3 && store.state?.b.tries == 2)

  // A transient key request is independent of the persistent bit. It neither
  // reads nor mutates protected state, preserving the malformed-store recovery
  // path and avoiding a hidden non-atomic clear.
  store = TestSlotStore(state: requested)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: true) == .recovery)
  #expect(store.operations.isEmpty && store.state == requested)
}

@Test func persistentRecoveryRequestRequiresExactCommittedClear() {
  let requested = ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 3, confirmed: false),
    b: SlotState(tries: 3, confirmed: false),
    recoveryRequested: true)
  var consumed = requested
  consumed.recoveryRequested = false

  // A lost acknowledgement is complete only when fresh readback proves the
  // exact committed clear. This is the same idempotent-transition rule as
  // update arming.
  var store = TestSlotStore(state: requested, writesSucceed: false)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery)
  #expect(store.operations == ["read", "write", "read"] && store.state == consumed)

  store = TestSlotStore(state: requested, writesSucceed: false, commitWrite: false)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"] && store.state == requested)

  store = TestSlotStore(state: requested, readback: requested)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"] && store.state == consumed)

  store = TestSlotStore(state: requested, loseReadback: true)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"] && store.state == consumed)
}

@Test func protectedRecoveryRequestIsAtomicAndIdempotent() {
  let initial = ProtectedSlotConfiguration(
    active: 1,
    a: SlotState(tries: 2, confirmed: true),
    b: SlotState(tries: 1, confirmed: false))
  var requested = initial
  requested.recoveryRequested = true

  var store = TestSlotStore(state: initial)
  #expect(requestProtectedRecoveryBoot(&store) == .requested)
  #expect(store.operations == ["read", "write", "read"])
  #expect(store.state == requested)

  store = TestSlotStore(state: requested)
  #expect(requestProtectedRecoveryBoot(&store) == .requested)
  #expect(store.operations == ["read"] && store.state == requested)

  store = TestSlotStore(state: initial, writesSucceed: false)
  #expect(requestProtectedRecoveryBoot(&store) == .requested)
  #expect(store.operations == ["read", "write", "read"] && store.state == requested)

  store = TestSlotStore(state: initial, writesSucceed: false, commitWrite: false)
  #expect(requestProtectedRecoveryBoot(&store) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"] && store.state == initial)

  store = TestSlotStore(state: nil)
  #expect(requestProtectedRecoveryBoot(&store) == .rejected)
  #expect(store.operations == ["read"])
  store = TestSlotStore(state: .init(
    active: 2, a: initial.a, b: initial.b))
  #expect(requestProtectedRecoveryBoot(&store) == .rejected)
  #expect(store.operations == ["read"])
}

@Test func bootSuccessRequiresDurableMatchingSlotConfirmation() {
  let attempted = SlotState(tries: 2, confirmed: false)
  let other = SlotState(tries: 3, confirmed: false)
  let initial = ProtectedSlotConfiguration(active: 0, a: attempted, b: other)
  var store = TestSlotStore(state: initial)
  #expect(confirmProtectedBootSuccess(&store, slot: .a) == .confirmed)
  #expect(store.operations == ["read", "write", "read"])
  #expect(store.state == .init(active: 0, a: .init(tries: 2, confirmed: true), b: other))

  store = TestSlotStore(state: store.state)
  #expect(confirmProtectedBootSuccess(&store, slot: .a) == .confirmed)
  #expect(store.operations == ["read"])

  store = TestSlotStore(state: .init(active: 1, a: attempted, b: other))
  #expect(confirmProtectedBootSuccess(&store, slot: .a) == .rejected)
  #expect(store.operations == ["read"])
  store = TestSlotStore(state: nil)
  #expect(confirmProtectedBootSuccess(&store, slot: .a) == .rejected)
  #expect(store.operations == ["read"])
  store = TestSlotStore(state: .init(active: 2, a: attempted, b: other))
  #expect(confirmProtectedBootSuccess(&store, slot: .a) == .rejected)
  #expect(store.operations == ["read"])
  store = TestSlotStore(state: .init(active: 0, a: .init(tries: 4, confirmed: false), b: other))
  #expect(confirmProtectedBootSuccess(&store, slot: .a) == .rejected)
  #expect(store.operations == ["read"])

  store = TestSlotStore(state: initial, writesSucceed: false)
  #expect(confirmProtectedBootSuccess(&store, slot: .a) == .persistenceUncertain)
  #expect(store.operations == ["read", "write"])
  store = TestSlotStore(state: initial, commitWrite: false)
  #expect(confirmProtectedBootSuccess(&store, slot: .a) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"] && store.state == initial)
  store = TestSlotStore(state: initial, readback: initial)
  #expect(confirmProtectedBootSuccess(&store, slot: .a) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"])
  store = TestSlotStore(state: initial, loseReadback: true)
  #expect(confirmProtectedBootSuccess(&store, slot: .a) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"])
}

@Test func inactiveSlotUpdateArmingIsAtomicAndPreservesFallback() {
  let fallback = SlotState(tries: 2, confirmed: true)
  let stale = SlotState(tries: 0, confirmed: true)
  let initial = ProtectedSlotConfiguration(active: 0, a: fallback, b: stale)
  guard let update = VerifiedInactiveSlotUpdate(slot: .b, bootSetAndSystemSnapshotVerified: true)
  else {
    Issue.record("verified update input must construct")
    return
  }
  #expect(VerifiedInactiveSlotUpdate(slot: .b, bootSetAndSystemSnapshotVerified: false) == nil)

  var store = TestSlotStore(state: initial)
  #expect(armProtectedSlotUpdate(&store, update: update) == .armed)
  #expect(store.operations == ["read", "write", "read"])
  #expect(store.state == .init(active: 1, a: fallback, b: .init(tries: 3, confirmed: false)))

  guard let updateA = VerifiedInactiveSlotUpdate(slot: .a, bootSetAndSystemSnapshotVerified: true)
  else {
    Issue.record("verified update input must construct")
    return
  }
  store = TestSlotStore(state: .init(active: 1, a: stale, b: fallback))
  #expect(armProtectedSlotUpdate(&store, update: updateA) == .armed)
  #expect(store.state == .init(active: 0, a: .init(tries: 3, confirmed: false), b: fallback))

  store = TestSlotStore(state: initial)
  #expect(armProtectedSlotUpdate(&store, update: updateA) == .rejected)
  #expect(store.operations == ["read"] && store.state == initial)
  store = TestSlotStore(state: nil)
  #expect(armProtectedSlotUpdate(&store, update: update) == .rejected)
  #expect(store.operations == ["read"])
  store = TestSlotStore(state: .init(active: 2, a: fallback, b: stale))
  #expect(armProtectedSlotUpdate(&store, update: update) == .rejected)
  #expect(store.operations == ["read"])
  store = TestSlotStore(state: .init(active: 0, a: .init(tries: 4, confirmed: false), b: stale))
  #expect(armProtectedSlotUpdate(&store, update: update) == .rejected)
  #expect(store.operations == ["read"])
}

@Test func inactiveSlotUpdateArmingAcceptsOnlyExactCommittedReadback() {
  let initial = ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 2, confirmed: true),
    b: SlotState(tries: 1, confirmed: false))
  let desired = ProtectedSlotConfiguration(
    active: 1,
    a: initial.a,
    b: SlotState(tries: 3, confirmed: false))
  guard let update = VerifiedInactiveSlotUpdate(slot: .b, bootSetAndSystemSnapshotVerified: true)
  else {
    Issue.record("verified update input must construct")
    return
  }

  var store = TestSlotStore(state: initial, writesSucceed: false)
  #expect(armProtectedSlotUpdate(&store, update: update) == .armed)
  #expect(store.operations == ["read", "write", "read"] && store.state == desired)

  store = TestSlotStore(state: initial, writesSucceed: false, commitWrite: false)
  #expect(armProtectedSlotUpdate(&store, update: update) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"] && store.state == initial)

  store = TestSlotStore(state: initial, readback: initial)
  #expect(armProtectedSlotUpdate(&store, update: update) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"] && store.state == desired)

  store = TestSlotStore(state: initial, loseReadback: true)
  #expect(armProtectedSlotUpdate(&store, update: update) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"] && store.state == desired)
}

/// Boot after boot of a slot whose set is always refused: selection, charge,
/// restart. Returns the selections made until tarboot must stop.
private func refusedBoots(from initial: ProtectedSlotConfiguration) -> [ProtectedBootSelection] {
  var state: ProtectedSlotConfiguration? = initial
  var selections: [ProtectedBootSelection] = []
  for _ in 0..<32 {
    var store = TestSlotStore(state: state)
    let selection = selectProtectedBootSlot(&store, recoveryRequested: false)
    selections.append(selection)
    store.operations = []
    let charge = chargeRefusedBootSet(&store, selection: selection)
    state = store.state
    if charge == .stop { return selections }
  }
  Issue.record("refused boot sets never reached a stop")
  return selections
}

@Test func refusedBootSetsRunBothSlotsDownAndEndInRecovery() {
  let fresh = SlotState(tries: 3, confirmed: false)
  let good = SlotState(tries: 3, confirmed: true)
  // Two new slots: three attempts each, then recovery, then nothing.
  #expect(
    refusedBoots(from: .init(active: 0, a: fresh, b: fresh))
      == [.slot(.a), .slot(.a), .slot(.a), .slot(.b), .slot(.b), .slot(.b), .recovery])
  // A confirmed slot gets as many attempts as a new one, not unlimited ones.
  #expect(
    refusedBoots(from: .init(active: 1, a: fresh, b: good))
      == [.slot(.b), .slot(.b), .slot(.b), .slot(.a), .slot(.a), .slot(.a), .recovery])
  #expect(
    refusedBoots(from: .init(active: 0, a: good, b: good)).last == .recovery)
}

@Test func refusedBootSetChargeTouchesOnlyTheSelectedConfirmedSlot() {
  let fresh = SlotState(tries: 3, confirmed: false)
  let good = SlotState(tries: 1, confirmed: true)
  let initial = ProtectedSlotConfiguration(active: 0, a: good, b: fresh)
  var store = TestSlotStore(state: initial)
  #expect(chargeRefusedBootSet(&store, selection: .slot(.a)) == .restart)
  #expect(store.state?.a.confirmed == false && store.state?.b == fresh && store.state?.active == 0)
  // The slot can still boot, and a later success confirms it again.
  var next = TestSlotStore(state: store.state)
  #expect(selectProtectedBootSlot(&next, recoveryRequested: false) == .slot(.a))
  #expect(confirmProtectedBootSuccess(&next, slot: .a) == .confirmed)

  // An unconfirmed slot already paid at selection: nothing more is written.
  store = TestSlotStore(state: .init(active: 1, a: good, b: fresh))
  #expect(chargeRefusedBootSet(&store, selection: .slot(.b)) == .restart)
  #expect(!store.operations.contains("write") && store.state?.b == fresh)

  // Recovery, an uncertain selection, a slot that is not the active one and
  // malformed or unwritable state all stop instead of restarting.
  for selection in [ProtectedBootSelection.recovery, .persistenceUncertain, .slot(.b)] {
    store = TestSlotStore(state: initial)
    #expect(chargeRefusedBootSet(&store, selection: selection) == .stop)
    #expect(store.state == initial)
  }
  store = TestSlotStore(state: nil)
  #expect(chargeRefusedBootSet(&store, selection: .slot(.a)) == .stop)
  store = TestSlotStore(state: initial, commitWrite: false)
  #expect(chargeRefusedBootSet(&store, selection: .slot(.a)) == .stop)
  store = TestSlotStore(state: initial, loseReadback: true)
  #expect(chargeRefusedBootSet(&store, selection: .slot(.a)) == .stop)
  // A lost acknowledgement with the exact state committed is complete.
  store = TestSlotStore(state: initial, writesSucceed: false)
  #expect(chargeRefusedBootSet(&store, selection: .slot(.a)) == .restart)
}

@Test func developerModeIsStoredOnceAndSurvivesEveryBootTransition() {
  let fresh = SlotState(tries: 3, confirmed: false)
  let good = SlotState(tries: 2, confirmed: true)
  let initial = ProtectedSlotConfiguration(active: 0, a: fresh, b: good, recoveryRequested: true)
  var store = TestSlotStore(state: initial)
  #expect(setProtectedDeveloperMode(&store, enabled: true) == .stored)
  #expect(store.operations == ["read", "write", "read"])
  // Nothing but the mode changed.
  var expected = initial
  expected.developerMode = true
  #expect(store.state == expected)
  // Asking again writes nothing; turning it off restores the first state.
  store = TestSlotStore(state: expected)
  #expect(setProtectedDeveloperMode(&store, enabled: true) == .stored)
  #expect(store.operations == ["read"])
  #expect(setProtectedDeveloperMode(&store, enabled: false) == .stored)
  #expect(store.state == initial)

  // Malformed or absent state is refused unwritten; an uncommitted or
  // unreadable write is uncertain; a committed write whose acknowledgement
  // was lost is stored.
  store = TestSlotStore(state: nil)
  #expect(setProtectedDeveloperMode(&store, enabled: true) == .rejected)
  store = TestSlotStore(state: .init(active: 2, a: fresh, b: good))
  #expect(setProtectedDeveloperMode(&store, enabled: true) == .rejected)
  #expect(store.operations == ["read"])
  store = TestSlotStore(state: initial, commitWrite: false)
  #expect(setProtectedDeveloperMode(&store, enabled: true) == .persistenceUncertain)
  store = TestSlotStore(state: initial, loseReadback: true)
  #expect(setProtectedDeveloperMode(&store, enabled: true) == .persistenceUncertain)
  store = TestSlotStore(state: initial, writesSucceed: false)
  #expect(setProtectedDeveloperMode(&store, enabled: true) == .stored)

  // Selection, a refused set, recovery, arming an update and confirmation
  // all leave the mode as it was.
  let developer = ProtectedSlotConfiguration(active: 0, a: fresh, b: good, developerMode: true)
  store = TestSlotStore(state: developer)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .slot(.a))
  #expect(store.state?.developerMode == true)
  store = TestSlotStore(state: store.state)
  #expect(confirmProtectedBootSuccess(&store, slot: .a) == .confirmed)
  #expect(store.state?.developerMode == true)
  store = TestSlotStore(state: store.state)
  #expect(chargeRefusedBootSet(&store, selection: .slot(.a)) == .restart)
  #expect(store.state?.developerMode == true)
  store = TestSlotStore(state: store.state)
  #expect(requestProtectedRecoveryBoot(&store) == .requested)
  #expect(store.state?.developerMode == true)
  store = TestSlotStore(state: store.state)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery)
  #expect(store.state?.developerMode == true && store.state?.recoveryRequested == false)
}
