import KCore
import TarwinArchHostedMachine

/// Multiplexes the hosted machine's one low-power wake alarm across the
/// processor-local scheduler deadlines that need it.
///
/// A deep idle state can stop the comparator that normally carries the
/// processor's next timer. The scheduler cannot drop that deadline: section
/// 12.7 makes the idle wake exact even though the kernel is tickless. This
/// object owns the machine alarm for kernel idle composition, publishes the
/// earliest pending processor wake to it, and retargets it when a processor
/// enters with an earlier wake or the target processor leaves idle. A wake
/// that has already become due is never stolen from its target: the expired
/// alarm is left to wake that processor first, and the next registration is
/// programmed by the target's exit pass.
///
/// The machine has one alarm. An owner that installs this object for idle
/// composition must not use the same alarm concurrently for system sleep or
/// runtime-service time control; boot chooses which composition owns that
/// hardware resource. All storage is pinned at initialization. Registration
/// and withdrawal update a fixed binary min-tree in at most nine comparisons
/// on the hosted machine's 512-processor bound and allocate nothing.
public final class HostedKernelIdleWakeAlarm: @unchecked Sendable {
  /// The machine whose counter and wake alarm are multiplexed.
  public let machine: HostedMachine
  /// Processors this object can target.
  public let cpuCount: Int

  private let lock: UnsafeMutablePointer<RawSpinLock>
  private let treeWidth: Int
  private let treeDeadlines: UnsafeMutableBufferPointer<UInt64>
  private let treeCPUs: UnsafeMutableBufferPointer<Int>
  private var armedCPU = -1
  private var armedDeadline = UInt64.max

  /// Pins the multiplex tree for `machine`. CPUs have no registered wake
  /// initially and the machine alarm is left untouched.
  public init(machine: HostedMachine) {
    var width = 1
    while width < machine.cpuCount { width <<= 1 }

    let lock = UnsafeMutablePointer<RawSpinLock>.allocate(capacity: 1)
    unsafe lock.initialize(to: RawSpinLock())
    let deadlines = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2 * width)
    let cpus = UnsafeMutableBufferPointer<Int>.allocate(capacity: 2 * width)
    deadlines.initialize(repeating: UInt64.max)
    cpus.initialize(repeating: -1)

    self.machine = machine
    cpuCount = machine.cpuCount
    self.lock = lock
    treeWidth = width
    treeDeadlines = deadlines
    treeCPUs = cpus
  }

  deinit {
    unsafe lock.deinitialize(count: 1)
    lock.deallocate()
    treeDeadlines.deinitialize()
    treeDeadlines.deallocate()
    treeCPUs.deinitialize()
    treeCPUs.deallocate()
  }

  /// Registers `wakeAt` as the next wake `cpu` must not lose while its local
  /// timer is stopped, and programs the machine alarm if this registration is
  /// the earliest live wake. False for an invalid CPU or the sentinel value
  /// the alarm hardware itself uses for disarmed. Registering again replaces
  /// the CPU's old registration; normal use pairs one registration with one
  /// `leftIdle(on:)` withdrawal.
  @discardableResult
  public func enteringIdle(on cpu: Int, wakeAt: UInt64) -> Bool {
    guard cpu >= 0, cpu < cpuCount, wakeAt != UInt64.max else { return false }
    unsafe lock.pointee.lock(pause: hostedSpinPause)
    updateTree(cpu: cpu, deadline: wakeAt)
    programAlarmLocked(preserveDueTarget: true)
    unsafe lock.pointee.unlock()
    return true
  }

  /// Withdraws `cpu`'s registration after it leaves the idle state. When
  /// that CPU owned the machine alarm, the earliest remaining registration is
  /// programmed before this returns; with none left the alarm is disarmed.
  public func leftIdle(on cpu: Int) {
    guard cpu >= 0, cpu < cpuCount else { return }
    unsafe lock.pointee.lock(pause: hostedSpinPause)
    updateTree(cpu: cpu, deadline: UInt64.max)
    if cpu == armedCPU {
      armedCPU = -1
      armedDeadline = UInt64.max
    }
    programAlarmLocked(preserveDueTarget: false)
    unsafe lock.pointee.unlock()
  }

  /// The registration currently visible at the root of the multiplex tree,
  /// exposed for diagnostics and tests. It is the scheduler-side earliest
  /// wake, not necessarily the alarm target while an already-due target is
  /// being allowed to run first.
  public func earliestWake() -> (cpu: Int, deadline: UInt64)? {
    unsafe lock.pointee.lock(pause: hostedSpinPause)
    let cpu = treeCPUs[1]
    let deadline = treeDeadlines[1]
    unsafe lock.pointee.unlock()
    return cpu >= 0 ? (cpu, deadline) : nil
  }

  private func updateTree(cpu: Int, deadline: UInt64) {
    var node = treeWidth + cpu
    treeDeadlines[node] = deadline
    treeCPUs[node] = deadline == UInt64.max ? -1 : cpu
    node /= 2
    while node != 0 {
      let left = node * 2
      let right = left + 1
      if treeDeadlines[left] <= treeDeadlines[right] {
        treeDeadlines[node] = treeDeadlines[left]
        treeCPUs[node] = treeCPUs[left]
      } else {
        treeDeadlines[node] = treeDeadlines[right]
        treeCPUs[node] = treeCPUs[right]
      }
      node /= 2
    }
  }

  /// Reconciles the one machine alarm with the root registration. The lock
  /// is held. `preserveDueTarget` is the entry-side rule that an expired
  /// alarm remains owned by its target even when another processor has since
  /// registered; withdrawal clears ownership first, so it passes false and
  /// can immediately move the alarm to the next sleeper.
  private func programAlarmLocked(preserveDueTarget: Bool) {
    let bestCPU = treeCPUs[1]
    let bestDeadline = treeDeadlines[1]
    guard bestCPU >= 0 else {
      if armedCPU >= 0 {
        machine.cancelWakeAlarm()
        armedCPU = -1
        armedDeadline = UInt64.max
      }
      return
    }

    if armedCPU >= 0 {
      if bestCPU == armedCPU {
        guard bestDeadline != armedDeadline else { return }
      } else {
        if preserveDueTarget, armedDeadline <= machine.counter() { return }
        guard bestDeadline < armedDeadline else { return }
      }
    }

    // Valid registrations are the only way a CPU enters the tree, so the
    // machine accepts this target by contract.
    _ = machine.armWakeAlarm(bestDeadline, target: bestCPU)
    armedCPU = bestCPU
    armedDeadline = bestDeadline
  }
}
