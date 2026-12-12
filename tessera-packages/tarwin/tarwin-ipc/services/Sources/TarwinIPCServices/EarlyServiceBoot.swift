import TarwinABI

/// The outcome of booting one early service (IP-097). Every failure edge
/// is transactional to the kernel-held end granularity (IP-102): nothing a
/// failed step consumed stays consumed, both ends of an unpublished pair
/// are closed when installation fails, and the peer end is closed whenever
/// the boot cannot complete, while the installed child end is never closed
/// after installation because the never-started process owns what it holds.
public enum EarlyBootOutcome: Equatable {
  /// The service's channel pair exists, its child end is the process's
  /// initial handle, its startup message with every wired entry is the one
  /// message the channel carries, and the service is registered. The
  /// composition may now start the process's main thread.
  case ready
  /// The kernel's channel machinery could not make the pair.
  case noSpace
  /// The child end could not be installed as the process's initial handle.
  /// Both ends of the unpublished pair were closed again.
  case installFailed
  /// The service index or process identity passed to the boot sequence is
  /// not one it can start. Nothing was written; nothing was consumed.
  case unwired
  /// This service's startup entries could not be resolved: an object the
  /// composition does not have, a service that was never registered, a
  /// peer end already consumed, or output storage too small. The failure
  /// and entry index are exact for the boot-fatal panic record. Nothing
  /// was written; consumption was rolled back before this answer.
  case resolutionFailed(BootEntryFailure, Int)
  /// The startup message itself was refused by the write plan. The exact
  /// plan outcome is carried; `.written` is impossible here by construction.
  case writeFailed(StartupWriteOutcome)
  /// The write published but the service could not be registered. A valid
  /// wiring over a correctly sized registry never reaches this; reaching it
  /// is the composition's exact boot-fatal defect.
  case registrationFailed(BootServiceRegisterOutcome)
}

/// The channel machinery one early process's startup needs, beyond what
/// `StartupWriteTransport` already abstracts: making the pair, naming the
/// ends for the registry and giving the child end to the suspended process.
/// Every handle the write carries is minted by the kernel itself at boot —
/// the resources of section 9.4, the root node, the jobs, the channel ends —
/// so the authority question the write plan asks is trivially true here and
/// the composition answers it with a closure that says so; the mechanism is
/// shared with the Launcher's privileged write, where it is not trivial
/// (decision IP-004).
public protocol EarlyBootMachine {
  /// One end of a kernel channel pair, opaque here.
  associatedtype End
  /// The write side of one peer end: a lightweight value binding the end,
  /// through which the write plan orders the privileged startup write.
  associatedtype Write: StartupWriteTransport
  /// A fresh channel pair for one early process. `process` is the kernel
  /// object identifier of the suspended process the pair is being made for,
  /// so the kernel end objects are charged to the same job as that process.
  /// Nil when the kernel's fixed pools are out — at boot that is a
  /// panic-grade failure, reported exactly rather than retried.
  mutating func makePair(for process: UInt64) -> (child: End, peer: End)?
  /// The kernel object identifier of an end, for the registry.
  func koid(of end: End) -> UInt64
  /// The one transport that writes through `peer`. Vending it is mutable
  /// machine state because a bootstrap pair carries exactly one startup
  /// write; implementations may refuse a second or stale request as a boot
  /// composition defect.
  mutating func writer(for peer: End) -> Write
  /// Give the suspended process its initial and only handle (Tarwin
  /// section 11.2 step 1). False when the process's table cannot take it.
  /// The operation is atomic: false means the process does not hold `child`,
  /// which therefore remains kernel-held for the boot sequence to close.
  /// The composition then never starts the process and ends it instead,
  /// which closes whatever it does hold.
  mutating func installInitial(_ child: End, of process: UInt64) -> Bool
  /// Close a kernel-held end that was never consumed into a startup
  /// message: either side of a pair whose initial-handle installation
  /// failed, the write side of a later failed boot attempt, or the peer
  /// end of a service no other service is wired to hold.
  mutating func closeKernelEnd(_ end: End)
  /// Close the kernel-held bootstrap peer endpoint identified by `endpoint`
  /// after the completed chain has proved that no startup wiring consumed it.
  /// This is the terminal form of `closeKernelEnd` for a live registration:
  /// the endpoint carried its one startup write, remains kernel-held, and is
  /// now closed so the bootstrap channel can drain that message but never
  /// gain a second kernel write or an unowned client reference. Implementations
  /// resolve the object identity they themselves registered; a consumed
  /// endpoint must never reach this operation because it is no longer
  /// kernel-held.
  mutating func closeKernelEndpoint(_ endpoint: UInt64)
  /// Release the kernel-held object reference whose capability a published
  /// startup message has just consumed. `endpoint` is the kernel object
  /// identifier the wiring resolution consumed and the write carried. This
  /// is a release of the composition's boot reference, never a close of the
  /// receiver's endpoint: the message now carries the only live authority,
  /// and an endpoint never wired into a message is instead closed through
  /// `closeKernelEndpoint` at completed-chain cleanup.
  mutating func releaseConsumedEndpoint(_ endpoint: UInt64)
}

extension EarlyBootMachine {
  /// A composition that does not hold boot references separately from the
  /// capabilities it publishes has nothing further to release. Compositions
  /// that do hold them override this exactly-once consumption edge.
  @_semantics("tarwin.context.any")
  public mutating func releaseConsumedEndpoint(_ endpoint: UInt64) {}
}

public enum EarlyServiceBoot {

  /// Start one early service's bootstrap: make its channel pair, install
  /// the child end as the process's only handle, resolve the wiring's
  /// startup entries through the registry — the boot-time discovery — and
  /// write the startup message through the peer end, then register the
  /// service so the services started after it can wire to it.
  ///
  /// The ordering contract, enforced by `BootWiring.startOrder`: every
  /// service this one's entries reference is already registered when this
  /// runs. The process is suspended throughout: nothing of this sequence
  /// is observable to user code until the composition starts the main
  /// thread, at which point the process's world is exactly the spec's —
  /// one handle, and on its bootstrap channel one message, the Startup
  /// message (LibTessera section 11.4).
  ///
  /// `process` is the new process's kernel object identifier; `identity`
  /// is its startup block; `objects` answers the kernel object token of a
  /// wiring ordinal; `scratch` is encode space of at least
  /// `48 + 8 * entries` bytes, clobbered only on a write attempt. A
  /// failure of any step is exact and leaves nothing half-visible: at boot
  /// it is fatal, but the outcome still names the step so the panic record
  /// says which service and why.
  // Invariant: the child end is installed before anything is written and
  // the registration happens after the write published, so a lookup never
  // returns a service whose bootstrap channel is not yet carrying its
  // startup message.
  @_semantics("tarwin.context.any")
  public static func start<Machine: EarlyBootMachine>(
    service: Int,
    wiring services: UnsafeBufferPointer<BootWiringService>,
    registry table: inout BootServiceTable,
    machine: inout Machine,
    process: UInt64,
    identity: StartupIdentity,
    objects: (UInt32) -> UInt64?,
    scratch: UnsafeMutableRawBufferPointer,
    tags: UnsafeMutableBufferPointer<UInt32>,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> EarlyBootOutcome {
    guard service >= 0, service < services.count, process != 0 else { return .unwired }
    guard let pair = machine.makePair(for: process) else { return .noSpace }
    guard machine.installInitial(pair.child, of: process) else {
      machine.closeKernelEnd(pair.child)
      machine.closeKernelEnd(pair.peer)
      return .installFailed
    }

    let resolution = unsafe BootWiringResolution.resolve(
      service: service, wiring: services, registry: &table, object: objects,
      tags: tags, handles: handles, localEndpoint: machine.koid(of: pair.peer))
    let count: Int
    switch resolution {
    case .failed(let failure, let entry):
      machine.closeKernelEnd(pair.peer)
      return .resolutionFailed(failure, entry)
    case .resolved(let resolved):
      count = resolved
    }

    // The startup write. The kernel minted every handle the entries carry,
    // so the preflight authority answers true for each of them; the plan's
    // ordering — shape, reserve, preflight, publish — is the same one the
    // Launcher's privileged write obeys.
    var writer = machine.writer(for: pair.peer)
    let outcome = unsafe StartupWritePlan.write(
      identity: identity,
      tags: unsafe UnsafeBufferPointer(start: tags.baseAddress, count: count),
      handles: unsafe UnsafeBufferPointer(start: handles.baseAddress, count: count),
      scratch: scratch,
      authority: { _ in true },
      transport: &writer)
    guard case .written = outcome else {
      // Every transport failure before publication moved nothing. The peer
      // endpoints the resolution consumed are therefore still the kernel's;
      // put them back into discovery before reporting the failed write, so
      // the whole boot step remains atomic rather than losing the services
      // this one was meant to reach.
      unsafe BootWiringResolution.restoreConsumedEndpoints(
        service: service, wiring: services, registry: &table,
        handles: UnsafeBufferPointer(start: handles.baseAddress, count: count),
        entries: count)
      machine.closeKernelEnd(pair.peer)
      return .writeFailed(outcome)
    }

    // Publication is the exact ownership transfer of every service-peer
    // endpoint the resolution consumed. Release those boot references only
    // now: before publication rollback must find them kernel-held, while
    // after publication the channel message is their owner. Kernel-object
    // entries are not consumed and keep the references boot wiring lent
    // them.
    let entries = unsafe services[service].entries
    for index in 0..<count where unsafe entries[index].kind == .servicePeer {
      unsafe machine.releaseConsumedEndpoint(handles[index])
    }

    let registration = unsafe table.register(
      name: unsafe services[service].name, process: process, endpoint: machine.koid(of: pair.peer))
    switch registration {
    case .registered:
      return .ready
    case .invalidName, .duplicate, .conflictingObject, .noSpace, .bootWindowClosed:
      // The wiring was validated and the order respected, so a registration
      // failure here means the composition's table or object identities are
      // not the ones the wiring required; exact, boot-fatal, and impossible
      // to hide. The peer end is still the kernel's — the write published
      // into it, but no consumer was ever wired for it — so it closes like
      // every other end the boot never handed out.
      machine.closeKernelEnd(pair.peer)
      return .registrationFailed(registration)
    }
  }
}
