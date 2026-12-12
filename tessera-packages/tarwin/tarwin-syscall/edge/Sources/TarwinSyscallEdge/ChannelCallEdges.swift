import TarwinSyscallExact

/// Exact mutable-evidence edges of asynchronous `Channel.call` after
/// EX-271's fixed operand shape. The plan covers the evidence order a direct
/// trap issuer can observe: handles before memory, the channel before the
/// port, capability proof before wire validation, the double resolution of
/// both objects, transaction reservation before completion pairing, exact
/// rollback of an unactivated reservation, and the completion ownership
/// boundary at which a transport failure stops being a submission error and
/// becomes the call's one completion. The transaction table, completion
/// queue internals, reply matching and direct-switch donation mechanics
/// remain production-kernel evidence.

/// What one resolution of the call's channel or completion port proved, in
/// the exact order of section 9.3.2: publication first, then exact object
/// type, then the Write right both objects require.
public enum ChannelCallEndEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingRights
  case present
}

/// What reading the request's fixed service header produced. The header is
/// the first payload memory the kernel inspects after the operand shape is
/// proved: an unreadable header is InvalidArgument, as is a well-formed
/// read whose wire-valid bit or nonzero transaction is absent. A zero or
/// malformed header can never carry the identity a reply matches, so it is
/// a submission error rather than a completion.
public enum ChannelCallHeaderEvidence: Equatable, Sendable {
  case valid(transaction: UInt64)
  case unreadable
  case malformed
  case zeroTransaction
}

/// The transaction evidence of one call at its reservation edge. A
/// duplicate transaction already outstanding on the same end is
/// InvalidArgument: replies match by transaction, so two live calls with
/// one identity could never be told apart.
public enum ChannelCallTransactionEvidence: Equatable, Sendable {
  case fresh
  case duplicate
}

/// Whether the call's deadline had already passed when the reservation was
/// measured. Timeout is an outcome of the call, not of its submission: an
/// expired deadline does not refuse the submission, it becomes the call's
/// one completion exactly as it would have a moment later.
public enum ChannelCallDeadlineEvidence: Equatable, Sendable {
  case open
  case alreadyExpired
}

/// Whether the fixed reservation storage can take one more outstanding
/// call. Storage capacity is measured before any transaction evidence:
/// binding the end's table and taking one of its slots precede even the
/// deadline, so when storage and every validation failure coincide the
/// answer is capacity. `storage` covers the pool's tables and their slots;
/// `endCapacity` is the end's own outstanding-call bound, measured only
/// after every validation because validation never consumes capacity. Both
/// answer ShouldWait because retrying when a reply or expiry frees the
/// storage is the honest continuation.
public enum ChannelCallReservationEvidence: Equatable, Sendable {
  case reserved
  case noSpace
}

/// Whether the completion port's fixed operation storage could pair with
/// the reservation. Failure abandons the unactivated transaction
/// reservation exactly: nothing remains outstanding, no completion exists
/// and the answer is the same ShouldWait an unreservable transaction gives.
public enum ChannelCallCompletionPairEvidence: Equatable, Sendable {
  case paired
  case exhausted
}

/// What became of the request write into the channel, evaluated after the
/// reservation was activated. Every failure here — including a request the
/// channel could not accept for closure or fullness and the transfer-handle
/// batch the write validates inside the transport — is the call's one
/// completion rather than a submission error, because the call is already
/// taken on and the completion is what its waiter or port observes.
public enum ChannelCallWriteEvidence: Equatable, Sendable {
  case accepted
  case transportFailed(SyscallErrorCode)
}

/// The ownership edge the call reached toward its completion.
public enum ChannelCallCompletionOwnership: Equatable, Sendable {
  /// No completion exists and none ever will: the submission was refused
  /// before the call was taken on, or every reservation was rolled back.
  case noCompletion
  /// The call is in flight. Exactly one completion fires later: a reply
  /// matching the transaction, the deadline passing, or the peer closing,
  /// whichever the pair serialization orders first.
  case inFlight
  /// The deadline had already passed, so the Timeout completion was posted
  /// synchronously inside the submission and exactly one sleeper was woken.
  case timeoutCompletionPosted
  /// The request write failed after activation, so the transport error
  /// completion was finished synchronously inside the submission.
  case transportCompletionPosted(SyscallErrorCode)
}

/// The externally visible outcome of an asynchronous `Channel.call`.
public enum ChannelCallSubmissionOutcome: Equatable, Sendable {
  /// The call was taken on: the synchronous result is success and carries
  /// nothing. Everything that happens to the call from here, including
  /// every transport failure, is its one completion on the port.
  case taken
  /// No room to take the call on. Nothing is outstanding and no completion
  /// exists; retrying when a reply or expiry frees the storage is the
  /// honest continuation.
  case capacityRefused
  /// The submission was refused for the carried error. Nothing is
  /// outstanding and no completion exists.
  case refused(SyscallErrorCode)
}

/// The ordered evidence edges of one asynchronous `Channel.call`.
public enum ChannelCallSubmissionStep: Equatable, Sendable {
  /// Prove the channel's publication, type and Write right first: handles
  /// before memory, and the channel before the port.
  case preflightChannelCapability
  /// Prove the completion port's publication, type and Write right.
  case preflightPortCapability
  /// Validate the fixed operand shape and user spans only after both
  /// capability preflights: a malformed request cannot probe a capability
  /// refusal, and a capability refusal never depends on user memory.
  case validateWireShape
  /// Authorize the port again under its lock and the caller's table writer
  /// lock, held in that order exactly as a ring capture on the port is.
  case lockedPortReauthorization
  /// Resolve the channel end again with Write under the pair and table
  /// locks: a close or replace since the preflight is observed here.
  case lockedChannelResolution
  /// Copy the request header and require its wire validity and nonzero
  /// transaction before any reservation.
  case validateRequestHeader
  /// Reserve the transaction: duplicates are InvalidArgument, exhaustion is
  /// ShouldWait, and an already-passed deadline takes the Timeout
  /// completion path rather than refusing or reserving.
  case reserveTransaction
  /// Pair the completion operation with the reservation, abandoning the
  /// unactivated reservation exactly when the port's operation storage is
  /// exhausted.
  case pairCompletionOperation
  /// Activate the reservation against the paired operation. From here the
  /// call is taken on and nothing is a submission error again.
  case activateReservation
  /// Write the request into the channel. Success is in-flight submission;
  /// every failure finishes the reserved completion synchronously.
  case writeRequest
}

public struct ChannelCallSubmissionPlan: Equatable, Sendable {
  public var outcome: ChannelCallSubmissionOutcome
  public var steps: [ChannelCallSubmissionStep]
  public var completion: ChannelCallCompletionOwnership

  public init(
    outcome: ChannelCallSubmissionOutcome, steps: [ChannelCallSubmissionStep],
    completion: ChannelCallCompletionOwnership
  ) {
    self.outcome = outcome
    self.steps = steps
    self.completion = completion
  }
}

private func channelCallEndError(_ evidence: ChannelCallEndEvidence) -> SyscallErrorCode? {
  switch evidence {
  case .missing: .invalidHandle
  case .wrongType: .wrongType
  case .lackingRights: .accessDenied
  case .present: nil
  }
}

/// Evaluate asynchronous `Channel.call`'s mutable edges. `wireValid` is the
/// outcome of EX-271's fixed validation, consumed only after both preflight
/// capability proofs; the oracle does not revalidate shape. `header`
/// carries the request's copied service-header evidence. `deadline` is
/// measured at the reservation edge rather than at the trap boundary. The
/// write evidence is consulted only after activation, which is the exact
/// boundary at which failure ownership moves from the submission to the
/// completion.
/// `storage` is the pre-validation reservation capacity and `endCapacity`
/// the post-validation per-end bound; the reservation edge consumes them in
/// exact production precedence: storage, then the deadline, then the
/// duplicate inspection, then the end's bound. Validation never consumes
/// capacity, so a duplicate is InvalidArgument even when the end's own
/// bound is also exhausted, while storage exhaustion precedes even the
/// deadline's Timeout completion.
public func assessChannelCallSubmissionWire(
  channelPreflight: ChannelCallEndEvidence,
  portPreflight: ChannelCallEndEvidence,
  wireValid: Bool,
  portLocked: ChannelCallEndEvidence,
  channelLocked: ChannelCallEndEvidence,
  header: ChannelCallHeaderEvidence,
  storage: ChannelCallReservationEvidence,
  deadline: ChannelCallDeadlineEvidence,
  transaction: ChannelCallTransactionEvidence,
  endCapacity: ChannelCallReservationEvidence,
  completionPair: ChannelCallCompletionPairEvidence,
  write: ChannelCallWriteEvidence
) -> ChannelCallSubmissionPlan {
  var steps: [ChannelCallSubmissionStep] = [.preflightChannelCapability]
  func finish(
    _ outcome: ChannelCallSubmissionOutcome, _ completion: ChannelCallCompletionOwnership
  ) -> ChannelCallSubmissionPlan {
    ChannelCallSubmissionPlan(outcome: outcome, steps: steps, completion: completion)
  }
  if let error = channelCallEndError(channelPreflight) {
    return finish(.refused(error), .noCompletion)
  }

  steps.append(.preflightPortCapability)
  if let error = channelCallEndError(portPreflight) {
    return finish(.refused(error), .noCompletion)
  }

  steps.append(.validateWireShape)
  guard wireValid else {
    return finish(.refused(.invalidArgument), .noCompletion)
  }

  steps.append(.lockedPortReauthorization)
  if let error = channelCallEndError(portLocked) {
    return finish(.refused(error), .noCompletion)
  }

  steps.append(.lockedChannelResolution)
  if let error = channelCallEndError(channelLocked) {
    return finish(.refused(error), .noCompletion)
  }

  steps.append(.validateRequestHeader)
  switch header {
  case .valid:
    break
  case .unreadable, .malformed, .zeroTransaction:
    return finish(.refused(.invalidArgument), .noCompletion)
  }

  steps.append(.reserveTransaction)
  guard storage == .reserved else {
    return finish(.capacityRefused, .noCompletion)
  }
  guard deadline != .alreadyExpired else {
    // The Timeout completion posts against the port's bounded completion
    // capacity like any other packet. When it cannot post, nothing is
    // outstanding and the answer is the same capacity refusal.
    guard completionPair == .paired else {
      return finish(.capacityRefused, .noCompletion)
    }
    return finish(.taken, .timeoutCompletionPosted)
  }
  guard transaction == .fresh else {
    return finish(.refused(.invalidArgument), .noCompletion)
  }
  guard endCapacity == .reserved else {
    return finish(.capacityRefused, .noCompletion)
  }

  steps.append(.pairCompletionOperation)
  guard completionPair == .paired else {
    return finish(.capacityRefused, .noCompletion)
  }

  steps.append(.activateReservation)
  steps.append(.writeRequest)
  switch write {
  case .accepted:
    return finish(.taken, .inFlight)
  case .transportFailed(let error):
    return finish(.taken, .transportCompletionPosted(error))
  }
}
