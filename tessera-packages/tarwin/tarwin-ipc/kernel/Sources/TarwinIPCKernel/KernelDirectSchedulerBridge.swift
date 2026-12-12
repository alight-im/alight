import TarwinIPCChannels
import TarwinObject
import TarwinSched
import TarwinSchedKernel

// The kernel scheduler's direct-operation CPU is the production
// implementation of the IPC boundary's direct switch (Tarwin §16.4): the
// operations and tokens have the same meanings, but tarwin-sched is a lower
// layer and cannot name this protocol. Stating the conformance here keeps a
// composing kernel from duplicating the scheduler's audited transition in
// adaptor code. The only witness that is not already spelled the same is
// the fused reply-and-wait: the scheduler's `replyAndWait` returns its own
// result type, which is converted case-for-case into the IPC boundary's.
extension KernelDirectCPU: @retroactive DirectSwitchCPU {
  /// Convert the production scheduler's fused reply-and-wait outcome into
  /// the IPC boundary's result. Every other requirement is witnessed by the
  /// operation of the same name on `KernelDirectCPU`.
  @_semantics("tarwin.context.any")
  public mutating func replyAndWaitResult(
    _ loan: Donation, now: UInt64, deliver: () -> Bool
  ) -> DirectSwitchReplyWait<Receiver> {
    kernelDirectReplyWait(replyAndWait(loan, now: now, deliver: deliver))
  }
}

// The production scheduler already has the explicit terminal-cause forms
// required by `DirectSwitchEndingCPU`: its `KernelDirectEnd` distinguishes
// ordinary resumption, deadline and cancellation, and its overloads write
// exactly that value into the resuming thread's direct-operation record.
// Stating the conformance here lets IPC's portable timer and cancellation
// paths use those overloads without depending on a concrete platform.
extension KernelDirectCPU: @retroactive DirectSwitchEndingCPU {}

/// The case-for-case conversion at the composition edge. It is separate
/// from the conformance so tests can exercise it without standing up a
/// processor; the operation producing `outcome` is tested with the
/// production scheduler.
@_semantics("tarwin.context.any")
func kernelDirectReplyWait(
  _ outcome: BootstrapCPU.ReplyWait
) -> DirectSwitchReplyWait<BootstrapCPU.Receiver> {
  switch outcome {
  case .failed:
    return .failed
  case .replied:
    return .replied
  case .parked(let receiver):
    return .parked(receiver)
  }
}

extension KernelScheduler {
  /// `ServiceCallMachine.onCPU` over the production scheduler's direct
  /// operation. `.max` is IPC's no-deadline word and arms no timer. A finite
  /// deadline uses the scheduler's ordinary tolerance choice for the
  /// caller's class. The body receives the processor index in the unsigned
  /// shape the IPC machine boundary uses.
  ///
  /// `direct` refuses only when the composition enters it nested, asks for
  /// a timed wait from idle, or gives a processor too few timer slots for
  /// its threads. All three break the kernel composition's invariant, so
  /// they are the scheduler's timer-refusal fault rather than an IPC error.
  @_semantics("tarwin.context.any")
  public func serviceOnCPU<R>(
    deadline: UInt64, _ body: (inout KernelDirectCPU<Platform>, UInt32) -> R
  ) -> (R, ServiceResume) {
    let outcome = direct(deadline: deadline == .max ? nil : deadline) { queue in
      body(&queue, UInt32(queue.cpu))
    }
    guard let (result, end) = outcome else { Platform.fault(.timerRefused) }
    return (result, kernelServiceResume(end))
  }
}

/// Why a thread returned from the scheduler's direct operation, as IPC's
/// service machine reports it.
@_semantics("tarwin.context.any")
func kernelServiceResume(_ end: KernelDirectEnd) -> ServiceResume {
  switch end {
  case .resumed:
    return .resumed
  case .deadline:
    return .timeout
  case .cancelled:
    return .cancelled
  }
}

/// The service-call pieces of the production scheduler's timer hooks.
///
/// A composing platform owns the timer object space and calls these helpers
/// from the two scheduler hooks after it has formed the Monotonic-clock
/// `now` used throughout IPC. They are small rather than hidden inside the
/// platform: the exact terminal-cause and exact-thread rules are IPC state,
/// while interrupt routing and fault policy remain platform composition.
public enum KernelServiceDeadlineBridge {
  /// Handle `KernelSchedulerPlatform.directWaitExpired` for one thread.
  /// A parked `Service.receive` receiver is withdrawn first because its
  /// registration names the exact thread. If none exists, the thread may be
  /// the caller of a donated call whose direct operation carried this
  /// deadline; that donation is expired only when its own deadline is due.
  /// The result is false when neither exact state was live, which is an
  /// inconsistency between the scheduler timer and the service space rather
  /// than a condition to retry.
  // Invariant: `services` is the pinned service space whose CPU array is
  // indexed by the scheduler processor index, and `queue` is the token the
  // scheduler supplied for this interrupt.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func directWaitExpired<Platform: KernelSchedulerPlatform>(
    _ thread: UInt64, on queue: inout KernelDirectCPU<Platform>,
    services: UnsafePointer<KernelServiceSpace<KernelDirectCPU<Platform>>>, now: UInt64
  ) -> Bool {
    let cpu = UInt32(queue.cpu)
    if unsafe services.pointee.withdraw(
      thread: thread, cpu: &queue, on: cpu, now: now, end: .deadline)
    {
      return true
    }
    return unsafe services.pointee.expire(
      thread: thread, cpu: &queue, on: cpu, now: now, end: .deadline)
  }

  /// End the synchronous-service direct wait of a thread being stopped.
  /// Receiver withdrawal is tried first because a parked `Service.receive`
  /// registration names the exact thread. If none exists, an outstanding
  /// donation whose caller is that exact thread is cancelled; unrelated
  /// receivers and callers are never used as substitutes.
  // Invariant: As for `directWaitExpired`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func cancelWait<Platform: KernelSchedulerPlatform>(
    _ thread: UInt64, on queue: inout KernelDirectCPU<Platform>,
    services: UnsafePointer<KernelServiceSpace<KernelDirectCPU<Platform>>>, now: UInt64
  ) -> Bool {
    let cpu = UInt32(queue.cpu)
    if unsafe services.pointee.withdraw(
      thread: thread, cpu: &queue, on: cpu, now: now, end: .cancelled)
    {
      return true
    }
    return unsafe services.pointee.cancel(
      thread: thread, cpu: &queue, on: cpu, now: now, end: .cancelled)
  }

  /// Drain due donated service calls on one CPU. This heap drain is the
  /// bounded fallback for compositions that fold service deadlines into a
  /// timer-object owner; a donation that is ended because its deadline
  /// passed resumes its caller with the scheduler's explicit `.deadline`
  /// terminal cause. A composition chooses either this owner or the direct
  /// operation's own timer as the authority for a donation: the first
  /// revocation consumes the token, so arming both and acting on both makes
  /// the second observe composition-inconsistent state. The return is the
  /// exact number of donations revoked.
  // Invariant: As for `directWaitExpired`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func expireCalls<Platform: KernelSchedulerPlatform>(
    on queue: inout KernelDirectCPU<Platform>,
    services: UnsafePointer<KernelServiceSpace<KernelDirectCPU<Platform>>>,
    now: UInt64, limit: Int = .max
  ) -> Int {
    unsafe services.pointee.expire(
      cpu: &queue, on: UInt32(queue.cpu), now: now, end: .deadline, limit: limit)
  }

  /// The next finite donated-call deadline on one CPU, or nil. A platform
  /// uses this when it has chosen the heap-owning expiry composition described
  /// at `expireCalls` and folds those deadlines into its timer wake plan.
  // Invariant: As for `directWaitExpired`.
  @_semantics("tarwin.context.any")
  public static func nextDeadline<Platform: KernelSchedulerPlatform>(
    on cpu: UInt32,
    services: UnsafePointer<KernelServiceSpace<KernelDirectCPU<Platform>>>
  ) -> UInt64? {
    unsafe services.pointee.nextDeadline(on: cpu)
  }
}

/// The production scheduler half of a service-work remote-call interrupt.
public enum KernelServiceWorkBridge {
  /// Drain service work addressed to the current CPU. The scheduler's
  /// no-deadline direct operation is explicitly legal from a processor's
  /// interrupt/idle context and is the only composition edge that can form
  /// the pinned `KernelDirectCPU` token `KernelServiceSpace.runWork` needs.
  /// `now` is the composition's Monotonic clock sample.
  ///
  /// `notify` is the service machine's onward cross-CPU notification edge
  /// (normally the pinned two-request remote-call router). It may run while
  /// a channel or service lock is held, so it must obey the same no-lock,
  /// no-allocation interrupt-context rules as the original notification.
  // Invariant: this is not nested in another scheduler direct operation;
  // `services` is the pinned service space whose CPU array is indexed by the
  // scheduler processor index. `retire` and `notify` are the composition's
  // bounded interrupt-context edges.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func runWork<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>,
    services: UnsafePointer<KernelServiceSpace<KernelDirectCPU<Platform>>>,
    now: UInt64, limit: Int = .max,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UInt32) -> Void
  ) -> Int {
    scheduler.serviceOnCPU(deadline: .max) { queue, index in
      unsafe services.pointee.runWork(
        cpu: &queue, on: index, now: now, limit: limit, retire: retire, notify: notify)
    }.0
  }
}

/// The complete production service-notification edge: posting, raising the
/// architecture interrupt and draining through the scheduler's direct CPU.
/// The object is a small copyable composition handle; the router, scheduler
/// and service space remain pinned in kernel storage.
@safe
public struct KernelServiceNotificationEdge<Platform: KernelSchedulerPlatform>: @unchecked Sendable {
  public let router: UnsafePointer<KernelServiceNotificationRouter>

  // Invariant: `router` is pinned for every use of this handle and covers
  // exactly the scheduler's processor indices.
  @_semantics("tarwin.context.any")
  public init(router: UnsafePointer<KernelServiceNotificationRouter>) {
    unsafe self.router = router
  }

  /// `ServiceCallMachine.notifyService` over the pinned two-request router.
  /// The queue post and interprocessor interrupt are the whole operation:
  /// it is legal in interrupt context and under a channel lock. A CPU outside
  /// the router, or a remote-call interrupt transport refusal after the post
  /// proved this caller owed one, is composition corruption rather than a
  /// service error.
  @_semantics("tarwin.context.any")
  public func notify(cpu: UInt32) {
    guard let index = Int(exactly: cpu) else { Platform.fault(.machineCompositionInvalid) }
    switch unsafe router.pointee.post(on: index) {
    case .queued(let interruptTarget):
      if interruptTarget, !Platform.sendRemoteCall(to: index) {
        Platform.fault(.machineCompositionInvalid)
      }
    case .covered:
      break
    case .unavailable:
      Platform.fault(.machineCompositionInvalid)
    }
  }

  /// Handle one remote-call interrupt for service work on `cpu`. Every
  /// retired request drains the service space through a no-deadline scheduler
  /// direct operation; onward notifications use this same edge. Returns nil
  /// when the CPU is outside the router.
  // Invariant: as for `KernelServiceWorkBridge.runWork`; this runs on `cpu`
  // in the architecture's remote-call interrupt path.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func interrupt(
    on cpu: UInt32,
    scheduler: KernelScheduler<Platform>,
    services: UnsafePointer<KernelServiceSpace<KernelDirectCPU<Platform>>>,
    now: UInt64, limit: Int = .max,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Int? {
    guard let index = Int(exactly: cpu) else { return nil }
    return unsafe router.pointee.interrupt(on: index) {
      _ = unsafe KernelServiceWorkBridge.runWork(
        scheduler: scheduler, services: services, now: now, limit: limit,
        retire: retire, notify: { self.notify(cpu: $0) })
    }
  }

  /// Positive pending-work evidence for architectures that multiplex one
  /// interprocessor interrupt between several dedicated queues.
  @_semantics("tarwin.context.any")
  public func hasPendingCalls(on cpu: UInt32) -> Bool? {
    guard let index = Int(exactly: cpu) else { return nil }
    return unsafe router.pointee.hasPendingCalls(on: index)
  }
}
