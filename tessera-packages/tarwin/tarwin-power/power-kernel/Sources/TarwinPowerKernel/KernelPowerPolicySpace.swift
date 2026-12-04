import TarwinPower
import TarwinPowerPolicy
import TarwinSync
import TarwinTime

/// The board operations of one sleep cycle, bound to the call machine. This
/// adapter is concrete in every specialized kernel build, so the suspend path
/// has no existential or runtime type erasure in the Embedded profile.
private struct MachineSleepPlatform<M: PowerCallMachine>: SuspendPlatform {
  let machine: M
  mutating func bootNow() -> UInt64 { machine.bootTime() }
  mutating func armWakeSources(_ mode: SleepMode, token: UInt64) -> Bool {
    machine.powerSleepArmWakeSources(mode, token: token)
  }
  mutating func suspendDevice(_ node: Int) -> Bool { machine.powerSleepSuspendDevice(node) }
  mutating func resumeDevice(_ node: Int) -> Bool { machine.powerSleepResumeDevice(node) }
  mutating func disarmAndDrain(token: UInt64) -> Bool { machine.powerSleepDisarmAndDrain(token: token) }
  mutating func parkSecondaryCPUs(_ mode: SleepMode, token: UInt64) -> Bool {
    machine.powerSleepParkSecondaryCPUs(mode, token: token)
  }
  mutating func prepareMemorySelfRefresh() -> Bool { machine.powerSleepPrepareMemorySelfRefresh() }
  mutating func parkBootCPU(_ mode: SleepMode, token: UInt64, wake: TimerWakePlan) {
    machine.powerSleepParkBootCPU(mode, token: token, wake: wake)
  }
  mutating func finishMemorySelfRefresh() { machine.powerSleepFinishMemorySelfRefresh() }
  mutating func resumeSecondaryCPUs() { machine.powerSleepResumeSecondaryCPUs() }
  mutating func timersOwed() -> SystemSleepTimers? { machine.powerSleepTimersOwed() }
}

/// The `Power` resource's policy in storage the composition pins for the
/// kernel's life. Reached only through the space, under its lock.
public struct KernelPowerPolicyState: ~Copyable {
  var policy: PowerResourcePolicy
  public init(policy: consuming PowerResourcePolicy) { self.policy = policy }
}

/// The kernel's owner of the `Power` resource's policy (Tarwin §9.4): the
/// dedicated-polling allowances of section 10.5 rule 2 and the exclusion of
/// system sleep, power-off and restart from one another. The power service
/// changes the polling allowances through `Power.allowPolling` and
/// `Power.withdrawPolling` (decision PW-112); the composition's suspend and
/// shutdown machinery runs the transitions themselves through `withPolicy`,
/// so one lock decides every operation of the policy, whoever started it.
///
/// One spin lock covers the policy. It is taken with nothing else held; the
/// machine's effectuation hooks (`powerPollingGranted`,
/// `powerPollingRevoked`) run under it and may take the polling directory's
/// lock inside it, so the power-policy lock is outside that lock in every
/// composition. Nothing else is called under it.
@safe
public struct KernelPowerPolicySpace: ~Copyable, @unchecked Sendable {
  private let state: UnsafeMutablePointer<KernelPowerPolicyState>
  private let lock = KernelSpinLock()

  /// `state` is pinned for the life of the space and reached only through
  /// it.
  // Invariant: The caller's promise above, taken once.
  public init(state: UnsafeMutablePointer<KernelPowerPolicyState>) {
    unsafe self.state = state
  }

  /// The policy with the lock held. The composition's transition machinery
  /// admits and finishes its sleep and shutdown cycles here, and the grant
  /// path of the polling CPUs consults the policy here, so a decision and
  /// the consult that depends on it cannot be reordered. The body must not
  /// sleep or reenter the space.
  // Invariant: `state` is the pinned state; the lock makes the access
  // exclusive.
  public func withPolicy<R>(_ body: (inout PowerResourcePolicy) -> R) -> R {
    lock.lock()
    let result = unsafe body(&state.pointee.policy)
    lock.unlock()
    return result
  }

  /// `Power.allowPolling` once authority is proven: allow `process` to keep
  /// `cpu` out of its idle states for polling, and tell the machine when a
  /// new allowance takes effect so its polling directory dedicates the CPU.
  /// A grant while a transition suspends polling takes effect when the
  /// transition ends and the allowances are granted again; the hook is
  /// best-effort, as the grant path's own retry is.
  // Invariant: As for `withPolicy`.
  public func allowPolling<M: PowerCallMachine>(
    _ authority: borrowing PowerAuthority, machine: M,
    process: UInt64, isSystemService: Bool, cpu: UInt32
  ) -> PollingAllowance {
    lock.lock()
    let allowance = unsafe state.pointee.policy.allowPolling(
      authority, process: process, isSystemService: isSystemService, cpu: cpu)
    if case .allowed = allowance { machine.powerPollingGranted(process: process, cpu: cpu) }
    lock.unlock()
    return allowance
  }

  /// `Power.withdrawPolling` once authority is proven. The machine is told
  /// of the revocation under the same hold of the lock, so a withdraw and a
  /// grant of the same CPU can never reach the polling directory out of
  /// order.
  // Invariant: As for `withPolicy`.
  public func withdrawPolling<M: PowerCallMachine>(
    _ authority: borrowing PowerAuthority, machine: M, process: UInt64
  ) -> UInt32? {
    lock.lock()
    let cpu = unsafe state.pointee.policy.withdrawPolling(authority, process: process)
    if let cpu { machine.powerPollingRevoked(process: process, cpu: cpu) }
    lock.unlock()
    return cpu
  }

  /// `Power.setFrequencyCeiling` once authority is proven. The machine owns
  /// where a cluster's governor lives and how it is serialized with
  /// dispatch; the policy operation itself runs here, under the same lock,
  /// so the authority-bearing decision is the operation the governor sees.
  // Invariant: As for `withPolicy`. The machine calls its `apply` closure
  // at most once and does not reenter this space.
  public func setFrequencyCeiling<M: PowerCallMachine>(
    _ authority: PowerAuthority, machine: M, cluster: UInt32, hertz: UInt64
  ) -> PowerFrequencyCeilingApplication {
    lock.lock()
    let result = machine.powerFrequencyCeiling(cluster: cluster, hertz: hertz) {
      governor, effective, program in
      unsafe state.pointee.policy.setFrequencyCeiling(
        authority, of: &governor, hertz: effective, programMaximum: program)
    }
    lock.unlock()
    return result
  }

  /// `Power.sleep` once authority is proven (Tarwin §26.1–3, decision
  /// PW-117). The machine owns the pinned sleep controller and every board
  /// operation; the policy operation itself runs here, under the same lock
  /// as every other transition decision, so sleep, power-off and restart
  /// exclude one another. The power lock is then taken inside it for the
  /// whole synchronous cycle: admission, the exact folded wake program and
  /// the wake-lock expiries are one serialized decision, and no expiry or
  /// close can reorder around deep idle. The machine never reenters either
  /// space from its board operations; the cycle is bounded by the validated
  /// device plane.
  // Invariant: As for `withPolicy`. The machine visits its pinned controller
  // at most once and its board operations do not reenter this space or the
  // power space.
  public func sleep<M: PowerCallMachine>(
    _ authority: PowerAuthority, machine: M, mode: SleepMode,
    power: UnsafePointer<KernelPowerSpace>
  ) -> PowerSleepTransition {
    lock.lock()
    let result = machine.withPowerSleepController { controller -> PowerSleepTransition in
      unsafe power.pointee.locked(machine) { locks, alarms, _ in
        guard let timers = machine.powerSleepTimersOwed() else { return .blocked }
        var host = unsafe KernelPowerHost(pinnedSpace: power, machine: machine)
        let now = machine.bootTime()
        let admission = unsafe state.pointee.policy.admitSleep(
          authority, mode, sleep: &controller, locks: &locks, alarms: alarms,
          timerWake: timers.wake, timerSleepAdmission: timers.admission,
          maintenanceWake: machine.powerSleepMaintenanceWake(for: mode), now: now,
          expired: { holder in host.wakeLockEnded(holder, state: .expired) })
        guard case .admitted(let token) = admission else {
          switch admission {
          case .blocked: return .blocked
          case .busy: return .busy
          case .unsupported: return .unsupported
          case .admitted: return .busy
          }
        }
        machine.powerSleepAdmitted(mode, token: token, at: now)
        var platform = MachineSleepPlatform(machine: machine)
        let outcome = unsafe state.pointee.policy.suspend(token, sleep: &controller, on: &platform)
        switch outcome {
        case .busy: return .busy
        case .recovering: return .recovering
        case .finished(let exit):
          machine.powerSleepFinished(exit, at: machine.bootTime())
          switch exit {
          case .wake(let cause): return .wake(cause)
          case .armingFailed: return .armingFailed
          case .deviceRefused: return .deviceRefused
          case .platformRefused: return .platformRefused
          case .platformReturned: return .platformReturned
          }
        }
      }
    } ?? .unsupported
    lock.unlock()
    return result
  }

  /// Finish the rollback or wake-source drain of a sleep cycle the service
  /// call already answered as `.recovering` (Tarwin §26.1–3, decision
  /// PW-119). This is a continuation of that authorized transition, not a
  /// new one, so it carries no authority of its own. The same two locks are
  /// held as in the cycle: the power-policy lock excludes a new transition,
  /// and the power lock keeps wake-lock expiry and close serialization from
  /// reordering around the resume. Only a finished cycle produces the
  /// composition's `powerSleepFinished` state-machine and trace point.
  // Invariant: As for `sleep`. The machine visits its pinned controller at
  // most once and its board operations do not reenter either space.
  public func recoverSleep<M: PowerCallMachine>(
    machine: M, power: UnsafePointer<KernelPowerSpace>
  ) -> PowerSleepTransition {
    lock.lock()
    let result = machine.withPowerSleepController { controller -> PowerSleepTransition in
      unsafe power.pointee.locked(machine) { _, _, _ in
        var platform = MachineSleepPlatform(machine: machine)
        let outcome = unsafe state.pointee.policy.recoverSleep(sleep: &controller, on: &platform)
        switch outcome {
        case .busy: return .busy
        case .recovering: return .recovering
        case .finished(let exit):
          machine.powerSleepFinished(exit, at: machine.bootTime())
          switch exit {
          case .wake(let cause): return .wake(cause)
          case .armingFailed: return .armingFailed
          case .deviceRefused: return .deviceRefused
          case .platformRefused: return .platformRefused
          case .platformReturned: return .platformReturned
          }
        }
      }
    } ?? .unsupported
    lock.unlock()
    return result
  }

  /// `Power.shutdown` once authority is proven (Tarwin §26.4, decision
  /// PW-116). The machine owns where the shutdown controller lives and what
  /// the device plane's closures are; the policy operation itself runs
  /// here, under the same lock as every other transition decision, so the
  /// exclusion of sleep, power-off and restart is the operation the
  /// controller sees. The hold spans the quiesce: by the time the service
  /// initiates a shutdown the system is already drained of the work this
  /// lock serializes, and a rollback is bounded by the plane's resume
  /// closures.
  // Invariant: As for `withPolicy`. The machine calls its `run` closure at
  // most once and does not reenter this space.
  public func shutdown<M: PowerCallMachine>(
    _ authority: PowerAuthority, machine: M, kind: ShutdownKind
  ) -> ShutdownResult {
    lock.lock()
    let result = machine.powerShutdown(kind: kind) { controller, sleep, platform, resume in
      unsafe state.pointee.policy.shutdown(
        authority, kind, using: &controller, sleep: sleep, platform: platform, resume: resume)
    }
    if case .finished(.accepted(let accepted)) = result {
      machine.powerShutdownAccepted(accepted, at: machine.bootTime())
    }
    lock.unlock()
    return result
  }

  /// Finish the rollback of a refused shutdown the service call already
  /// answered as `.recovering` (Tarwin §26.4, decision PW-119). This is a
  /// continuation of that authorized transition, not a new one, so it carries
  /// no authority of its own. The power-policy lock is held across the retry,
  /// so recovery finishes before sleep or another shutdown can be admitted;
  /// the platform primitive is never re-invoked.
  // Invariant: As for `shutdown`. The machine calls its `run` closure at
  // most once and does not reenter this space.
  public func recoverShutdown<M: PowerCallMachine>(machine: M) -> ShutdownResult {
    lock.lock()
    let result = machine.powerShutdownRecovery { controller, resume in
      unsafe state.pointee.policy.recoverShutdown(using: &controller, resume: resume)
    }
    lock.unlock()
    return result
  }

  /// The process exited: its allowance goes with it, whoever it was. The
  /// kernel calls it for every process; the cost is that process's hash
  /// chain.
  // Invariant: As for `withPolicy`.
  public func processExited<M: PowerCallMachine>(_ process: UInt64, machine: M) {
    lock.lock()
    if let cpu = unsafe state.pointee.policy.processExited(process) {
      machine.powerPollingRevoked(process: process, cpu: cpu)
    }
    lock.unlock()
  }

  /// A CPU is going offline: nothing may be dedicated to it any more. The
  /// machine revokes the dedication of the process that held it.
  // Invariant: As for `withPolicy`.
  public func cpuOffline<M: PowerCallMachine>(_ cpu: UInt32, machine: M) {
    lock.lock()
    if let process = unsafe state.pointee.policy.cpuOffline(cpu) {
      machine.powerPollingRevoked(process: process, cpu: cpu)
    }
    lock.unlock()
  }
}
