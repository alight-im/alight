import Foundation
import KCore
import Testing

/// Pinned host storage for one coordinator. Kernel compositions use per-CPU
/// variables and boot-pinned scratch; the reference class is only the hosted
/// owner's lifetime scaffolding around the same fixed storage contract.
private final class ShootdownFixture: @unchecked Sendable {
  let cpuCount: Int
  let states: UnsafeMutablePointer<KernelTranslationShootdownCpuState>
  let referenceStorage: UnsafeMutablePointer<KernelTranslationShootdownCpuReference>
  let scratchStorage: UnsafeMutablePointer<Int>
  let references: UnsafeMutableBufferPointer<KernelTranslationShootdownCpuReference>
  let scratch: UnsafeMutableBufferPointer<Int>
  let coordinator: KernelTranslationShootdown

  init(cpuCount: Int) {
    self.cpuCount = cpuCount
    let states = UnsafeMutablePointer<KernelTranslationShootdownCpuState>.allocate(capacity: cpuCount)
    for cpu in 0..<cpuCount {
      states.advanced(by: cpu).initialize(to: KernelTranslationShootdownCpuState())
    }
    let referenceStorage = UnsafeMutablePointer<KernelTranslationShootdownCpuReference>.allocate(
      capacity: cpuCount)
    for cpu in 0..<cpuCount {
      referenceStorage.advanced(by: cpu).initialize(
        to: KernelTranslationShootdownCpuReference(UnsafePointer(states.advanced(by: cpu))))
    }
    let scratchStorage = UnsafeMutablePointer<Int>.allocate(capacity: cpuCount)
    for index in 0..<cpuCount { scratchStorage.advanced(by: index).initialize(to: 0) }

    let referenceBuffer = UnsafeMutableBufferPointer(start: referenceStorage, count: cpuCount)
    let scratchBuffer = UnsafeMutableBufferPointer(start: scratchStorage, count: cpuCount)
    self.states = states
    self.referenceStorage = referenceStorage
    self.scratchStorage = scratchStorage
    self.references = referenceBuffer
    self.scratch = scratchBuffer
    guard let coordinator = KernelTranslationShootdown(
      cpus: UnsafeBufferPointer(start: referenceStorage, count: cpuCount),
      targetScratch: scratchBuffer)
    else {
      preconditionFailure("valid shootdown fixture was refused")
    }
    self.coordinator = coordinator
  }

  deinit {
    scratchStorage.deinitialize(count: cpuCount)
    scratchStorage.deallocate()
    referenceStorage.deinitialize(count: cpuCount)
    referenceStorage.deallocate()
    states.deinitialize(count: cpuCount)
    states.deallocate()
  }
}

private func withTargetList<R>(
  _ values: [Int], _ body: (UnsafeBufferPointer<Int>) -> R
) -> R {
  values.withUnsafeBufferPointer(body)
}

private func pendingTicket(_ start: KernelTranslationShootdownStart) -> UInt64? {
  guard case .pending(let ticket) = start else { return nil }
  return ticket
}

private func completeTicket(_ start: KernelTranslationShootdownStart) -> UInt64? {
  guard case .complete(let ticket) = start else { return nil }
  return ticket
}

@Test func translationShootdownRejectsMalformedTablesAndTargetLists() {
  let fixture = ShootdownFixture(cpuCount: 2)
  let tooSmallRefused = KernelTranslationShootdown(
    cpus: UnsafeBufferPointer(start: fixture.referenceStorage, count: fixture.cpuCount),
    targetScratch: UnsafeMutableBufferPointer(start: fixture.scratchStorage, count: 1)
  ) == nil
  #expect(tooSmallRefused)

  // Two CPU indexes naming the same mailbox would let one acknowledgment
  // stand for two different processors.
  let duplicateReference = fixture.references[0]
  let duplicateStorage = UnsafeMutablePointer<KernelTranslationShootdownCpuReference>.allocate(
    capacity: 2)
  duplicateStorage.initialize(to: duplicateReference)
  duplicateStorage.advanced(by: 1).initialize(to: duplicateReference)
  defer {
    duplicateStorage.deinitialize(count: 2)
    duplicateStorage.deallocate()
  }
  let duplicatesRefused = KernelTranslationShootdown(
    cpus: UnsafeBufferPointer(start: duplicateStorage, count: 2), targetScratch: fixture.scratch
  ) == nil
  #expect(duplicatesRefused)

  let invalidHigh = withTargetList([fixture.cpuCount]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  #expect(invalidHigh == .invalid)
  let invalidNegative = withTargetList([-1]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  #expect(invalidNegative == .invalid)
  let tooMany = withTargetList([0, 1, 0]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  #expect(tooMany == .invalid)
  let invalidInitiator = withTargetList([0]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: fixture.cpuCount, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  #expect(invalidInitiator == .invalid)
}

@Test func translationShootdownLocalOnlyTargetCompletesSynchronously() {
  let fixture = ShootdownFixture(cpuCount: 3)
  var invalidations: [UInt64] = []
  var signals = 0
  let start = fixture.coordinator.begin(
    initiatingCpu: 0,
    broadcastAvailable: false,
    isTarget: { $0 == 0 },
    broadcastInvalidate: { _ in
      Issue.record("broadcast was selected with no remote target")
      return true
    },
    localInvalidate: { ticket in
      invalidations.append(ticket)
      return true
    },
    sendIpi: { _, _ in
      signals += 1
      return true
    },
    pause: {})

  guard let ticket = completeTicket(start) else {
    Issue.record("local-only shootdown did not complete synchronously: \(start)")
    return
  }
  #expect(invalidations == [ticket])
  #expect(signals == 0)
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .idle
    #expect(observed)
  }
}

@Test func translationShootdownRemoteTargetCompletesOnlyAfterExactService() {
  let fixture = ShootdownFixture(cpuCount: 3)
  var localInvalidations = 0
  var remoteInvalidations: [UInt64] = []
  var signalled: [(cpu: Int, ticket: UInt64)] = []
  let start = withTargetList([0, 2]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in
        Issue.record("broadcast was selected while unavailable")
        return true
      },
      localInvalidate: { _ in
        localInvalidations += 1
        return true
      },
      sendIpi: { cpu, ticket in
        signalled.append((cpu, ticket))
        return true
      },
      pause: {})
  }

  guard let ticket = pendingTicket(start) else {
    Issue.record("remote shootdown was not pending: \(start)")
    return
  }
  #expect(localInvalidations == 1)
  #expect(signalled.count == 1 && signalled[0].cpu == 2 && signalled[0].ticket == ticket)
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .pending(ticket)
    #expect(observed)
  }

  // A wrong CPU cannot invent the missing evidence.
  do {
    let observed = fixture.coordinator.serveTarget(on: 1, invalidate: { _ in true }) == .none
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .pending(ticket)
    #expect(observed)
  }

  let outcome = fixture.coordinator.serveTarget(on: 2) { served in
    remoteInvalidations.append(served)
    return true
  }
  #expect(outcome == .acknowledged(ticket: ticket))
  #expect(remoteInvalidations == [ticket])
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .complete(ticket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .idle
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.serveTarget(on: 2, invalidate: { _ in true }) == .none
    #expect(observed)
  }
}

@Test func translationShootdownPredicateCapturesExactlySelectedTargets() {
  let fixture = ShootdownFixture(cpuCount: 4)
  var signals: [Int] = []
  let start = fixture.coordinator.begin(
    initiatingCpu: 0, broadcastAvailable: false,
    isTarget: { $0 == 1 || $0 == 3 },
    broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
    sendIpi: { cpu, _ in
      signals.append(cpu)
      return true
    },
    pause: {})
  guard let ticket = pendingTicket(start) else {
    Issue.record("predicate shootdown was not pending: \(start)")
    return
  }
  #expect(signals == [1, 3])
  do {
    let observed = fixture.coordinator.serveTarget(on: 2, invalidate: { _ in true }) == .none
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.serveTarget(on: 1, invalidate: { _ in true }) == .acknowledged(ticket: ticket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .pending(ticket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.serveTarget(on: 3, invalidate: { _ in true }) == .acknowledged(ticket: ticket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .complete(ticket)
    #expect(observed)
  }
}

@Test func translationShootdownBroadcastIsSynchronousEvidenceAndSendsNoIPI() {
  let fixture = ShootdownFixture(cpuCount: 4)
  var broadcasts: [UInt64] = []
  var signals = 0
  let start = fixture.coordinator.begin(
    initiatingCpu: 0,
    broadcastAvailable: true,
    isTarget: { $0 == 1 || $0 == 3 },
    broadcastInvalidate: { ticket in
      broadcasts.append(ticket)
      return true
    },
    localInvalidate: { _ in
      Issue.record("remote-only generation ran a local invalidation")
      return true
    },
    sendIpi: { _, _ in
      signals += 1
      return true
    },
    pause: {})

  guard let ticket = completeTicket(start) else {
    Issue.record("broadcast shootdown did not complete synchronously: \(start)")
    return
  }
  #expect(broadcasts == [ticket])
  #expect(signals == 0)
  do {
    let observed = fixture.coordinator.serveTarget(on: 1, invalidate: { _ in true }) == .none
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.serveTarget(on: 3, invalidate: { _ in true }) == .none
    #expect(observed)
  }
}

@Test func translationShootdownFailureIsNotEvidenceAndRetryUsesANewGeneration() {
  let fixture = ShootdownFixture(cpuCount: 2)
  var acceptSignals = false
  let failed = withTargetList([1]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in acceptSignals }, pause: {})
  }
  #expect(failed == .failed)
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .idle
    #expect(observed)
  }
  // The never-published request is withdrawn exactly, so a late target
  // cannot service stale work for the failed generation.
  do {
    let observed = fixture.coordinator.serveTarget(on: 1, invalidate: { _ in true }) == .none
    #expect(observed)
  }

  acceptSignals = true
  var retried = false
  let retry = withTargetList([1]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true },
      localInvalidate: { _ in true },
      sendIpi: { _, _ in
        retried = true
        return true
      },
      pause: {})
  }
  guard let retryTicket = pendingTicket(retry) else {
    Issue.record("retry did not become pending: \(retry)")
    return
  }
  #expect(retried)

  // The exact failed-generation ticket is no longer servable work. Only the
  // retry's ticket can satisfy the retry.
  let outcome = fixture.coordinator.serveTarget(on: 1) { $0 == retryTicket }
  #expect(outcome == .acknowledged(ticket: retryTicket))
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .complete(retryTicket)
    #expect(observed)
  }
}

@Test func translationShootdownEmptyTargetListCompletesWithoutArchitectureWork() {
  let fixture = ShootdownFixture(cpuCount: 2)
  var broadcasted = false
  var invalidated = false
  var signalled = false
  let start = withTargetList([]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: true,
      broadcastInvalidate: { _ in
        broadcasted = true
        return true
      },
      localInvalidate: { _ in
        invalidated = true
        return true
      },
      sendIpi: { _, _ in
        signalled = true
        return true
      },
      pause: {})
  }
  guard let ticket = completeTicket(start) else {
    Issue.record("empty shootdown did not complete: \(start)")
    return
  }
  #expect(ticket & 1 == 1)
  #expect(!broadcasted && !invalidated && !signalled)
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .idle
    #expect(observed)
  }
}

@Test func translationShootdownReservationAdmitsOneIncompleteGeneration() {
  let fixture = ShootdownFixture(cpuCount: 2)
  let first = withTargetList([1]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  guard let ticket = pendingTicket(first) else {
    Issue.record("first shootdown was not pending: \(first)")
    return
  }
  let second = withTargetList([1]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  #expect(second == .busy)
  do {
    let observed = fixture.coordinator.serveTarget(on: 1, invalidate: { _ in true }) == .acknowledged(ticket: ticket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .complete(ticket)
    #expect(observed)
  }

  // Once the first generation is complete the reservation admits the next.
  let third = withTargetList([1]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  #expect(pendingTicket(third) != nil)
}

@Test func translationShootdownPartialSignalFailureWithdrawsAcceptedTargets() {
  let fixture = ShootdownFixture(cpuCount: 3)
  var calls = 0
  let start = withTargetList([1, 2]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in
        calls += 1
        return calls == 1
      },
      pause: {})
  }
  #expect(start == .failed)
  #expect(calls == 2)
  // The first delivery was accepted before the second failed. Both published
  // requests are still withdrawn exactly because the generation never became
  // active evidence.
  do {
    let observed = fixture.coordinator.serveTarget(on: 1, invalidate: { _ in true }) == .none
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.serveTarget(on: 2, invalidate: { _ in true }) == .none
    #expect(observed)
  }
}

@Test func translationShootdownInvalidationRefusalRemainsOwedUntilServed() {
  let fixture = ShootdownFixture(cpuCount: 2)
  let start = withTargetList([1]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  guard let ticket = pendingTicket(start) else {
    Issue.record("shootdown was not pending: \(start)")
    return
  }

  var attempts = 0
  let refused = fixture.coordinator.serveTarget(on: 1) { _ in
    attempts += 1
    return false
  }
  #expect(refused == .invalidationFailed(ticket: ticket))
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .pending(ticket)
    #expect(observed)
  }

  let repaired = fixture.coordinator.serveTarget(on: 1) { _ in
    attempts += 1
    return true
  }
  #expect(repaired == .acknowledged(ticket: ticket))
  #expect(attempts == 2)
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .complete(ticket)
    #expect(observed)
  }
}

@Test func translationShootdownDuplicateExplicitTargetsDoNotDuplicateEvidenceRequirements() {
  let fixture = ShootdownFixture(cpuCount: 2)
  var signals = 0
  let start = withTargetList([1, 1]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in
        signals += 1
        return true
      },
      pause: {})
  }
  guard let ticket = pendingTicket(start) else {
    Issue.record("duplicate-target shootdown was not pending: \(start)")
    return
  }
  // Duplicates are signalled as listed, but both entries name one mailbox:
  // one exact service is the completion evidence for that CPU.
  #expect(signals == 2)
  do {
    let observed = fixture.coordinator.serveTarget(on: 1, invalidate: { _ in true }) == .acknowledged(ticket: ticket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .complete(ticket)
    #expect(observed)
  }
}

@Test func translationShootdownAbandonmentWithdrawsUncertainEvidence() {
  let fixture = ShootdownFixture(cpuCount: 3)
  let start = withTargetList([1, 2]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  guard let abandonedTicket = pendingTicket(start) else {
    Issue.record("shootdown was not pending: \(start)")
    return
  }
  do {
    let observed = fixture.coordinator.serveTarget(on: 1, invalidate: { _ in true })
      == .acknowledged(ticket: abandonedTicket)
    #expect(observed)
  }

  let abandonment = fixture.coordinator.abandon(pause: {})
  #expect(abandonment == .abandoned(ticket: abandonedTicket, unacknowledged: 1))
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .idle
    #expect(observed)
  }
  // Cancellation is exact: the withdrawn ticket is no longer servable work.
  do {
    let observed = fixture.coordinator.serveTarget(on: 2, invalidate: { _ in true }) == .none
    #expect(observed)
  }

  // A repair generation cannot inherit the abandoned acknowledgment. Both
  // captured CPUs must serve its newer ticket exactly.
  let repair = withTargetList([1, 2]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  guard let repairTicket = pendingTicket(repair) else {
    Issue.record("repair shootdown was not pending: \(repair)")
    return
  }
  #expect(repairTicket != abandonedTicket)
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .pending(repairTicket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.serveTarget(on: 1, invalidate: { _ in true })
      == .acknowledged(ticket: repairTicket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .pending(repairTicket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.serveTarget(on: 2, invalidate: { _ in true })
      == .acknowledged(ticket: repairTicket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .complete(repairTicket)
    #expect(observed)
  }
}

@Test func translationShootdownAbandonmentAfterFinalAcknowledgmentCompletes() {
  let fixture = ShootdownFixture(cpuCount: 2)
  let start = withTargetList([1]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  guard let ticket = pendingTicket(start) else {
    Issue.record("shootdown was not pending: \(start)")
    return
  }
  do {
    let observed = fixture.coordinator.serveTarget(on: 1, invalidate: { _ in true }) == .acknowledged(ticket: ticket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.abandon(pause: {}) == .complete(ticket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .idle
    #expect(observed)
  }
}

private func withRetryScratch<R>(
  cpuCount: Int, _ body: (UnsafeMutableBufferPointer<Int>) -> R
) -> R {
  var values = [Int](repeating: 0, count: cpuCount)
  return values.withUnsafeMutableBufferPointer { scratch in
    body(scratch)
  }
}

@Test func translationShootdownProgressCountsExactCapturedEntries() {
  let fixture = ShootdownFixture(cpuCount: 3)
  #expect(fixture.coordinator.progress(pause: {}) == nil)

  let start = withTargetList([1, 2]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  guard let ticket = pendingTicket(start) else {
    Issue.record("shootdown was not pending: \(start)")
    return
  }
  #expect(
    fixture.coordinator.progress(pause: {})
      == KernelTranslationShootdownProgress(
        ticket: ticket, targetCount: 2, acknowledgedTargets: 0, incompleteTargets: 2))

  do {
    let observed = fixture.coordinator.serveTarget(on: 1, invalidate: { _ in true })
      == .acknowledged(ticket: ticket)
    #expect(observed)
  }
  #expect(
    fixture.coordinator.progress(pause: {})
      == KernelTranslationShootdownProgress(
        ticket: ticket, targetCount: 2, acknowledgedTargets: 1, incompleteTargets: 1))

  do {
    let observed = fixture.coordinator.serveTarget(on: 2, invalidate: { _ in true })
      == .acknowledged(ticket: ticket)
    #expect(observed)
  }
  // Progress is diagnostic only: even with no incomplete entries it does not
  // take the terminal completion transition.
  #expect(
    fixture.coordinator.progress(pause: {})
      == KernelTranslationShootdownProgress(
        ticket: ticket, targetCount: 2, acknowledgedTargets: 2, incompleteTargets: 0))
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .complete(ticket)
    #expect(observed)
  }
  #expect(fixture.coordinator.progress(pause: {}) == nil)
}

@Test func translationShootdownRetrySignalsOnlyEntriesStillOwingTicket() {
  let fixture = ShootdownFixture(cpuCount: 4)
  let start = withTargetList([1, 2, 3]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  guard let ticket = pendingTicket(start) else {
    Issue.record("shootdown was not pending: \(start)")
    return
  }
  do {
    let observed = fixture.coordinator.serveTarget(on: 1, invalidate: { _ in true })
      == .acknowledged(ticket: ticket)
    #expect(observed)
  }

  var signalled: [Int] = []
  let retry = withRetryScratch(cpuCount: fixture.cpuCount) { scratch in
    fixture.coordinator.retryDelivery(
      into: scratch,
      sendIpi: { cpu, signalledTicket in
        guard signalledTicket == ticket else {
          Issue.record("retry signalled \(signalledTicket), not \(ticket)")
          return false
        }
        signalled.append(cpu)
        return true
      },
      pause: {})
  }
  #expect(
    retry == .pending(
      ticket: ticket, acceptedSignals: 2, refusedSignals: 0, remainingTargets: 2))
  #expect(signalled == [2, 3])

  // A second retry before either handler executes repeats delivery for the
  // same owed entries; acceptance alone never rewrites completion evidence.
  signalled.removeAll()
  let repeated = withRetryScratch(cpuCount: fixture.cpuCount) { scratch in
    fixture.coordinator.retryDelivery(
      into: scratch,
      sendIpi: { cpu, _ in
        signalled.append(cpu)
        return true
      },
      pause: {})
  }
  #expect(
    repeated == .pending(
      ticket: ticket, acceptedSignals: 2, refusedSignals: 0, remainingTargets: 2))
  #expect(signalled == [2, 3])

  do {
    let observed = fixture.coordinator.serveTarget(on: 2, invalidate: { _ in true })
      == .acknowledged(ticket: ticket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.serveTarget(on: 3, invalidate: { _ in true })
      == .acknowledged(ticket: ticket)
    #expect(observed)
  }
  let completed = withRetryScratch(cpuCount: fixture.cpuCount) { scratch in
    fixture.coordinator.retryDelivery(
      into: scratch,
      sendIpi: { _, _ in
        Issue.record("completed entries were signalled again")
        return true
      },
      pause: {})
  }
  #expect(completed == .complete(ticket))
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .idle
    #expect(observed)
  }
}

@Test func translationShootdownRetryRefusalIsExactAndRepeatable() {
  let fixture = ShootdownFixture(cpuCount: 2)
  let start = withTargetList([1]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  guard let ticket = pendingTicket(start) else {
    Issue.record("shootdown was not pending: \(start)")
    return
  }

  var acceptSignal = false
  let refused = withRetryScratch(cpuCount: fixture.cpuCount) { scratch in
    fixture.coordinator.retryDelivery(
      into: scratch,
      sendIpi: { _, _ in acceptSignal },
      pause: {})
  }
  #expect(
    refused == .pending(
      ticket: ticket, acceptedSignals: 0, refusedSignals: 1, remainingTargets: 1))
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .pending(ticket)
    #expect(observed)
  }

  acceptSignal = true
  let accepted = withRetryScratch(cpuCount: fixture.cpuCount) { scratch in
    fixture.coordinator.retryDelivery(
      into: scratch,
      sendIpi: { _, _ in acceptSignal },
      pause: {})
  }
  #expect(
    accepted == .pending(
      ticket: ticket, acceptedSignals: 1, refusedSignals: 0, remainingTargets: 1))
  do {
    let observed = fixture.coordinator.serveTarget(on: 1, invalidate: { _ in true })
      == .acknowledged(ticket: ticket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .complete(ticket)
    #expect(observed)
  }
}

@Test func translationShootdownRetryRepairsTransientTargetInvalidationFailure() {
  let fixture = ShootdownFixture(cpuCount: 2)
  let start = withTargetList([1]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  guard let ticket = pendingTicket(start) else {
    Issue.record("shootdown was not pending: \(start)")
    return
  }

  var invalidationAttempts = 0
  let failedService = fixture.coordinator.serveTarget(on: 1) { _ in
    invalidationAttempts += 1
    return false
  }
  #expect(failedService == .invalidationFailed(ticket: ticket))
  #expect(
    fixture.coordinator.progress(pause: {})
      == KernelTranslationShootdownProgress(
        ticket: ticket, targetCount: 1, acknowledgedTargets: 0, incompleteTargets: 1))

  var repairSignals = 0
  let retry = withRetryScratch(cpuCount: fixture.cpuCount) { scratch in
    fixture.coordinator.retryDelivery(
      into: scratch,
      sendIpi: { cpu, retriedTicket in
        guard cpu == 1, retriedTicket == ticket else {
          Issue.record("retry signalled cpu \(cpu) ticket \(retriedTicket), not cpu 1 ticket \(ticket)")
          return false
        }
        repairSignals += 1
        return true
      },
      pause: {})
  }
  #expect(repairSignals == 1)
  #expect(
    retry == .pending(
      ticket: ticket, acceptedSignals: 1, refusedSignals: 0, remainingTargets: 1))

  let repairedService = fixture.coordinator.serveTarget(on: 1) { _ in
    invalidationAttempts += 1
    return true
  }
  #expect(repairedService == .acknowledged(ticket: ticket))
  #expect(invalidationAttempts == 2)
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .complete(ticket)
    #expect(observed)
  }
}

@Test func translationShootdownRetryRejectsSmallScratchWithoutChangingGeneration() {
  let fixture = ShootdownFixture(cpuCount: 2)
  let start = withTargetList([1]) { targets in
    fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  guard let ticket = pendingTicket(start) else {
    Issue.record("shootdown was not pending: \(start)")
    return
  }

  var smallScratch = [0]
  var signalled = false
  let retry = smallScratch.withUnsafeMutableBufferPointer { scratch in
    fixture.coordinator.retryDelivery(
      into: scratch,
      sendIpi: { _, _ in
        signalled = true
        return true
      },
      pause: {})
  }
  #expect(retry == .scratchTooSmall)
  #expect(!signalled)
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .pending(ticket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.serveTarget(on: 1, invalidate: { _ in true })
      == .acknowledged(ticket: ticket)
    #expect(observed)
  }
  do {
    let observed = fixture.coordinator.completion(pause: {}) == .complete(ticket)
    #expect(observed)
  }

  let idle = withRetryScratch(cpuCount: fixture.cpuCount) { scratch in
    fixture.coordinator.retryDelivery(
      into: scratch, sendIpi: { _, _ in true }, pause: {})
  }
  #expect(idle == .idle)
}

private final class ShootdownMask: KernelInterruptMask {
  private(set) var depth = 0
  private(set) var maskCount = 0
  private(set) var restoreCount = 0
  private(set) var pauseCount = 0

  func maskInterrupts() -> UInt64 {
    maskCount += 1
    let token = UInt64(depth)
    depth += 1
    return token
  }

  func restoreInterrupts(_ token: UInt64) {
    restoreCount += 1
    depth = Int(token)
  }

  func pauseWhileInterruptsMasked() {
    pauseCount += 1
  }
}

@Test func translationShootdownInterruptFormsRestoreExactMaskTokens() {
  let fixture = ShootdownFixture(cpuCount: 2)
  let mask = ShootdownMask()
  let start = withTargetList([1]) { targets in
    fixture.coordinator.beginInterrupts(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, interruptMask: mask)
  }
  guard let ticket = pendingTicket(start) else {
    Issue.record("interrupt-safe shootdown was not pending: \(start)")
    return
  }
  #expect(mask.depth == 0)
  #expect(mask.maskCount == mask.restoreCount)
  #expect(
    fixture.coordinator.progressInterrupts(interruptMask: mask)
      == KernelTranslationShootdownProgress(
        ticket: ticket, targetCount: 1, acknowledgedTargets: 0, incompleteTargets: 1))
  #expect(mask.depth == 0)
  #expect(mask.maskCount == mask.restoreCount)

  let retry = withRetryScratch(cpuCount: fixture.cpuCount) { scratch in
    fixture.coordinator.retryDeliveryInterrupts(
      into: scratch,
      sendIpi: { _, retriedTicket in
        guard retriedTicket == ticket else {
          Issue.record("interrupt retry signalled \(retriedTicket), not \(ticket)")
          return false
        }
        return true
      },
      interruptMask: mask)
  }
  #expect(
    retry == .pending(
      ticket: ticket, acceptedSignals: 1, refusedSignals: 0, remainingTargets: 1))
  #expect(mask.depth == 0)
  #expect(mask.maskCount == mask.restoreCount)

  let served = fixture.coordinator.serveTargetInterrupts(
    on: 1, invalidate: { _ in true }, interruptMask: mask)
  #expect(served == .acknowledged(ticket: ticket))
  #expect(mask.depth == 0)
  #expect(mask.maskCount == mask.restoreCount)
  do {
    let observed = fixture.coordinator.completionInterrupts(interruptMask: mask) == .complete(ticket)
    #expect(observed)
  }
  #expect(mask.depth == 0)
  #expect(mask.maskCount == mask.restoreCount)
}

private final class ConcurrentShootdownService: @unchecked Sendable {
  let fixture: ShootdownFixture
  let invalidations = KernelAtomicUInt64(0)

  init(cpuCount: Int) {
    fixture = ShootdownFixture(cpuCount: cpuCount)
  }
}

@Test func translationShootdownConcurrentTargetsCompleteOnceEachAcknowledges() {
  let cpuCount = 8
  let shared = ConcurrentShootdownService(cpuCount: cpuCount)
  let targetValues = Array(1..<cpuCount)
  let start = withTargetList(targetValues) { targets in
    shared.fixture.coordinator.begin(
      initiatingCpu: 0, targets: targets, broadcastAvailable: false,
      broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
      sendIpi: { _, _ in true }, pause: {})
  }
  guard let ticket = pendingTicket(start) else {
    Issue.record("concurrent shootdown was not pending: \(start)")
    return
  }

  var threads: [Thread] = []
  for cpu in targetValues {
    let thread = Thread {
      let outcome = shared.fixture.coordinator.serveTarget(on: cpu) { served in
        guard served == ticket else { return false }
        _ = shared.invalidations.wrappingAddSeqCst(1)
        return true
      }
      if outcome != .acknowledged(ticket: ticket) {
        Issue.record("target \(cpu) did not acknowledge exactly: \(outcome)")
      }
    }
    thread.start()
    threads.append(thread)
  }
  for thread in threads {
    while !thread.isFinished { sched_yield() }
  }

  #expect(shared.invalidations.loadSeqCst() == UInt64(targetValues.count))
  let deadline = Date().addingTimeInterval(10)
  var completion = shared.fixture.coordinator.completion(pause: {})
  while completion == .pending(ticket), Date() < deadline {
    sched_yield()
    completion = shared.fixture.coordinator.completion(pause: {})
  }
  #expect(completion == .complete(ticket))
}

/// Scale benchmark: explicit-target starting, target service and completion
/// inspect the captured target list, not every CPU in the machine table.
@Test func translationShootdownCostFollowsTargetCountNotMachineCPUCount() {
  let clock = ContinuousClock()

  func nanosecondsPerGeneration(cpuCount: Int, rounds: Int) -> Double {
    let fixture = ShootdownFixture(cpuCount: cpuCount)
    var best = Double.infinity
    for _ in 0..<5 {
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          let target = cpuCount - 1
          let start = withTargetList([target]) { targets in
            fixture.coordinator.begin(
              initiatingCpu: 0, targets: targets, broadcastAvailable: false,
              broadcastInvalidate: { _ in true }, localInvalidate: { _ in true },
              sendIpi: { _, _ in true }, pause: {})
          }
          guard let ticket = pendingTicket(start) else {
            Issue.record("scale generation did not start")
            return
          }
          if fixture.coordinator.serveTarget(on: target, invalidate: { _ in true })
            != .acknowledged(ticket: ticket)
          {
            Issue.record("scale target did not acknowledge")
          }
          if fixture.coordinator.completion(pause: {}) != .complete(ticket) {
            Issue.record("scale generation did not complete")
          }
        }
      }
      let nanoseconds =
        Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
      best = min(best, nanoseconds / Double(rounds))
    }
    return best
  }

  let small = nanosecondsPerGeneration(cpuCount: 32, rounds: 512)
  let large = nanosecondsPerGeneration(cpuCount: 4096, rounds: 512)
  print("translation shootdown one target: \(small) ns at 32 CPUs, \(large) ns at 4096 CPUs")
  // Wider tables cost memory cache footprint even though only the same one
  // target is touched. A scan of unrelated CPUs would be orders of magnitude.
  #expect(large < small * 24 + 2_000)
}
