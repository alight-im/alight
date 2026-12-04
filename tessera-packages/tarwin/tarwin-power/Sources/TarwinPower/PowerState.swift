/// The system power states of Tarwin §26.1. There is no hibernation state:
/// memory is never written to storage as a resumable image.
public enum SystemPowerState: UInt8, Equatable, Sendable {
  case running = 0
  case suspendToIdle = 1
  case connectedStandby = 2
  case off = 3
}

/// Why the system changed power state. Wake causes mirror `WakeCause`; the
/// refusal and spurious causes name the suspend attempts that ended without a
/// validated wake.
public enum PowerStateCause: UInt8, Equatable, Sendable {
  /// The Power resource holder asked for the transition.
  case request = 1
  case wakeInterrupt = 2
  case wakeTimer = 3
  case wakeNetworkPattern = 4
  case policyChange = 5
  /// Wake-source arming, a device or the platform refused before any effect.
  case refused = 6
  /// The platform returned from deep idle without a validated wake cause.
  case spurious = 7
  /// The maintenance interval of connected standby ended.
  case maintenanceDone = 8
}

/// What the machine is doing inside connected standby. The state itself
/// spans the maintenance wake-ups: only the phase changes.
public enum StandbyPhase: UInt8, Equatable, Sendable {
  case none = 0
  case idle = 1
  case maintenance = 2
}

/// One power state change, as recorded and as written to the kernel trace
/// ring (§28.2). `boot` is the Boot-clock instant of the change.
public struct PowerStateEvent: Equatable, Sendable {
  public let boot: UInt64
  public let from: SystemPowerState
  public let to: SystemPowerState
  public let phase: StandbyPhase
  public let cause: PowerStateCause

  public init(
    boot: UInt64, from: SystemPowerState, to: SystemPowerState, phase: StandbyPhase,
    cause: PowerStateCause
  ) {
    self.boot = boot
    self.from = from
    self.to = to
    self.phase = phase
    self.cause = cause
  }

  /// Subject word of the kernel trace record: zero names the system as a
  /// whole (device power changes carry their device there).
  public var traceSubject: UInt64 { 0 }

  /// The previous-state word of the kernel trace record (bits 0-31 of its
  /// value): the state the system left.
  public var tracePrevious: UInt32 { UInt32(from.rawValue) }

  /// The new-state word of the kernel trace record (bits 32-63 of its
  /// value): the state entered in its low byte, then the standby phase, then
  /// the cause, one byte each.
  public var traceNext: UInt32 {
    UInt32(to.rawValue) | UInt32(phase.rawValue) << 8 | UInt32(cause.rawValue) << 16
  }

  /// Value word of the kernel trace record, in the layout the trace rings
  /// define for power state changes: previous state in bits 0-31, new state
  /// in bits 32-63.
  public var traceValue: UInt64 { UInt64(tracePrevious) | UInt64(traceNext) << 32 }

  /// Decode a trace value written by `traceValue`. Unknown encodings are not
  /// events.
  public init?(boot: UInt64, traceValue: UInt64) {
    let previous = UInt32(truncatingIfNeeded: traceValue)
    let next = UInt32(truncatingIfNeeded: traceValue >> 32)
    guard previous >> 8 == 0, next >> 24 == 0,
      let from = SystemPowerState(rawValue: UInt8(truncatingIfNeeded: previous)),
      let to = SystemPowerState(rawValue: UInt8(truncatingIfNeeded: next)),
      let phase = StandbyPhase(rawValue: UInt8(truncatingIfNeeded: next >> 8)),
      let cause = PowerStateCause(rawValue: UInt8(truncatingIfNeeded: next >> 16))
    else { return nil }
    self.init(boot: boot, from: from, to: to, phase: phase, cause: cause)
  }
}

/// How connected standby treats its wake-ups. Both values come from the
/// platform's power policy; neither has a kernel default.
public struct StandbyPolicy: Equatable, Sendable {
  /// Longest Boot-time interval one maintenance wake-up may keep the machine
  /// out of deep idle before the kernel asks to re-enter it.
  public let maintenanceBudget: UInt64
  /// Consecutive returns from deep idle without a wake cause after which
  /// standby gives up and returns to Running rather than cycling.
  public let spuriousLimit: UInt32

  public init?(maintenanceBudget: UInt64, spuriousLimit: UInt32) {
    guard maintenanceBudget != 0, spuriousLimit != 0 else { return nil }
    self.maintenanceBudget = maintenanceBudget
    self.spuriousLimit = spuriousLimit
  }
}

/// What the power controller does after a suspend cycle finishes.
public enum SleepFollowUp: Equatable, Sendable {
  /// The system is Running again.
  case resumed
  /// Connected standby continues: do the maintenance work, then re-enter
  /// deep idle no later than `until`.
  case maintain(until: UInt64)
  /// Connected standby continues: re-enter deep idle now.
  case reenter
}

/// Time spent and transitions made, for the power service's drain and
/// standby reports. All durations are Boot-clock nanoseconds and saturate.
public struct PowerResidency: Equatable, Sendable {
  public internal(set) var running: UInt64 = 0
  public internal(set) var suspendToIdle: UInt64 = 0
  /// Connected standby in deep idle (or on its way in and out of it).
  public internal(set) var standbyIdle: UInt64 = 0
  /// Connected standby doing maintenance work.
  public internal(set) var standbyMaintenance: UInt64 = 0
  public internal(set) var sleepEntries: UInt64 = 0
  public internal(set) var wakes: UInt64 = 0
  public internal(set) var maintenanceWakes: UInt64 = 0
  public internal(set) var refusals: UInt64 = 0
  public internal(set) var spuriousReturns: UInt64 = 0

  public init() {}
}

private func powerSaturatingAdd(_ a: UInt64, _ b: UInt64) -> UInt64 {
  let (sum, overflow) = a.addingReportingOverflow(b)
  return overflow ? .max : sum
}

/// The system power state, serialized with suspend admission by the power
/// policy lock. It accepts only the transitions of §26.1 (Running to either
/// sleep state and back, Running to Off), keeps connected standby as one
/// state across its maintenance wake-ups, and returns each change as the
/// event to trace. A refused transition changes nothing and returns nil.
public struct SystemPowerStateMachine: ~Copyable {
  public private(set) var state: SystemPowerState = .running
  public private(set) var phase: StandbyPhase = .none
  public private(set) var residency = PowerResidency()
  /// End of the current maintenance interval, while in that phase.
  public private(set) var maintenanceDeadline: UInt64?
  private let standby: StandbyPolicy?
  private var since: UInt64
  private var consecutiveSpurious: UInt32 = 0
  private var idleDeeply = false

  /// `standby` is nil on hardware without connected standby; that mode is
  /// then never entered.
  public init(bootNow: UInt64, standby: StandbyPolicy? = nil) {
    since = bootNow
    self.standby = standby
  }

  private mutating func settle(_ now: UInt64) {
    let elapsed = now - since
    since = now
    switch state {
    case .running: residency.running = powerSaturatingAdd(residency.running, elapsed)
    case .suspendToIdle:
      residency.suspendToIdle = powerSaturatingAdd(residency.suspendToIdle, elapsed)
    case .connectedStandby:
      if phase == .maintenance {
        residency.standbyMaintenance = powerSaturatingAdd(residency.standbyMaintenance, elapsed)
      } else {
        residency.standbyIdle = powerSaturatingAdd(residency.standbyIdle, elapsed)
      }
    case .off: break
    }
  }

  private mutating func move(
    to next: SystemPowerState, phase nextPhase: StandbyPhase, cause: PowerStateCause, at now: UInt64
  ) -> PowerStateEvent {
    settle(now)
    let event = PowerStateEvent(boot: now, from: state, to: next, phase: nextPhase, cause: cause)
    state = next
    phase = nextPhase
    if nextPhase != .maintenance { maintenanceDeadline = nil }
    return event
  }

  /// Residency including the time since the last change, without changing
  /// state. Nil when `now` is before the last change.
  public func residency(at now: UInt64) -> PowerResidency? {
    guard now >= since else { return nil }
    var copy = SystemPowerStateMachine(bootNow: since, standby: standby)
    copy.state = state
    copy.phase = phase
    copy.residency = residency
    copy.settle(now)
    return copy.residency
  }

  /// Record that a suspend cycle was admitted in `mode`. Allowed from
  /// Running, and from connected standby's maintenance phase for that same
  /// mode (the re-entry after a maintenance wake-up).
  public mutating func beginSleep(_ mode: SleepMode, at now: UInt64) -> PowerStateEvent? {
    guard now >= since else { return nil }
    switch (state, mode) {
    case (.running, .suspendToIdle):
      idleDeeply = true
      residency.sleepEntries = powerSaturatingAdd(residency.sleepEntries, 1)
      return move(to: .suspendToIdle, phase: .none, cause: .request, at: now)
    case (.running, .connectedStandby):
      guard standby != nil else { return nil }
      idleDeeply = true
      consecutiveSpurious = 0
      residency.sleepEntries = powerSaturatingAdd(residency.sleepEntries, 1)
      return move(to: .connectedStandby, phase: .idle, cause: .request, at: now)
    case (.connectedStandby, .connectedStandby):
      guard phase == .maintenance else { return nil }
      idleDeeply = true
      residency.sleepEntries = powerSaturatingAdd(residency.sleepEntries, 1)
      return move(to: .connectedStandby, phase: .idle, cause: .maintenanceDone, at: now)
    default:
      return nil
    }
  }

  /// Record how the suspend cycle begun by `beginSleep` finished, and decide
  /// what follows. Suspend-to-idle always resumes to Running. In connected
  /// standby a wake timer or a matching network packet starts a maintenance
  /// interval and the state continues; a device interrupt or a policy change
  /// resumes to Running; a refusal resumes to Running so the power service
  /// sees it; a return without a wake cause re-enters, up to the policy's
  /// limit of consecutive such returns.
  public mutating func finishSleep(_ exit: SleepExit, at now: UInt64)
    -> (event: PowerStateEvent, followUp: SleepFollowUp)?
  {
    guard now >= since, idleDeeply, state == .suspendToIdle || state == .connectedStandby
    else { return nil }
    idleDeeply = false
    let cause: PowerStateCause
    switch exit {
    case .wake(.interrupt): cause = .wakeInterrupt
    case .wake(.timer): cause = .wakeTimer
    case .wake(.networkPattern): cause = .wakeNetworkPattern
    case .wake(.policyChange): cause = .policyChange
    case .armingFailed, .deviceRefused, .platformRefused: cause = .refused
    case .platformReturned: cause = .spurious
    }
    switch cause {
    case .refused: residency.refusals = powerSaturatingAdd(residency.refusals, 1)
    case .spurious: residency.spuriousReturns = powerSaturatingAdd(residency.spuriousReturns, 1)
    default: residency.wakes = powerSaturatingAdd(residency.wakes, 1)
    }
    if state == .connectedStandby, let standby {
      switch cause {
      case .wakeTimer, .wakeNetworkPattern:
        consecutiveSpurious = 0
        residency.maintenanceWakes = powerSaturatingAdd(residency.maintenanceWakes, 1)
        let until = powerSaturatingAdd(now, standby.maintenanceBudget)
        let event = move(to: .connectedStandby, phase: .maintenance, cause: cause, at: now)
        maintenanceDeadline = until
        return (event, .maintain(until: until))
      case .spurious:
        consecutiveSpurious += 1
        if consecutiveSpurious < standby.spuriousLimit {
          let event = move(to: .connectedStandby, phase: .maintenance, cause: cause, at: now)
          maintenanceDeadline = now
          return (event, .reenter)
        }
      default:
        break
      }
    }
    consecutiveSpurious = 0
    return (move(to: .running, phase: .none, cause: cause, at: now), .resumed)
  }

  /// Whether a maintenance interval has used its whole budget, so the kernel
  /// must ask to re-enter deep idle. Wake locks still decide whether that
  /// re-entry is admitted.
  public func maintenanceOverdue(at now: UInt64) -> Bool {
    guard state == .connectedStandby, phase == .maintenance, let maintenanceDeadline
    else { return false }
    return now >= maintenanceDeadline
  }

  /// Leave connected standby for Running during a maintenance interval: the
  /// power service's response to user input or a policy change that arrives
  /// while the machine is already awake.
  public mutating func leaveStandby(cause: PowerStateCause, at now: UInt64) -> PowerStateEvent? {
    guard now >= since, state == .connectedStandby, phase == .maintenance,
      cause == .request || cause == .wakeInterrupt || cause == .policyChange
    else { return nil }
    consecutiveSpurious = 0
    return move(to: .running, phase: .none, cause: cause, at: now)
  }

  /// Record that power-off or restart reached the platform's point of no
  /// return. Off is terminal for this kernel instance. It is reached from
  /// Running, or directly from connected standby's maintenance phase: the
  /// machine is already awake there even though the standby state spans the
  /// interval. A system still deep in a sleep state resumes first.
  public mutating func powerOff(at now: UInt64) -> PowerStateEvent? {
    guard now >= since,
      state == .running || (state == .connectedStandby && phase == .maintenance)
    else { return nil }
    return move(to: .off, phase: .none, cause: .request, at: now)
  }
}
