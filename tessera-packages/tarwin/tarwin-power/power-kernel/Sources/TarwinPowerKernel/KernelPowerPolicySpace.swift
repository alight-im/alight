import TarwinPower
import TarwinPowerPolicy
import TarwinSync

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
