import Tarboot
import Testing

private struct TestSlotStore: ProtectedSlotStore {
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

@Test func updateArmingResetsOnlyTheTargetSlotAndRequiresDurableReadback() {
  let fallback = SlotState(tries: 0, confirmed: true)
  let stale = SlotState(tries: 1, confirmed: true)
  let initial = ProtectedSlotConfiguration(active: 0, a: fallback, b: stale)
  var store = TestSlotStore(state: initial)
  #expect(armProtectedBootSlotForUpdate(&store, slot: .b) == .armed)
  #expect(store.operations == ["read", "write", "read"])
  #expect(
    store.state == .init(
      active: 1, a: fallback, b: SlotState(tries: 3, confirmed: false)))

  store = TestSlotStore(state: store.state)
  #expect(armProtectedBootSlotForUpdate(&store, slot: .b) == .armed)
  #expect(store.operations == ["read"])

  store = TestSlotStore(
    state: .init(active: 1, a: stale, b: SlotState(tries: 2, confirmed: false)))
  #expect(armProtectedBootSlotForUpdate(&store, slot: .a) == .armed)
  #expect(
    store.state == .init(
      active: 0, a: SlotState(tries: 3, confirmed: false),
      b: SlotState(tries: 2, confirmed: false)))

  store = TestSlotStore(state: nil)
  #expect(armProtectedBootSlotForUpdate(&store, slot: .b) == .rejected)
  #expect(store.operations == ["read"])
  store = TestSlotStore(state: .init(active: 2, a: fallback, b: stale))
  #expect(armProtectedBootSlotForUpdate(&store, slot: .b) == .rejected)
  #expect(store.operations == ["read"])
  store = TestSlotStore(state: .init(active: 1, a: fallback, b: stale))
  #expect(armProtectedBootSlotForUpdate(&store, slot: .b) == .rejected)
  #expect(store.operations == ["read"])
  store = TestSlotStore(state: .init(active: 0, a: .init(tries: 4, confirmed: false), b: stale))
  #expect(armProtectedBootSlotForUpdate(&store, slot: .b) == .rejected)
  #expect(store.operations == ["read"])

  store = TestSlotStore(state: initial, writesSucceed: false)
  #expect(armProtectedBootSlotForUpdate(&store, slot: .b) == .persistenceUncertain)
  #expect(store.operations == ["read", "write"])
  store = TestSlotStore(state: initial, commitWrite: false)
  #expect(armProtectedBootSlotForUpdate(&store, slot: .b) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"] && store.state == initial)
  store = TestSlotStore(state: initial, readback: initial)
  #expect(armProtectedBootSlotForUpdate(&store, slot: .b) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"])
  store = TestSlotStore(state: initial, loseReadback: true)
  #expect(armProtectedBootSlotForUpdate(&store, slot: .b) == .persistenceUncertain)
  #expect(store.operations == ["read", "write", "read"])
}
