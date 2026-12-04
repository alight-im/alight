import TarwinArchHostedMachine
import TarwinArchHostedSched
import TarwinIPC
import TarwinSched

// The Objects and IPC suite's synchronous-call case (Tarwin.md section 34.1,
// first row; sections 12.5 and 16.4). It composes the production service wire
// validation, transaction matcher, service-call state machine and scheduler
// direct switch: the server executes while the caller's context is charged,
// the reply switches directly back, and a parked receiver can serve again.

/// Fixed storage for one service transaction matcher.
private final class HostedServiceTransactionHarness {
  let slots: UnsafeMutableBufferPointer<ServiceTransactionSlot>
  var table: ServiceTransactionTable

  init?(capacity: Int = 8) {
    slots = .allocate(capacity: capacity)
    slots.initialize(repeating: ServiceTransactionSlot())
    guard let table = ServiceTransactionTable(slots: slots) else {
      slots.deinitialize()
      slots.deallocate()
      return nil
    }
    self.table = table
  }

  deinit {
    slots.deinitialize()
    slots.deallocate()
  }
}

private func serviceWireFrame(_ transaction: UInt64, flags: UInt32) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 24)
  for index in 0..<8 {
    bytes[index] = UInt8(truncatingIfNeeded: transaction >> UInt64(index * 8))
  }
  for index in 0..<4 {
    bytes[16 + index] = UInt8(truncatingIfNeeded: flags >> UInt32(index * 8))
  }
  return bytes
}

/// The fixed v1 header admits only the transaction/routing shapes the kernel
/// can act on: a nonzero request with no response bits, a response with the
/// response bit and no event bit, and no routed transaction otherwise.
private func synchronousWireRoutingHolds() -> Bool {
  let request = serviceWireFrame(77, flags: 0)
  let requestValid = request.withUnsafeBytes {
    serviceRequestTransactionValid($0, transaction: 77)
  }
  let requestNotReply = request.withUnsafeBytes {
    !serviceReplyTransactionValid($0, transaction: 77) && serviceResponseTransaction($0) == nil
  }
  guard requestValid, requestNotReply else { return false }

  let wrongTransaction = request.withUnsafeBytes {
    serviceRequestTransactionValid($0, transaction: 78)
  }
  guard !wrongTransaction else { return false }

  let reply = serviceWireFrame(77, flags: 1)
  let replyValid = reply.withUnsafeBytes {
    serviceReplyTransactionValid($0, transaction: 77) && serviceResponseTransaction($0) == 77
  }
  let replyNotRequest = reply.withUnsafeBytes {
    !serviceRequestTransactionValid($0, transaction: 77)
  }
  guard replyValid, replyNotRequest else { return false }

  let eventReply = serviceWireFrame(77, flags: 5)
  let eventRejected = eventReply.withUnsafeBytes {
    !serviceReplyTransactionValid($0, transaction: 77) && serviceResponseTransaction($0) == nil
  }
  let unsolicited = serviceWireFrame(0, flags: 4)
  let zeroRejected = unsolicited.withUnsafeBytes {
    !serviceRequestTransactionValid($0, transaction: 0) && serviceResponseTransaction($0) == nil
  }
  return eventRejected && zeroRejected
}

/// Live transaction ids are unique and generation-checked; responses consume
/// their call exactly once, expiry wins at its instant, token cancellation is
/// exact, and peer close drains the remainder without a second completion.
private func synchronousTransactionTableHolds() -> Bool {
  guard let harness = HostedServiceTransactionHarness() else { return false }
  guard case .opened(let token) = harness.table.open(
    transaction: 41, deadline: 30, port: 70, key: 1, context: 900, now: 0),
    harness.table.open(
      transaction: 0, deadline: .max, port: 70, key: 9, context: 0, now: 0)
      == .invalidTransaction,
    harness.table.open(
      transaction: 41, deadline: .max, port: 70, key: 9, context: 0, now: 0)
      == .duplicate,
    harness.table.open(
      transaction: 42, deadline: 5, port: 70, key: 9, context: 0, now: 5)
      == .expired,
    case .opened = harness.table.open(
      transaction: 43, deadline: 10, port: 70, key: 2, context: 901, now: 0),
    case .opened = harness.table.open(
      transaction: 44, deadline: .max, port: 70, key: 3, context: 902, now: 0),
    harness.table.nextDeadline == 10
  else { return false }

  guard case .matched(let outOfOrder) = harness.table.match(transaction: 44, now: 1),
    outOfOrder.transaction == 44, outOfOrder.context == 902,
    harness.table.match(transaction: 44, now: 1) == .none,
    !harness.table.contains(transaction: 44)
  else { return false }

  guard case .expired(let expired) = harness.table.match(transaction: 43, now: 10),
    expired.transaction == 43, expired.context == 901,
    harness.table.match(transaction: 43, now: 10) == .none
  else { return false }

  guard let cancelled = harness.table.cancel(token: token),
    cancelled.transaction == 41, cancelled.key == 1,
    harness.table.cancel(token: token) == nil,
    harness.table.count == 0
  else { return false }

  guard case .opened = harness.table.open(
    transaction: 45, deadline: .max, port: 70, key: 4, context: 903, now: 1),
    let peerClosed = harness.table.takePeerClosed(), peerClosed.transaction == 45,
    harness.table.takePeerClosed() == nil, harness.table.count == 0
  else { return false }
  return true
}

/// A service call has one winner: only a live waiting call can be received,
/// only its serving worker and transaction can reply, donation is visible
/// only to that worker, and timeout or cancellation closes every later
/// transition.
private func synchronousServiceCallStateHolds() -> Bool {
  var call = ServiceCall(
    transaction: 55, deadline: 20, context: 910, server: 0, state: .waiting)
  guard call.live(), !call.receive(0, 0), call.receive(8, 1),
    call.server == 8, call.donatedTo(8) == 910, call.donatedTo(9) == 0,
    !call.reply(56, 8, 2), !call.reply(55, 9, 2),
    call.reply(55, 8, 2), !call.live(), !call.cancel(false)
  else { return false }

  var timingOut = ServiceCall(
    transaction: 56, deadline: 20, context: 911, server: 0, state: .waiting)
  guard timingOut.receive(8, 1), !timingOut.expire(19), timingOut.expire(20),
    !timingOut.reply(56, 8, 20)
  else { return false }

  var cancelled = ServiceCall(
    transaction: 57, deadline: .max, context: 912, server: 0, state: .waiting)
  guard cancelled.cancel(false), !cancelled.receive(8, 1),
    !cancelled.reply(57, 8, 2), cancelled.donatedTo(8) == 0
  else { return false }
  return true
}

/// The scheduler's synchronous handoff is direct and CPU-local: a waiting
/// server executes on the caller's slot while accounting continues to charge
/// the caller, the reply returns directly to the caller, and `replyAndWait`
/// leaves a receiver token that a later call can reuse without a run-queue
/// round trip.
private func synchronousDirectSwitchDonationHolds(machine: HostedMachine) -> Bool {
  var heart = SchedulerHeart(now: 0, identity: 1, machine: HostedSchedulerMachine(machine: machine))
  guard heart.create(id: 1, qos: SchedClass.normal),
    heart.create(id: 2, qos: SchedClass.interactive)
  else { return false }
  _ = heart.wake(1, now: 0)
  guard machine.loadedThread == 1 else { return false }
  guard let waiting = heart.waitForService(99, now: 1), machine.loadedThread == 0 else {
    return false
  }
  _ = heart.wake(2, now: 2)
  guard machine.loadedThread == 2 else { return false }

  var delivered = false
  guard let loan = heart.call(99, waiting: waiting.receiver, now: 3, deliver: {
    delivered = true
    return true
  }), delivered, machine.loadedThread == 1, heart.running == 1
  else { return false }

  guard machine.advanceCounter(by: 500) else { return false }
  var replied = false
  guard heart.reply(loan, now: 4, deliver: {
    replied = true
    return true
  }), replied, machine.loadedThread == 2, heart.running == 2,
    machine.cpuTicks(ofThread: 2) == 500, machine.cpuTicks(ofThread: 1) == 0
  else { return false }

  // Let the server run, park it again, and use replyAndWait's parked token
  // for a second direct handoff. No intermediate run-queue dispatch of the
  // server is needed before that second call.
  _ = heart.block(2, now: 5)
  guard machine.loadedThread == 1 else { return false }
  guard let secondWaiting = heart.waitForService(99, now: 6), machine.loadedThread == 0 else {
    return false
  }
  _ = heart.wake(2, now: 7)
  guard machine.loadedThread == 2 else { return false }
  guard let secondLoan = heart.call(99, waiting: secondWaiting.receiver, now: 8, deliver: {
    true
  }), machine.loadedThread == 1
  else { return false }
  guard case .parked(let thirdReceiver) = heart.replyAndWait(secondLoan, now: 9, deliver: {
    true
  }), machine.loadedThread == 2
  else { return false }
  guard heart.call(99, waiting: thirdReceiver, now: 10, deliver: { true }) != nil,
    machine.loadedThread == 1
  else { return false }
  return true
}

/// `objects.synchronous-call-semantics`: service-wire routing, transaction
/// matching, call-state ownership and the direct-switch scheduling donation
/// of section 16.4 on the hosted machine.
func makeSynchronousCallCase() -> HostedCase {
  HostedCase(
    key: "objects.synchronous-call-semantics", suite: HostedSuiteName.objectsIPC,
    title: "synchronous calls, direct switch and context donation"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      ipcEvidence(
        &rows, &failures, behavior: "wire-routing-shape",
        passed: synchronousWireRoutingHolds(),
        detail: "request, reply or event routing wrong", family: "synchronous-call")
      ipcEvidence(
        &rows, &failures, behavior: "transaction-matching-exactly-once",
        passed: synchronousTransactionTableHolds(),
        detail: "duplicate, expiry, cancellation or peer close wrong", family: "synchronous-call")
      ipcEvidence(
        &rows, &failures, behavior: "service-call-state-single-winner",
        passed: synchronousServiceCallStateHolds(),
        detail: "receive, reply, timeout or cancellation transition wrong",
        family: "synchronous-call")
      ipcEvidence(
        &rows, &failures, behavior: "direct-switch-charges-caller",
        passed: synchronousDirectSwitchDonationHolds(machine: context.machine),
        detail: "server did not execute on the caller context or hand back directly",
        family: "synchronous-call")
      if failures.isEmpty {
        return .passed(
          "wire routing, transaction ownership, service state and direct-switch donation held",
          rows: rows)
      }
      return .failed(failures.joined(separator: ","), rows: rows)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}
