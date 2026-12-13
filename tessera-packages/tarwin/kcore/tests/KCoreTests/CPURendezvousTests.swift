import Foundation
import KCore
import Testing

private final class RendezvousHarness: @unchecked Sendable {
  let cpuCount: Int
  let mailboxPointer: UnsafeMutablePointer<KernelCPURendezvousMailbox>
  let referencePointer: UnsafeMutablePointer<KernelCPURendezvousMailboxReference>
  let scratchPointer: UnsafeMutablePointer<UInt32>
  let scratchElementCount: Int
  let rendezvous: KernelCPURendezvous

  init?(cpuCount: Int, scratchCount: Int? = nil) {
    let elementCount = max(cpuCount, 1)
    let scratchElements = max(scratchCount ?? cpuCount, 1)
    let mailboxStorage = UnsafeMutablePointer<KernelCPURendezvousMailbox>.allocate(
      capacity: elementCount)
    let referenceStorage = UnsafeMutablePointer<KernelCPURendezvousMailboxReference>.allocate(
      capacity: elementCount)
    let scratchStorage = UnsafeMutablePointer<UInt32>.allocate(capacity: scratchElements)
    for cpu in 0..<elementCount {
      (mailboxStorage + cpu).initialize(to: KernelCPURendezvousMailbox())
      (referenceStorage + cpu).initialize(
        to: unsafe KernelCPURendezvousMailboxReference(mailboxStorage + cpu))
    }
    scratchStorage.initialize(repeating: 0, count: scratchElements)
    guard let rendezvous = unsafe KernelCPURendezvous(
      mailboxes: UnsafeBufferPointer(start: referenceStorage, count: cpuCount),
      targetScratch: UnsafeMutableBufferPointer(
        start: scratchStorage, count: scratchCount ?? cpuCount)
    ) else {
      scratchStorage.deinitialize(count: scratchElements)
      scratchStorage.deallocate()
      referenceStorage.deinitialize(count: elementCount)
      referenceStorage.deallocate()
      mailboxStorage.deinitialize(count: elementCount)
      mailboxStorage.deallocate()
      return nil
    }
    self.cpuCount = cpuCount
    self.mailboxPointer = mailboxStorage
    self.referencePointer = referenceStorage
    self.scratchPointer = scratchStorage
    self.scratchElementCount = scratchElements
    self.rendezvous = rendezvous
  }

  deinit {
    scratchPointer.deinitialize(count: scratchElementCount)
    scratchPointer.deallocate()
    referencePointer.deinitialize(count: max(cpuCount, 1))
    referencePointer.deallocate()
    mailboxPointer.deinitialize(count: max(cpuCount, 1))
    mailboxPointer.deallocate()
  }

  func completion() -> KernelCPURendezvousCompletion {
    rendezvous.completion()
  }

  func progress() -> KernelCPURendezvousProgress? {
    rendezvous.progress()
  }

  func requested(on cpu: UInt32) -> UInt64? {
    rendezvous.requested(on: cpu)
  }

  func acknowledge(on cpu: UInt32, ticket: UInt64) -> Bool {
    rendezvous.acknowledge(on: cpu, ticket: ticket)
  }

  func serve(
    on cpu: UInt32, perform: (UInt64) -> Bool
  ) -> KernelCPURendezvousService {
    rendezvous.serve(on: cpu, perform: perform)
  }

  func retryDelivery(
    _ deliver: (UInt32, UInt64) -> Bool
  ) -> KernelCPURendezvousDelivery {
    rendezvous.retryDelivery(deliver: deliver)
  }

  func abandon() -> KernelCPURendezvousAbandonment {
    rendezvous.abandon()
  }

  func requested(_ cpu: Int) -> UInt64 {
    (mailboxPointer + cpu).pointee.requestedTicket()
  }

  func completed(_ cpu: Int) -> UInt64 {
    (mailboxPointer + cpu).pointee.completedTicket()
  }
}

private func targetBuffer(_ cpus: [UInt32]) -> UnsafeMutableBufferPointer<UInt32> {
  let storage = UnsafeMutablePointer<UInt32>.allocate(capacity: max(cpus.count, 1))
  storage.initialize(repeating: 0, count: max(cpus.count, 1))
  for (index, cpu) in cpus.enumerated() { storage[index] = cpu }
  return UnsafeMutableBufferPointer(start: storage, count: cpus.count)
}

@Test func cpuRendezvousFormationRefusesBadGeometryAndDuplicateMailboxes() {
  guard let harness = RendezvousHarness(cpuCount: 4) else {
    Issue.record("valid rendezvous formation refused")
    return
  }
  #expect(harness.cpuCount == 4)

  let shortScratch = RendezvousHarness(cpuCount: 4, scratchCount: 3) == nil
  #expect(shortScratch)
  let emptyTable = RendezvousHarness(cpuCount: 0) == nil
  #expect(emptyTable)

  let mailboxes = UnsafeMutablePointer<KernelCPURendezvousMailbox>.allocate(capacity: 2)
  let references = UnsafeMutablePointer<KernelCPURendezvousMailboxReference>.allocate(capacity: 2)
  let scratch = UnsafeMutablePointer<UInt32>.allocate(capacity: 2)
  defer {
    scratch.deinitialize(count: 2)
    scratch.deallocate()
    references.deinitialize(count: 2)
    references.deallocate()
    mailboxes.deinitialize(count: 2)
    mailboxes.deallocate()
  }
  for cpu in 0..<2 { (mailboxes + cpu).initialize(to: KernelCPURendezvousMailbox()) }
  scratch.initialize(repeating: 0, count: 2)
  (references + 0).initialize(to: unsafe KernelCPURendezvousMailboxReference(mailboxes))
  (references + 1).initialize(to: unsafe KernelCPURendezvousMailboxReference(mailboxes))
  let duplicateRefused = unsafe KernelCPURendezvous(
    mailboxes: UnsafeBufferPointer(start: references, count: 2),
    targetScratch: UnsafeMutableBufferPointer(start: scratch, count: 2)
  ) == nil
  #expect(duplicateRefused)
}

@Test func cpuRendezvousMalformedStartMutatesNothing() {
  guard let harness = RendezvousHarness(cpuCount: 4) else {
    Issue.record("rendezvous formation failed")
    return
  }
  var publications = 0
  let publish: () -> Bool = {
    publications += 1
    return true
  }
  let local: (UInt64) -> Bool = { _ in true }
  let deliver: (UInt32, UInt64) -> Bool = { _, _ in true }

  let valid = targetBuffer([1])
  defer { valid.deallocate() }
  let outsideInitiator = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 4, targets: .init(valid),
    publish: publish, performLocal: local, deliver: deliver)
  #expect(outsideInitiator == .malformed)

  let badTarget = targetBuffer([4])
  defer { badTarget.deallocate() }
  let badTargetOutcome = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(badTarget),
    publish: publish, performLocal: local, deliver: deliver)
  #expect(badTargetOutcome == .malformed)

  let tooMany = targetBuffer([0, 1, 2, 3, 0])
  defer { tooMany.deallocate() }
  let tooManyOutcome = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(tooMany),
    publish: publish, performLocal: local, deliver: deliver)
  #expect(tooManyOutcome == .malformed)

  #expect(publications == 0)
  for cpu in 0..<4 {
    #expect(harness.requested(cpu) == 0)
    #expect(harness.completed(cpu) == 0)
  }
  #expect(harness.completion() == .idle)
}

@Test func cpuRendezvousPublicationRefusalRequestsNoCPU() {
  guard let harness = RendezvousHarness(cpuCount: 3) else {
    Issue.record("rendezvous formation failed")
    return
  }
  let targets = targetBuffer([0, 2])
  defer { targets.deallocate() }
  let outcome = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(targets),
    publish: { false },
    performLocal: { _ in true },
    deliver: { _, _ in true })
  #expect(outcome == .publicationRejected)
  for cpu in 0..<3 {
    #expect(harness.requested(cpu) == 0)
  }
  #expect(harness.completion() == .idle)
}

@Test func cpuRendezvousEmptyTargetPublicationCompletesVacuously() {
  guard let harness = RendezvousHarness(cpuCount: 2) else {
    Issue.record("rendezvous formation failed")
    return
  }
  let targets = targetBuffer([])
  defer { targets.deallocate() }
  let outcome = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(targets),
    publish: { true },
    performLocal: { _ in true },
    deliver: { _, _ in true })
  #expect(outcome == .complete(1))
  #expect(harness.completion() == .idle)
  for cpu in 0..<2 {
    #expect(harness.requested(cpu) == 0)
    #expect(harness.completed(cpu) == 0)
  }
}

@Test func cpuRendezvousRepairableStartOrdersPublicationLocalWorkAndDelivery() {
  guard let harness = RendezvousHarness(cpuCount: 4) else {
    Issue.record("rendezvous formation failed")
    return
  }
  var events: [String] = []
  let targets = targetBuffer([0, 2])
  defer { targets.deallocate() }
  let outcome = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(targets),
    publish: {
      events.append("publish")
      return true
    },
    performLocal: { ticket in
      events.append("local\(ticket)")
      return true
    },
    deliver: { cpu, ticket in
      events.append("deliver\(cpu):\(ticket)")
      return true
    })

  #expect(outcome == .pending(1))
  #expect(events == ["publish", "local1", "deliver2:1"])
  #expect(harness.requested(on: 0) == nil)
  #expect(harness.requested(on: 2) == 1)
  #expect(harness.completion() == .pending(1))
  #expect(!harness.acknowledge(on: 2, ticket: 3))
  #expect(harness.acknowledge(on: 2, ticket: 1))
  #expect(harness.completion() == .complete(1))
  #expect(harness.completion() == .idle)
}

@Test func cpuRendezvousBusyBeginMutatesNoMailboxOrPublication() {
  guard let harness = RendezvousHarness(cpuCount: 3) else {
    Issue.record("rendezvous formation failed")
    return
  }
  let targets = targetBuffer([1])
  defer { targets.deallocate() }
  var publications = 0
  let publish: () -> Bool = {
    publications += 1
    return true
  }
  let started = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(targets),
    publish: publish,
    performLocal: { _ in true },
    deliver: { _, _ in true })
  #expect(started == .pending(1))
  #expect(publications == 1)

  let busy = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(targets),
    publish: publish,
    performLocal: { _ in true },
    deliver: { _, _ in true })
  #expect(busy == .busy)
  #expect(publications == 1)
  #expect(harness.requested(1) == 1)
  #expect(harness.completion() == .pending(1))
}

@Test func cpuRendezvousDuplicateTargetsCostDuplicateDeliveryNotDuplicateIdentity() {
  guard let harness = RendezvousHarness(cpuCount: 3) else {
    Issue.record("rendezvous formation failed")
    return
  }
  var deliveries: [UInt32] = []
  let targets = targetBuffer([1, 1])
  defer { targets.deallocate() }
  let outcome = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(targets),
    publish: { true },
    performLocal: { _ in true },
    deliver: { cpu, _ in
      deliveries.append(cpu)
      return true
    })
  #expect(outcome == .pending(1))
  #expect(deliveries == [1, 1])
  #expect(harness.acknowledge(on: 1, ticket: 1))
  #expect(harness.completion() == .complete(1))
}

@Test func cpuRendezvousRepairableLocalAndDeliveryFailuresSkipTickets() {
  guard let harness = RendezvousHarness(cpuCount: 3) else {
    Issue.record("rendezvous formation failed")
    return
  }
  let targets = targetBuffer([0, 1])
  defer { targets.deallocate() }
  let localFailure = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(targets),
    publish: { true },
    performLocal: { _ in false },
    deliver: { _, _ in true })
  #expect(localFailure == .failed)
  #expect(harness.completion() == .idle)
  // The skipped generation's already-published requests are withdrawn as
  // even cancellation sentinels before the reservation admits a repair.
  #expect(harness.requested(1) == 2)
  #expect(!harness.acknowledge(on: 1, ticket: 1))

  let deliveryFailure = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(targets),
    publish: { true },
    performLocal: { _ in true },
    deliver: { _, _ in false })
  #expect(deliveryFailure == .failed)
  #expect(harness.completion() == .idle)
  #expect(harness.requested(1) == 4)
  #expect(!harness.acknowledge(on: 1, ticket: 3))

  let onlyLocal = targetBuffer([0])
  defer { onlyLocal.deallocate() }
  let repair = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(onlyLocal),
    publish: { true },
    performLocal: { _ in true },
    deliver: { _, _ in false })
  // Both failed attempts retired their unpublished reservations, so the
  // repair generation is the next odd ticket after two skipped tickets.
  #expect(repair == .complete(5))
}

@Test func cpuRendezvousIrreversibleDeliveryRefusalStaysActiveAndRetriesExactly() {
  guard let harness = RendezvousHarness(cpuCount: 4) else {
    Issue.record("rendezvous formation failed")
    return
  }
  var localTickets: [UInt64] = []
  var initialDeliveries: [UInt32] = []
  let targets = targetBuffer([0, 1, 2])
  defer { targets.deallocate() }
  let outcome = unsafe harness.rendezvous.beginIrreversibleAfterPublication(
    initiatingCpu: 0, targets: .init(targets),
    publish: { true },
    performLocal: { ticket in localTickets.append(ticket) },
    deliver: { cpu, _ in
      initialDeliveries.append(cpu)
      return cpu != 1
    })

  #expect(outcome == .deliveryRefused(ticket: 1, cpu: 1))
  #expect(localTickets == [1])
  #expect(initialDeliveries == [1])
  #expect(harness.progress() == KernelCPURendezvousProgress(
    ticket: 1, targetCount: 3, acknowledgedTargets: 1, incompleteTargets: 2))
  #expect(harness.completion() == .pending(1))
  #expect(harness.requested(on: 1) == 1)
  #expect(harness.requested(on: 2) == 1)

  var retries: [UInt32] = []
  let refusedRetry = harness.retryDelivery { cpu, _ in
    retries.append(cpu)
    return false
  }
  #expect(refusedRetry == .deliveryRefused(ticket: 1, cpu: 1))
  #expect(retries == [1])

  retries.removeAll()
  let acceptedRetry = harness.retryDelivery { cpu, _ in
    retries.append(cpu)
    return true
  }
  #expect(acceptedRetry == .pending(1))
  #expect(retries == [1, 2])
  #expect(harness.acknowledge(on: 1, ticket: 1))
  #expect(harness.progress() == KernelCPURendezvousProgress(
    ticket: 1, targetCount: 3, acknowledgedTargets: 2, incompleteTargets: 1))
  #expect(harness.completion() == .pending(1))
  #expect(harness.acknowledge(on: 2, ticket: 1))
  #expect(harness.completion() == .complete(1))
  #expect(harness.progress() == nil)
  #expect(harness.retryDelivery { _, _ in false } == .idle)
}

@Test func cpuRendezvousAbandonmentCancelsExactTicketAndAdmitsRepair() {
  guard let harness = RendezvousHarness(cpuCount: 4) else {
    Issue.record("rendezvous formation failed")
    return
  }
  let targets = targetBuffer([1, 2])
  defer { targets.deallocate() }
  let started = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(targets),
    publish: { true },
    performLocal: { _ in true },
    deliver: { _, _ in true })
  #expect(started == .pending(1))
  #expect(harness.acknowledge(on: 1, ticket: 1))

  #expect(harness.abandon() == .abandoned(ticket: 1, unacknowledged: 1))
  #expect(harness.requested(2) == 2)
  #expect(!harness.acknowledge(on: 2, ticket: 1))
  #expect(harness.completion() == .idle)

  let repairTargets = targetBuffer([2])
  defer { repairTargets.deallocate() }
  let repair = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(repairTargets),
    publish: { true },
    performLocal: { _ in true },
    deliver: { _, _ in true })
  #expect(repair == .pending(3))
  #expect(harness.acknowledge(on: 2, ticket: 3))
  #expect(harness.completion() == .complete(3))
}

@Test func cpuRendezvousAbandonmentPreservesAlreadyCompleteEvidence() {
  guard let harness = RendezvousHarness(cpuCount: 3) else {
    Issue.record("rendezvous formation failed")
    return
  }
  let targets = targetBuffer([1])
  defer { targets.deallocate() }
  let started = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(targets),
    publish: { true },
    performLocal: { _ in true },
    deliver: { _, _ in true })
  #expect(started == .pending(1))
  #expect(harness.acknowledge(on: 1, ticket: 1))
  #expect(harness.abandon() == .complete(1))
  #expect(harness.completion() == .idle)
}

@Test func cpuRendezvousServiceOrdersLocalWorkAndExactAcknowledgment() {
  guard let harness = RendezvousHarness(cpuCount: 3) else {
    Issue.record("rendezvous formation failed")
    return
  }
  let targets = targetBuffer([1])
  defer { targets.deallocate() }

  let started = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(targets),
    publish: { true },
    performLocal: { _ in true },
    deliver: { _, _ in true })
  #expect(started == .pending(1))
  #expect(harness.serve(on: 7) { _ in true } == .invalid)
  #expect(harness.serve(on: 2) { _ in true } == .none)

  var localSawUnacknowledged = false
  let serviced = harness.serve(on: 1) { ticket in
    localSawUnacknowledged = ticket == 1 && harness.completed(1) == 0
    return true
  }
  #expect(localSawUnacknowledged)
  #expect(serviced == .acknowledged(ticket: 1))
  #expect(harness.completion() == .complete(1))

  let second = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(targets),
    publish: { true },
    performLocal: { _ in true },
    deliver: { _, _ in true })
  #expect(second == .pending(3))
  let refused = harness.serve(on: 1) { _ in false }
  #expect(refused == .localRefused(ticket: 3))
  #expect(harness.completed(1) == 1)
  #expect(harness.completion() == .pending(3))
  let repaired = harness.serve(on: 1) { _ in true }
  #expect(repaired == .acknowledged(ticket: 3))
  #expect(harness.completion() == .complete(3))
}

@Test func cpuRendezvousServiceReportsSupersededLocalWorkExactly() {
  guard let harness = RendezvousHarness(cpuCount: 2) else {
    Issue.record("rendezvous formation failed")
    return
  }
  let targets = targetBuffer([1])
  defer { targets.deallocate() }
  let started = unsafe harness.rendezvous.beginAfterPublication(
    initiatingCpu: 0, targets: .init(targets),
    publish: { true },
    performLocal: { _ in true },
    deliver: { _, _ in true })
  #expect(started == .pending(1))

  var abandonmentObserved = false
  let serviced = harness.serve(on: 1) { ticket in
    abandonmentObserved = harness.abandon()
      == .abandoned(ticket: ticket, unacknowledged: 1)
    return true
  }
  #expect(abandonmentObserved)
  #expect(serviced == .superseded(ticket: 1))
  #expect(harness.completion() == .idle)
}

/// Concurrent target acknowledgments are independent exact mailbox
/// transitions: every captured CPU observes the same odd ticket, a stale or
/// repeated acknowledgment is refused or harmless, and the coordinator's
/// completion transition happens exactly once.
@Test func cpuRendezvousConcurrentTargetsAcknowledgeExactlyOnce() {
  let cpuCount = 8
  for _ in 0..<20 {
    guard let harness = RendezvousHarness(cpuCount: cpuCount) else {
      Issue.record("rendezvous concurrency harness formation failed")
      return
    }
    let shared = harness
    let targets = targetBuffer((1..<cpuCount).map { UInt32($0) })
    let started = unsafe shared.rendezvous.beginAfterPublication(
      initiatingCpu: 0, targets: .init(targets),
      publish: { true },
      performLocal: { _ in true },
      deliver: { _, _ in true })
    targets.deallocate()
    #expect(started == .pending(1))

    let group = DispatchGroup()
    for cpu in 1..<cpuCount {
      group.enter()
      Thread.detachNewThread {
        defer { group.leave() }
        var spins = 0
        while shared.requested(on: UInt32(cpu)) != 1 {
          spins += 1
          if spins > 1_000_000 {
            Issue.record("target \(cpu) never observed the rendezvous ticket")
            return
          }
        }
        if shared.acknowledge(on: UInt32(cpu), ticket: 1) {
          // A repeated acknowledgment is not a second transition or fresh
          // evidence; it may be true only while the same newest request is
          // still visible, never for a malformed ticket.
          _ = shared.acknowledge(on: UInt32(cpu), ticket: 1)
        } else {
          Issue.record("target \(cpu) refused its exact rendezvous ticket")
        }
      }
    }
    group.wait()

    #expect(shared.completion() == .complete(1))
    #expect(shared.completion() == .idle)
  }
}

/// Completion and retry scans follow the captured target population rather
/// than unrelated machine width. Formation is deliberately outside the
/// measurement: it is boot-time fixed-table validation, not rendezvous cost.
@Test func cpuRendezvousCostFollowsCapturedTargetsNotMachineWidth() {
  let clock = ContinuousClock()
  func cost(cpuCount: Int, rounds: Int) -> Double {
    guard let harness = RendezvousHarness(cpuCount: cpuCount) else {
      Issue.record("rendezvous scale harness formation failed")
      return .infinity
    }
    let remote = UInt32(cpuCount / 2)
    let targets = targetBuffer([0, remote])
    defer { targets.deallocate() }
    var best = Double.infinity
    for _ in 0..<5 {
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          let started = unsafe harness.rendezvous.beginAfterPublication(
            initiatingCpu: 0, targets: .init(targets),
            publish: { true },
            performLocal: { _ in true },
            deliver: { _, _ in true })
          guard case .pending(let ticket) = started else {
            Issue.record("rendezvous scale start did not pend")
            return
          }
          guard harness.progress()?.incompleteTargets == 1 else {
            Issue.record("rendezvous scale progress missed the remote target")
            return
          }
          if !harness.acknowledge(on: remote, ticket: ticket) {
            Issue.record("rendezvous scale acknowledgment refused")
            return
          }
          guard harness.completion() == .complete(ticket) else {
            Issue.record("rendezvous scale completion refused")
            return
          }
        }
      }
      best = min(best, Double(elapsed.components.seconds) * 1e9
        + Double(elapsed.components.attoseconds) / 1e9)
    }
    return best / Double(rounds)
  }

  let small = cost(cpuCount: 8, rounds: 20_000)
  let large = cost(cpuCount: 4_096, rounds: 2_000)
  print("cpu-rendezvous generation: \(small) ns on 8 CPUs, \(large) ns on 4096 CPUs")
  // Both generations capture exactly two targets. Cache and pointer-table
  // footprint can change a constant factor, but cost must not follow the
  // 512-fold machine-width ratio.
  #expect(large < small * 20 + 400)
}
