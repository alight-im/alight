import TarwinPower
import TarwinTime

/// One CPU's polling allowance. Caller-pinned storage, one slot per CPU.
public struct PollingAllowanceSlot {
  fileprivate var process: UInt64 = 0
  /// Live allowances, so suspending and resuming polling visits only them.
  fileprivate var previous: Int32 = -1, next: Int32 = -1
  /// Hash chain of allowances by process.
  fileprivate var chain: Int32 = -1
  public init() {}
}

public enum PollingAllowance: Equatable {
  case allowed
  /// The process already holds exactly this allowance.
  case unchanged
  /// Section 10.5 rule 2: system services only.
  case notSystemService
  /// The CPU is allowed to another process; withdraw that one first.
  case cpuTaken(by: UInt64)
  /// The process is allowed another CPU; one process polls on one CPU.
  case processHolds(cpu: UInt32)
  /// Process zero or a CPU this machine does not have.
  case invalid
}

/// Which system transition the Power resource holder has in flight.
public enum PowerTransition: Equatable {
  case running
  /// A sleep cycle admitted under this wake-gate token has not finished.
  case sleeping(token: UInt64)
  /// Devices are being quiesced, or a refused shutdown is still rolling back.
  case shuttingDown(ShutdownKind)
  /// The platform accepted power-off or restart. Terminal for this kernel.
  case off(ShutdownKind)
}

/// The kernel side of the `Power` resource's policy (Tarwin §9.4): what the
/// power service has decided, and the one place its system transitions
/// start. It holds
///
/// - which system service may keep which CPU out of its idle states to poll
///   its port rings (§10.5 rule 2), answered to `tarwin-ipc` through
///   `DedicatedPollingPolicy`;
/// - which of system sleep, power-off and restart is in flight, so that the
///   three exclude each other and nothing follows an accepted shutdown.
///
/// Device power policy (wake-event selection, wake-lock revocation) and the
/// per-cluster frequency ceiling act on their own tables and are gated here
/// by the same authority.
///
/// Every operation is constant time: the CPU index is direct, the process
/// index a hash chain kept in the slots. The caller serializes all
/// operations under the power-policy lock that also covers
/// `SystemSleep.admit`. Pin the value: `DedicatedPollingPolicy` points at it.
public struct PowerResourcePolicy: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<PollingAllowanceSlot>
  private let buckets: UnsafeMutableBufferPointer<Int32>
  private let shift: UInt64
  private var head: Int32 = -1
  public private(set) var allowanceCount = 0
  public private(set) var transition = PowerTransition.running

  /// `slots` holds one slot per CPU. `buckets` is a power of two of at least
  /// that many words. Both are pinned and reached only through this value.
  public init?(
    slots: UnsafeMutableBufferPointer<PollingAllowanceSlot>,
    buckets: UnsafeMutableBufferPointer<Int32>
  ) {
    guard slots.count != 0, slots.count <= Int(Int32.max),
      buckets.count >= slots.count, buckets.count & (buckets.count - 1) == 0
    else { return nil }
    self.slots = slots
    self.buckets = buckets
    // A single bucket uses no hash bits; shifting by the word size is not a
    // shift, so that table is indexed without one.
    shift = UInt64(64 - buckets.count.trailingZeroBitCount)
    for index in slots.indices { slots[index] = PollingAllowanceSlot() }
    for index in buckets.indices { buckets[index] = -1 }
  }

  // MARK: CPU power policy: dedicated polling

  private func bucket(_ process: UInt64) -> Int {
    shift == 64 ? 0 : Int((process &* 0x9E37_79B9_7F4A_7C15) >> shift)
  }

  private func slot(of process: UInt64) -> Int32 {
    var at = buckets[bucket(process)]
    while at >= 0, slots[Int(at)].process != process { at = slots[Int(at)].chain }
    return at
  }

  private mutating func remove(_ index: Int32) {
    let process = slots[Int(index)].process
    let home = bucket(process)
    if buckets[home] == index {
      buckets[home] = slots[Int(index)].chain
    } else {
      var at = buckets[home]
      while at >= 0, slots[Int(at)].chain != index { at = slots[Int(at)].chain }
      if at >= 0 { slots[Int(at)].chain = slots[Int(index)].chain }
    }
    let previous = slots[Int(index)].previous
    let next = slots[Int(index)].next
    if previous >= 0 { slots[Int(previous)].next = next } else { head = next }
    if next >= 0 { slots[Int(next)].previous = previous }
    slots[Int(index)] = PollingAllowanceSlot()
    allowanceCount -= 1
  }

  /// Allow `process` to keep `cpu` polling its port rings. The caller has
  /// resolved whether the process is a system service from its identity; an
  /// application is refused whatever the power service asks.
  public mutating func allowPolling(
    _ authority: borrowing PowerAuthority, process: UInt64, isSystemService: Bool, cpu: UInt32
  ) -> PollingAllowance {
    guard process != 0, Int(cpu) < slots.count else { return .invalid }
    guard isSystemService else { return .notSystemService }
    let held = slot(of: process)
    if held >= 0 { return held == Int32(cpu) ? .unchanged : .processHolds(cpu: UInt32(held)) }
    let index = Int(cpu)
    guard slots[index].process == 0 else { return .cpuTaken(by: slots[index].process) }
    let home = bucket(process)
    slots[index].process = process
    slots[index].chain = buckets[home]
    buckets[home] = Int32(index)
    slots[index].previous = -1
    slots[index].next = head
    if head >= 0 { slots[Int(head)].previous = Int32(index) }
    head = Int32(index)
    allowanceCount += 1
    return .allowed
  }

  /// Withdraw a process's allowance. The returned CPU is the one whose grant
  /// the caller now revokes in the polling directory.
  public mutating func withdrawPolling(
    _ authority: borrowing PowerAuthority, process: UInt64
  ) -> UInt32? {
    processExited(process)
  }

  /// A process is gone: its allowance goes with it.
  public mutating func processExited(_ process: UInt64) -> UInt32? {
    let index = slot(of: process)
    guard index >= 0 else { return nil }
    remove(index)
    return UInt32(index)
  }

  /// A CPU is going offline: nothing may be dedicated to it any more.
  /// Returns the process whose grant the caller revokes.
  public mutating func cpuOffline(_ cpu: UInt32) -> UInt64? {
    guard Int(cpu) < slots.count, slots[Int(cpu)].process != 0 else { return nil }
    let process = slots[Int(cpu)].process
    remove(Int32(cpu))
    return process
  }

  /// The CPU `process` is allowed to poll on, whether or not a transition
  /// currently suspends polling.
  public func pollingCPU(of process: UInt64) -> UInt32? {
    let index = slot(of: process)
    return index >= 0 ? UInt32(index) : nil
  }

  /// What `tarwin-ipc` asks before it dedicates a CPU. No CPU polls while a
  /// sleep or shutdown is in flight: a polling CPU never enters an idle
  /// state, and suspend-to-idle needs every CPU in its deepest one.
  public func allowsDedicatedPolling(process: UInt64, cpu: UInt32) -> Bool {
    guard transition == .running, process != 0, Int(cpu) < slots.count else { return false }
    return slots[Int(cpu)].process == process
  }

  /// Every allowance, most recent first. Its cost is the number of
  /// allowances, not of CPUs.
  public func forEachAllowance(_ yield: (_ process: UInt64, _ cpu: UInt32) -> Void) {
    var at = head
    while at >= 0 {
      let next = slots[Int(at)].next
      yield(slots[Int(at)].process, UInt32(at))
      at = next
    }
  }

  // MARK: System sleep

  /// `SystemSleep.admit` for the Power resource holder. Refused as `.busy`
  /// while another sleep or a shutdown is in flight and after an accepted
  /// shutdown. From admission until the cycle finishes no CPU is allowed to
  /// poll; the caller withdraws the grants (`suspendRingPolling`) before it
  /// suspends.
  public mutating func admitSleep(
    _ authority: borrowing PowerAuthority, _ mode: SleepMode,
    sleep: inout SystemSleep, locks: inout WakeLocks, alarms: borrowing WakeAlarms,
    timerWake: TimerWakePlan, timerSleepAdmission: TimerSleepAdmission,
    maintenanceWake: UInt64? = nil, now: UInt64, expired: (WakeHolder) -> Void
  ) -> SleepAdmission {
    guard transition == .running else { return .busy }
    let admission = sleep.admit(
      mode, locks: &locks, alarms: alarms, timerWake: timerWake,
      timerSleepAdmission: timerSleepAdmission, maintenanceWake: maintenanceWake, now: now,
      expired: expired)
    if case .admitted(let token) = admission { transition = .sleeping(token: token) }
    return admission
  }

  private mutating func settle(_ result: SuspendResult) -> SuspendResult {
    if case .finished = result { transition = .running }
    return result
  }

  /// Run the admitted cycle on the platform. Only the token this policy
  /// admitted is accepted.
  public mutating func suspend<Platform: SuspendPlatform & ~Copyable>(
    _ token: UInt64, sleep: inout SystemSleep, on platform: inout Platform
  ) -> SuspendResult {
    guard transition == .sleeping(token: token) else { return .busy }
    return settle(sleep.suspend(token, on: &platform))
  }

  /// Retry an unfinished resume. Polling stays suspended until it finishes.
  public mutating func recoverSleep<Platform: SuspendPlatform & ~Copyable>(
    sleep: inout SystemSleep, on platform: inout Platform
  ) -> SuspendResult {
    guard case .sleeping = transition else { return .busy }
    return settle(sleep.recover(on: &platform))
  }

  // MARK: Power-off and restart

  private mutating func settle(_ result: ShutdownResult, _ kind: ShutdownKind) -> ShutdownResult {
    switch result {
    case .finished(.accepted): transition = .off(kind)
    case .finished: transition = .running
    case .recovering: transition = .shuttingDown(kind)
    case .busy: break
    }
    return result
  }

  /// `SystemShutdown.shutdown` for the Power resource holder. Refused as
  /// `.busy` while a sleep cycle or another shutdown is in flight. Polling is
  /// suspended from here on, and for good once the platform accepts.
  public mutating func shutdown(
    _ authority: borrowing PowerAuthority, _ kind: ShutdownKind,
    using controller: inout SystemShutdown,
    sleep: (Int) -> Bool, platform: (ShutdownKind) -> Bool, resume: (Int) -> Bool
  ) -> ShutdownResult {
    guard transition == .running else { return .busy }
    return settle(
      controller.shutdown(kind, sleep: sleep, platform: platform, resume: resume), kind)
  }

  /// Retry the rollback of a refused shutdown.
  public mutating func recoverShutdown(
    using controller: inout SystemShutdown, resume: (Int) -> Bool
  ) -> ShutdownResult {
    guard case .shuttingDown(let kind) = transition else { return .busy }
    return settle(controller.recover(resume: resume), kind)
  }

  // MARK: Device power policy and the frequency ceiling

  /// The power service's wake-event selection (DeviceKit.md section 16.4):
  /// whether a registered source is armed by later sleeps. The owner's own
  /// enable is separate, and an armed source is not reconfigured.
  public func selectWakeSource(
    _ authority: borrowing PowerAuthority, in registry: inout WakeSourceRegistry,
    id: UInt64, selected: Bool
  ) -> Bool {
    registry.setSelected(id: id, selected: selected)
  }

  /// Revoke a wake lock under thermal or battery policy (LibTessera §18.2).
  /// The holder is returned for the audit record and the PEER_CLOSED signal.
  public func revokeWakeLock(
    _ authority: borrowing PowerAuthority, in locks: inout WakeLocks, id: UInt64
  ) -> WakeHolder? {
    locks.revoke(id)
  }

  /// Set (or with zero clear) one cluster's frequency ceiling, for example
  /// for low-power mode. It lowers the programmed maximum below what the
  /// thermal band allows and never raises it.
  public func setFrequencyCeiling(
    _ authority: borrowing PowerAuthority, of governor: inout ClusterGovernor,
    hertz: UInt64, programMaximum: (UInt64) -> Bool
  ) -> Bool {
    governor.setPolicyCeiling(hertz, programMaximum: programMaximum)
  }
}
