import TarwinTime

public enum SleepMode: Equatable, Sendable { case suspendToIdle, connectedStandby }
public enum SleepExit: Equatable {
  case wake(WakeCause)
  case armingFailed, deviceRefused, platformRefused, platformReturned
}
public enum SuspendResult: Equatable {
  case busy, recovering
  case finished(SleepExit)
}
public enum SleepAdmission: Equatable {
  case blocked, busy, unsupported
  case admitted(UInt64)
}

extension WakeAlarms {
  /// Fold ordinary wake-timer queues and process-surviving power alarms into
  /// the single Boot-clock wake program the platform must preserve through
  /// deep idle. The nearest instant wins and `.unavailable` is sticky: the
  /// same value is used for admission and for programming the low-power wake,
  /// so those decisions cannot disagree.
  public func sleepWakePlan(including timerWake: TimerWakePlan) -> TimerWakePlan {
    guard let wake = nextWakeLimit else { return timerWake }
    return timerWake.including(.atBoot(wake))
  }
}

/// One controller per power plane. Serialize changes of locks/topology with
/// admission: a change after admission must wake the gate or wait for recovery.
public struct SystemSleep: ~Copyable {
  private let gate: UnsafePointer<WakeGate>
  private let connectedStandbySupported: Bool
  private var devices: SleepTransaction, generation: UInt64?, outcome: SleepExit?
  private var mode: SleepMode?, wakePlan: TimerWakePlan?
  /// `order` must be initialized, pinned storage of at least `nodes` words
  /// and remain immutable while this controller exists. `scratch` needs the
  /// `suspendScratchCount` words only during validation and may be reused
  /// afterwards; neither validation nor a later suspend cycle allocates.
  public init?(
    nodes: Int, dependencies: UnsafeBufferPointer<PowerEdge>,
    scratch: UnsafeMutableBufferPointer<Int>, order: UnsafeMutableBufferPointer<Int>,
    gate: UnsafePointer<WakeGate>, connectedStandbySupported: Bool = false
  ) {
    guard planSuspend(nodes, dependencies, scratch: scratch, into: order) else { return nil }
    // `order` is caller-pinned capacity and may be larger than the plane.
    // Validation writes exactly `nodes` entries; carrying the whole backing
    // into the transaction would treat uninitialized spare capacity as devices.
    devices = SleepTransaction(
      order: UnsafeBufferPointer(start: order.baseAddress, count: nodes))
    self.gate = gate
    self.connectedStandbySupported = connectedStandbySupported
  }
  /// Hold the policy and topology admission lock for this short section
  /// only. Publish the token to policy-change producers before unlocking.
  /// Connected standby additionally requires the ID of a live periodic
  /// maintenance wake in the same serialized alarm registry. That direct
  /// generationed lookup is the admission proof that Tarwin's periodic wake
  /// half of connected standby is armed; a maintenance deadline already
  /// reached blocks admission until the wake is drained and rearmed.
  ///
  /// `timerWake` is the folded `OneShotTimers.nextWake(preparingSleep: true)`
  /// plan for every timer queue serialized with this admission, and
  /// `timerSleepAdmission` is the OR of their exact `systemSleepAdmission`
  /// results. They are part of the wake-source contract rather than hints: a
  /// plan already at or before the current Boot time is a pending wake and
  /// must be drained first, `.unavailable` means a live wake-marked timer
  /// cannot be preserved across deep idle, and a monotonic wake-source timer
  /// refuses entry because no independent low-power alarm can carry a clock
  /// that stops for the sleep interval. `.none`/`.admissible` are valid only
  /// when the folded queues contain no wake source requiring either response.
  ///
  /// Admission retains the exact folded plan with the cycle token. Suspend
  /// passes that immutable value to the platform parking primitive rather than
  /// recomputing or accepting a second plan, so admission and low-power wake
  /// programming cannot diverge inside one serialized cycle.
  public mutating func admit(
    _ mode: SleepMode, locks: inout WakeLocks, alarms: borrowing WakeAlarms,
    timerWake: TimerWakePlan, timerSleepAdmission: TimerSleepAdmission,
    maintenanceWake: UInt64? = nil, now: UInt64,
    expired: (WakeHolder) -> Void
  ) -> SleepAdmission {
    guard generation == nil else { return .busy }
    if mode == .connectedStandby {
      guard connectedStandbySupported, let maintenanceWake,
        let maintenance = alarms.alarm(id: maintenanceWake), maintenance.period != 0
      else { return .unsupported }
      guard maintenance.deadline > now else { return .blocked }
    }
    guard timerSleepAdmission == .admissible else { return .blocked }
    // Every registered Power.scheduleWake alarm is a wake timer. While the
    // alarm is inside its post-deadline tolerance window the platform can
    // still program the window end as the low-power wake. Once that end has
    // also been reached, however, the alarm is a pending wake source rather
    // than merely work that may be noticed after resume: entering suspend
    // before draining it could leave no future timer interrupt. Fold it with
    // the ordinary timer plan so admission and wake programming use the same
    // nearest Boot instant. Connected standby maintenance is checked above as
    // well because admission must prove that particular periodic registration
    // rather than infer it from any queue head.
    let wakePlan = alarms.sleepWakePlan(including: timerWake)
    switch wakePlan {
    case .none:
      break
    case .atBoot(let wake):
      if wake <= now { return .blocked }
    case .unavailable:
      return .blocked
    }
    // Expiry and the prevents-sleep test are one atomic policy-lock operation:
    // a CPU lock whose Boot-time deadline has passed must never block admission.
    // Attribution cannot be discarded here: the power service owes each holder
    // the same audit/close notification as a timer-driven expiry.
    locks.expire(now: now, yield: expired)
    guard !locks.preventsSystemSleep() else { return .blocked }
    guard let token = gate.pointee.arm() else { return .busy }
    generation = token
    self.mode = mode
    self.wakePlan = wakePlan
    return .admitted(token)
  }
  private enum ParkOutcome: Equatable {
    case completed
    case refused
  }

  /// Arm sources before powering down the first device. The platform idle
  /// primitive must check gate.armed(token) as part of parking, paired with
  /// the producer's persistent kick. A plain check followed by WFI is unsafe.
  private mutating func transition(
    _ token: UInt64,
    arm: (SleepMode, UInt64) -> Bool, sleep: (Int) -> Bool,
    park: (SleepMode, UInt64, TimerWakePlan) -> ParkOutcome, resume: (Int) -> Bool,
    disarmAndDrain: (UInt64) -> Bool
  ) -> SuspendResult {
    guard generation == token, let mode, let wakePlan, outcome == nil else { return .busy }
    if !arm(mode, token) {
      // A wake can race partial arming. Even when the arm operation then
      // reports failure, the validated cause means the machine must take the
      // wake path rather than misclassifying the event as a mere arming
      // failure; stale causes cannot exist because the token names this cycle.
      if let cause = gate.pointee.cause(token) {
        outcome = .wake(cause)
      } else {
        outcome = .armingFailed
      }
    } else if !devices.quiesce(sleep, { !gate.pointee.armed(token) }, resume) {
      if let cause = gate.pointee.cause(token) {
        outcome = .wake(cause)
      } else {
        outcome = .deviceRefused
      }
      if devices.asleep != 0 { return .recovering }
    } else {
      var parkOutcome = ParkOutcome.completed
      if gate.pointee.armed(token) { parkOutcome = park(mode, token, wakePlan) }
      if let cause = gate.pointee.cause(token) {
        outcome = .wake(cause)
      } else {
        outcome = parkOutcome == .completed ? .platformReturned : .platformRefused
      }
    }
    return recover(resume: resume, disarmAndDrain: disarmAndDrain)
  }

  /// Arm sources before powering down the first device. The platform idle
  /// primitive must check gate.armed(token) as part of parking, paired with
  /// the producer's persistent kick. A plain check followed by WFI is unsafe.
  /// Use this primitive only when that one platform operation already contains
  /// the required secondary-CPU and memory-self-refresh ordering; otherwise
  /// use `suspendWithPlatform`, which makes that ordering explicit.
  public mutating func suspend(
    _ token: UInt64,
    arm: (SleepMode, UInt64) -> Bool, sleep: (Int) -> Bool,
    park: (SleepMode, UInt64, TimerWakePlan) -> Void, resume: (Int) -> Bool,
    disarmAndDrain: (UInt64) -> Bool
  ) -> SuspendResult {
    transition(
      token,
      arm: arm, sleep: sleep,
      park: { mode, token, wakePlan in
        park(mode, token, wakePlan)
        return .completed
      },
      resume: resume, disarmAndDrain: disarmAndDrain)
  }

  /// Suspend with the platform operations in the order Tarwin requires but
  /// cannot itself perform portably: secondary CPUs are parked while memory
  /// is still coherent, the memory controller is prepared for self-refresh,
  /// and the boot CPU enters the platform's deepest idle state. While the
  /// machine is idle the platform must hold memory in self-refresh; the exact
  /// hardware transition may be inside the deepest-idle primitive. Wake or a
  /// spurious return reverses the software preparation before the first
  /// device is resumed.
  ///
  /// `parkSecondaryCPUs` returns false only when it has left every secondary
  /// CPU running; it may use the token to fail fast on a pending wake. Memory
  /// preparation is also a pre-effect refusal. `parkBootCPU` receives the exact
  /// wake plan admission used, programs its independent low-power alarm from
  /// that value (treating an instant already reached as an immediate wake), and
  /// owns the final atomic armed check paired with the persistent wake kick and
  /// the platform evidence that memory reached self-refresh for the idle interval.
  /// Finishing memory self-refresh and secondary resume are mandatory
  /// platform operations after a successful preparation/park pair, so they
  /// are infallible at this boundary.
  public mutating func suspendWithPlatform(
    _ token: UInt64,
    arm: (SleepMode, UInt64) -> Bool, sleep: (Int) -> Bool,
    resume: (Int) -> Bool, disarmAndDrain: (UInt64) -> Bool,
    parkSecondaryCPUs: (SleepMode, UInt64) -> Bool,
    prepareMemorySelfRefresh: () -> Bool,
    parkBootCPU: (SleepMode, UInt64, TimerWakePlan) -> Void,
    finishMemorySelfRefresh: () -> Void,
    resumeSecondaryCPUs: () -> Void
  ) -> SuspendResult {
    transition(
      token,
      arm: arm, sleep: sleep,
      park: { mode, token, wakePlan in
        guard parkSecondaryCPUs(mode, token) else { return .refused }
        guard prepareMemorySelfRefresh() else {
          resumeSecondaryCPUs()
          return .refused
        }
        parkBootCPU(mode, token, wakePlan)
        finishMemorySelfRefresh()
        resumeSecondaryCPUs()
        return .completed
      },
      resume: resume, disarmAndDrain: disarmAndDrain)
  }
  /// Retry only the unavailable provider or undrained wake sources. No
  /// second sleep is admitted and no already restored dependent is replayed.
  public mutating func recover(resume: (Int) -> Bool, disarmAndDrain: (UInt64) -> Bool)
    -> SuspendResult
  {
    guard let token = generation, let outcome else { return .busy }
    guard devices.restore(resume), disarmAndDrain(token) else { return .recovering }
    gate.pointee.retire(token)
    generation = nil
    mode = nil
    wakePlan = nil
    self.outcome = nil
    return .finished(outcome)
  }
}
