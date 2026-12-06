import TarwinCallKernel
import TarwinIPC
import TarwinIPCObservers
import TarwinObject

/// The production object-lifecycle routing of the kernel's IPC objects: the
/// fan-out every kernel machine performs from its `CallMachine` and
/// `PortCallMachine` hooks to the spaces that own the objects. Every routing
/// rule here is one the audited machine hooks already require, gathered once
/// so a composition cannot wire half of them:
///
/// - `destroyedObject` is `CallMachine.destroy`: the last reference to an
///   object is gone. Channels, ports and timers each answer whether the
///   header is theirs, in constant work under any lock; the teardown itself
///   is the deferred settlement each space documents. True means an IPC
///   space claimed the object, so the machine forwards foreign objects to
///   the rest of the kernel only when this answers false.
/// - `lastHandleClosed` is `CallMachine.lastHandleClosed`: the last handle
///   name of an object closed in every table. Only channel ends and ports
///   keep state keyed by open names; timers do not, because a timer's
///   object destruction already withdraws its arming.
/// - `invalidatedName` is `CallMachine.invalidated`: closing, replacing or
///   transferring one handle name cancels the asynchronous operations
///   started through it (Tarwin §9.1). The port space owns the index from
///   (process, name) to the completion slots reserved through that name.
/// - `objectSignalsChanged` is `CallMachine.signalsChanged`: an object's
///   signal word changed, which the observer space reports to the lists of
///   the object's koid.
/// - `portQueueEvent` is `PortCallMachine.portEvent`: a repeating observer's
///   completion taken from its port (`rearm`) is evaluated again. The other
///   ring events are the entering thread's own turn traffic and have no
///   object-lifecycle owner.
/// - `cancelPortOperation` is `PortCallMachine.cancelOperation`: `Port.cancel`
///   reached a pending operation. Signal waits are kind 1 and timers kind
///   2; each space ignores every other kind, so the fan-out names both and
///   exactly one acts. Asynchronous channel calls are not routed here at
///   all: their cancellation is parked on the port as work a thread of the
///   caller carries out (`KernelCallRouting`).
/// - `disarmPortOperation` is `PortCallMachine.disarmOperation`: the port an
///   observer delivers to is being shut, so the observer leaves its object
///   and delivers nothing. A timer whose port is gone stops at its next
///   turn through the timer space's own delivery path.
/// - `processTerminated` is the IPC half of `CallMachine.terminated`: a
///   system service with a dedicated polling CPU loses the grant with its
///   process (Tarwin §10.5 rule 2), because the handle table the CPU locks
///   belongs to the dead process. The rings are handed back to
///   notifications by the polling CPU's next passes before the CPU is
///   free, exactly as `KernelPollSpace.revoke` specifies.
///
/// The value is a copyable arrangement of pointers: the spaces are pinned
/// kernel storage that outlive every hook routed here, exactly as for
/// `KernelObjectRingBackend`. Nothing is allocated and no lock ordering is
/// introduced: each method takes only the locks the space it fans out to
/// already takes for the same hook, in the same order.
@safe
public struct KernelObjectLifecycle {
  public let channels: UnsafePointer<KernelChannelSpace>
  public let ports: UnsafePointer<KernelPortSpace>
  public let observers: UnsafePointer<KernelObserverSpace>
  public let timers: UnsafePointer<KernelTimerSpace>
  /// The kernel's dedicated ring polling, or nil in a kernel without it:
  /// termination then revokes nothing.
  public let polling: UnsafePointer<KernelPollSpace>?

  /// The spaces are the kernel's pinned object pools, alive for every hook
  /// that can be routed through this value.
  // Invariant: the caller's pinning promise above is taken once; each hook
  // uses only the spaces it is documented to reach.
  public init(
    channels: UnsafePointer<KernelChannelSpace>, ports: UnsafePointer<KernelPortSpace>,
    observers: UnsafePointer<KernelObserverSpace>, timers: UnsafePointer<KernelTimerSpace>,
    polling: UnsafePointer<KernelPollSpace>? = nil
  ) {
    unsafe self.channels = channels
    unsafe self.ports = ports
    unsafe self.observers = observers
    unsafe self.timers = timers
    unsafe self.polling = polling
  }

  /// `CallMachine.destroy`: the last reference to `header` is gone. True
  /// when a channel, port or timer space claimed it; a false answer means
  /// the object is not IPC's and the machine routes it elsewhere. Constant
  /// work under any lock; each space's `settle` performs the teardown.
  // Invariant: the initializer's promise; the address is only located in
  // each space's slab, never followed, exactly as the spaces specify.
  @_semantics("tarwin.context.any")
  public func destroyedObject(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    if unsafe channels.pointee.destroy(header) { return true }
    if unsafe ports.pointee.destroy(header) { return true }
    if unsafe timers.pointee.destroy(header) { return true }
    return false
  }

  /// `CallMachine.lastHandleClosed`: the last name of `koid` closed
  /// everywhere. Channel ends and ports keep open-name state; every other
  /// kind is unaffected.
  // Invariant: the initializer's promise.
  @_semantics("tarwin.context.any")
  public func lastHandleClosed(koid: UInt64, kind: UInt32) {
    if kind == TarwinKind.channel { unsafe channels.pointee.lastHandleClosed(koid: koid) }
    if kind == TarwinKind.port { unsafe ports.pointee.lastHandleClosed(koid: koid) }
  }

  /// `CallMachine.invalidated`: the operations started through
  /// (process, name) are cancelled (Tarwin §9.1). Only queues under the
  /// closing process's handle-table lock; the port space's `settle` carries
  /// the cancellations out.
  // Invariant: the initializer's promise.
  @_semantics("tarwin.context.any")
  public func invalidatedName(process: UInt64, name: UInt64) {
    unsafe ports.pointee.invalidated(process: process, name: name)
  }

  /// `CallMachine.signalsChanged`: the object's signal word changed. Only
  /// sets the observer space's flag, whatever lock the hook is called
  /// under; delivery is the space's `settle`.
  // Invariant: the initializer's promise; the header is the live object
  // the kernel reported, so its koid is readable.
  @_semantics("tarwin.context.any")
  public func objectSignalsChanged(_ object: UnsafePointer<ObjectHeader>) {
    unsafe observers.pointee.signalsChanged(koid: object.pointee.koid)
  }

  /// `PortCallMachine.portEvent`: a repeating observer's completion was
  /// taken from its port, so the observer is evaluated again. Readiness is
  /// the port context's own and the ring events belong to the entering
  /// thread's turn; neither has an object-lifecycle owner.
  // Invariant: the initializer's promise.
  @_semantics("tarwin.context.any")
  public func portQueueEvent(_ event: PortQueueEvent) {
    if case .rearm(_, let operation) = event { unsafe observers.pointee.consumed(operation) }
  }

  /// `PortCallMachine.cancelOperation`: `Port.cancel` reached a pending
  /// operation. Each space answers only its own kind (signal waits are
  /// kind 1, timers kind 2), so naming both completes exactly the one
  /// owner. The operation of an asynchronous channel call never arrives
  /// here: it is parked on the port as work when it is cancelled.
  // Invariant: the initializer's promise.
  @_semantics("tarwin.context.any")
  public func cancelPortOperation(port: UInt64, source: UInt64, operation: PortOperation) {
    unsafe observers.pointee.cancelled(operation)
    unsafe timers.pointee.cancelled(operation)
  }

  /// `PortCallMachine.disarmOperation`: the port is being shut. A signal
  /// observer that delivered to it is taken off its object; a timer's
  /// arming ends through the timer space's own delivery path when it next
  /// turns.
  // Invariant: the initializer's promise.
  @_semantics("tarwin.context.any")
  public func disarmPortOperation(port: UInt64, source: UInt64, operation: PortOperation) {
    unsafe observers.pointee.portClosed(operation)
  }

  /// The IPC half of `CallMachine.terminated`: the process's dedicated
  /// polling CPU grant is revoked (Tarwin §10.5 rule 2). The answer is nil
  /// in a kernel without polling, and `.notGranted` for a process that
  /// never held a CPU. While rings are still polled the CPU keeps running
  /// passes until each has had the turn that restores its notifications.
  // Invariant: the initializer's promise.
  @discardableResult
  public func processTerminated<M: CallMachine>(process: UInt64, machine: M) -> RingPollRevocation? {
    guard let polling = unsafe polling else { return nil }
    return unsafe polling.pointee.revoke(process: process, machine: machine)
  }
}
