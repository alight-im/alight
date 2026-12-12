import TarwinABI

/// The outcome of running a whole boot wiring. `ready` counts the services
/// started and registered; every one of them holds its bootstrap channel
/// with its startup message as the one message the channel carries, every
/// wired peer capability has exactly its message or terminal-close owner,
/// and the composition may now start their main threads — no service
/// observes another's start, only the channels it was given.
public enum BootChainOutcome: Equatable {
  case ready(Int)
  case failed(BootChainFailure)
}

/// Why running a whole boot wiring failed, exact enough for the boot-fatal
/// panic record. Every case names a state in which nothing inconsistent was
/// published: validation failures and capacity failures are proven before
/// the first channel pair exists, and a service failure carries the exact
/// wiring index and boot outcome of the service that failed.
public enum BootChainFailure: Equatable {
  /// The wiring itself did not validate; nothing was started.
  case invalidWiring(BootWiringVerdict)
  /// The validator passed but no start order exists — a reference cycle
  /// longer than the self-reference the validator refuses. Nothing was
  /// started. Reaching this is a wiring bug the validation must grow to
  /// refuse, which is why it is exact rather than folded into the verdict.
  case unordered
  /// The registry cannot hold the whole validated wiring. Nothing was
  /// started: discovering this only when a later service registered would
  /// leave earlier startup messages published for a boot that cannot
  /// complete, so the chain proves the fixed capacity before the first
  /// channel pair exists.
  case insufficientRegistry(required: Int, available: Int)
  /// The service at this index of the wiring failed its boot sequence
  /// with this outcome. Everything started before it is still registered
  /// and wired; the boot is failed exactly here, and the composition's
  /// panic record names the service by its index into the wiring it owns.
  case service(Int, EarlyBootOutcome)
}

/// The driver that boots every service of one wiring (Tarwin section 6.1:
/// init, the DeviceKit manager, the boot-device drivers). It validates the
/// wiring once, orders it so a referenced service always starts before its
/// consumers, and runs `EarlyServiceBoot.start` for each in that order.
/// Successful completion is also the terminal ownership edge of every
/// bootstrap peer endpoint: an end consumed into a startup message is left
/// untouched, while an end no service consumed is first retired from
/// boot-service endpoint attribution and then closed exactly once through the
/// machine, so no kernel-held client reference survives boot.
///
/// The driver owns no storage of its own: the composition supplies the
/// order buffer (`order`, exactly the service count), the encode scratch
/// and the resolve output arrays, all reused service to service — nothing
/// of one service's startup survives into the next's, because consumption
/// already moved what the wiring meant to move. The per-service facts the
/// driver cannot know — the process object the composition created for it
/// and the startup identity block — are closures of the service index.
///
/// A failure stops the chain at the exact service and step. The services
/// already started are not withdrawn: at boot the failure is fatal, and
/// the exactness the record needs is which service failed and how, not a
/// rollback nobody boots again through.
// Invariant: `order` is written only by `startOrder` below the service
// count it was sized for; `scratch`, `tags` and `handles` are clobbered
// per service and never read across a service boundary.
public enum BootChain {

  @_semantics("tarwin.context.any")
  public static func run<Machine: EarlyBootMachine>(
    wiring services: UnsafeBufferPointer<BootWiringService>,
    registry table: inout BootServiceTable,
    machine: inout Machine,
    process: (Int) -> UInt64,
    identity: (Int) -> StartupIdentity,
    objects: (UInt32) -> UInt64?,
    order: UnsafeMutableBufferPointer<Int>,
    scratch: UnsafeMutableRawBufferPointer,
    tags: UnsafeMutableBufferPointer<UInt32>,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> BootChainOutcome {
    let verdict = unsafe BootWiring.validate(services)
    guard verdict == .valid else { return .failed(.invalidWiring(verdict)) }
    let available = table.capacity - table.count
    guard services.count <= available else {
      return .failed(.insufficientRegistry(required: services.count, available: available))
    }
    guard unsafe BootWiring.startOrderOfValidated(services, into: order) else {
      return .failed(.unordered)
    }
    var started = 0
    for position in 0..<services.count {
      let service = unsafe order[position]
      let outcome = unsafe EarlyServiceBoot.start(
        service: service, wiring: services, registry: &table, machine: &machine,
        process: process(service), identity: identity(service), objects: objects,
        scratch: scratch, tags: tags, handles: handles)
      guard outcome == .ready else {
        return .failed(.service(service, outcome))
      }
      started += 1
    }

    // A bootstrap peer end has exactly two terminal ownership outcomes at a
    // completed chain: either a startup message consumed it, or no wiring did
    // and the kernel must close the one boot-chain reference it still holds.
    // The second transition is deliberate, not service death. Retire endpoint
    // discovery in the registry before dropping the reference so object
    // destruction routed through the normal lifecycle cannot be misattributed
    // as an early-service endpoint close. Consumed endpoints have registration
    // endpoint zero and are never touched here: their capabilities now belong
    // to the startup messages that carry them.
    for service in 0..<services.count {
      guard let registration = unsafe table.lookup(name: unsafe services[service].name) else {
        preconditionFailure("registered boot service missing at terminal endpoint cleanup")
      }
      guard registration.endpoint != 0 else { continue }
      precondition(
        table.closeUnconsumedEndpoint(
          token: registration.token, endpoint: registration.endpoint),
        "bootstrap endpoint consumption state changed during terminal cleanup")
      machine.closeKernelEndpoint(registration.endpoint)
    }
    return .ready(started)
  }
}
