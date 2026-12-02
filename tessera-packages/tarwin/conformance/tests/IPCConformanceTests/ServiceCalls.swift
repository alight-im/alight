import TarwinIPC
import Testing

// Section 34 objects-and-IPC conformance pins for the synchronous-call state
// machine (sections 16.4 and 16.5). Hosted mechanism pins only; they do not
// measure the section 16.4.4 round-trip target and do not replace the native
// ipc.* acceptance cases. Mutating state-machine transitions execute inside
// scenario helpers that report copyable outcomes; the expectations pin the
// spec-visible results.

private func call(
  transaction: UInt64 = 7, deadline: UInt64 = 2_000, context: UInt64 = 42
) -> ServiceCall {
  ServiceCall(transaction: transaction, deadline: deadline, context: context, server: 0, state: .waiting)
}

@Test func inlineRegisterCallBoundaryIsSpecExact() {
  // Section 16.4.3: up to 128 bytes and 4 handles travel in registers and a
  // per-thread message area; anything larger uses the channel path.
  #expect(inlineCall(128, 4))
  #expect(inlineCall(0, 0))
  #expect(!inlineCall(129, 4))
  #expect(!inlineCall(128, 5))
}

private struct ExpiryOutcome: Equatable {
  var beforeDeadlineSurvives = false
  var atDeadlineCancels = false
  var terminalStaysTerminal = false
  var unboundedNeverExpires = false
  var servingExpiryCancels = false
}

private func expiryScenario() -> ExpiryOutcome {
  var outcome = ExpiryOutcome()
  // Section 16.5: a caller's deadline expiring cancels its call.
  var live = call()
  outcome.beforeDeadlineSurvives = !live.expire(1_999) && live.state == .waiting
  outcome.atDeadlineCancels = live.expire(2_000) && live.state == .timedOut
  outcome.terminalStaysTerminal = !live.expire(2_001)

  // The no-deadline sentinel never expires.
  var unbounded = call(deadline: 0xffff_ffff_ffff_ffff)
  outcome.unboundedNeverExpires = !unbounded.expire(0xffff_ffff_ffff_fffe)
    && !unbounded.expire(.max) && unbounded.state == .waiting

  // Expiry applies to a serving call as much as to a waiting one.
  var serving = call()
  outcome.servingExpiryCancels = serving.receive(9, 1_000) && serving.expire(2_000)
    && serving.state == .timedOut
  return outcome
}

@Test func serviceCallDeadlineExpiryCancelsOnlyAtOrPastTheDeadline() {
  let outcome = expiryScenario()
  #expect(outcome.beforeDeadlineSurvives)
  #expect(outcome.atDeadlineCancels)
  #expect(outcome.terminalStaysTerminal)
  #expect(outcome.unboundedNeverExpires)
  #expect(outcome.servingExpiryCancels)
}

private struct TransitionOutcome: Equatable {
  var zeroWorkerCannotReceive = false
  var waitingReceiveStartsServing = false
  var servingCannotBeReceivedAgain = false
  var wrongTransactionCannotReply = false
  var wrongWorkerCannotReply = false
  var servingWorkerReplies = false
  var terminalCannotReplyAgain = false
  var expiredAtReceiveNeverServes = false
}

private func transitionScenario() -> TransitionOutcome {
  var outcome = TransitionOutcome()
  var serving = call()
  // Only a waiting call can be received, by a real worker.
  outcome.zeroWorkerCannotReceive = !serving.receive(0, 1_000)
  outcome.waitingReceiveStartsServing = serving.receive(9, 1_000)
  outcome.servingCannotBeReceivedAgain = !serving.receive(10, 1_001) && serving.state == .serving

  // Section 16.4.2: the reply must come from the serving worker of the same
  // transaction; anything else is not a reply to this call.
  outcome.wrongTransactionCannotReply = !serving.reply(8, 9, 1_100)
  outcome.wrongWorkerCannotReply = !serving.reply(7, 10, 1_100)
  outcome.servingWorkerReplies = serving.reply(7, 9, 1_100) && serving.state == .replied
  outcome.terminalCannotReplyAgain = !serving.reply(7, 9, 1_101)

  // A receive that finds the deadline already passed does not start service.
  var late = call()
  outcome.expiredAtReceiveNeverServes = !late.receive(9, 2_000) && late.state == .timedOut
  return outcome
}

@Test func serviceCallReceiveAndReplyFollowTheServingTransition() {
  let outcome = transitionScenario()
  #expect(outcome.zeroWorkerCannotReceive)
  #expect(outcome.waitingReceiveStartsServing)
  #expect(outcome.servingCannotBeReceivedAgain)
  #expect(outcome.wrongTransactionCannotReply)
  #expect(outcome.wrongWorkerCannotReply)
  #expect(outcome.servingWorkerReplies)
  #expect(outcome.terminalCannotReplyAgain)
  #expect(outcome.expiredAtReceiveNeverServes)
}

private struct CancellationOutcome: Equatable {
  var replyAfterExpiryDiscarded = false
  var cancelledCallDiscardsReply = false
  var peerDeathFailsPending = false
  var terminalCannotRecancel = false
  var peerClosedDiscardsReply = false
  var completedSurvivesCancellation = false
}

private func cancellationScenario() -> CancellationOutcome {
  var outcome = CancellationOutcome()
  // Section 16.5: the server's reply to a cancelled call is discarded, and
  // peer death fails pending calls.
  var expired = call()
  _ = expired.receive(9, 1_000)
  _ = expired.expire(2_000)
  outcome.replyAfterExpiryDiscarded = !expired.reply(7, 9, 2_001) && expired.state == .timedOut

  var cancelled = call()
  _ = cancelled.receive(9, 1_000)
  _ = cancelled.cancel(false)
  outcome.cancelledCallDiscardsReply = cancelled.state == .cancelled && !cancelled.reply(7, 9, 1_100)

  // Closing a channel end fails pending calls with PeerClosed on the other.
  var peerGone = call()
  _ = peerGone.cancel(true)
  outcome.peerDeathFailsPending = peerGone.state == .peerClosed
  outcome.terminalCannotRecancel = !peerGone.cancel(true)
  outcome.peerClosedDiscardsReply = !peerGone.reply(7, 9, 1_100)

  // A completed call is not affected by a later cancellation.
  var done = call()
  _ = done.receive(9, 1_000)
  _ = done.reply(7, 9, 1_100)
  outcome.completedSurvivesCancellation = !done.cancel(true) && done.state == .replied
  return outcome
}

@Test func serviceCallReplyToACancelledCallIsDiscarded() {
  let outcome = cancellationScenario()
  #expect(outcome.replyAfterExpiryDiscarded)
  #expect(outcome.cancelledCallDiscardsReply)
  #expect(outcome.peerDeathFailsPending)
  #expect(outcome.terminalCannotRecancel)
  #expect(outcome.peerClosedDiscardsReply)
  #expect(outcome.completedSurvivesCancellation)
}

private struct DonationOutcome: Equatable {
  var nothingBeforeReceive = false
  var servingWorkerRunsOnCallerContext = false
  var otherWorkerReceivesNothing = false
  var replyEndsDonation = false
}

private func donationScenario() -> DonationOutcome {
  var outcome = DonationOutcome()
  // Sections 16.4.2 and 12.5: the server runs on the caller's scheduling
  // context while it is serving — never before the receive, never for
  // another worker, never after the reply.
  var donating = call(context: 42)
  outcome.nothingBeforeReceive = donating.donatedTo(9) == 0
  _ = donating.receive(9, 1_000)
  outcome.servingWorkerRunsOnCallerContext = donating.donatedTo(9) == 42
  outcome.otherWorkerReceivesNothing = donating.donatedTo(10) == 0
  _ = donating.reply(7, 9, 1_100)
  outcome.replyEndsDonation = donating.donatedTo(9) == 0
  return outcome
}

@Test func schedulingContextDonationAppliesOnlyToTheServingWorker() {
  let outcome = donationScenario()
  #expect(outcome.nothingBeforeReceive)
  #expect(outcome.servingWorkerRunsOnCallerContext)
  #expect(outcome.otherWorkerReceivesNothing)
  #expect(outcome.replyEndsDonation)
}
