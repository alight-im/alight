import KCore
import TarwinArchHostedMachine
import TarwinSched

/// The hosted machine's one wake alarm in the machine counter's compare-value
/// timebase. Conversion from scheduler Monotonic nanoseconds happens in the
/// hosted platform before this hardware boundary, so no approximation happens here.
private struct HostedIdleWakeHardware: SchedulerIdleWakeHardware {
  let machine: HostedMachine

  mutating func armIdleWake(deadline: UInt64, target cpu: Int) -> Bool {
    machine.armWakeAlarm(deadline, target: cpu)
  }

  mutating func cancelIdleWake() { machine.cancelWakeAlarm() }

  mutating func idleWakeNow() -> UInt64 { machine.counter() }
}

/// Multiplexes the hosted machine's one low-power wake alarm across the
/// processor-local scheduler deadlines that need it.
///
/// A deep idle state can stop the comparator that normally carries the
/// processor's next timer. The scheduler cannot drop that deadline: section
/// 12.7 makes the idle wake exact even though the kernel is tickless. This
/// object owns the machine alarm for kernel idle composition, serializes the
/// fixed-memory multiplexer, publishes the earliest pending processor wake
/// to it in the machine alarm's compare-value timebase, and retargets it
/// when a processor enters with an earlier wake or
/// the target processor leaves idle. A wake that has already become due is
/// never stolen from its target: the expired alarm is left to wake that
/// processor first, and the next registration is programmed by the target's
/// exit pass.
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
  private let treeDeadlines: UnsafeMutableBufferPointer<UInt64>
  private let treeCPUs: UnsafeMutableBufferPointer<Int>
  private var multiplexer: SchedulerIdleWakeMultiplexer<HostedIdleWakeHardware>

  /// Pins the multiplex tree for `machine`. CPUs have no registered wake
  /// initially and the machine alarm is left untouched.
  public init(machine: HostedMachine) {
    guard
      let nodes = SchedulerIdleWakeMultiplexer<HostedIdleWakeHardware>.storageNodes(
        cpuCount: machine.cpuCount)
    else { preconditionFailure("the hosted machine's CPU count cannot form an idle-wake tree") }

    let lock = UnsafeMutablePointer<RawSpinLock>.allocate(capacity: 1)
    unsafe lock.initialize(to: RawSpinLock())
    let deadlines = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: nodes)
    let cpus = UnsafeMutableBufferPointer<Int>.allocate(capacity: nodes)
    guard
      let multiplexer = unsafe SchedulerIdleWakeMultiplexer(
        cpuCount: machine.cpuCount,
        hardware: HostedIdleWakeHardware(machine: machine),
        deadlines: deadlines, cpus: cpus)
    else {
      lock.deinitialize(count: 1)
      lock.deallocate()
      deadlines.deallocate()
      cpus.deallocate()
      preconditionFailure("the hosted machine's idle-wake tree storage is invalid")
    }

    self.machine = machine
    cpuCount = machine.cpuCount
    self.lock = lock
    treeDeadlines = deadlines
    treeCPUs = cpus
    self.multiplexer = multiplexer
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
  /// timer is stopped. The value is an absolute compare value in the hosted
  /// counter epoch, not a scheduler Monotonic nanosecond deadline; the
  /// platform performs that conversion before calling. The machine alarm is
  /// programmed if this registration
  /// is the earliest live wake. False for an invalid CPU, the sentinel value
  /// the alarm hardware itself uses for disarmed, or hardware divergence.
  /// Registering again replaces the CPU's old registration; normal use pairs
  /// one registration with one `leftIdle(on:)` withdrawal.
  @discardableResult
  public func enteringIdle(on cpu: Int, wakeAt: UInt64) -> Bool {
    unsafe lock.pointee.lock(pause: hostedSpinPause)
    let entered = multiplexer.enteringIdle(on: cpu, wakeAt: wakeAt)
    unsafe lock.pointee.unlock()
    return entered
  }

  /// Withdraws `cpu`'s registration after it leaves the idle state. When
  /// that CPU owned the machine alarm, the earliest remaining registration
  /// is programmed before this returns; with none left the alarm is
  /// disarmed.
  @discardableResult
  public func leftIdle(on cpu: Int) -> Bool {
    unsafe lock.pointee.lock(pause: hostedSpinPause)
    let withdrawn = multiplexer.leftIdle(on: cpu)
    unsafe lock.pointee.unlock()
    return withdrawn
  }

  /// The registration currently visible at the root of the multiplex tree,
  /// exposed for diagnostics and tests. It is the scheduler-side earliest
  /// wake in compare values, not necessarily the alarm target while an
  /// already-due target is being allowed to run first.
  public func earliestWake() -> (cpu: Int, deadline: UInt64)? {
    unsafe lock.pointee.lock(pause: hostedSpinPause)
    let earliest = multiplexer.earliestWake()
    unsafe lock.pointee.unlock()
    return earliest
  }
}
