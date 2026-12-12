import TarwinSyscallExact

/// Exact mutable-evidence edges of the completion-port wait and post calls
/// after EX-271's fixed wire shape. `Port.wait`'s plan covers the evidence
/// order a direct trap issuer can observe: the section 9.3.2 capability
/// order against user-memory pinning, the close race between the wait pin
/// and the locked resolution, ring-ownership exclusion, the atomic
/// empty-check/enrollment edge, deadline admission, exact completion count
/// and the wake-passing ownership of a stranded wake. `Port.post`'s plan
/// covers its packet capture order, forced completion fields, bounded
/// completion capacity and exactly-one-sleeper wakeup. Waiter slots, queue
/// internals, rearm mechanics and scheduler parking remain production-kernel
/// evidence.

/// What one resolution of the port for a wait or post proved, in the exact
/// order of section 9.3.2: publication first, then Port type, then the
/// operation's authority. `Port.wait` requires Wait; `Port.post` requires
/// Write. Cancellation authority through `Port.cancel` is possession alone,
/// so it has no rights case here.
public enum PortAccessEndEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingRights
  case present
}

/// What pinning the wait's writable completion array produced. Pinning
/// follows the preflight capability proof and the output span's fixed
/// validation; its refusal precedes every queue and enrollment edge.
public enum PortWaitOutputEvidence: Equatable, Sendable {
  case pinned
  case pinFaulted
}

/// Whether the final locked resolution still names the port the wait pin
/// opened. A close or replacement of the handle name between the pin and
/// the locked resolution is observed as a pin mismatch and fails the call
/// before a waiter is committed, rather than pinning the sleep to an object
/// the caller no longer names.
public enum PortWaitPinMatchEvidence: Equatable, Sendable {
  case samePort
  case mismatched
}

/// Whether the resolved port carries a shared completion ring. Ring
/// ownership of completions is exclusive: a synchronous wait on a ring port
/// would corrupt the shared-memory consumer's ordering, so it is Busy
/// before any queue occupancy evidence. Synchronous wait remains available
/// on ringless ports.
public enum PortRingOwnershipEvidence: Equatable, Sendable {
  case ringless
  case ringOwned
}

/// The deadline evidence of one `Port.wait` whose dequeue found nothing.
/// The zero deadline is the nonblocking form: it never enrolls. A finite
/// deadline already reached is the same Timeout before enrollment. Every
/// other deadline — including the maximum word's infinite wait — is
/// opaque valid input that enrolls.
public enum PortWaitDeadlineEvidence: Equatable, Sendable {
  case nonblocking
  case alreadyExpired
  case open
}

/// Whether the fixed waiter storage can enrol one more sleeper. Enrollment
/// happens under the port lock inside the same serialized edge as the empty
/// dequeue, so no completion can post between the empty check and the
/// enrollment; exhaustion is OutOfMemory rather than a spurious wake.
public enum PortWaitEnrollmentEvidence: Equatable, Sendable {
  case enrolled
  case exhausted
}

/// How a parked waiter's sleep ended. Wake passing is the ownership edge a
/// woken waiter owes the port: when its re-attempt fails, exactly one wake
/// moves to the next sleeper rather than leaving the completion beside a
/// sleeping port. A cancel is the close of the handle name the wait pinned
/// and answers Cancelled rather than Timeout.
public enum PortWaitParkEnd: Equatable, Sendable {
  case woken
  case timeout
  case cancelled
}

/// The externally visible outcome of one `Port.wait` attempt.
public enum PortWaitEdgeOutcome: Equatable, Sendable {
  /// Exactly this many completions were dequeued in FIFO order and written
  /// as whole 64-byte records. The count is at least one and at most the
  /// validated maximum; a success never enrolls a waiter.
  case dequeued(count: UInt64)
  /// The queue was empty, the deadline admitted a wait and the waiter was
  /// enrolled atomically with the empty check. The call's terminal answer
  /// belongs to the park: a later wake re-attempts the whole dequeue, a
  /// timeout is Timeout and a close of the pinned name is Cancelled.
  case enrolledWaiter
  case refused(SyscallErrorCode)
}

/// The ordered evidence edges of one `Port.wait` attempt.
public enum PortWaitEdgeStep: Equatable, Sendable {
  /// Prove handle publication, Port type and Wait authority before any
  /// output memory is pinned. Section 9.3.2 makes a capability refusal
  /// unreachable by memory probing.
  case preflightCapabilityResolution
  /// Pin the writable completion array as one nonfaulting span.
  case pinCompletionOutput
  /// Authorize again under the port and table locks, and require the wait
  /// pin's object to be the same port the locked resolution names.
  case lockedResolutionAndPinMatch
  /// Refuse ring-owned ports before queue occupancy evidence.
  case checkRingOwnership
  /// Dequeue up to the validated maximum in FIFO order inside the port
  /// serialization, rearming multi-shot operations as their completions are
  /// taken. One or more completions is success; none is wait evidence.
  case dequeueAvailableCompletions
  /// Measure the deadline only after the empty dequeue: nonblocking and
  /// already-expired deadlines are Timeout without enrollment.
  case measureDeadline
  /// Enrol the waiter in the same serialized edge as the empty check, so a
  /// completion can never post into the gap. Enrollment exhaustion is
  /// OutOfMemory; success commits the call to exactly one park outcome.
  case enrollWaiterAtomically
}

public struct PortWaitEdgePlan: Equatable, Sendable {
  public var outcome: PortWaitEdgeOutcome
  public var steps: [PortWaitEdgeStep]

  public init(outcome: PortWaitEdgeOutcome, steps: [PortWaitEdgeStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

private func portAccessError(_ evidence: PortAccessEndEvidence) -> SyscallErrorCode? {
  switch evidence {
  case .missing: .invalidHandle
  case .wrongType: .wrongType
  case .lackingRights: .accessDenied
  case .present: nil
  }
}

/// Evaluate one `Port.wait` attempt's mutable edges after EX-271 validated
/// the nonzero UInt32 count and the aligned output span. `available` is the
/// number of completions the port can dequeue now, already bounded by the
/// caller's maximum: the oracle treats dequeue as one FIFO batch because
/// the port lock makes the batch atomic. `preflight` and `locked` are
/// independent evidence because capability state can change between them.
public func assessPortWaitEdgeWire(
  preflight: PortAccessEndEvidence,
  output: PortWaitOutputEvidence,
  locked: PortAccessEndEvidence,
  pinMatch: PortWaitPinMatchEvidence,
  ring: PortRingOwnershipEvidence,
  available: UInt64,
  deadline: PortWaitDeadlineEvidence,
  enrollment: PortWaitEnrollmentEvidence
) -> PortWaitEdgePlan {
  var steps: [PortWaitEdgeStep] = [.preflightCapabilityResolution]
  func finish(_ outcome: PortWaitEdgeOutcome) -> PortWaitEdgePlan {
    PortWaitEdgePlan(outcome: outcome, steps: steps)
  }
  if let error = portAccessError(preflight) {
    return finish(.refused(error))
  }

  steps.append(.pinCompletionOutput)
  guard output == .pinned else {
    return finish(.refused(.invalidArgument))
  }

  steps.append(.lockedResolutionAndPinMatch)
  if let error = portAccessError(locked) {
    return finish(.refused(error))
  }
  guard pinMatch == .samePort else {
    return finish(.refused(.invalidHandle))
  }

  steps.append(.checkRingOwnership)
  guard ring == .ringless else {
    return finish(.refused(.busy))
  }

  steps.append(.dequeueAvailableCompletions)
  if available != 0 {
    return finish(.dequeued(count: available))
  }

  steps.append(.measureDeadline)
  switch deadline {
  case .nonblocking, .alreadyExpired:
    return finish(.refused(.timeout))
  case .open:
    break
  }

  steps.append(.enrollWaiterAtomically)
  guard enrollment == .enrolled else {
    return finish(.refused(.outOfMemory))
  }
  return finish(.enrolledWaiter)
}

/// What one re-attempt after a wake found, as the park loop consumes it.
public enum PortWaitReattemptEvidence: Equatable, Sendable {
  /// Completions were dequeued: the call answers success and no wake is
  /// owed, because the wake's completion was exactly what was taken.
  case dequeued
  /// The re-attempt enrolled a waiter again. The earlier wake's completion
  /// was provably taken by another consumer between the wake and the
  /// re-attempt, so the wake is consumed rather than passed and the call
  /// keeps sleeping.
  case reenrolled
  /// The re-attempt ended in refusal. Exactly one wake passes to the next
  /// sleeper before the refusal returns, so the completion whose wake was
  /// consumed is never stranded beside a sleeping port.
  case refused
}

/// The terminal answer of a whole `Port.wait` call after one park, with
/// the wake-passing ownership the caller visibly owes the port.
public enum PortWaitTerminalOutcome: Equatable, Sendable {
  /// The re-attempt dequeued completions; nothing is owed.
  case success
  /// The call sleeps again; the wake was consumed without passing.
  case stillBlocked
  /// Timeout is owed no wake: the park ended without one.
  case timedOut
  /// The pinned name was closed; the park ended without a usable wake.
  case cancelled
  /// A woken re-attempt refused; exactly one wake passed on.
  case refusedWithWakePassed(SyscallErrorCode)
}

/// Compose one park outcome with the re-attempt evidence it implies. A
/// wake never completes the call by itself: it re-runs the whole attempt,
/// and only that dequeue can answer success. Timeout and cancellation end
/// the call owning nothing because the wake was never theirs; a woken
/// re-attempt that refuses owes exactly one passed wake, while one that
/// re-enrolls owes nothing because the completion it was woken for is
/// provably gone.
/// `reattempt` is consulted only for a woken park; timeout and cancellation
/// end the call before any re-attempt exists, so their evidence value is
/// ignored input rather than a lattice case.
public func assessPortWaitParkOutcome(
  park: PortWaitParkEnd,
  reattempt: PortWaitReattemptEvidence,
  reattemptError: SyscallErrorCode = .internal
) -> PortWaitTerminalOutcome {
  switch park {
  case .timeout:
    return .timedOut
  case .cancelled:
    return .cancelled
  case .woken:
    switch reattempt {
    case .dequeued:
      return .success
    case .reenrolled:
      return .stillBlocked
    case .refused:
      return .refusedWithWakePassed(reattemptError)
    }
  }
}

// MARK: - Port.post

/// What copying the fixed 64-byte user packet produced. The copy follows
/// the preflight capability proof; the low half of the kind/flags word and
/// the timestamp word are ignored input because the kernel forces the user
/// completion kind and stamps the post time itself.
public enum PortPostCaptureEvidence: Equatable, Sendable {
  case captured
  case copyFaulted
}

/// Whether the port's bounded completion capacity can take one user post.
/// Capacity is reserved at submission time so a completion never needs to
/// allocate; a full port answers ShouldWait backpressure rather than
/// dropping or erroring the packet, because the poster may wait for room.
public enum PortPostCapacityEvidence: Equatable, Sendable {
  case room
  case full
}

/// The externally visible outcome of `Port.post`.
public enum PortPostEdgeOutcome: Equatable, Sendable {
  /// The packet is published with the forced user completion kind and the
  /// kernel's timestamp, and exactly one sleeper was woken. A port with no
  /// sleeper still counts the post as success: the wake edge is not a
  /// delivery promise to any particular thread.
  case posted
  case refused(SyscallErrorCode)
}

/// The ordered evidence edges of one `Port.post`.
public enum PortPostEdgeStep: Equatable, Sendable {
  /// Prove handle publication, Port type and the Write right before the
  /// user packet is copied.
  case preflightCapabilityResolution
  /// Copy the fixed packet into kernel storage.
  case capturePacket
  /// Authorize again under the port lock.
  case lockedCapabilityResolution
  /// Force the user completion kind, stamp the post time and measure the
  /// port's bounded completion capacity. Fullness is ShouldWait and
  /// publishes nothing.
  case measureCompletionCapacity
  /// Publish the packet into the completion queue and wake exactly one
  /// sleeper in the same serialized edge.
  case publishAndWakeOne
}

public struct PortPostEdgePlan: Equatable, Sendable {
  public var outcome: PortPostEdgeOutcome
  public var steps: [PortPostEdgeStep]

  public init(outcome: PortPostEdgeOutcome, steps: [PortPostEdgeStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate `Port.post`'s mutable edges after EX-271 validated the packet
/// span and copied lane shape. The packet contents other than the forced
/// fields are opaque input: every key, error, detail, flags and result bit
/// pattern is valid.
public func assessPortPostEdgeWire(
  preflight: PortAccessEndEvidence,
  capture: PortPostCaptureEvidence,
  locked: PortAccessEndEvidence,
  capacity: PortPostCapacityEvidence
) -> PortPostEdgePlan {
  var steps: [PortPostEdgeStep] = [.preflightCapabilityResolution]
  func finish(_ outcome: PortPostEdgeOutcome) -> PortPostEdgePlan {
    PortPostEdgePlan(outcome: outcome, steps: steps)
  }
  if let error = portAccessError(preflight) {
    return finish(.refused(error))
  }

  steps.append(.capturePacket)
  guard capture == .captured else {
    return finish(.refused(.invalidArgument))
  }

  steps.append(.lockedCapabilityResolution)
  if let error = portAccessError(locked) {
    return finish(.refused(error))
  }

  steps.append(.measureCompletionCapacity)
  guard capacity == .room else {
    return finish(.refused(.shouldWait))
  }

  steps.append(.publishAndWakeOne)
  return finish(.posted)
}
