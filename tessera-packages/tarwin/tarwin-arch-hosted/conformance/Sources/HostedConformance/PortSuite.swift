import TarwinArchHostedMachine
import TarwinIPC

// The Objects and IPC suite's port case (Tarwin.md section 34.1, first row;
// sections 10.5 and 16.3). It drives TarwinIPC's production completion port:
// per-object completion order, the user/kernel provenance boundary, reusable
// subscription credits, process-owned deferred work, completion-ring
// backpressure without loss, and close-time disarming.

/// Fixed storage for one completion port. The kernel pins port slabs in the
/// same way; hosted conformance supplies pinned host memory instead.
private final class HostedPortHarness {
  let slots: UnsafeMutableBufferPointer<PortSlot>
  var port: CompletionPort

  init?(capacity: Int = 16) {
    slots = .allocate(capacity: capacity)
    slots.initialize(repeating: PortSlot())
    guard let port = CompletionPort(storage: slots) else {
      slots.deinitialize()
      slots.deallocate()
      return nil
    }
    self.port = port
  }

  deinit {
    slots.deinitialize()
    slots.deallocate()
  }
}

private func completionPacket(key: UInt64, result0: UInt64 = 0, kind: UInt32 = 0) -> PortPacket {
  var packet = PortPacket()
  packet.key = key
  packet.result0 = result0
  packet.kind = kind
  return packet
}

private func ringPacketKey(_ record: RingRecord) -> UInt64 {
  UInt64(record.words[0]) | UInt64(record.words[1]) << 32
}

/// Completion order is per object even when backends finish out of order.
/// User posts can never impersonate a kernel completion kind; kernel posts
/// keep the already authenticated kind.
private func portOrderingAndPostProvenanceHold() -> Bool {
  guard let harness = HostedPortHarness() else { return false }
  guard let first = harness.port.reserve(object: 77, key: 1, kind: 2),
    let second = harness.port.reserve(object: 77, key: 2, kind: 2)
  else { return false }

  guard harness.port.finish(second, at: 1, result: {
    completionPacket(key: 2, result0: 22)
  }) == 0, harness.port.take() == nil,
    harness.port.finish(first, at: 2, result: {
      completionPacket(key: 1, result0: 11)
    }) == 2,
    let firstOut = harness.port.take(), firstOut.key == 1, firstOut.kind == 2,
    firstOut.result0 == 11, firstOut.flags == 0,
    let secondOut = harness.port.take(), secondOut.key == 2, secondOut.kind == 2,
    secondOut.result0 == 22, harness.port.take() == nil
  else { return false }

  var user = completionPacket(key: 3, result0: 33, kind: 9)
  user.error = 0
  guard harness.port.post(user), let userOut = harness.port.take(),
    userOut.key == 3, userOut.kind == 0, userOut.result0 == 33
  else { return false }

  guard harness.port.postKernel(completionPacket(key: 4, result0: 44, kind: 9)),
    let kernelOut = harness.port.take(), kernelOut.key == 4, kernelOut.kind == 9,
    kernelOut.result0 == 44, harness.port.take() == nil
  else { return false }
  return true
}

/// A repeating observer owns one reusable MORE credit. Taking that packet
/// rearms the still-pending operation, a later pulse can reuse the credit,
/// and the terminal completion is not marked MORE.
private func portRepeatingCreditHolds() -> Bool {
  guard let harness = HostedPortHarness(capacity: 4) else { return false }
  guard let operation = harness.port.reserve(
    object: 78, key: 10, kind: 1, repeating: true)
  else { return false }
  var rearmed: [PortOperation] = []
  guard case .committed(let firstWake) = harness.port.more(
    operation, at: 3, completionPacket(key: 10, result0: 50)), firstWake == 1,
    let first = harness.port.take(rearm: { rearmed.append($0) }),
    first.key == 10, first.kind == 1, first.result0 == 50, first.flags == 1,
    rearmed == [operation]
  else { return false }

  guard case .committed(let secondWake) = harness.port.more(
    operation, at: 4, completionPacket(key: 10, result0: 51)), secondWake == 1,
    let second = harness.port.take(rearm: { rearmed.append($0) }),
    second.result0 == 51, second.flags == 1, rearmed.count == 2
  else { return false }

  guard harness.port.finish(operation, at: 5, result: {
    completionPacket(key: 10, result0: 52)
  }) == 1,
    let terminal = harness.port.take(), terminal.key == 10, terminal.kind == 1,
    terminal.result0 == 52, terminal.flags == 0, harness.port.take() == nil
  else { return false }
  return true
}

/// Parked work belongs to the process whose buffers and handles it names. A
/// foreign process is turned away without becoming the drainer; the owning
/// process receives the operands unchanged and can then finish the operation.
private func portDeferredWorkOwnershipHolds() -> Bool {
  guard let harness = HostedPortHarness() else { return false }
  guard let owner = OperationHandle(process: 7, name: 11),
    let operation = harness.port.reserve(
      object: 79, key: 20, kind: 3, owner: owner, attachment: 91),
    harness.port.deferWork(operation, operands: (1, 2, 3), extra: 4)
  else { return false }

  guard case .foreign(let first) = harness.port.takeDeferred(holding: false, process: 8),
    first,
    case .foreign(let again) = harness.port.takeDeferred(holding: false, process: 8),
    !again,
    case .work(let work) = harness.port.takeDeferred(holding: false, process: 7)
  else { return false }
  guard work.operation == operation, work.operands.0 == 1, work.operands.1 == 2,
    work.operands.2 == 3, work.extra == 4, !work.cancelled
  else { return false }

  guard harness.port.finish(operation, at: 6, result: {
    completionPacket(key: 20, result0: 60)
  }) == 1,
    let packet = harness.port.take(), packet.key == 20, packet.result0 == 60
  else { return false }
  return true
}

/// A full completion ring leaves the next completion queued in the bounded
/// port instead of dropping or reordering it. Once the consumer advances,
/// exactly that queued completion is published and every key arrives in
/// completion order.
private func portCompletionRingBackpressureHolds() -> Bool {
  guard let harness = HostedPortHarness(capacity: 8) else { return false }
  let memory = HostedRingMemory(stride: 64)
  defer { withExtendedLifetime(memory) {} }
  guard var producer = RingEndpoint(fresh: memory.view, completion: true, producer: true),
    var consumer = RingEndpoint(fresh: memory.view, completion: true, producer: false)
  else { return false }

  func finishOne(_ index: UInt64) -> Bool {
    guard let operation = harness.port.reserve(
      object: 200 + index, key: 1_000 + index, kind: 4)
    else { return false }
    return harness.port.finish(operation, at: index, result: {
      completionPacket(key: 1_000 + index, result0: index)
    }) == 1
  }

  for index: UInt64 in 0..<64 {
    guard finishOne(index) else { return false }
    guard case .transferred = harness.port.publishNext(to: &producer) else { return false }
  }
  guard finishOne(64), harness.port.available == 1 else { return false }
  guard case .wait = harness.port.publishNext(to: &producer),
    harness.port.available == 1
  else { return false }

  var record = RingRecord()
  guard case .transferred = consumer.pop(into: &record), ringPacketKey(record) == 1_000
  else { return false }
  guard case .transferred = harness.port.publishNext(to: &producer),
    harness.port.available == 0
  else { return false }

  var keys: [UInt64] = []
  for _ in 0..<64 {
    guard case .transferred = consumer.pop(into: &record) else { return false }
    keys.append(ringPacketKey(record))
  }
  guard keys == (1_001...1_064).map(UInt64.init) else { return false }
  var empty = RingRecord()
  return consumer.pop(into: &empty) == .wait
}

/// Closing a port disarms its signal subscriptions and discards every queued
/// or pending completion. Stale operation tokens neither finish nor cancel
/// afterwards, and even kernel-originated posts are refused.
private func portCloseDisarmsAndInvalidates() -> Bool {
  guard let harness = HostedPortHarness() else { return false }
  guard let signal = harness.port.reserve(object: 81, key: 30, kind: 1),
    let other = harness.port.reserve(object: 82, key: 31, kind: 4)
  else { return false }
  _ = harness.port.finish(other, at: 7, result: { completionPacket(key: 31, result0: 70) })

  var disarmed: [UInt64] = []
  harness.port.close(disarmSignal: { object, _ in disarmed.append(object) })
  guard disarmed == [81], harness.port.closed,
    harness.port.finish(signal, at: 8, result: { completionPacket(key: 30) }) == 0,
    harness.port.cancel(key: 30, schedule: { _ in }) == 0,
    harness.port.take() == nil,
    !harness.port.postKernel(completionPacket(key: 32, kind: 4))
  else { return false }
  return true
}

/// `objects.port-completion-semantics`: completion order, provenance,
/// repeating credits, deferred-work ownership, completion-ring backpressure
/// and close invalidation through the production completion port.
func makePortCompletionCase() -> HostedCase {
  HostedCase(
    key: "objects.port-completion-semantics", suite: HostedSuiteName.objectsIPC,
    title: "port completion ordering, rings, credits and close"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      ipcEvidence(
        &rows, &failures, behavior: "per-object-order-and-post-provenance",
        passed: portOrderingAndPostProvenanceHold(),
        detail: "ordering or completion provenance wrong", family: "port-completion")
      ipcEvidence(
        &rows, &failures, behavior: "repeating-credit-rearms-and-terminates",
        passed: portRepeatingCreditHolds(),
        detail: "MORE credit or terminal completion wrong", family: "port-completion")
      ipcEvidence(
        &rows, &failures, behavior: "deferred-work-owned-by-process",
        passed: portDeferredWorkOwnershipHolds(),
        detail: "foreign process drained or operands changed", family: "port-completion")
      ipcEvidence(
        &rows, &failures, behavior: "completion-ring-backpressure-no-loss",
        passed: portCompletionRingBackpressureHolds(),
        detail: "backpressure dropped or reordered a completion", family: "port-completion")
      ipcEvidence(
        &rows, &failures, behavior: "close-disarms-and-invalidates",
        passed: portCloseDisarmsAndInvalidates(),
        detail: "close left work alive or accepted a post", family: "port-completion")
      if failures.isEmpty {
        return .passed(
          "ordering, provenance, subscription credits, process ownership, ring backpressure and close held",
          rows: rows)
      }
      return .failed(failures.joined(separator: ","), rows: rows)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}
