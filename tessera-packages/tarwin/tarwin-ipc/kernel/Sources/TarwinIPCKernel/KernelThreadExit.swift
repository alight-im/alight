import TarwinCallKernel
import TarwinIPC
import TarwinIPCChannels
import TarwinObject

/// What IPC took back while one thread ended.
@safe
public struct KernelIPCThreadExitReport: Equatable {
  /// How the CPU-critical section ended for the exiting thread.
  public let resume: ServiceResume
  /// Whether asynchronous-call completion ownership existed to release.
  public let completionOwnershipComposed: Bool
  /// The completion wait registrations released for the thread.
  public let completionOperationsReleased: Int

  public init(
    resume: ServiceResume, completionOwnershipComposed: Bool,
    completionOperationsReleased: Int
  ) {
    self.resume = resume
    self.completionOwnershipComposed = completionOwnershipComposed
    self.completionOperationsReleased = completionOperationsReleased
  }
}

/// The production thread-exit routing of the kernel's synchronous and
/// asynchronous IPC state (Tarwin §16.4, §16.5): one composition performs
/// the three cleanups that must agree on the thread's final state.
///
/// - `KernelServiceSpace.threadExited` withdraws the thread from
///   Service.receive, cancels the synchronous calls it was serving on
///   donated scheduling contexts and releases the classes queued callers
///   lent it.
/// - `KernelCallRouting.releaseCompletionOwner` drops the thread's
///   ownership of asynchronous-call completions, so a completion produced
///   after the thread is gone is no longer counted against a dead owner.
/// - `KernelServiceAreas.discard` closes handles still in transit in the
///   thread's direct-message area and releases a request retained only
///   because those handles had nowhere to go.
///
/// The order is part of the contract: scheduler-visible service state is
/// ended while the CPU is still in the machine's critical section; only
/// then are asynchronous completion ownership and kernel-transit object
/// references released. A caller whose death is first observed by the
/// scheduler therefore cannot keep a server wait, a donation, a completion
/// registration or a transferred handle alive past the thread slot's reuse.
///
/// The value is a copyable arrangement of pinned kernel storage, as for
/// `KernelObjectLifecycle`: it allocates nothing and introduces no lock
/// order. `exited` enters the machine's CPU section and propagation graph
/// through the same machine hooks the service calls use.
@safe
public struct KernelIPCThreadExit<CPU: DirectSwitchCPU & ~Copyable> {
  public let services: UnsafePointer<KernelServiceSpace<CPU>>
  public let areas: KernelServiceAreas
  /// The kernel's asynchronous `Channel.call` routing, or nil in a kernel
  /// without asynchronous calls.
  public let routing: KernelCallRouting?

  /// `services` and the storage of `areas` are pinned kernel memory that
  /// outlives every thread exit routed here; `areas` has a slot for every
  /// thread slot of the machine.
  // Invariant: The caller's pinning promise above is taken once. `slot`
  // passed to `exited` is the machine slot of the thread that is ending.
  @_semantics("tarwin.context.any")
  public init(
    services: UnsafePointer<KernelServiceSpace<CPU>>, areas: KernelServiceAreas,
    routing: KernelCallRouting? = nil
  ) {
    unsafe self.services = services
    self.areas = areas
    self.routing = routing
  }

  /// The thread `machine.thread` is ending in area `slot`: end every IPC
  /// state it still owns before the kernel reuses the slot. The caller is
  /// the thread-exit path of the ending thread itself, before its final
  /// scheduler removal. No handle-table, channel or service lock is held.
  ///
  /// `retire` receives every object whose last reference was in kernel
  /// transit; it is invoked after the CPU section has ended, through the
  /// kernel's ordinary retirement path. The method performs bounded work:
  /// one CPU-local cancellation pass, the thread's completion-owner chain
  /// and at most the fixed transit slots of one message area.
  // Invariant: `slot` names the ending thread's area and nothing else can
  // read or write that area now. The initializer's pinning promise holds;
  // `retire` is handed on untouched.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func exited<M: ServiceCallMachine>(
    machine: M, slot: Int, retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> KernelIPCThreadExitReport where M.CPU == CPU {
    let services = unsafe self.services
    let thread = machine.thread
    let outcome = machine.onCPU(deadline: .max) { cpu, index in
      machine.withPropagation { graph, baseClass, apply in
        unsafe services.pointee.threadExited(
          thread, cpu: &cpu, on: index, now: machine.monotonic(),
          graph: &graph, baseClass: baseClass, apply: apply)
      }
    }
    var completionOperationsReleased = 0
    // Routing alone is only the asynchronous-call edge. Completion ownership
    // exists to release when the fixed lending table is composed with it; a
    // routing value without that table must not be reported as ownership
    // cleanup that ran.
    let completionOwnershipComposed = unsafe routing?.completionWaits != nil
    if completionOwnershipComposed, let routing {
      completionOperationsReleased =
        routing.releaseCompletionOwner(thread, machine: machine) ?? 0
    }
    unsafe areas.discard(slot: slot, retire: retire)
    return KernelIPCThreadExitReport(
      resume: outcome.1,
      completionOwnershipComposed: completionOwnershipComposed,
      completionOperationsReleased: completionOperationsReleased)
  }
}
