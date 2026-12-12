import KCore

/// The result of asking a CPU to drain synchronous-service work.
public enum KernelServiceNotificationPost: Equatable, Sendable {
  /// A request entered the target's dedicated remote-call queue. As in
  /// KCore, `interruptTarget` is true exactly when this poster owes the
  /// architecture's remote-call interrupt.
  case queued(interruptTarget: Bool)
  /// No new request was needed: both pinned requests were already busy. On
  /// one target CPU at most one busy request can be executing, so the other
  /// is still queued (or is only being linked before its queueing becomes
  /// visible); either way a later scan covers the work this post reports.
  case covered
  /// The CPU is outside the pinned remote-call set.
  case unavailable
}

/// Dedicated remote-call queues for synchronous-service work notification
/// (Tarwin §16.4 over §18.3).
///
/// A writer of a bound channel end may queue work for a receiver parked on
/// another CPU while itself running in a channel lock section, in an
/// interrupt, or on an exception stack. It therefore cannot run that CPU's
/// service work directly and cannot allocate a notification. This object
/// owns two pinned `KernelRemoteCall` requests per target CPU and posts one
/// to that CPU's dedicated queue.
///
/// Two requests are the exact coalescing bound. One request would have a
/// lost-wake window: work posted while the request was executing but after
/// its scan would find it busy and could not post another. With two, when
/// both are busy at most one is executing on the single target CPU; the
/// other is queued or is being linked, so its later scan observes the new
/// work. When only one is busy the other is posted. The queue remains
/// dedicated to this one routine, so no unrelated remote operation can
/// starve or confuse that handshake.
///
/// The object owns no memory: the composition supplies pinned, uninitialized
/// queue and request storage whose lifetime covers every CPU that can send
/// or receive these notifications.
@safe
public struct KernelServiceNotificationRouter: ~Copyable, @unchecked Sendable {
  /// Routine identity carried in every queue entry this object posts. The
  /// queues are dedicated to service work, so this value needs to be unique
  /// only within them.
  public static var serviceWorkRoutine: UInt64 { 1 }

  private let queues: UnsafeMutableBufferPointer<KernelRemoteCallQueue>
  private let calls: UnsafeMutableBufferPointer<KernelRemoteCall>

  /// Initialize one queue per CPU and two pinned requests per CPU. Nil when
  /// the CPU count is empty or `calls` is not exactly twice `queues`.
  // Invariant: the caller of this `@unsafe` initializer vouches that both
  // buffers name disjoint, uninitialized, pinned storage of their exact
  // element types and that the storage remains exclusively owned by this
  // composition until no CPU can post or receive through it.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    initializingQueues queues: UnsafeMutableBufferPointer<KernelRemoteCallQueue>,
    serviceCalls calls: UnsafeMutableBufferPointer<KernelRemoteCall>
  ) {
    guard !queues.isEmpty, calls.count == queues.count * 2,
      let queueBase = queues.baseAddress, let callBase = calls.baseAddress
    else { return nil }
    for index in queues.indices {
      unsafe queueBase.advanced(by: index).initialize(to: KernelRemoteCallQueue())
    }
    for index in calls.indices {
      unsafe callBase.advanced(by: index).initialize(to: KernelRemoteCall())
    }
    unsafe self.queues = unsafe queues
    unsafe self.calls = unsafe calls
  }

  /// Processors covered by the pinned storage.
  @_semantics("tarwin.context.any")
  public var cpuCount: Int { unsafe queues.count }

  @unsafe private func queue(on cpu: Int) -> UnsafeMutablePointer<KernelRemoteCallQueue>? {
    let count = unsafe queues.count
    guard cpu >= 0, cpu < count, let base = unsafe queues.baseAddress else { return nil }
    return unsafe base.advanced(by: cpu)
  }

  @unsafe private func call(on cpu: Int, phase: Int) -> UnsafeMutablePointer<KernelRemoteCall>? {
    let count = unsafe queues.count
    guard cpu >= 0, cpu < count, let base = unsafe calls.baseAddress else { return nil }
    return unsafe base.advanced(by: cpu * 2 + phase)
  }

  /// Whether the processor's queue positively has a service notification.
  /// Nil means the processor is outside this composition. Architectures that
  /// multiplex their remote-call interrupt use this positive check before
  /// treating an empty drain as corruption; a post after an empty observation
  /// sees an empty queue and sends its own interrupt.
  @_semantics("tarwin.context.any")
  public func hasPendingCalls(on cpu: Int) -> Bool? {
    guard let queue = unsafe queue(on: cpu) else { return nil }
    return unsafe !queue.pointee.isEmpty()
  }

  /// Ask `cpu` to drain synchronous-service work. The operation is wait-free
  /// apart from the bounded compare-exchange retry in KCore, allocates
  /// nothing and takes no lock, so it is legal in every context in which a
  /// channel writer may discover remote service work.
  // Invariant: as the initializer; each pinned request is not reused until
  // the receiver retires it, exactly as `KernelRemoteCall` requires.
  @_semantics("tarwin.context.any")
  public func post(on cpu: Int) -> KernelServiceNotificationPost {
    guard let queue = unsafe queue(on: cpu) else { return .unavailable }
    for phase in 0..<2 {
      guard let request = unsafe call(on: cpu, phase: phase) else { return .unavailable }
      switch unsafe queue.pointee.post(
        request, routine: Self.serviceWorkRoutine, argument: UInt64(UInt(bitPattern: cpu)))
      {
      case .queued(let interruptTarget):
        return .queued(interruptTarget: interruptTarget)
      case .busy:
        continue
      }
    }
    return .covered
  }

  /// Drain this CPU's dedicated service-notification queue from its
  /// remote-call interrupt. `work` runs once per retired request; duplicate
  /// requests are harmless because service-work draining is idempotent and
  /// bounded by the service space. The return is the number retired, or nil
  /// when the CPU is outside the composition.
  ///
  /// Routine and target words are validated before `work` runs. A mismatch
  /// is impossible without memory corruption or a foreign post to this
  /// dedicated queue, both of which break the composition's invariant.
  // Invariant: this runs on the CPU that owns the queue, as KCore requires;
  // `work` is bounded interrupt-context service settlement supplied by the
  // composition.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func interrupt(on cpu: Int, work: () -> Void) -> Int? {
    guard let queue = unsafe queue(on: cpu) else { return nil }
    return unsafe queue.pointee.drain { routine, argument in
      precondition(
        routine == Self.serviceWorkRoutine && argument == UInt64(UInt(bitPattern: cpu)),
        "a foreign remote call entered the dedicated service-work queue")
      work()
    }
  }
}
