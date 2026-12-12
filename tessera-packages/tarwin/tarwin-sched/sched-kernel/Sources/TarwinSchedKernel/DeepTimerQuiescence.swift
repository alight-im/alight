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
