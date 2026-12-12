import TarwinCallKernel
import TarwinIPC
import TarwinIPCObservers
import TarwinIPCServices
import TarwinObject
import TarwinSync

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
/// - `processTerminated` is the IPC half of `CallMachine.terminated`: while
///   the kernel-owned boot window is live, a dead boot service is attributed
///   by exact process object identity and withdrawn from discovery before
///   init could mistake it for a live service. Independently, a system
///   service with a dedicated polling CPU loses the grant with its process
///   (Tarwin §10.5 rule 2), because the handle table the CPU locks belongs
///   to the dead process. The rings are handed back to notifications by the
///   polling CPU's next passes before the CPU is free, exactly as
///   `KernelPollSpace.revoke` specifies.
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
  /// The boot service registry while the kernel-owned boot window is live,
  /// or nil after tessera.init has taken over service supervision. The table
  /// is mutable because death attribution withdraws the dead registration
  /// exactly once. A composition binds it here only after `BootChain.run` has
  /// finished every registration and before it starts the first service
  /// thread: while the chain itself is writing the table there is no safe
  /// concurrent termination attribution, and after the chain there are no
  /// registrations left to race the death withdrawals the lock serializes.
  public let bootServices: UnsafeMutablePointer<BootServiceTable>?
  /// The leaf lock serializing boot-registry mutation. Process termination
  /// finalization can run for different processes on different CPUs after
  /// their individual process locks have been released, so object identity
  /// attribution cannot rely on termination being globally serial. The lock
  /// protects only the fixed boot table and its bounded name copy.
  public let bootServicesLock: UnsafePointer<KernelSpinLock>?

  /// The spaces are the kernel's pinned object pools, alive for every hook
  /// that can be routed through this value. When `bootServices` is present it
  /// is pinned boot-window storage serialized by `bootServicesLock`.
  // Invariant: the caller's pinning promise above is taken once; each hook
  // uses only the spaces it is documented to reach.
  public init(
    channels: UnsafePointer<KernelChannelSpace>, ports: UnsafePointer<KernelPortSpace>,
    observers: UnsafePointer<KernelObserverSpace>, timers: UnsafePointer<KernelTimerSpace>,
    polling: UnsafePointer<KernelPollSpace>? = nil,
    bootServices: UnsafeMutablePointer<BootServiceTable>? = nil,
    bootServicesLock: UnsafePointer<KernelSpinLock>? = nil
  ) {
    let noBootServices = unsafe bootServices == nil
    let hasBootServicesLock = unsafe bootServicesLock != nil
    precondition(
      noBootServices || hasBootServicesLock,
      "a boot service registry without its mutation lock cannot be terminated into")
    unsafe self.channels = channels
    unsafe self.ports = ports
    unsafe self.observers = observers
    unsafe self.timers = timers
    unsafe self.polling = polling
    unsafe self.bootServices = bootServices
    unsafe self.bootServicesLock = bootServicesLock
  }

  /// `CallMachine.destroy`: the last reference to `header` is gone. True
  /// when a channel, port or timer space claimed it; a false answer means
  /// the object is not IPC's and the machine routes it elsewhere. Constant
  /// work under any lock; each space's `settle` performs the teardown.
  ///
  /// While the kernel-owned boot window is live, destruction of a channel
  /// end is also endpoint death attribution: the registration still
  /// discoverable through that endpoint is withdrawn and named exactly as
  /// `processTerminated` names a dead boot service. The lookup cannot hit a
  /// consumed endpoint because consumption retired discovery before the end
  /// moved into a startup message; its later close belongs to the consumer.
  /// `bootDeathReport` is per-destruction-lane storage, never shared between
  /// processors that can destroy objects concurrently. Attribution runs even
  /// when either output is absent, because withdrawal is object-lifecycle
  /// state rather than logging.
  // Invariant: the initializer's promise. The address is only located in
  // each space's slab; once the channel space has claimed it, the immutable
  // koid of the still-pinned slab header is read for exact endpoint
  // attribution. The boot registry lock is a leaf and is never held across
  // any object-space call.
  @_semantics("tarwin.context.any")
  public func destroyedObject(
    _ header: UnsafePointer<ObjectHeader>,
    bootDeathReport report: UnsafeMutableBufferPointer<UInt8>? = nil,
    bootServiceDeath outcome: UnsafeMutablePointer<BootServiceDeathOutcome>? = nil
  ) -> Bool {
    var attribution = BootServiceDeathOutcome.notBootService
    let channelOwned = unsafe channels.pointee.destroy(header)
    if channelOwned, let registry = unsafe bootServices, let lock = unsafe bootServicesLock {
      unsafe lock.pointee.lock()
      if let report = unsafe report {
        attribution = unsafe BootServiceDeath.endpointClosed(
          unsafe header.pointee.koid, registry: &registry.pointee, report: report)
      } else {
        let empty = unsafe UnsafeMutableBufferPointer<UInt8>(start: nil, count: 0)
        attribution = unsafe BootServiceDeath.endpointClosed(
          unsafe header.pointee.koid, registry: &registry.pointee, report: empty)
      }
      unsafe lock.pointee.unlock()
    }
    if let outcome = unsafe outcome { unsafe outcome.pointee = attribution }
    if channelOwned { return true }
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

  /// The IPC half of `CallMachine.terminated`: while the boot window is
  /// live, first attribute the death through the boot service registry and
  /// withdraw a hit exactly once; then revoke the process's dedicated polling
  /// CPU grant (Tarwin §10.5 rule 2). The answer is nil in a kernel without
  /// polling, and `.notGranted` for a process that never held a CPU. While
  /// rings are still polled the CPU keeps running passes until each has had
  /// the turn that restores its notifications.
  ///
  /// `bootDeathReport` is the caller's storage for the dead service's name.
  /// It belongs to this termination lane rather than the shared lifecycle:
  /// concurrent terminations cannot overwrite one another's panic evidence.
  /// `bootServiceDeath`, when non-nil, receives the exact attribution outcome
  /// even when no registry is bound (`.notBootService`). Attribution is still
  /// performed when either output is absent because withdrawal is
  /// object-lifecycle state, not logging; the composition cannot accidentally
  /// leave a dead service discoverable by omitting a report. A hit means the
  /// kernel-owned boot has failed; reporting or panicking remains the
  /// composition's decision, while the registry mutation itself is exact.
  // Invariant: the initializer's promise. The registry mutation and polling
  // revocation each keep their existing serialization; no lock is held across
  // the two independent halves.
  @discardableResult
  public func processTerminated<M: CallMachine>(
    process: UInt64, machine: M,
    bootDeathReport report: UnsafeMutableBufferPointer<UInt8>? = nil,
    bootServiceDeath outcome: UnsafeMutablePointer<BootServiceDeathOutcome>? = nil
  ) -> RingPollRevocation? {
    var attribution = BootServiceDeathOutcome.notBootService
    if let registry = unsafe bootServices, let lock = unsafe bootServicesLock {
      unsafe lock.pointee.lock()
      if let report = unsafe report {
        attribution = unsafe BootServiceDeath.processDied(
          process, registry: &registry.pointee, report: report)
      } else {
        let empty = unsafe UnsafeMutableBufferPointer<UInt8>(start: nil, count: 0)
        attribution = unsafe BootServiceDeath.processDied(
          process, registry: &registry.pointee, report: empty)
      }
      unsafe lock.pointee.unlock()
    }
    if let outcome = unsafe outcome { unsafe outcome.pointee = attribution }
    guard let polling = unsafe polling else { return nil }
    return unsafe polling.pointee.revoke(process: process, machine: machine)
  }
}
