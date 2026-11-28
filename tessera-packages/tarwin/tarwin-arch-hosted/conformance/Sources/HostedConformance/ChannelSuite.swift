import TarwinArchHostedMachine
import TarwinIPC

// The Objects and IPC suite's asynchronous Channel.call completion case
// (Tarwin.md section 34.1, first row; LibTessera's cancellation and peer-death
// semantics). It composes TarwinIPC's production completion port and channel
// transaction table exactly as the syscall provider does: reserve the call,
// pair its completion operation before exposure, then let response, deadline,
// cancellation or peer close consume the pair exactly once.

private final class HostedChannelCallHarness {
  let transactionSlots: UnsafeMutableBufferPointer<ServiceTransactionSlot>
  let callSlots: UnsafeMutableBufferPointer<ChannelCallSlot>
  let portSlots: UnsafeMutableBufferPointer<PortSlot>
  var table: ChannelCallTable
  var port: CompletionPort

  init?(capacity: Int = 4, portCapacity: Int = 8) {
    transactionSlots = .allocate(capacity: capacity)
    callSlots = .allocate(capacity: capacity)
    portSlots = .allocate(capacity: portCapacity)
    transactionSlots.initialize(repeating: ServiceTransactionSlot())
    callSlots.initialize(repeating: ChannelCallSlot())
    portSlots.initialize(repeating: PortSlot())
    guard let table = ChannelCallTable(transactions: transactionSlots, calls: callSlots),
      let port = CompletionPort(storage: portSlots)
    else {
      transactionSlots.deinitialize()
      transactionSlots.deallocate()
      callSlots.deinitialize()
      callSlots.deallocate()
      portSlots.deinitialize()
      portSlots.deallocate()
      return nil
    }
    self.table = table
    self.port = port
  }

  deinit {
    transactionSlots.deinitialize()
    transactionSlots.deallocate()
    callSlots.deinitialize()
    callSlots.deallocate()
    portSlots.deinitialize()
    portSlots.deallocate()
  }

  private func response(_ base: UInt64) -> ChannelCallResponse {
    ChannelCallResponse(
      process: 55, bytesAddress: base, byteCapacity: 128,
      handlesAddress: base + 0x1000, handleCapacity: 4)
  }

  func open(
    _ transaction: UInt64, deadline: UInt64 = .max, key: UInt64, object: UInt64 = 33
  ) -> (reservation: ChannelCallReservation, operation: PortOperation)? {
    guard case .reserved(let reservation) = table.begin(
      transaction: transaction, deadline: deadline, port: 70, key: key,
      response: response(transaction << 8), now: 0),
      let operation = port.reserve(object: object, key: key, kind: 10, attachment: reservation.attachment),
      table.activate(reservation, operation: operation)
    else { return nil }
    return (reservation, operation)
  }
}

/// A user cancellation wins its operation token exactly once, is completed as
/// Cancelled through the cancellation path, and cannot be overtaken by a later
/// timeout or by reuse of the stale operation token.
private func channelCancellationExactlyOnce() -> Bool {
  guard let harness = HostedChannelCallHarness() else { return false }
  guard let (_, operation) = harness.open(4, key: 90) else { return false }
  var cancelled: PendingChannelCall?
  guard harness.port.cancel(key: 90, schedule: { operation in
    cancelled = harness.table.cancelOperation(operation)
  }) == 1, let pending = cancelled, pending.operation == operation,
    pending.transaction == 4, pending.key == 90,
    harness.table.cancelOperation(operation) == nil,
    finishCancelledChannelCall(pending, at: 44, queue: &harness.port) == 1,
    let packet = harness.port.take(), packet.error == 26, packet.subsystem == 1,
    packet.key == 90, packet.kind == 10,
    finishChannelCall(pending, error: .timeout, at: 45, queue: &harness.port) == 0,
    harness.port.take() == nil
  else { return false }
  return true
}

/// Deadline order is the transaction table's order, expiry wins a response at
/// the same instant, and each removal consumes its transaction exactly once.
private func channelDeadlineAndResponseExactlyOnce() -> Bool {
  guard let harness = HostedChannelCallHarness() else { return false }
  guard let _ = harness.open(1, deadline: 10, key: 51),
    let _ = harness.open(2, deadline: 20, key: 52),
    let _ = harness.open(3, key: 53)
  else { return false }
  guard drainExpiredChannelCalls(from: &harness.table, at: 10, queue: &harness.port)
      == ChannelCallDrain(completed: 1, wake: 1),
    let timeout = harness.port.take(), timeout.error == 25, timeout.key == 51,
    drainExpiredChannelCalls(from: &harness.table, at: 10, queue: &harness.port) == ChannelCallDrain()
  else { return false }

  guard case .expired(let expired) = harness.table.matchResponse(transaction: 2, now: 20),
    expired.transaction == 2,
    harness.table.matchResponse(transaction: 2, now: 20) == .none
  else { return false }

  guard case .matched(let matched) = harness.table.matchResponse(transaction: 3, now: 20),
    matched.transaction == 3,
    harness.table.matchResponse(transaction: 3, now: 20) == .none,
    harness.table.count == 0
  else { return false }
  return true
}

/// Peer close consumes every outstanding call independently, publishes every
/// completion as PeerClosed, and leaves no transaction to close or finish again.
private func channelPeerCloseExactlyOnce() -> Bool {
  guard let harness = HostedChannelCallHarness(capacity: 4, portCapacity: 8) else { return false }
  guard let _ = harness.open(1, key: 61),
    let _ = harness.open(2, key: 62),
    let _ = harness.open(3, key: 63)
  else { return false }
  guard drainPeerClosedChannelCalls(from: &harness.table, at: 30, queue: &harness.port)
      == ChannelCallDrain(completed: 3, wake: 3)
  else { return false }
  var keys: Set<UInt64> = []
  for _ in 0..<3 {
    guard let packet = harness.port.take(), packet.error == 27, packet.subsystem == 1 else {
      return false
    }
    keys.insert(packet.key)
  }
  guard keys == [61, 62, 63], harness.port.take() == nil,
    drainPeerClosedChannelCalls(from: &harness.table, at: 31, queue: &harness.port)
      == ChannelCallDrain(),
    harness.table.count == 0
  else { return false }
  return true
}

/// `ipc.cancel`: asynchronous Channel.call cancellation and deadline
/// ownership through the production transaction table and completion port.
func makeChannelCompletionCase() -> HostedCase {
  HostedCase(
    key: "ipc.cancel", suite: HostedSuiteName.objectsIPC,
    title: "channel completion cancellation and deadline ownership"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var failures: [String] = []
      if !channelCancellationExactlyOnce() { failures.append("cancellation-exactly-once") }
      if !channelDeadlineAndResponseExactlyOnce() { failures.append("deadline-and-response-exactly-once") }
      let passed = failures.isEmpty && context.machine.frameFaultCount == 0
      let rows = [
        "object-ipc-behavior\tcancellation\t\(passed ? "completed-passed" : "completed-failed")"
      ]
      if passed {
        return .passed("cancellation and deadline ordering owned every completion exactly once", rows: rows)
      }
      if context.machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
      return .failed(failures.joined(separator: ","), rows: rows)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

/// `ipc.peer-death`: peer close consumes every outstanding asynchronous
/// channel call independently, publishes PeerClosed exactly once and leaves
/// no transaction alive for a later response or close to consume again.
func makeChannelPeerDeathCase() -> HostedCase {
  HostedCase(
    key: "ipc.peer-death", suite: HostedSuiteName.objectsIPC,
    title: "channel peer-death completion ownership"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var failures: [String] = []
      if !channelPeerCloseExactlyOnce() { failures.append("peer-close-exactly-once") }
      let passed = failures.isEmpty && context.machine.frameFaultCount == 0
      let rows = [
        "object-ipc-behavior\tpeer-death\t\(passed ? "completed-passed" : "completed-failed")"
      ]
      if passed { return .passed("peer close owned every completion exactly once", rows: rows) }
      if context.machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
      return .failed(failures.joined(separator: ","), rows: rows)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}
