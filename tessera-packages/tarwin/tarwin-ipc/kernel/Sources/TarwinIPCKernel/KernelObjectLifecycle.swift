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
///   init could mistake it for a live service. `endBootServiceWindow` is the
///   serialized handoff edge after which that death belongs to init, and
///   `afterBootServiceHandoff` is the routing copy with both boot-registry
///   words removed together. Independently, a system
///   service with a dedicated polling CPU loses the grant with its process
///   (Tarwin §10.5 rule 2), because the handle table the CPU locks belongs
///   to the dead process. The rings are handed back to notifications by the
///   polling CPU's next passes before the CPU is free, exactly as
///   `KernelPollSpace.revoke` specifies. When the lifecycle also carries a
///   `KernelRingPollAccountTable`, the state-pointer form withdraws the
///   dead process's channel-buffer account publication in the same edge, so
///   a later process of the same slot can never inherit or be charged for
///   the dead process's queued ring bytes.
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
  /// Process-state to channel-buffer-account routing, when the kernel gives
  /// every process slot one account of the channel space. The table's fixed
  /// storage is pinned exactly as the object spaces are; this copy is routing
  /// evidence, not a second owner of the accounts.
  public let ringPollAccounts: KernelRingPollAccountTable?

  /// The spaces are the kernel's pinned object pools, alive for every hook
  /// that can be routed through this value. When `bootServices` is present it
  /// is pinned boot-window storage serialized by `bootServicesLock`.
  /// `ringPollAccounts` covers the pinned process-state slots, and `channels`
  /// must carry an account at every such slot. The account table may be
  /// larger: extra slots can be fixed kernel or job accounts and are simply
  /// never routed through the process-state table.
  // Invariant: the caller's pinning promise above is taken once; each hook
  // uses only the spaces it is documented to reach.
  public init(
    channels: UnsafePointer<KernelChannelSpace>, ports: UnsafePointer<KernelPortSpace>,
    observers: UnsafePointer<KernelObserverSpace>, timers: UnsafePointer<KernelTimerSpace>,
    polling: UnsafePointer<KernelPollSpace>? = nil,
    bootServices: UnsafeMutablePointer<BootServiceTable>? = nil,
    bootServicesLock: UnsafePointer<KernelSpinLock>? = nil,
    ringPollAccounts: KernelRingPollAccountTable? = nil
  ) {
    let noBootServices = unsafe bootServices == nil
    let hasBootServicesLock = unsafe bootServicesLock != nil
    precondition(
      noBootServices || hasBootServicesLock,
      "a boot service registry without its mutation lock cannot be terminated into")
    if let ringPollAccounts {
      guard let accounts = unsafe channels.pointee.accounts else {
        preconditionFailure("ring-polling account routing without channel buffer accounts")
      }
      precondition(
        accounts.count >= ringPollAccounts.count,
        "ring-polling account routing and channel buffer accounts do not cover every process slot")
    }
    unsafe self.channels = channels
    unsafe self.ports = ports
    unsafe self.observers = observers
    unsafe self.timers = timers
    unsafe self.polling = polling
    unsafe self.bootServices = bootServices
    unsafe self.bootServicesLock = bootServicesLock
    self.ringPollAccounts = ringPollAccounts
  }

  /// End this routing's boot-service window under the registry's own leaf
  /// lock and answer the exact census init took over. Nil means this routing
  /// already carries no boot registry. When a registry is present the table
  /// edge itself is idempotent, so a repeated pre-replacement call reports
  /// `newlyEnded == false` rather than manufacturing a second transition.
  ///
  /// This method deliberately does not mutate `self`: lifecycle values are
  /// copied through kernel machines, so the composition owns the one edge at
  /// which it installs `afterBootServiceHandoff()` in future machines. That
  /// replacement cannot reopen attribution because the table transition here
  /// has already made every boot lookup inert; a termination that wins the
  /// registry lock first is still attributed before the handoff.
  // Invariant: the registry lock is a leaf. It is held only for the table's
  // constant-time flag transition, never across an object-space call.
  @_semantics("tarwin.context.any")
  public func endBootServiceWindow() -> BootServiceHandoff? {
    guard let registry = unsafe bootServices, let lock = unsafe bootServicesLock else { return nil }
    unsafe lock.pointee.lock()
    let handoff = unsafe registry.pointee.endBootWindow()
    unsafe lock.pointee.unlock()
    return handoff
  }

  /// The same object-lifecycle routing after the boot-service supervision
  /// handoff. Constructing the post-handoff routing through this method
  /// carries every non-boot routing word forward exactly — especially the
  /// polling space and ring-poll account table — while removing both boot
  /// registry words together. The composition must first end the table's
  /// boot window under `bootServicesLock`; that order means a termination
  /// serialized before the handoff is still kernel-fatal attribution, while
  /// one serialized after it belongs to tessera.init. When this value still
  /// carries a registry, the method requires that terminal table state rather
  /// than silently dropping live attribution. The returned value is a routing
  /// copy, not a second owner of any pinned space.
  // Invariant: the initializer's pinning promises are unchanged; the copy
  // intentionally has no boot-registry pointers. Correct compositions reach
  // this copy only at the serialized handoff edge, so the table state read
  // here cannot race the edge it verifies.
  @_semantics("tarwin.context.any")
  public func afterBootServiceHandoff() -> KernelObjectLifecycle {
    if let registry = unsafe bootServices {
      let windowOpen = unsafe registry.pointee.bootWindowIsOpen
      precondition(
        !windowOpen, "boot-service routing cannot be dropped before the supervision handoff")
    }
    return unsafe KernelObjectLifecycle(
      channels: channels, ports: ports, observers: observers, timers: timers,
      polling: polling, ringPollAccounts: ringPollAccounts)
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

  /// Open and publish the channel-buffer account of a newly created process.
  /// The composition calls this after `KernelTaskSpace.createProcess` has made
  /// the state pointer exact and before the process can perform or be polled
  /// for IPC. Nil means this lifecycle carries no account routing, the state
  /// is outside the pinned process slab, or the account slot's generation
  /// space is exhausted. In the last two cases the process must not be
  /// admitted: its channel and ring writes would be footprint-free.
  ///
  /// The returned stamp is the value channel and service contexts install in
  /// their `buffers` field for ordinary system calls made by the process.
  /// `processBufferAccount` is the same lookup for contexts made later.
  // Invariant: the initializer proved that the channel-space account array
  // covers every slot the process-state table can route. Publication
  // serialization with the process slot's creation lifetime is the caller's
  // contract, exactly as `KernelRingPollAccountTable.openAccount` documents.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func openProcessBufferAccount(
    for process: UnsafeMutablePointer<ProcessCallState>
  ) -> UInt64? {
    guard let ringPollAccounts, let accounts = unsafe channels.pointee.accounts else {
      return nil
    }
    return unsafe ringPollAccounts.openAccount(for: process, in: accounts)
  }

  /// The currently published channel-buffer account stamp of `process`, zero
  /// when this lifecycle has no routing or none is published. Contexts use
  /// the atomic answer at construction; account generation checking inside
  /// `ChannelBufferAccounts` prevents a stamp whose process has terminated
  /// from being charged afterward.
  // Invariant: as `openProcessBufferAccount`; the lookup is bounded atomic
  // routing evidence and dereferences no process state.
  @_semantics("tarwin.context.any")
  public func processBufferAccount(
    for process: UnsafeMutablePointer<ProcessCallState>
  ) -> UInt64 {
    guard let ringPollAccounts else { return 0 }
    return unsafe ringPollAccounts.bufferAccount(for: process)
  }

  /// Withdraw and close the process's channel-buffer account publication.
  /// False means there is no routing or the state had no published account.
  /// Withdrawal precedes the account close inside the table implementation,
  /// so new polling lookups immediately become uncharged while a racing
  /// operation that already copied the old stamp fails that stamp's
  /// generation check rather than charging a later use of the slot.
  // Invariant: as `openProcessBufferAccount`. Termination serialization is
  // supplied by the caller; this leaf performs only the atomic withdrawal and
  // one account-lock generation transition.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func closeProcessBufferAccount(
    for process: UnsafeMutablePointer<ProcessCallState>
  ) -> Bool {
    guard let ringPollAccounts, let accounts = unsafe channels.pointee.accounts else {
      return false
    }
    return unsafe ringPollAccounts.closeAccount(for: process, in: accounts)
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

  /// The state-pointer form of `CallMachine.terminated`, the form the task
  /// space actually raises. It first withdraws the process's channel-buffer
  /// account publication when this lifecycle carries the process-slot table,
  /// then performs the boot-death and polling-grant routing of the koid form.
  /// Closing first is deliberate: ring drain operations already carrying the
  /// old stamp fail its generation check, new polling lookups see zero, and
  /// neither can charge bytes to the next process admitted to the same slot.
  ///
  /// A process that never opened an account is valid and simply has nothing
  /// to close; `closeProcessBufferAccount`'s false answer is not a
  /// termination failure because kernels may run without IPC buffer accounts
  /// or admit uncharged kernel-internal process records deliberately.
  // Invariant: `state` is the pinned live process state supplied by the task
  // space at its cleanup edge. The koid read is immutable object identity;
  // the independent account, boot-registry and polling mutations retain the
  // serialization documented on their own operations.
  @discardableResult
  public func processTerminated<M: CallMachine>(
    state: UnsafeMutablePointer<ProcessCallState>, machine: M,
    bootDeathReport report: UnsafeMutableBufferPointer<UInt8>? = nil,
    bootServiceDeath outcome: UnsafeMutablePointer<BootServiceDeathOutcome>? = nil
  ) -> RingPollRevocation? {
    _ = unsafe closeProcessBufferAccount(for: state)
    let process = unsafe state.pointee.koid
    return unsafe processTerminated(
      process: process, machine: machine,
      bootDeathReport: report, bootServiceDeath: outcome)
  }
}
