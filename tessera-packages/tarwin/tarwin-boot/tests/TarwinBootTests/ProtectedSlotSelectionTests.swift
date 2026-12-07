import TarwinBoot
import Testing

/// A controllable protected-slot store probe. The write acknowledgement and
/// the actual commit are independent because the durable-transport contract
/// explicitly permits a committed write whose acknowledgement was lost; the
/// readback is always the persistent state, never a cache.
private struct SelectionProbeStore: ProtectedSlotStore {
  var state: ProtectedSlotConfiguration?
  var writeAcknowledged = true
  var writeCommits = true
  var writes = 0
  var lastWritten: ProtectedSlotConfiguration?

  mutating func read() -> ProtectedSlotConfiguration? { state }

  mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
    writes += 1
    lastWritten = configuration
    if writeCommits { state = configuration }
    return writeAcknowledged
  }
}

private func selectionState(
  active: UInt8 = 0,
  a: SlotState = SlotState(tries: 3, confirmed: false),
  b: SlotState = SlotState(tries: 3, confirmed: false),
  recoveryRequested: Bool = false,
  developerMode: Bool = false
) -> ProtectedSlotConfiguration {
  ProtectedSlotConfiguration(
    active: active, a: a, b: b,
    recoveryRequested: recoveryRequested, developerMode: developerMode)
}

// MARK: - Selection

@Test func transientRecoveryRequestSelectsRecoveryWithoutMutatingState() {
  let state = selectionState()
  var store = SelectionProbeStore(state: state)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: true) == .recovery)
  #expect(store.writes == 0 && store.state == state)
}

@Test func persistentRecoveryRequestIsConsumedBeforeRecoveryBoots() {
  var store = SelectionProbeStore(state: selectionState(recoveryRequested: true))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery)
  #expect(store.state?.recoveryRequested == false)
}

@Test func persistentRecoveryConsumptionWithLostAcknowledgementStillBootsRecovery() {
  var store = SelectionProbeStore(
    state: selectionState(recoveryRequested: true), writeAcknowledged: false)
  // The write committed even though its acknowledgement was lost: exact
  // committed readback completes the one-shot consumption.
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery)
}

@Test func persistentRecoveryConsumptionWithDroppedWriteIsUncertain() {
  var store = SelectionProbeStore(
    state: selectionState(recoveryRequested: true), writeCommits: false)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .persistenceUncertain)
}

@Test func unreadableStoreSelectsRecovery() {
  var store = SelectionProbeStore(state: nil)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery)
  #expect(store.writes == 0)
}

@Test func invalidActiveSlotSelectsRecoveryWithoutMutation() {
  var store = SelectionProbeStore(state: selectionState(active: 2))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery)
  #expect(store.writes == 0)
}

@Test func impossibleAttemptCounterSelectsRecoveryWithoutMutation() {
  var store = SelectionProbeStore(
    state: selectionState(a: SlotState(tries: 4, confirmed: false)))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery)
  #expect(store.writes == 0)
}

@Test func confirmedActiveSlotBootsWithoutSpendingATry() {
  var store = SelectionProbeStore(
    state: selectionState(a: SlotState(tries: 2, confirmed: true)))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .slot(.a))
  #expect(store.writes == 0 && store.state?.a.tries == 2)
}

@Test func unconfirmedActiveSlotSpendsExactlyOneTryBeforeBoot() {
  var store = SelectionProbeStore(
    state: selectionState(a: SlotState(tries: 3, confirmed: false)))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .slot(.a))
  #expect(store.state?.a.tries == 2 && store.state?.active == 0)
}

@Test func exhaustedActiveSlotFallsBackToTheOtherSlot() {
  var store = SelectionProbeStore(
    state: selectionState(
      a: SlotState(tries: 0, confirmed: false),
      b: SlotState(tries: 3, confirmed: false)))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .slot(.b))
  #expect(store.state?.active == 1 && store.state?.b.tries == 2)
}

@Test func fallbackToAConfirmedOtherSlotSpendsNothingButSwitchesActive() {
  var store = SelectionProbeStore(
    state: selectionState(
      a: SlotState(tries: 0, confirmed: false),
      b: SlotState(tries: 1, confirmed: true)))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .slot(.b))
  #expect(store.state?.active == 1 && store.state?.b.tries == 1 && store.state?.b.confirmed == true)
}

@Test func bothSlotsExhaustedSelectsRecovery() {
  var store = SelectionProbeStore(
    state: selectionState(
      a: SlotState(tries: 0, confirmed: false),
      b: SlotState(tries: 0, confirmed: false)))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery)
  #expect(store.writes == 0)
}

@Test func selectionPersistenceWithLostAcknowledgementCompletesWhenCommitted() {
  var store = SelectionProbeStore(
    state: selectionState(a: SlotState(tries: 3, confirmed: false)),
    writeAcknowledged: false)
  // The write committed even though its acknowledgement was lost: the exact
  // committed readback proves the one try was spent exactly once, so the
  // candidate boots. Treating the transition as uncertain instead would
  // spend another try on every later boot attempt of a machine whose store
  // merely loses acknowledgements.
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .slot(.a))
  #expect(store.state?.a.tries == 2)
}

@Test func selectionPersistenceWithLostAcknowledgementSpendsNoSecondTry() {
  var store = SelectionProbeStore(
    state: selectionState(a: SlotState(tries: 3, confirmed: false)),
    writeAcknowledged: false)
  _ = selectProtectedBootSlot(&store, recoveryRequested: false)
  _ = selectProtectedBootSlot(&store, recoveryRequested: false)
  // Two boot attempts on a store that commits but never acknowledges spend
  // exactly two tries in total, never a third for a lost acknowledgement.
  #expect(store.state?.a.tries == 1)
}

@Test func selectionPersistenceWithDroppedWriteIsUncertain() {
  var store = SelectionProbeStore(
    state: selectionState(a: SlotState(tries: 3, confirmed: false)),
    writeCommits: false)
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .persistenceUncertain)
}

@Test func selectionNeverClearsDeveloperModeOrTheRecoveryBit() {
  var store = SelectionProbeStore(
    state: selectionState(a: SlotState(tries: 2, confirmed: false), developerMode: true))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .slot(.a))
  #expect(store.state?.developerMode == true)
}

// MARK: - Charging a refused boot set

@Test func refusedBootSetOfAnUnconfirmedSlotIsAlreadyPaid() {
  let state = selectionState(a: SlotState(tries: 2, confirmed: false))
  var store = SelectionProbeStore(state: state)
  #expect(chargeRefusedBootSet(&store, selection: .slot(.a)) == .restart)
  #expect(store.writes == 0 && store.state == state)
}

@Test func refusedBootSetOfAConfirmedSlotCostsItsConfirmationAndKeepsTwoTries() {
  var store = SelectionProbeStore(
    state: selectionState(a: SlotState(tries: 3, confirmed: true)))
  #expect(chargeRefusedBootSet(&store, selection: .slot(.a)) == .restart)
  #expect(store.state?.a == SlotState(tries: 2, confirmed: false))
}

@Test func refusedBootSetOfAConfirmedSlotPreservesTheFallbackSlotByteForByte() {
  let b = SlotState(tries: 1, confirmed: true)
  var store = SelectionProbeStore(
    state: selectionState(a: SlotState(tries: 0, confirmed: true), b: b))
  #expect(chargeRefusedBootSet(&store, selection: .slot(.a)) == .restart)
  #expect(store.state?.b == b)
}

@Test func chargingARecoverySelectionStops() {
  var store = SelectionProbeStore(state: selectionState())
  #expect(chargeRefusedBootSet(&store, selection: .recovery) == .stop)
  #expect(store.writes == 0)
}

@Test func chargingAgainstAMismatchedActiveSlotStops() {
  var store = SelectionProbeStore(state: selectionState(active: 1))
  #expect(chargeRefusedBootSet(&store, selection: .slot(.a)) == .stop)
  #expect(store.writes == 0)
}

@Test func chargingWithDroppedWriteStops() {
  var store = SelectionProbeStore(
    state: selectionState(a: SlotState(tries: 3, confirmed: true)),
    writeCommits: false)
  #expect(chargeRefusedBootSet(&store, selection: .slot(.a)) == .stop)
}

// MARK: - Persistent recovery requests

@Test func recoveryRequestPersistsTheOneShotBit() {
  var store = SelectionProbeStore(state: selectionState())
  #expect(requestProtectedRecoveryBoot(&store) == .requested)
  #expect(store.state?.recoveryRequested == true)
}

@Test func recoveryRequestAlreadyPendingNeedsNoWrite() {
  var store = SelectionProbeStore(state: selectionState(recoveryRequested: true))
  #expect(requestProtectedRecoveryBoot(&store) == .requested)
  #expect(store.writes == 0)
}

@Test func recoveryRequestKeepsSlotStateAndDeveloperMode() {
  var store = SelectionProbeStore(
    state: selectionState(
      a: SlotState(tries: 1, confirmed: true), developerMode: true))
  #expect(requestProtectedRecoveryBoot(&store) == .requested)
  #expect(
    store.state?.a == SlotState(tries: 1, confirmed: true) && store.state?.developerMode == true)
}

@Test func recoveryRequestAgainstMalformedStateIsRejected() {
  var store = SelectionProbeStore(state: selectionState(active: 2))
  #expect(requestProtectedRecoveryBoot(&store) == .rejected)
  #expect(store.writes == 0)
}

@Test func recoveryRequestWithLostAcknowledgementStillCompletesWhenCommitted() {
  var store = SelectionProbeStore(state: selectionState(), writeAcknowledged: false)
  #expect(requestProtectedRecoveryBoot(&store) == .requested)
}

@Test func recoveryRequestWithDroppedWriteIsUncertain() {
  var store = SelectionProbeStore(state: selectionState(), writeCommits: false)
  #expect(requestProtectedRecoveryBoot(&store) == .persistenceUncertain)
}

// MARK: - Developer mode

@Test func enablingDeveloperModePreservesSlotStateAndRecoveryBit() {
  var store = SelectionProbeStore(
    state: selectionState(
      a: SlotState(tries: 2, confirmed: false), recoveryRequested: true))
  #expect(setProtectedDeveloperMode(&store, enabled: true) == .stored)
  #expect(
    store.state?.developerMode == true && store.state?.recoveryRequested == true
      && store.state?.a == SlotState(tries: 2, confirmed: false))
}

@Test func developerModeAlreadyInTheRequestedStateNeedsNoWrite() {
  var store = SelectionProbeStore(state: selectionState(developerMode: true))
  #expect(setProtectedDeveloperMode(&store, enabled: true) == .stored)
  #expect(store.writes == 0)
}

@Test func developerModeAgainstMalformedStateIsRejected() {
  var store = SelectionProbeStore(
    state: selectionState(b: SlotState(tries: 9, confirmed: false)))
  #expect(setProtectedDeveloperMode(&store, enabled: true) == .rejected)
  #expect(store.writes == 0)
}

@Test func developerModeChangeWithLostAcknowledgementCompletesWhenCommitted() {
  var store = SelectionProbeStore(state: selectionState(), writeAcknowledged: false)
  #expect(setProtectedDeveloperMode(&store, enabled: true) == .stored)
}

@Test func developerModeChangeWithDroppedWriteIsUncertain() {
  var store = SelectionProbeStore(state: selectionState(), writeCommits: false)
  #expect(setProtectedDeveloperMode(&store, enabled: true) == .persistenceUncertain)
}

// MARK: - Boot-success confirmation

@Test func confirmationMarksTheActiveSlotSuccessful() {
  var store = SelectionProbeStore(
    state: selectionState(a: SlotState(tries: 2, confirmed: false)))
  #expect(confirmProtectedBootSuccess(&store, slot: .a) == .confirmed)
  #expect(store.state?.a.confirmed == true && store.state?.a.tries == 2)
}

@Test func confirmationOfAnAlreadyConfirmedSlotNeedsNoWrite() {
  var store = SelectionProbeStore(
    state: selectionState(a: SlotState(tries: 1, confirmed: true)))
  #expect(confirmProtectedBootSuccess(&store, slot: .a) == .confirmed)
  #expect(store.writes == 0)
}

@Test func confirmationOfTheNonActiveSlotIsRejected() {
  var store = SelectionProbeStore(state: selectionState(active: 0))
  #expect(confirmProtectedBootSuccess(&store, slot: .b) == .rejected)
  #expect(store.writes == 0)
}

@Test func confirmationAgainstMalformedStateIsRejected() {
  var store = SelectionProbeStore(state: nil)
  #expect(confirmProtectedBootSuccess(&store, slot: .a) == .rejected)
}

@Test func confirmationWithUncertainWriteIsNotTreatedAsConfirmed() {
  var store = SelectionProbeStore(
    state: selectionState(a: SlotState(tries: 2, confirmed: false)),
    writeCommits: false)
  #expect(confirmProtectedBootSuccess(&store, slot: .a) == .persistenceUncertain)
}

// MARK: - Update arming

@Test func armingActivatesTheVerifiedInactiveSlotWithThreeTriesAndNoSuccess() {
  var store = SelectionProbeStore(
    state: selectionState(
      active: 0,
      a: SlotState(tries: 1, confirmed: true),
      b: SlotState(tries: 0, confirmed: true)))
  guard let update = VerifiedInactiveSlotUpdate(slot: .b, bootSetAndSystemSnapshotVerified: true)
  else { Issue.record("verified update construction refused"); return }
  #expect(armProtectedSlotUpdate(&store, update: update) == .armed)
  #expect(
    store.state?.active == 1 && store.state?.b == SlotState(tries: 3, confirmed: false))
}

@Test func armingPreservesTheFallbackSlotByteForByte() {
  let a = SlotState(tries: 1, confirmed: true)
  var store = SelectionProbeStore(state: selectionState(active: 0, a: a))
  guard let update = VerifiedInactiveSlotUpdate(slot: .b, bootSetAndSystemSnapshotVerified: true)
  else { Issue.record("verified update construction refused"); return }
  #expect(armProtectedSlotUpdate(&store, update: update) == .armed)
  #expect(store.state?.a == a)
}

@Test func armingTheActiveSlotIsAlwaysRejected() {
  var store = SelectionProbeStore(
    state: selectionState(active: 0, a: SlotState(tries: 3, confirmed: false)))
  guard let update = VerifiedInactiveSlotUpdate(slot: .a, bootSetAndSystemSnapshotVerified: true)
  else { Issue.record("verified update construction refused"); return }
  // Even when the slot already carries the same three-try state, success
  // evidence belongs only to the boot that produced it.
  #expect(armProtectedSlotUpdate(&store, update: update) == .rejected)
  #expect(store.writes == 0)
}

@Test func armingAgainstMalformedStateIsRejected() {
  var store = SelectionProbeStore(state: selectionState(active: 3))
  guard let update = VerifiedInactiveSlotUpdate(slot: .b, bootSetAndSystemSnapshotVerified: true)
  else { Issue.record("verified update construction refused"); return }
  #expect(armProtectedSlotUpdate(&store, update: update) == .rejected)
  #expect(store.writes == 0)
}

@Test func armingWithLostAcknowledgementCompletesWhenCommitted() {
  var store = SelectionProbeStore(state: selectionState(), writeAcknowledged: false)
  guard let update = VerifiedInactiveSlotUpdate(slot: .b, bootSetAndSystemSnapshotVerified: true)
  else { Issue.record("verified update construction refused"); return }
  #expect(armProtectedSlotUpdate(&store, update: update) == .armed)
}

@Test func armingWithDroppedWriteIsUncertain() {
  var store = SelectionProbeStore(state: selectionState(), writeCommits: false)
  guard let update = VerifiedInactiveSlotUpdate(slot: .b, bootSetAndSystemSnapshotVerified: true)
  else { Issue.record("verified update construction refused"); return }
  #expect(armProtectedSlotUpdate(&store, update: update) == .persistenceUncertain)
}

@Test func unverifiedUpdateCannotBeConstructed() {
  #expect(VerifiedInactiveSlotUpdate(slot: .a, bootSetAndSystemSnapshotVerified: false) == nil)
}

@Test func armingKeepsAPendingRecoveryRequestAndDeveloperMode() {
  var store = SelectionProbeStore(
    state: selectionState(recoveryRequested: true, developerMode: true))
  guard let update = VerifiedInactiveSlotUpdate(slot: .b, bootSetAndSystemSnapshotVerified: true)
  else { Issue.record("verified update construction refused"); return }
  #expect(armProtectedSlotUpdate(&store, update: update) == .armed)
  #expect(store.state?.recoveryRequested == true && store.state?.developerMode == true)
}

// MARK: - Whole-lifecycle behavior

@Test func anExhaustedUnconfirmedSlotFallsBackAndEventuallyReachesRecovery() {
  // Drive the selection machine the way the machine does: each boot spends
  // one try of the active unconfirmed slot, a refusal never restores it, and
  // the machine must always reach either the other slot or recovery rather
  // than selecting the same state forever.
  var store = SelectionProbeStore(
    state: selectionState(
      a: SlotState(tries: 1, confirmed: false),
      b: SlotState(tries: 1, confirmed: false)))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .slot(.a))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .slot(.b))
  #expect(selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery)
}
