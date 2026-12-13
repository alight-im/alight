import Foundation
import KCore
import Testing

private let evidencePayloadBytes = 16

private final class EvidenceHarness: @unchecked Sendable {
  let cpuCount: Int
  let payloadByteCount: Int
  let mailboxPointer: UnsafeMutablePointer<KernelCPUEvidenceMailbox>
  let referencePointer: UnsafeMutablePointer<KernelCPUEvidenceMailboxReference>
  let scratchPointer: UnsafeMutablePointer<UInt32>
  let scratchElementCount: Int
  let payloadPointer: UnsafeMutablePointer<UInt8>
  let payloadElementCount: Int
  let collection: KernelCPUEvidenceCollection

  init?(
    cpuCount: Int,
    scratchCount: Int? = nil,
    payloadBytes: Int = evidencePayloadBytes,
    payloadScale: Int? = nil
  ) {
    let elementCount = max(cpuCount, 1)
    let scratchElements = max(scratchCount ?? cpuCount, 1)
    let payloadElements = max((payloadScale ?? cpuCount) * payloadBytes, 1)
    let mailboxStorage = UnsafeMutablePointer<KernelCPUEvidenceMailbox>.allocate(
      capacity: elementCount)
    let referenceStorage = UnsafeMutablePointer<KernelCPUEvidenceMailboxReference>.allocate(
      capacity: elementCount)
    let scratchStorage = UnsafeMutablePointer<UInt32>.allocate(capacity: scratchElements)
    let payloadStorage = UnsafeMutablePointer<UInt8>.allocate(capacity: payloadElements)
    for cpu in 0..<elementCount {
      (mailboxStorage + cpu).initialize(to: KernelCPUEvidenceMailbox())
      (referenceStorage + cpu).initialize(
        to: unsafe KernelCPUEvidenceMailboxReference(mailboxStorage + cpu))
    }
    scratchStorage.initialize(repeating: 0, count: scratchElements)
    payloadStorage.initialize(repeating: 0, count: payloadElements)
    guard let collection = unsafe KernelCPUEvidenceCollection(
      mailboxes: UnsafeBufferPointer(start: referenceStorage, count: cpuCount),
      targetScratch: UnsafeMutableBufferPointer(
        start: scratchStorage, count: scratchCount ?? cpuCount),
      payload: UnsafeMutableBufferPointer(start: payloadStorage, count: payloadElements),
      payloadBytes: payloadBytes
    ) else {
      payloadStorage.deinitialize(count: payloadElements)
      payloadStorage.deallocate()
      scratchStorage.deinitialize(count: scratchElements)
      scratchStorage.deallocate()
      referenceStorage.deinitialize(count: elementCount)
      referenceStorage.deallocate()
      mailboxStorage.deinitialize(count: elementCount)
      mailboxStorage.deallocate()
      return nil
    }
    self.cpuCount = cpuCount
    self.payloadByteCount = payloadBytes
    self.mailboxPointer = mailboxStorage
    self.referencePointer = referenceStorage
    self.scratchPointer = scratchStorage
    self.scratchElementCount = scratchElements
    self.payloadPointer = payloadStorage
    self.payloadElementCount = payloadElements
    self.collection = collection
  }

  deinit {
    payloadPointer.deinitialize(count: payloadElementCount)
    payloadPointer.deallocate()
    scratchPointer.deinitialize(count: scratchElementCount)
    scratchPointer.deallocate()
    referencePointer.deinitialize(count: max(cpuCount, 1))
    referencePointer.deallocate()
    mailboxPointer.deinitialize(count: max(cpuCount, 1))
    mailboxPointer.deallocate()
  }

  func completion() -> KernelCPUEvidenceCompletion {
    collection.completion()
  }

  func progress() -> KernelCPUEvidenceProgress? {
    collection.progress()
  }

  func requested(on cpu: UInt32) -> UInt64? {
    collection.requested(on: cpu)
  }

  func serve(
    on cpu: UInt32,
    sample: (UInt32, UInt64, UnsafeMutableBufferPointer<UInt8>) -> Bool
  ) -> KernelCPUEvidenceService {
    collection.serve(on: cpu, sample: sample)
  }

  func retryDelivery(
    deliver: (UInt32, UInt64) -> Bool
  ) -> KernelCPUEvidenceDelivery {
    collection.retryDelivery(deliver: deliver)
  }

  func abandon() -> KernelCPUEvidenceAbandonment {
    collection.abandon()
  }

  func requested(_ cpu: Int) -> UInt64 {
    (mailboxPointer + cpu).pointee.requestedTicket()
  }

  func completed(_ cpu: Int) -> UInt64 {
    (mailboxPointer + cpu).pointee.completedTicket()
  }

  /// The sampler every successful test service shares: it stamps the ticket
  /// in the first eight bytes and the CPU index in the next four, so copied
  /// evidence proves both the generation and the CPU it came from.
  static func stamp(
    _ cpu: UInt32, _ ticket: UInt64, _ payload: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool {
    guard let base = payload.baseAddress, payload.count >= 12 else { return false }
    for byte in 0..<8 {
      base[byte] = UInt8(truncatingIfNeeded: ticket >> UInt64(byte * 8))
    }
    for byte in 0..<4 {
      base[8 + byte] = UInt8(truncatingIfNeeded: cpu >> UInt32(byte * 8))
    }
    return true
  }

  static func copyOutput() -> UnsafeMutableBufferPointer<UInt8> {
    let storage = UnsafeMutablePointer<UInt8>.allocate(capacity: evidencePayloadBytes)
    storage.initialize(repeating: 0xFF, count: evidencePayloadBytes)
    return UnsafeMutableBufferPointer(start: storage, count: evidencePayloadBytes)
  }

  static func releaseOutput(_ output: UnsafeMutableBufferPointer<UInt8>) {
    output.baseAddress?.deinitialize(count: evidencePayloadBytes)
    output.baseAddress?.deallocate()
  }
}

/// Per-CPU acknowledgment counters shared across a concurrent service
/// fan-out. Each slot is written by exactly one concurrent iteration (slots
/// are keyed by CPU), so the buffer itself carries no data race.
private final class EvidenceCounters: @unchecked Sendable {
  private let storage: UnsafeMutablePointer<Int>

  init() {
    storage = UnsafeMutablePointer<Int>.allocate(capacity: 8)
    storage.initialize(repeating: 0, count: 8)
  }

  func release() {
    storage.deinitialize(count: 8)
    storage.deallocate()
  }

  func increment(_ index: Int) {
    storage[index] += 1
  }

  func value(_ index: Int) -> Int {
    storage[index]
  }
}

private func evidenceTargets(_ cpus: [UInt32]) -> UnsafeMutableBufferPointer<UInt32> {
  let storage = UnsafeMutablePointer<UInt32>.allocate(capacity: max(cpus.count, 1))
  storage.initialize(repeating: 0, count: max(cpus.count, 1))
  for (index, cpu) in cpus.enumerated() { storage[index] = cpu }
  return UnsafeMutableBufferPointer(start: storage, count: cpus.count)
}

private func freeEvidenceTargets(_ targets: UnsafeMutableBufferPointer<UInt32>) {
  targets.baseAddress?.deinitialize(count: max(targets.count, 1))
  targets.baseAddress?.deallocate()
}

@Test func cpuEvidenceFormationRefusesBadGeometryAndDuplicateMailboxes() {
  guard let harness = EvidenceHarness(cpuCount: 4) else {
    Issue.record("valid collection formation refused")
    return
  }
  #expect(harness.cpuCount == 4)
  #expect(harness.collection.payloadBytes() == evidencePayloadBytes)

  #expect(EvidenceHarness(cpuCount: 4, scratchCount: 3) == nil)
  #expect(EvidenceHarness(cpuCount: 0) == nil)
  #expect(EvidenceHarness(cpuCount: 4, payloadBytes: 0) == nil)
  // A payload region one stride short is not one exact slot per CPU.
  #expect(EvidenceHarness(cpuCount: 4, payloadScale: 3) == nil)

  let mailboxes = UnsafeMutablePointer<KernelCPUEvidenceMailbox>.allocate(capacity: 2)
  let references = UnsafeMutablePointer<KernelCPUEvidenceMailboxReference>.allocate(capacity: 2)
  let scratch = UnsafeMutablePointer<UInt32>.allocate(capacity: 2)
  let payload = UnsafeMutablePointer<UInt8>.allocate(capacity: 2 * evidencePayloadBytes)
  defer {
    payload.deallocate()
    scratch.deallocate()
    references.deallocate()
    mailboxes.deallocate()
  }
  (mailboxes + 0).initialize(to: KernelCPUEvidenceMailbox())
  (mailboxes + 1).initialize(to: KernelCPUEvidenceMailbox())
  defer {
    (mailboxes + 0).deinitialize(count: 1)
    (mailboxes + 1).deinitialize(count: 1)
  }
  (references + 0).initialize(to: unsafe KernelCPUEvidenceMailboxReference(mailboxes + 0))
  (references + 1).initialize(to: unsafe KernelCPUEvidenceMailboxReference(mailboxes + 0))
  defer { references.deinitialize(count: 2) }
  scratch.initialize(repeating: 0, count: 2)
  payload.initialize(repeating: 0, count: 2 * evidencePayloadBytes)
  let duplicate = unsafe KernelCPUEvidenceCollection(
    mailboxes: UnsafeBufferPointer(start: references, count: 2),
    targetScratch: UnsafeMutableBufferPointer(start: scratch, count: 2),
    payload: UnsafeMutableBufferPointer(start: payload, count: 2 * evidencePayloadBytes),
    payloadBytes: evidencePayloadBytes) == nil
  #expect(duplicate)
}

@Test func cpuEvidenceBeginRefusesMalformedGeometryWithoutMutation() {
  guard let harness = EvidenceHarness(cpuCount: 4) else {
    Issue.record("formation failed")
    return
  }
  let targets = evidenceTargets([1, 2])
  defer { freeEvidenceTargets(targets) }

  let badInitiator = unsafe harness.collection.begin(
    initiatingCpu: 4, targets: UnsafeBufferPointer(targets),
    sample: EvidenceHarness.stamp, deliver: { _, _ in true })
  #expect(badInitiator == .malformed)

  let outOfRange = evidenceTargets([1, 7])
  defer { freeEvidenceTargets(outOfRange) }
  let badTarget = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(outOfRange),
    sample: EvidenceHarness.stamp, deliver: { _, _ in true })
  #expect(badTarget == .malformed)

  // Failure atomicity: no mailbox was requested and the reservation is idle,
  // so the next begin receives the first ticket.
  for cpu in 0..<4 {
    #expect(harness.requested(cpu) == 0)
    #expect(harness.completed(cpu) == 0)
  }
  let retry = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: EvidenceHarness.stamp, deliver: { _, _ in true })
  guard case .pending(let ticket) = retry else {
    Issue.record("expected pending generation, got \(retry)")
    return
  }
  #expect(ticket == 1)
  _ = harness.abandon()
}

@Test func cpuEvidenceEmptyTargetListCompletesVacuously() {
  guard let harness = EvidenceHarness(cpuCount: 2) else {
    Issue.record("formation failed")
    return
  }
  let empty = evidenceTargets([])
  defer { freeEvidenceTargets(empty) }
  var deliveries = 0
  let start = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(empty),
    sample: EvidenceHarness.stamp,
    deliver: { _, _ in deliveries += 1; return true })
  guard case .complete(let ticket) = start else {
    Issue.record("expected vacuous completion, got \(start)")
    return
  }
  #expect(ticket == 1)
  #expect(deliveries == 0)
  #expect(harness.progress() == nil)
  if case .idle = harness.completion() {} else {
    Issue.record("vacuous completion did not retire the generation")
  }
}

@Test func cpuEvidenceBusyStartMutatesNothing() {
  guard let harness = EvidenceHarness(cpuCount: 3) else {
    Issue.record("formation failed")
    return
  }
  let targets = evidenceTargets([0, 1, 2])
  defer { freeEvidenceTargets(targets) }
  let start = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: EvidenceHarness.stamp, deliver: { _, _ in true })
  guard case .pending = start else {
    Issue.record("expected pending, got \(start)")
    return
  }
  let busy = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: EvidenceHarness.stamp, deliver: { _, _ in true })
  #expect(busy == .busy)
  #expect(harness.requested(1) == 1)
  #expect(harness.requested(2) == 1)
  _ = harness.abandon()
}

@Test func cpuEvidenceLocalSampleFailureWithdrawsEverything() {
  guard let harness = EvidenceHarness(cpuCount: 3) else {
    Issue.record("formation failed")
    return
  }
  let targets = evidenceTargets([0, 1, 2])
  defer { freeEvidenceTargets(targets) }
  var deliveries = 0
  let start = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: { _, _, _ in false },
    deliver: { _, _ in deliveries += 1; return true })
  #expect(start == .failed)
  // Exact rollback: no delivery was arranged, every exact request withdrawn,
  // no completion evidence anywhere and the collection is idle.
  #expect(deliveries == 0)
  for cpu in 0..<3 {
    #expect(harness.completed(cpu) == 0)
    #expect(harness.requested(cpu) & 1 == 0)
    #expect(harness.requested(on: UInt32(cpu)) == nil)
  }
  if case .idle = harness.completion() {} else {
    Issue.record("failed generation still active")
  }
  // A stale service of the skipped ticket is exact non-evidence.
  let service = harness.serve(on: 1, sample: EvidenceHarness.stamp)
  #expect(service == .none)
}

@Test func cpuEvidenceDeliveryRefusalWithdrawsEverything() {
  guard let harness = EvidenceHarness(cpuCount: 3) else {
    Issue.record("formation failed")
    return
  }
  let targets = evidenceTargets([0, 1, 2])
  defer { freeEvidenceTargets(targets) }
  let start = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: EvidenceHarness.stamp,
    deliver: { cpu, _ in cpu != 2 })
  #expect(start == .failed)
  // The initiating CPU's already written evidence and acknowledgment retired
  // with the generation: the withdrawn requests can never complete.
  #expect(harness.requested(on: 1) == nil)
  #expect(harness.requested(on: 2) == nil)
  if case .idle = harness.completion() {} else {
    Issue.record("failed generation still active")
  }
  // The next generation is a fresh ticket rather than a continuation.
  let second = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: EvidenceHarness.stamp, deliver: { _, _ in true })
  guard case .pending(let ticket) = second else {
    Issue.record("expected pending, got \(second)")
    return
  }
  #expect(ticket == 3)
  _ = harness.abandon()
}

@Test func cpuEvidenceEndToEndCollectionCopiesExactBytes() {
  guard let harness = EvidenceHarness(cpuCount: 4) else {
    Issue.record("formation failed")
    return
  }
  let targets = evidenceTargets([0, 1, 3])
  defer { freeEvidenceTargets(targets) }
  var delivered: [UInt32] = []
  let start = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: EvidenceHarness.stamp,
    deliver: { cpu, _ in delivered.append(cpu); return true })
  guard case .pending(let ticket) = start else {
    Issue.record("expected pending, got \(start)")
    return
  }
  #expect(delivered == [1, 3])
  // The initiating CPU already sampled; cpu 2 was never a target.
  #expect(harness.completed(0) == ticket)

  // Copy-out before a target acknowledges is exact refusal, never partial
  // evidence.
  let early = EvidenceHarness.copyOutput()
  defer { EvidenceHarness.releaseOutput(early) }
  let premature = unsafe harness.collection.copyEvidence(
    on: 1, ticket: ticket, into: early)
  #expect(premature == .incomplete)
  #expect(early[0] == 0xFF)

  let serviceOne = harness.serve(on: 1, sample: EvidenceHarness.stamp)
  #expect(serviceOne == .acknowledged(ticket: ticket))
  let serviceThree = harness.serve(on: 3, sample: EvidenceHarness.stamp)
  #expect(serviceThree == .acknowledged(ticket: ticket))

  let outcome = harness.completion()
  #expect(outcome == .complete(ticket))

  for cpu in [UInt32(0), 1, 3] {
    let output = EvidenceHarness.copyOutput()
    defer { EvidenceHarness.releaseOutput(output) }
    let copy = unsafe harness.collection.copyEvidence(
      on: cpu, ticket: ticket, into: output)
    #expect(copy == .copied)
    var readTicket: UInt64 = 0
    for byte in 0..<8 {
      readTicket |= UInt64(output[byte]) << UInt64(byte * 8)
    }
    var readCPU: UInt32 = 0
    for byte in 0..<4 {
      readCPU |= UInt32(output[8 + byte]) << UInt32(byte * 8)
    }
    #expect(readTicket == ticket)
    #expect(readCPU == cpu)
  }

  // CPU 2 was never a captured target of this generation.
  let foreign = EvidenceHarness.copyOutput()
  defer { EvidenceHarness.releaseOutput(foreign) }
  let foreignCopy = unsafe harness.collection.copyEvidence(
    on: 2, ticket: ticket, into: foreign)
  #expect(foreignCopy == .notTarget)
  #expect(foreign[0] == 0xFF)
}

@Test func cpuEvidenceCopyValidationRefusesMalformedAndStale() {
  guard let harness = EvidenceHarness(cpuCount: 2) else {
    Issue.record("formation failed")
    return
  }
  let targets = evidenceTargets([0, 1])
  defer { freeEvidenceTargets(targets) }
  let start = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: EvidenceHarness.stamp, deliver: { _, _ in true })
  guard case .pending(let ticket) = start else {
    Issue.record("expected pending, got \(start)")
    return
  }
  _ = harness.serve(on: 1, sample: EvidenceHarness.stamp)
  #expect(harness.completion() == .complete(ticket))

  // Out-of-machine CPU, short output and even tickets are exact refusals.
  let output = EvidenceHarness.copyOutput()
  defer { EvidenceHarness.releaseOutput(output) }
  #expect(
    unsafe harness.collection.copyEvidence(on: 9, ticket: ticket, into: output)
      == .malformed)
  #expect(
    unsafe harness.collection.copyEvidence(on: 1, ticket: ticket + 1, into: output)
      == .incomplete)

  let shortStorage = UnsafeMutablePointer<UInt8>.allocate(capacity: 2)
  shortStorage.initialize(repeating: 0, count: 2)
  defer {
    shortStorage.deinitialize(count: 2)
    shortStorage.deallocate()
  }
  let short = UnsafeMutableBufferPointer(start: shortStorage, count: 2)
  #expect(
    unsafe harness.collection.copyEvidence(on: 1, ticket: ticket, into: short)
      == .malformed)

  // A newer generation supersedes the evidence window: copying the completed
  // generation's bytes is exact staleness refusal rather than torn evidence.
  let second = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: EvidenceHarness.stamp, deliver: { _, _ in true })
  guard case .pending(let secondTicket) = second else {
    Issue.record("expected pending, got \(second)")
    return
  }
  #expect(secondTicket == ticket + 2)
  let stale = unsafe harness.collection.copyEvidence(
    on: 1, ticket: ticket, into: output)
  #expect(stale == .stale)
  _ = harness.abandon()
}

@Test func cpuEvidenceAbandonedGenerationKeepsOnlyExactEvidence() {
  guard let harness = EvidenceHarness(cpuCount: 3) else {
    Issue.record("formation failed")
    return
  }
  let targets = evidenceTargets([1, 2])
  defer { freeEvidenceTargets(targets) }
  let start = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: EvidenceHarness.stamp, deliver: { _, _ in true })
  guard case .pending(let ticket) = start else {
    Issue.record("expected pending, got \(start)")
    return
  }
  _ = harness.serve(on: 1, sample: EvidenceHarness.stamp)
  let abandonment = harness.abandon()
  #expect(abandonment == .abandoned(ticket: ticket, unacknowledged: 1))

  // The acknowledged target's evidence stays valid exact evidence of the
  // machine state when it sampled, even though the generation was abandoned.
  let output = EvidenceHarness.copyOutput()
  defer { EvidenceHarness.releaseOutput(output) }
  let copy = unsafe harness.collection.copyEvidence(on: 1, ticket: ticket, into: output)
  #expect(copy == .copied)

  // The unacknowledged target never becomes evidence, even if its late
  // service runs the sampler: the acknowledgment is superseded and copy-out
  // refuses the bytes.
  let late = harness.serve(on: 2, sample: EvidenceHarness.stamp)
  #expect(late == .none)
  let refused = unsafe harness.collection.copyEvidence(
    on: 2, ticket: ticket, into: output)
  #expect(refused == .incomplete)
}

@Test func cpuEvidenceRetryDeliveryVisitsOnlyOwedTargets() {
  guard let harness = EvidenceHarness(cpuCount: 4) else {
    Issue.record("formation failed")
    return
  }
  let targets = evidenceTargets([0, 1, 2, 3])
  defer { freeEvidenceTargets(targets) }
  let start = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: EvidenceHarness.stamp, deliver: { _, _ in true })
  guard case .pending(let ticket) = start else {
    Issue.record("expected pending, got \(start)")
    return
  }
  _ = harness.serve(on: 1, sample: EvidenceHarness.stamp)

  var retried: [UInt32] = []
  let outcome = harness.retryDelivery(
    deliver: { cpu, _ in retried.append(cpu); return true })
  #expect(outcome == .pending(ticket))
  #expect(retried == [2, 3])

  _ = harness.serve(on: 2, sample: EvidenceHarness.stamp)
  _ = harness.serve(on: 3, sample: EvidenceHarness.stamp)
  let final = harness.retryDelivery(deliver: { _, _ in true })
  #expect(final == .complete(ticket))
}

@Test func cpuEvidenceRetryDeliveryRefusalIsExact() {
  guard let harness = EvidenceHarness(cpuCount: 3) else {
    Issue.record("formation failed")
    return
  }
  let targets = evidenceTargets([1, 2])
  defer { freeEvidenceTargets(targets) }
  let start = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: EvidenceHarness.stamp, deliver: { _, _ in true })
  guard case .pending(let ticket) = start else {
    Issue.record("expected pending, got \(start)")
    return
  }
  let outcome = harness.retryDelivery(
    deliver: { cpu, _ in cpu != 2 })
  #expect(outcome == .deliveryRefused(ticket: ticket, cpu: 2))
  // The generation is still active and exact: the refused CPU still owes its
  // acknowledgment and progress reflects it.
  guard let progress = harness.progress() else {
    Issue.record("expected active progress")
    return
  }
  #expect(progress.incompleteTargets == 2)
  #expect(progress.acknowledgedTargets == 0)
  _ = harness.abandon()
}

@Test func cpuEvidenceProgressAndServiceBoundaries() {
  guard let harness = EvidenceHarness(cpuCount: 4) else {
    Issue.record("formation failed")
    return
  }
  // Duplicate target entries are delivered separately and counted separately
  // exactly as the rendezvous algebra requires, while completion still reads
  // the one mailbox each entry names.
  let targets = evidenceTargets([1, 1, 2])
  defer { freeEvidenceTargets(targets) }
  let start = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: EvidenceHarness.stamp, deliver: { _, _ in true })
  guard case .pending(let ticket) = start else {
    Issue.record("expected pending, got \(start)")
    return
  }
  guard let progress = harness.progress() else {
    Issue.record("expected progress")
    return
  }
  #expect(progress.ticket == ticket)
  #expect(progress.targetCount == 3)
  #expect(progress.incompleteTargets == 3)

  // Invalid CPUs and empty mailboxes are exact non-evidence.
  #expect(harness.serve(on: 9, sample: EvidenceHarness.stamp) == .invalid)
  #expect(harness.serve(on: 3, sample: EvidenceHarness.stamp) == .none)

  // A refused sampler publishes no acknowledgment.
  let refused = harness.serve(on: 1, sample: { _, _, _ in false })
  #expect(refused == .sampleRefused(ticket: ticket))
  #expect(harness.completed(1) == 0)
  #expect(harness.requested(on: 1) == ticket)

  // Repeated delivery of one ticket is idempotent once acknowledged.
  _ = harness.serve(on: 1, sample: EvidenceHarness.stamp)
  #expect(harness.serve(on: 1, sample: EvidenceHarness.stamp) == .none)
  _ = harness.serve(on: 2, sample: EvidenceHarness.stamp)
  #expect(harness.completion() == .complete(ticket))
  #expect(harness.progress() == nil)
  _ = harness.abandon()
}

@Test func cpuEvidenceSamplerObservesWholeSliceAndExactCPU() {
  guard let harness = EvidenceHarness(cpuCount: 2) else {
    Issue.record("formation failed")
    return
  }
  let targets = evidenceTargets([1])
  defer { freeEvidenceTargets(targets) }
  var observedCPU: UInt32 = .max
  var observedCount = 0
  let start = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: { cpu, _, payload in
      observedCPU = cpu
      observedCount = payload.count
      return EvidenceHarness.stamp(cpu, 0, payload)
    },
    deliver: { _, _ in true })
  guard case .pending = start else {
    Issue.record("expected pending, got \(start)")
    return
  }
  _ = harness.abandon()
  // The begin-time sampler does not run for a non-initiating target; the
  // target-side service observes exactly the CPU's own stride.
  let service = harness.serve(on: 1) { cpu, ticket, payload in
    observedCPU = cpu
    observedCount = payload.count
    return EvidenceHarness.stamp(cpu, ticket, payload)
  }
  // The generation was abandoned before service, so the sampler never ran.
  #expect(service == .none)
  #expect(observedCount == 0)

  let second = unsafe harness.collection.begin(
    initiatingCpu: 1, targets: UnsafeBufferPointer(targets),
    sample: { cpu, ticket, payload in
      observedCPU = cpu
      observedCount = payload.count
      return EvidenceHarness.stamp(cpu, ticket, payload)
    },
    deliver: { _, _ in true })
  guard case .complete = second else {
    Issue.record("expected single-target completion, got \(second)")
    return
  }
  #expect(observedCPU == 1)
  #expect(observedCount == evidencePayloadBytes)
}

@Test func cpuEvidenceConcurrentAcknowledgmentIsExactlyOnce() {
  guard let harness = EvidenceHarness(cpuCount: 8) else {
    Issue.record("formation failed")
    return
  }
  let targetList = [UInt32](1..<8)
  let targets = evidenceTargets(targetList)
  defer { freeEvidenceTargets(targets) }

  for round in 0..<50 {
    let start = unsafe harness.collection.begin(
      initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
      sample: EvidenceHarness.stamp, deliver: { _, _ in true })
    guard case .pending(let ticket) = start else {
      Issue.record("round \(round): expected pending, got \(start)")
      return
    }
    let acknowledgments = EvidenceCounters()
    defer { acknowledgments.release() }
    DispatchQueue.concurrentPerform(iterations: targetList.count) { index in
      let cpu = targetList[index]
      let outcome = harness.serve(on: cpu, sample: EvidenceHarness.stamp)
      if case .acknowledged = outcome {
        acknowledgments.increment(Int(cpu))
      }
    }
    var total = 0
    for cpu in 1..<8 { total += acknowledgments.value(cpu) }
    #expect(total == targetList.count)
    #expect(harness.completion() == .complete(ticket))
  }
}

@Test func cpuEvidenceFailedBeginClosesTheCopyWindow() {
  guard let harness = EvidenceHarness(cpuCount: 3) else {
    Issue.record("formation failed")
    return
  }
  let targets = evidenceTargets([0, 1])
  defer { freeEvidenceTargets(targets) }
  let first = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: EvidenceHarness.stamp, deliver: { _, _ in true })
  guard case .pending(let ticket) = first else {
    Issue.record("expected pending, got \(first)")
    return
  }
  _ = harness.serve(on: 1, sample: EvidenceHarness.stamp)
  #expect(harness.completion() == .complete(ticket))
  let output = EvidenceHarness.copyOutput()
  defer { EvidenceHarness.releaseOutput(output) }
  #expect(
    unsafe harness.collection.copyEvidence(on: 1, ticket: ticket, into: output)
      == .copied)

  // A begin that fails its delivery never activates: its own ticket has no
  // copyable evidence even where the initiating CPU's local sample already
  // reached a mailbox, and the completed generation behind it is exact
  // staleness refusal because the scratch now describes the failed ticket.
  let failed = unsafe harness.collection.begin(
    initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
    sample: EvidenceHarness.stamp, deliver: { _, _ in false })
  #expect(failed == .failed)
  #expect(
    unsafe harness.collection.copyEvidence(on: 1, ticket: ticket, into: output)
      == .stale)
  #expect(
    unsafe harness.collection.copyEvidence(on: 0, ticket: ticket + 2, into: output)
      == .stale)
}

@Test func cpuEvidenceCostFollowsPopulationNotMachineWidth() {
  // The same fixed four-target begin/complete/copy round over growing dense
  // machine widths must not cost more as unrelated CPUs join the table.
  let clock = ContinuousClock()
  func cost(cpuCount: Int, rounds: Int) -> Double {
    guard let harness = EvidenceHarness(cpuCount: cpuCount) else {
      Issue.record("formation failed at width \(cpuCount)")
      return .infinity
    }
    let targets = evidenceTargets([0, 1, 2, 3])
    defer { freeEvidenceTargets(targets) }
    let output = EvidenceHarness.copyOutput()
    defer { EvidenceHarness.releaseOutput(output) }
    var best = Double.infinity
    for _ in 0..<5 {
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          let start = unsafe harness.collection.begin(
            initiatingCpu: 0, targets: UnsafeBufferPointer(targets),
            sample: EvidenceHarness.stamp, deliver: { _, _ in true })
          guard case .pending(let ticket) = start else {
            Issue.record("scale begin refused")
            return
          }
          for cpu in [UInt32(1), 2, 3] {
            _ = harness.serve(on: cpu, sample: EvidenceHarness.stamp)
          }
          _ = harness.completion()
          _ = unsafe harness.collection.copyEvidence(on: 2, ticket: ticket, into: output)
        }
      }
      best = min(best, Double(elapsed.components.seconds) * 1e9
        + Double(elapsed.components.attoseconds) / 1e9)
    }
    return best / Double(rounds)
  }

  let small = cost(cpuCount: 8, rounds: 20_000)
  let large = cost(cpuCount: 4_096, rounds: 2_000)
  print("evidence begin+serve+complete+copy: \(small) ns on 8 CPUs, \(large) ns on 4096 CPUs")
  // The 4096-CPU formation validates uniqueness once at boot; the operation
  // round itself visits only the four captured targets, so a bounded constant
  // factor is allowed but cost following the 512-fold width ratio is not.
  #expect(large < small * 30 + 400)
}
