// Tarwin §30.2.3: "`tessera.init` watches the system-critical services and
// restarts them; a service that cannot be restarted panics the system", and
// §30.1: the loss of a system-critical process panics.
//
// The kernel's side of that contract. `tessera.init` is the supervisor: its
// own loss panics at once, because nothing is left to restart anything. The
// loss of a supervised service is reported to the supervisor, which must
// register a replacement before a deadline. A missed deadline, the
// supervisor's own report that the restart failed, or a service that keeps
// dying is a service that cannot be restarted.

public struct CriticalServicePolicy: Sendable, Equatable {
  /// How long the supervisor has to register a replacement process.
  public let restartDeadlineNanoseconds: UInt64
  /// Losses of one service within `windowNanoseconds` after which it counts
  /// as not restartable.
  public let maximumLosses: UInt32
  public let windowNanoseconds: UInt64

  @_semantics("tarwin.context.any")
  public init?(restartDeadlineNanoseconds: UInt64, maximumLosses: UInt32, windowNanoseconds: UInt64)
  {
    guard restartDeadlineNanoseconds > 0, maximumLosses > 0, windowNanoseconds > 0 else {
      return nil
    }
    self.restartDeadlineNanoseconds = restartDeadlineNanoseconds
    self.maximumLosses = maximumLosses
    self.windowNanoseconds = windowNanoseconds
  }

  /// The train's policy: 30 s to restart; the fifth loss within 5 min panics.
  @_semantics("tarwin.context.any")
  public static var standard: CriticalServicePolicy {
    CriticalServicePolicy(unchecked: 30_000_000_000, losses: 5, window: 300_000_000_000)
  }
  @_semantics("tarwin.context.any")
  private init(unchecked deadline: UInt64, losses: UInt32, window: UInt64) {
    restartDeadlineNanoseconds = deadline
    maximumLosses = losses
    windowNanoseconds = window
  }
}

/// One supervised service. Storage for the table; initialize with `init()`.
public struct CriticalServiceSlot: Sendable {
  var service: UInt64 = 0
  var process: UInt64 = 0
  var deadline: UInt64 = 0
  var windowStart: UInt64 = 0
  var losses: UInt32 = 0
  var used = false
  var lost = false
  @_semantics("tarwin.context.any")
  public init() {}
}

public enum CriticalServiceEvent: Sendable, Equatable {
  /// The process is not system-critical here; nothing to do.
  case none
  /// Tell the supervisor to restart `service`; it has until `deadline`.
  case restart(service: UInt64, deadline: UInt64)
  /// The system must panic.
  case panic(PanicCause)
}

public enum CriticalServiceRegistration: Sendable, Equatable {
  case registered
  /// A lost service has its replacement.
  case restarted
  case refused
}

/// The system-critical processes. Mutated under the composing lock; the
/// linked `TarwinCriticalEntry` module supplies that serialization for the
/// kernel's one table. Only processes the kernel has flagged system-critical
/// are reported here, so the table is consulted on the rare loss of one, not
/// on every exit.
@safe public struct CriticalServiceTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<CriticalServiceSlot>
  public let policy: CriticalServicePolicy
  private var supervisor: UInt64 = 0
  private var lostCount = 0
  private var earliestDeadline: UInt64 = .max

  /// `storage` holds one slot per service the system may supervise; it is
  /// initialized here and must stay pinned and exclusively owned.
  // Invariant: the caller hands the storage over exclusively; it is
  // initialized here before the table can be used.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    storage: UnsafeMutableBufferPointer<CriticalServiceSlot>,
    policy: CriticalServicePolicy = .standard
  ) {
    guard storage.count > 0, unsafe storage.baseAddress != nil else { return nil }
    unsafe storage.initialize(repeating: CriticalServiceSlot())
    unsafe slots = storage
    self.policy = policy
  }

  // Invariant: every index comes from `slots.indices`, and the table is the
  // storage's only user.
  @_semantics("tarwin.context.any")
  private func index(service: UInt64) -> Int? {
    for i in unsafe slots.indices where unsafe slots[i].used && slots[i].service == service {
      return i
    }
    return nil
  }

  // Invariant: every index comes from `slots.indices`, and the table is the
  // storage's only user.
  @_semantics("tarwin.context.any")
  private mutating func refreshDeadline() {
    earliestDeadline = .max
    guard lostCount > 0 else { return }
    for i in unsafe slots.indices where unsafe slots[i].used && slots[i].lost {
      earliestDeadline = unsafe min(earliestDeadline, slots[i].deadline)
    }
  }

  /// `tessera.init` started as `process`. Accepted once; the supervisor is
  /// never replaced, because its loss panics.
  @_semantics("tarwin.context.any")
  public mutating func registerSupervisor(process: UInt64) -> Bool {
    guard supervisor == 0, process != 0 else { return false }
    supervisor = process
    return true
  }

  /// The supervisor started `service` as `process`, for the first time or
  /// as the replacement of a lost one. `caller` is the registering process:
  /// only the supervisor may register. A service that is running cannot be
  /// registered again, and one process cannot back two services. A
  /// replacement is within its deadline only when `now` is before it; one at
  /// or after the deadline is refused and the outstanding deadline is left
  /// for the timer to panic on.
  // Invariant: every index comes from `slots.indices`, and the table is the
  // storage's only user.
  @_semantics("tarwin.context.any")
  public mutating func register(
    service: UInt64, process: UInt64, caller: UInt64, now: UInt64
  ) -> CriticalServiceRegistration {
    guard supervisor != 0, caller == supervisor, service != 0, process != 0,
      process != supervisor
    else { return .refused }
    for i in unsafe slots.indices where unsafe slots[i].used && !slots[i].lost
      && slots[i].process == process
    {
      return .refused
    }
    if let i = index(service: service) {
      guard unsafe slots[i].lost, now < (unsafe slots[i].deadline) else { return .refused }
      unsafe slots[i].lost = false
      unsafe slots[i].process = process
      unsafe slots[i].deadline = 0
      lostCount -= 1
      refreshDeadline()
      return .restarted
    }
    for i in unsafe slots.indices where unsafe !slots[i].used {
      var slot = CriticalServiceSlot()
      slot.used = true
      slot.service = service
      slot.process = process
      unsafe slots[i] = slot
      return .registered
    }
    return .refused
  }

  /// A system-critical process was lost: it exited, was terminated, or
  /// crashed. `reason` is its termination reason.
  // Invariant: every index comes from `slots.indices`, and the table is the
  // storage's only user.
  @_semantics("tarwin.context.any")
  public mutating func processLost(
    process: UInt64, reason: UInt64, now: UInt64, cpu: UInt32
  ) -> CriticalServiceEvent {
    guard process != 0 else { return .none }
    if process == supervisor {
      return .panic(.criticalProcessExited(cpu: cpu, process: process, terminationReason: reason))
    }
    for i in unsafe slots.indices where unsafe slots[i].used && !slots[i].lost
      && slots[i].process == process
    {
      var slot = unsafe slots[i]
      if slot.losses == 0 || now < slot.windowStart
        || now - slot.windowStart >= policy.windowNanoseconds
      {
        slot.windowStart = now
        slot.losses = 0
      }
      slot.losses += 1
      if slot.losses >= policy.maximumLosses {
        return .panic(
          .criticalServiceNotRestarted(
            cpu: cpu, service: slot.service, attempts: UInt64(slot.losses - 1)))
      }
      slot.lost = true
      slot.process = 0
      let (deadline, overflow) = now.addingReportingOverflow(policy.restartDeadlineNanoseconds)
      slot.deadline = overflow ? .max : deadline
      unsafe slots[i] = slot
      lostCount += 1
      earliestDeadline = min(earliestDeadline, slot.deadline)
      return .restart(service: slot.service, deadline: slot.deadline)
    }
    // Flagged system-critical but supervised by nobody: there is no one to
    // restart it.
    return .panic(.criticalProcessExited(cpu: cpu, process: process, terminationReason: reason))
  }

  /// The supervisor reports that it cannot restart `service`.
  // Invariant: every index comes from `slots.indices`, and the table is the
  // storage's only user.
  @_semantics("tarwin.context.any")
  public mutating func restartFailed(
    service: UInt64, caller: UInt64, cpu: UInt32
  ) -> CriticalServiceEvent {
    guard caller == supervisor, supervisor != 0, let i = index(service: service),
      unsafe slots[i].lost
    else { return .none }
    let losses = unsafe slots[i].losses
    return .panic(.criticalServiceNotRestarted(cpu: cpu, service: service, attempts: UInt64(losses)))
  }

  /// The earliest restart deadline outstanding, for arming the kernel timer.
  @_semantics("tarwin.context.any")
  public var nextDeadline: UInt64? { lostCount > 0 ? earliestDeadline : nil }

  /// The restart timer fired. Panics for a service whose replacement did
  /// not arrive in time.
  // Invariant: every index comes from `slots.indices`, and the table is the
  // storage's only user.
  @_semantics("tarwin.context.any")
  public mutating func poll(now: UInt64, cpu: UInt32) -> CriticalServiceEvent {
    guard lostCount > 0, now >= earliestDeadline else { return .none }
    for i in unsafe slots.indices where unsafe slots[i].used && slots[i].lost
      && slots[i].deadline <= now
    {
      let slot = unsafe slots[i]
      return .panic(
        .criticalServiceNotRestarted(cpu: cpu, service: slot.service, attempts: UInt64(slot.losses)))
    }
    return .none
  }
}
