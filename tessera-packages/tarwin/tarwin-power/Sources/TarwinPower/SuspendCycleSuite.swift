import TarwinTime

/// The platform operations one suspend cycle needs, in one value the kernel
/// composition implements once per architecture and board. `SystemSleep`
/// calls them in the order Tarwin §26.1 and §26.3 require; the contract of
/// each operation is the one documented on `SystemSleep.suspendWithPlatform`.
public protocol SuspendPlatform: ~Copyable {
  /// The Boot clock, which keeps counting through suspend.
  mutating func bootNow() -> UInt64
  /// Arm wake-capable interrupts, wake timers and network wake patterns.
  mutating func armWakeSources(_ mode: SleepMode, token: UInt64) -> Bool
  /// Suspend one device of the power plane; false leaves it running.
  mutating func suspendDevice(_ node: Int) -> Bool
  /// Resume one device; false means it is not available yet and is retried.
  mutating func resumeDevice(_ node: Int) -> Bool
  /// Disarm the wake sources and drain what they latched.
  mutating func disarmAndDrain(token: UInt64) -> Bool
  /// Park every secondary CPU; false leaves all of them running.
  mutating func parkSecondaryCPUs(_ mode: SleepMode, token: UInt64) -> Bool
  /// Prepare memory for self-refresh; false is a refusal before any effect.
  mutating func prepareMemorySelfRefresh() -> Bool
  /// Enter the deepest idle state until a wake, programming `wake` as the
  /// independent low-power alarm and checking the gate atomically.
  mutating func parkBootCPU(_ mode: SleepMode, token: UInt64, wake: TimerWakePlan)
  mutating func finishMemorySelfRefresh()
  mutating func resumeSecondaryCPUs()
  /// What the kernel's timer tables owe a sleep entered now (Tarwin §17.2
  /// rule 2): the fold of every timer queue and every table of timer
  /// objects, taken under the lock that serializes arming with admission.
  /// Nil when the clocks cannot be read, which refuses the sleep. The
  /// power alarms are not part of it; admission folds them in itself.
  mutating func timersOwed() -> SystemSleepTimers?
}

extension SuspendPlatform where Self: ~Copyable {
  /// A platform whose only wake timers are the power alarms.
  public mutating func timersOwed() -> SystemSleepTimers? { SystemSleepTimers() }
}

extension SystemSleep {
  /// `admit` for a sleep `platform` is to carry: its timer tables are asked
  /// what they owe the sleep, and its Boot clock, read after they answered,
  /// is the admission's present, so a wake a table already owes blocks the
  /// admission instead of being programmed as an alarm in the past.
  public mutating func admit<Platform: SuspendPlatform & ~Copyable>(
    _ mode: SleepMode, on platform: inout Platform, locks: inout WakeLocks,
    alarms: borrowing WakeAlarms, maintenanceWake: UInt64? = nil,
    expired: (WakeHolder) -> Void
  ) -> SleepAdmission {
    guard let owed = platform.timersOwed() else { return .blocked }
    return admit(
      mode, locks: &locks, alarms: alarms, timerWake: owed.wake,
      timerSleepAdmission: owed.admission, maintenanceWake: maintenanceWake,
      now: platform.bootNow(), expired: expired)
  }

  /// `suspendWithPlatform` over one platform value.
  public mutating func suspend<Platform: SuspendPlatform & ~Copyable>(
    _ token: UInt64, on platform: inout Platform
  ) -> SuspendResult {
    withUnsafeMutablePointer(to: &platform) { p in
      suspendWithPlatform(
        token,
        arm: { p.pointee.armWakeSources($0, token: $1) },
        sleep: { p.pointee.suspendDevice($0) },
        resume: { p.pointee.resumeDevice($0) },
        disarmAndDrain: { p.pointee.disarmAndDrain(token: $0) },
        parkSecondaryCPUs: { p.pointee.parkSecondaryCPUs($0, token: $1) },
        prepareMemorySelfRefresh: { p.pointee.prepareMemorySelfRefresh() },
        parkBootCPU: { p.pointee.parkBootCPU($0, token: $1, wake: $2) },
        finishMemorySelfRefresh: { p.pointee.finishMemorySelfRefresh() },
        resumeSecondaryCPUs: { p.pointee.resumeSecondaryCPUs() })
    }
  }

  /// `recover` over one platform value.
  public mutating func recover<Platform: SuspendPlatform & ~Copyable>(
    on platform: inout Platform
  ) -> SuspendResult {
    withUnsafeMutablePointer(to: &platform) { p in
      recover(
        resume: { p.pointee.resumeDevice($0) },
        disarmAndDrain: { p.pointee.disarmAndDrain(token: $0) })
    }
  }
}

/// Why a suspend-resume cycle of the Power suite (§34.1) did not count.
public enum SuspendCycleFailure: UInt8, Equatable, Sendable {
  /// The self-wake alarm could not be registered.
  case alarmRefused = 1
  /// Admission did not admit the cycle.
  case notAdmitted = 2
  /// The power state machine refused the transition.
  case stateRefused = 3
  /// The cycle finished with something other than the self-wake timer.
  case wrongExit = 4
  /// The machine resumed before the self-wake deadline.
  case earlyWake = 5
  /// The machine resumed later than the plan allows after the wake window.
  case lateWake = 6
  /// The Boot clock went backwards across the cycle.
  case clockWentBack = 7
  /// Devices suspended and devices resumed do not balance.
  case deviceImbalance = 8
  /// Recovery did not finish within the plan's attempts.
  case recoveryStuck = 9
  /// The self-wake alarm was not due, or not present, after the cycle.
  case alarmLost = 10
  /// The self-wake came due before admission on every attempt the plan
  /// allows: the machine never got from planning the cycle to its sleep
  /// within the plan's interval.
  case wakeDueBeforeSleep = 11
}

/// What the Power suite runs. All durations are Boot-time nanoseconds and are
/// supplied by the lab plan for the reference device; none has a default.
public struct SuspendCyclePlan: Equatable, Sendable {
  public let mode: SleepMode
  public let cycles: UInt64
  /// How long after entry the self-wake timer fires.
  public let sleepInterval: UInt64
  /// Coalescing tolerance of the self-wake timer.
  public let tolerance: UInt64
  /// Longest acceptable resume latency after the end of the wake window.
  public let resumeBound: UInt64
  /// How many times recovery is retried for a device that is not back yet.
  public let recoveryAttempts: UInt32

  public init?(
    mode: SleepMode, cycles: UInt64, sleepInterval: UInt64, tolerance: UInt64,
    resumeBound: UInt64, recoveryAttempts: UInt32
  ) {
    guard cycles != 0, sleepInterval != 0, recoveryAttempts != 0 else { return nil }
    self.mode = mode
    self.cycles = cycles
    self.sleepInterval = sleepInterval
    self.tolerance = tolerance
    self.resumeBound = resumeBound
    self.recoveryAttempts = recoveryAttempts
  }
}

/// The counters of one Power-suite run.
public struct SuspendCycleTally: Equatable, Sendable {
  public internal(set) var successful: UInt64 = 0
  public internal(set) var failed: UInt64 = 0
  /// The first failure and the zero-based cycle it happened in.
  public internal(set) var firstFailure: SuspendCycleFailure?
  public internal(set) var firstFailedCycle: UInt64 = 0
  /// Longest observed resume latency after the self-wake deadline.
  public internal(set) var worstResumeLatency: UInt64 = 0
  /// True when a recovery never finished: the run stopped there because the
  /// machine is not in a state another cycle may start from.
  public internal(set) var aborted = false
  /// Cycles planned again because their self-wake came due before the
  /// machine could be admitted to the sleep: the kernel rightly did not
  /// sleep past a due wake, so no suspend happened to judge.
  public internal(set) var replanned: UInt64 = 0
  public init() {}

  mutating func fail(_ failure: SuspendCycleFailure, cycle: UInt64) {
    failed &+= 1
    if firstFailure == nil {
      firstFailure = failure
      firstFailedCycle = cycle
    }
  }
}

/// Counts device suspends and resumes around the real platform so each cycle
/// can be judged without trusting the platform's own bookkeeping.
private struct CountingPlatform<Platform: SuspendPlatform & ~Copyable>: SuspendPlatform, ~Copyable {
  let base: UnsafeMutablePointer<Platform>
  var suspended: UInt64 = 0
  var resumed: UInt64 = 0
  init(_ base: UnsafeMutablePointer<Platform>) { self.base = base }
  mutating func bootNow() -> UInt64 { base.pointee.bootNow() }
  mutating func armWakeSources(_ mode: SleepMode, token: UInt64) -> Bool {
    base.pointee.armWakeSources(mode, token: token)
  }
  mutating func suspendDevice(_ node: Int) -> Bool {
    guard base.pointee.suspendDevice(node) else { return false }
    suspended &+= 1
    return true
  }
  mutating func resumeDevice(_ node: Int) -> Bool {
    guard base.pointee.resumeDevice(node) else { return false }
    resumed &+= 1
    return true
  }
  mutating func disarmAndDrain(token: UInt64) -> Bool { base.pointee.disarmAndDrain(token: token) }
  mutating func parkSecondaryCPUs(_ mode: SleepMode, token: UInt64) -> Bool {
    base.pointee.parkSecondaryCPUs(mode, token: token)
  }
  mutating func prepareMemorySelfRefresh() -> Bool { base.pointee.prepareMemorySelfRefresh() }
  mutating func parkBootCPU(_ mode: SleepMode, token: UInt64, wake: TimerWakePlan) {
    base.pointee.parkBootCPU(mode, token: token, wake: wake)
  }
  mutating func finishMemorySelfRefresh() { base.pointee.finishMemorySelfRefresh() }
  mutating func resumeSecondaryCPUs() { base.pointee.resumeSecondaryCPUs() }
  mutating func timersOwed() -> SystemSleepTimers? { base.pointee.timersOwed() }
}

/// Run the suspend-resume cycles of the Power suite (§34.1) on this machine.
///
/// Each cycle registers a self-wake alarm for `process`/`port`, admits the
/// plan's sleep mode, suspends through `platform`, and after resume judges the
/// cycle: it finished by the wake timer, not before the alarm's deadline and
/// within the plan's bound after its window; the Boot clock did not go back;
/// every device that was suspended was resumed; and the alarm is due. The
/// platform's timer tables are part of each admission, so a wake timer of
/// theirs earlier than the self-wake fails the cycle as an early wake and
/// one that refuses the sleep fails it as not admitted. A cycle whose own
/// self-wake came due before admission (the processor was taken away for
/// longer than the plan's interval between the two) never slept: it is
/// planned again with a new alarm, at most `recoveryAttempts` times, and
/// counted in `replanned`; after that it fails as `wakeDueBeforeSleep`. A cycle
/// that fails any check counts as failed and the run continues, so the tally
/// is the evidence; only a recovery that never finishes stops the run.
///
/// Every state change is passed to `trace` for the kernel trace ring. The
/// caller holds the Power resource and serializes this run with policy and
/// topology changes exactly as for `SystemSleep.admit`.
public func runSuspendCycles<Platform: SuspendPlatform & ~Copyable>(
  _ plan: SuspendCyclePlan, sleep: inout SystemSleep, locks: inout WakeLocks,
  alarms: inout WakeAlarms, state: inout SystemPowerStateMachine,
  platform: inout Platform, process: UInt64, port: UInt64,
  trace: (PowerStateEvent) -> Void
) -> SuspendCycleTally {
  var tally = SuspendCycleTally()
  withUnsafeMutablePointer(to: &platform) { base in
    var counting = CountingPlatform(base)
    var cycle: UInt64 = 0
    var replans: UInt32 = 0
    while cycle < plan.cycles {
      var replan = false
      defer {
        if replan {
          replans += 1
          tally.replanned &+= 1
        } else {
          replans = 0
          cycle += 1
        }
      }
      let before = counting.bootNow()
      let (deadline, overflow) = before.addingReportingOverflow(plan.sleepInterval)
      guard !overflow else {
        tally.fail(.alarmRefused, cycle: cycle)
        continue
      }
      // Connected standby is admitted only against a live periodic
      // maintenance wake, so its self-wake is periodic; the one-shot form is
      // exactly what Power.scheduleWake registers.
      let alarm =
        plan.mode == .connectedStandby
        ? alarms.schedulePeriodic(
          process: process, port: port, key: cycle, deadline: deadline,
          tolerance: plan.tolerance, period: plan.sleepInterval)
        : alarms.schedule(
          process: process, port: port, key: cycle, deadline: deadline,
          tolerance: plan.tolerance)
      guard alarm != 0, let registered = alarms.alarm(id: alarm) else {
        tally.fail(.alarmRefused, cycle: cycle)
        continue
      }
      guard
        case .admitted(let token) = sleep.admit(
          plan.mode, on: &counting, locks: &locks, alarms: alarms,
          maintenanceWake: plan.mode == .connectedStandby ? alarm : nil,
          expired: { _ in })
      else {
        _ = alarms.cancel(alarm)
        if counting.bootNow() < deadline {
          tally.fail(.notAdmitted, cycle: cycle)
        } else if replans < plan.recoveryAttempts {
          replan = true
        } else {
          tally.fail(.wakeDueBeforeSleep, cycle: cycle)
        }
        continue
      }
      var failure: SuspendCycleFailure?
      if let event = state.beginSleep(plan.mode, at: before) {
        trace(event)
      } else {
        failure = .stateRefused
      }

      let suspendedBefore = counting.suspended
      let resumedBefore = counting.resumed
      var result = sleep.suspend(token, on: &counting)
      var attempts = plan.recoveryAttempts
      while result == .recovering, attempts != 0 {
        attempts -= 1
        result = sleep.recover(on: &counting)
      }
      let after = counting.bootNow()
      guard case .finished(let exit) = result else {
        // The controller still owns an unfinished cycle: no further cycle can
        // be admitted, and the alarm stays registered for the recovery path.
        tally.fail(.recoveryStuck, cycle: cycle)
        tally.aborted = true
        return
      }
      if failure == nil {
        // A clock that went back is this cycle's failure, judged below; the
        // state machine still has to leave the sleep state it entered.
        if let finished = state.finishSleep(exit, at: after < before ? before : after) {
          trace(finished.event)
        } else {
          failure = .stateRefused
        }
      }

      if failure == nil {
        if after < before {
          failure = .clockWentBack
        } else if exit != .wake(.timer) {
          failure = .wrongExit
        } else if after < deadline {
          failure = .earlyWake
        } else if after > registered.latest, after - registered.latest > plan.resumeBound {
          failure = .lateWake
        } else if counting.suspended &- suspendedBefore != counting.resumed &- resumedBefore {
          failure = .deviceImbalance
        } else if alarms.alarm(id: alarm) == nil {
          failure = .alarmLost
        }
      }
      _ = alarms.cancel(alarm)
      if let failure {
        tally.fail(failure, cycle: cycle)
      } else {
        tally.successful &+= 1
        let latency = after - deadline
        if latency > tally.worstResumeLatency { tally.worstResumeLatency = latency }
      }
    }
    // A standby run ends awake: the suite, holding Power, asks for Running.
    if state.state == .connectedStandby,
      let event = state.leaveStandby(cause: .request, at: counting.bootNow())
    {
      trace(event)
    }
  }
  return tally
}

/// Fixed-buffer writer for the evidence record.
private struct EvidenceSink {
  let buffer: UnsafeMutableBufferPointer<UInt8>
  var count = 0
  var overflowed = false

  mutating func byte(_ value: UInt8) {
    guard count < buffer.count else {
      overflowed = true
      return
    }
    buffer[count] = value
    count += 1
  }
  mutating func text(_ value: StaticString) {
    value.withUTF8Buffer { for byte in $0 { self.byte(byte) } }
  }
  mutating func bytes(_ value: UnsafeBufferPointer<UInt8>) {
    for byte in value { self.byte(byte) }
  }
  mutating func decimal(_ value: UInt64) {
    var divisor: UInt64 = 1
    while value / divisor >= 10 { divisor *= 10 }
    var rest = value
    while divisor != 0 {
      byte(UInt8(48 + rest / divisor))
      rest %= divisor
      divisor /= 10
    }
  }
  mutating func hex(_ value: UInt8) {
    let digits: StaticString = "0123456789ABCDEF"
    byte(digits.utf8Start[Int(value >> 4)])
    byte(digits.utf8Start[Int(value & 15)])
  }
}

private func evidenceToken(_ value: UnsafeBufferPointer<UInt8>) -> Bool {
  guard !value.isEmpty else { return false }
  for byte in value where byte < 0x21 || byte > 0x7e { return false }
  return true
}

extension SuspendCycleTally {
  /// Write the machine-readable counter record the §34 acceptance collection
  /// reads from the head of a reference device's `power.10000-cycles`
  /// capture: a header naming the record, its format version and `release`,
  /// then the collection (16 UUID bytes), the case key, the device's
  /// architecture and kernel build, and the two counters, tab-separated one
  /// per line, closed by a terminator line. Returns the bytes written, or nil
  /// when the buffer is too small or a caller-supplied field is empty or not
  /// printable ASCII (which could forge a line or a field).
  public func writeEvidence(
    into buffer: UnsafeMutableBufferPointer<UInt8>, release: UnsafeBufferPointer<UInt8>,
    collection: UnsafeBufferPointer<UInt8>, arch: UnsafeBufferPointer<UInt8>,
    build: UnsafeBufferPointer<UInt8>
  ) -> Int? {
    guard collection.count == 16, evidenceToken(release), evidenceToken(arch),
      evidenceToken(build)
    else { return nil }
    var sink = EvidenceSink(buffer: buffer)
    sink.text("tarwin-power-cycles\tv1\t")
    sink.bytes(release)
    sink.text("\ncollection\t")
    for index in 0..<16 {
      if index == 4 || index == 6 || index == 8 || index == 10 { sink.byte(0x2d) }
      sink.hex(collection[index])
    }
    sink.text("\nkey\tpower.10000-cycles\narch\t")
    sink.bytes(arch)
    sink.text("\nbuild\t")
    sink.bytes(build)
    sink.text("\nsuccessful-cycles\t")
    sink.decimal(successful)
    sink.text("\nfailed-cycles\t")
    sink.decimal(failed)
    sink.text("\nend\ttarwin-power-cycles\n")
    return sink.overflowed ? nil : sink.count
  }
}
