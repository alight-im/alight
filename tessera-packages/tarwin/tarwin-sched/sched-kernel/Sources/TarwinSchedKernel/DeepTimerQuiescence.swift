import KCore

/// The result of posting one owner-local deep-comparator quiescence call.
/// `.busy` means an earlier call for the same processor has not retired; it
/// is already the same idempotent operation, so the caller can wait for it
/// rather than posting another. `.unavailable` means the processor is outside
/// the pinned remote-call set.
public enum KernelSchedulerDeepTimerQuiescencePost: Equatable, Sendable {
  case queued(interruptTarget: Bool)
  case busy
  case unavailable
}

/// How a machine may repeat remote-call transport while one quiescence call
/// is still queued. `.firstEmptyOnly` is the exact policy of a dedicated
/// architectural interrupt whose extra delivery would appear as an empty
/// drain: only the poster the queue itself named as owing the interrupt may
/// send it. `.everyPendingPost` is for a transport whose redundant drain is
/// harmless and whose send operation can positively refuse an offline or
/// stopped target without cancelling the queued call; every waiter may
/// re-present that still-pending call.
public enum KernelSchedulerDeepTimerQuiescenceInterruptPolicy: Equatable, Sendable {
  case firstEmptyOnly
  case everyPendingPost
}

/// The exact gate at which waiting for owner-local quiescence ended.
/// `.transportRefused` means this operation still owed transport evidence
/// when its bounded wait ended; `.expired` means the operation no longer
/// owed that evidence — it had been accepted, or the machine's policy had
/// exactly assigned it to another poster — but the owner did not retire the
/// call in time. Only `.quiesced` is positive evidence for a hotplug
/// continuation.
public enum KernelSchedulerDeepTimerQuiescenceWait: Equatable, Sendable {
  case quiesced
  case unavailable
  case transportRefused
  case expired
}

/// Dedicated per-processor remote-call queues for deep-timer hotplug
/// quiescence (sections 12.8 and 18.3). The object owns no memory: a machine
/// composition initializes it over pinned queue and call storage whose
/// lifetime covers every CPU that can receive the calls. Each processor has
/// one queue and one pinned quiescence call because hotplug transitions are
/// serialized; `KernelRemoteCall`'s ownership rule therefore remains exact
/// even when the poster and receiver are different CPUs.
///
/// The queues are dedicated to the deep-timer routine. A kernel that needs
/// unrelated remote operations composes its own queues rather than weakening
/// the routine-validation failure here. The receiver drains this object from
/// its architecture's remote-call interrupt; the routine itself is one
/// bounded owner-local comparator write and is legal on the exception stack.
@safe
public struct KernelSchedulerDeepTimerRemoteCalls<Platform: KernelSchedulerPlatform>: ~Copyable,
  @unchecked Sendable
{
  /// Routine identity carried in every queue entry this object posts.
  public static var deepTimerQuiescenceRoutine: UInt64 { 1 }

  private let queues: UnsafeMutableBufferPointer<KernelRemoteCallQueue>
  private let quiesceCalls: UnsafeMutableBufferPointer<KernelRemoteCall>

  /// Initialize every queue and call in caller-owned pinned storage. Nil when
  /// the processor counts differ or are empty. The buffers may be backed by
  /// any pinned memory; they are initialized exactly once here and are never
  /// copied or deinitialized by this object.
  // Invariant: the caller of this `@unsafe` initializer vouches that both
  // buffers name disjoint, uninitialized, pinned storage of their exact
  // element types and that the storage remains exclusively owned by this
  // composition until no CPU can post or receive through it.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    initializingQueues queues: UnsafeMutableBufferPointer<KernelRemoteCallQueue>,
    quiesceCalls: UnsafeMutableBufferPointer<KernelRemoteCall>
  ) {
    guard !queues.isEmpty, queues.count == quiesceCalls.count else { return nil }
    guard let queueBase = queues.baseAddress, let callBase = quiesceCalls.baseAddress
    else { return nil }
    for index in queues.indices {
      unsafe queueBase.advanced(by: index).initialize(to: KernelRemoteCallQueue())
      unsafe callBase.advanced(by: index).initialize(to: KernelRemoteCall())
    }
    unsafe self.queues = unsafe queues
    unsafe self.quiesceCalls = unsafe quiesceCalls
  }

  /// The processor count covered by the pinned storage.
  @_semantics("tarwin.context.any")
  public var cpuCount: Int { unsafe queues.count }

  @unsafe private func queue(on cpu: Int) -> UnsafeMutablePointer<KernelRemoteCallQueue>? {
    let count = unsafe queues.count
    guard cpu >= 0, cpu < count, let base = unsafe queues.baseAddress else { return nil }
    return unsafe base.advanced(by: cpu)
  }

  @unsafe private func quiesceCall(on cpu: Int) -> UnsafeMutablePointer<KernelRemoteCall>? {
    let count = unsafe quiesceCalls.count
    guard cpu >= 0, cpu < count, let base = unsafe quiesceCalls.baseAddress else { return nil }
    return unsafe base.advanced(by: cpu)
  }

  /// Whether the processor's queue positively has a call. Nil means the
  /// processor is outside the composition. Architectures that multiplex this
  /// interrupt with another inter-processor message use this to avoid treating
  /// an empty drain as corruption; a post after the empty observation sees an
  /// empty queue and sends its own interrupt.
  @_semantics("tarwin.context.any")
  public func hasPendingCalls(on cpu: Int) -> Bool? {
    guard let queue = unsafe queue(on: cpu) else { return nil }
    return unsafe !queue.pointee.isEmpty()
  }

  /// Post owner-local comparator quiescence to `cpu`. The result's
  /// `interruptTarget` is exactly the queue's first-empty evidence: when it is
  /// true the caller owes `sendQuiescenceInterrupt(on:)`, and when false an
  /// earlier interrupt is already due and will drain this call too.
  // Invariant: as the initializer; the pinned call is not reused until the
  // receiver retires it.
  @_semantics("tarwin.context.any")
  public func postQuiescence(on cpu: Int) -> KernelSchedulerDeepTimerQuiescencePost {
    guard let queue = unsafe queue(on: cpu), let call = unsafe quiesceCall(on: cpu)
    else { return .unavailable }
    let posted = unsafe queue.pointee.post(
      call, routine: Self.deepTimerQuiescenceRoutine, argument: UInt64(cpu))
    switch posted {
    case .busy: return .busy
    case .queued(let interruptTarget): return .queued(interruptTarget: interruptTarget)
    }
  }

  /// Send the architecture's remote-call interrupt after a post said this
  /// caller owed it. False is exact transport evidence; the queued call is
  /// still owned by the receiver queue and the hotplug caller may retry this
  /// bounded send until the machine accepts it.
  @_semantics("tarwin.context.any")
  public func sendQuiescenceInterrupt(on cpu: Int) -> Bool {
    let count = unsafe queues.count
    guard cpu >= 0, cpu < count else { return false }
    return Platform.sendRemoteCall(to: cpu)
  }

  /// Whether the processor's pinned quiescence call has retired. This is
  /// completion evidence only after `postQuiescence` or `.busy` established
  /// that the operation is in flight; before the first post every call is
  /// trivially idle. The atomic retirement in `KernelRemoteCall` is the
  /// release/acquire edge that publishes the owner's comparator write to the
  /// hotplug controller.
  @_semantics("tarwin.context.any")
  public func quiesced(on cpu: Int) -> Bool {
    guard let call = unsafe quiesceCall(on: cpu) else { return false }
    return unsafe call.pointee.isIdle()
  }

  /// Post quiescence and wait for exact owner retirement in one bounded
  /// operation. `send` is the machine's transport for one target and follows
  /// `interruptPolicy`; `now` is a monotonic counter in the caller's chosen
  /// units that advances while the machine executes, and `timeoutTicks` is
  /// the total budget for both transport establishment and owner retirement.
  /// Unsigned subtraction makes
  /// a wrapping counter exact. `spin` is the machine's bounded pause or its
  /// deadlock-avoiding remote-call wait step.
  ///
  /// A transport refusal is not cancellation: the pinned call remains queued.
  /// For `.firstEmptyOnly` this operation itself retries an owed send until
  /// the budget ends, so transient refusal does not strand the call behind a
  /// poster that can no longer establish interrupt evidence; a later waiter
  /// behind `.busy` may wait for that poster's accepted transport but must
  /// not duplicate a dedicated architectural interrupt. For
  /// `.everyPendingPost`, a waiter behind `.busy` may present the still
  /// pending queue as well, which is how closure and message transports
  /// recover from a target that was offline when an earlier poster tried.
  /// Repeating successful sends stops at the first acceptance; redundant
  /// interrupts are not generated merely because retirement is slow.
  // Invariant: as `postQuiescence`. The closures are synchronous and never
  // escape this bounded wait; their implementations uphold the same
  // allocation-free, non-sleeping remote-call transport contract.
  @_semantics("tarwin.context.any")
  public func waitForQuiescence(
    on cpu: Int, interruptPolicy: KernelSchedulerDeepTimerQuiescenceInterruptPolicy,
    timeoutTicks: UInt64, now: () -> UInt64,
    send: (Int) -> Bool, spin: () -> Void
  ) -> KernelSchedulerDeepTimerQuiescenceWait {
    let posted = postQuiescence(on: cpu)
    var owesTransport: Bool
    switch posted {
    case .unavailable:
      return .unavailable
    case .queued(let interruptTarget):
      switch interruptPolicy {
      case .firstEmptyOnly:
        owesTransport = interruptTarget
      case .everyPendingPost:
        // A closure/message transport has no raw vector beneath it that an
        // earlier poster can still be trusted to have established. Sending
        // for every accepted queue post makes an offline-target retry exact;
        // the transport's redundant drain of the dedicated queue is empty
        // and harmless.
        owesTransport = true
      }
    case .busy:
      switch interruptPolicy {
      case .firstEmptyOnly:
        // The earlier poster remains the exact owner of a dedicated
        // architectural interrupt. A duplicate could become an empty drain
        // and be indistinguishable from machine-composition corruption.
        owesTransport = false
      case .everyPendingPost:
        owesTransport = hasPendingCalls(on: cpu) == true
      }
    }

    let start = now()
    while !quiesced(on: cpu) {
      guard now() &- start < timeoutTicks else {
        return owesTransport ? .transportRefused : .expired
      }
      if owesTransport {
        if send(cpu) {
          owesTransport = false
        } else {
          spin()
          continue
        }
      }
      spin()
    }
    return .quiesced
  }

  /// Drain every remote call queued for this processor. The architecture
  /// invokes this from its remote-call interrupt after finishing or
  /// acknowledging the interrupt in a way that lets a concurrent post raise
  /// the next one. Any entry that is not this object's exact CPU-bound
  /// quiescence routine is machine-composition corruption: these queues are
  /// dedicated and no fallback may silently skip remote work.
  // Invariant: every pointer the queue yields belongs to the pinned call
  // storage initialized here or corruption the fault path stops on.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func interrupt(on cpu: Int) -> Int {
    guard let queue = unsafe queue(on: cpu) else { Platform.fault(.processorMissing) }
    return unsafe queue.pointee.drain { routine, argument in
      guard routine == Self.deepTimerQuiescenceRoutine, argument == UInt64(cpu)
      else { Platform.fault(.machineCompositionInvalid) }
      Platform.quiesceDeepTimerComparatorOnOwner(cpu)
    }
  }
}
