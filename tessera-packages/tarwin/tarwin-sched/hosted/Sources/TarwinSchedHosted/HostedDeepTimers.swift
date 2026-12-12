import TarwinArchHostedMachine
import TarwinSched
import TarwinSchedKernel
import TarwinTime
import TarwinTimeDeep

/// The hosted machine's per-CPU counter/compare pair as deep-timer hardware.
/// The compare and counter are the same invariant clock the hosted scheduler
/// platform programs; a refusal to act because the caller executes for no
/// virtual CPU is a scheduler composition fault, not timer evidence.
public struct HostedKernelDeadlineHardware<Owner: HostedKernelSchedulerOwner>:
  DeepDeadlineTimerHardware
{
  private let machine: HostedMachine

  public init(machine: HostedMachine) { self.machine = machine }

  public mutating func readCounter() -> UInt64 { machine.counter() }

  public mutating func programDeadline(_ counter: UInt64) -> Bool {
    guard machine.armDeadline(counter) else { Owner.fault(.processorMissing) }
    return true
  }

  public mutating func cancelDeadline() {
    guard machine.disarmDeadline() else { Owner.fault(.processorMissing) }
  }
}

/// Fixed per-CPU deep-timer lanes for a hosted kernel composition.
///
/// Every CPU has the Monotonic and Boot queues timer objects use, a deadline
/// center with room for the scheduler execution and exact sleep-queue
/// sources the platform publishes and any further accounting or subsystem
/// sources the kernel registers, plus stable registrations of both. The storage
/// is pinned for the machine's lifetime. Mutating a lane remains serialized exactly as
/// `DeepTimerLane` requires; these accessors expose the pinned objects and do
/// not add a second synchronization domain.
public final class HostedKernelTimerLanes: @unchecked Sendable {
  /// Stable center token of one processor's scheduler execution wake source.
  /// The high-bit scheduler namespace keeps this positive identity distinct
  /// from exact queue registrations and from timer-object or CPU-accounting
  /// queue identities.
  public static func schedulerToken(on cpu: Int) -> UInt64? {
    kernelSchedulerDeepDeadlineToken(on: cpu)
  }

  public let cpuCount: Int
  public let timerSlotsPerCPU: Int
  public let centerSlotsPerCPU: Int

  private let lanes: UnsafeMutablePointer<DeepTimerLane>
  /// One independently stored key per CPU. Pinned elements avoid a Swift
  /// array value whose whole-property mutation would make simultaneous
  /// hotplug restoration and another CPU's scheduler publication a data race
  /// even when they name different processors. Each element is still mutated
  /// only under the hotplug serialization that owns that processor transition.
  private let schedulerSourceStorage: UnsafeMutableBufferPointer<DeepDeadlineKey?>
  /// One independently stored exact sleep-queue registration key per CPU.
  /// It is separate from the execution key so hotplug restoration and remote
  /// withdrawal never have to infer one center source from the other.
  private let sleepTimerSourceStorage: UnsafeMutableBufferPointer<DeepDeadlineKey?>
  private var initializedLanes = 0
  private var monotonicStorage: [UnsafeMutableBufferPointer<TimerSlot>] = []
  private var bootStorage: [UnsafeMutableBufferPointer<TimerSlot>] = []
  private var centerStorage: [UnsafeMutableBufferPointer<DeepDeadlineSlot>] = []
  private var allocationsDestroyed = false

  /// Pin lanes for exactly the processor set `machine` has. Deriving the
  /// count from the machine keeps the platform hook from covering a different
  /// processor count through a hand-copied boot fact. The returned object
  /// must remain alive for as long as any scheduler CPU can publish or take
  /// a timer through the lanes.
  public static func pin(
    machine: HostedMachine, timerSlotsPerCPU: Int, centerSlotsPerCPU: Int,
    wakesSystem: Bool
  ) -> HostedKernelTimerLanes? {
    HostedKernelTimerLanes(
      cpuCount: machine.cpuCount, timerSlotsPerCPU: timerSlotsPerCPU,
      centerSlotsPerCPU: centerSlotsPerCPU, wakesSystem: wakesSystem)
  }

  /// Construct lanes for every CPU. Nil when a count is invalid, center
  /// storage cannot hold the two lane publications plus both scheduler
  /// sources, or a lane rejects its fixed storage. On failure every partial
  /// allocation is released before the initializer returns. Machine compositions normally
  /// use `pin(machine:timerSlotsPerCPU:centerSlotsPerCPU:wakesSystem:)`; this
  /// count form is the validated primitive beneath it.
  public init?(cpuCount: Int, timerSlotsPerCPU: Int, centerSlotsPerCPU: Int, wakesSystem: Bool) {
    guard cpuCount > 0, cpuCount <= SchedulerPlacementBoard.maximumCPUs,
      timerSlotsPerCPU > 0,
      timerSlotsPerCPU <= OneShotTimers.maximumSlots,
      centerSlotsPerCPU >= 4, centerSlotsPerCPU <= DeepDeadlineCenter.maximumSlots
    else { return nil }
    self.cpuCount = cpuCount
    self.timerSlotsPerCPU = timerSlotsPerCPU
    self.centerSlotsPerCPU = centerSlotsPerCPU
    lanes = UnsafeMutablePointer<DeepTimerLane>.allocate(capacity: cpuCount)
    schedulerSourceStorage = .allocate(capacity: cpuCount)
    schedulerSourceStorage.initialize(repeating: nil)
    sleepTimerSourceStorage = .allocate(capacity: cpuCount)
    sleepTimerSourceStorage.initialize(repeating: nil)

    var complete = false
    defer {
      if !complete { destroyAllocations() }
    }

    for cpu in 0..<cpuCount {
      let monotonic = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: timerSlotsPerCPU)
      monotonic.baseAddress!.initialize(repeating: TimerSlot(), count: timerSlotsPerCPU)
      let boot = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: timerSlotsPerCPU)
      boot.baseAddress!.initialize(repeating: TimerSlot(), count: timerSlotsPerCPU)
      let center = UnsafeMutableBufferPointer<DeepDeadlineSlot>.allocate(capacity: centerSlotsPerCPU)
      center.baseAddress!.initialize(repeating: DeepDeadlineSlot(), count: centerSlotsPerCPU)
      monotonicStorage.append(monotonic)
      bootStorage.append(boot)
      centerStorage.append(center)

      let identityBase = UInt64(cpu + 1) * 4
      guard let identities = DeepTimerLaneIdentities(
        monotonicQueue: identityBase, bootQueue: identityBase &+ 1,
        center: identityBase &+ 2),
        var lane = unsafe DeepTimerLane(
          monotonicStorage: monotonic, bootStorage: boot, centerStorage: center,
          identities: identities, wakesSystem: wakesSystem),
        let scheduler = registerKernelSchedulerDeadlineSource(
          lane: &lane, cpu: cpu),
        let sleepTimer = registerKernelSchedulerSleepTimerDeadlineSource(
          lane: &lane, cpu: cpu)
      else { return nil }
      schedulerSourceStorage[cpu] = scheduler.key
      sleepTimerSourceStorage[cpu] = sleepTimer.key
      lanes.advanced(by: cpu).initialize(to: consume lane)
      initializedLanes += 1
    }
    complete = true
  }

  private func destroyAllocations() {
    guard !allocationsDestroyed else { return }
    allocationsDestroyed = true
    for index in 0..<initializedLanes {
      lanes.advanced(by: index).deinitialize(count: 1)
    }
    lanes.deallocate()
    schedulerSourceStorage.deinitialize()
    schedulerSourceStorage.deallocate()
    sleepTimerSourceStorage.deinitialize()
    sleepTimerSourceStorage.deallocate()
    for buffer in monotonicStorage {
      buffer.deinitialize()
      buffer.deallocate()
    }
    for buffer in bootStorage {
      buffer.deinitialize()
      buffer.deallocate()
    }
    for buffer in centerStorage {
      buffer.deinitialize()
      buffer.deallocate()
    }
  }

  deinit { destroyAllocations() }

  /// The pinned lane of one CPU, or nil for a processor the set does not
  /// have. The caller mutates it only under that CPU's timer serialization.
  public func lane(on cpu: Int) -> UnsafeMutablePointer<DeepTimerLane>? {
    guard cpu >= 0, cpu < initializedLanes else { return nil }
    return lanes.advanced(by: cpu)
  }

  /// The scheduler's identity-validated center binding in one CPU's lane.
  /// Nil means the CPU is absent or the registration no longer carries the
  /// exact scheduler token; callers never have to trust a bare same-domain
  /// key as scheduler evidence.
  public func schedulerBinding(on cpu: Int) -> KernelSchedulerDeepDeadlineBinding? {
    guard cpu >= 0, cpu < schedulerSourceStorage.count,
      let key = schedulerSourceStorage[cpu],
      let lane = lane(on: cpu)
    else { return nil }
    return KernelSchedulerDeepDeadlineBinding(
      cpu: cpu, key: key, lane: lane.pointee)
  }

  /// The scheduler's execution-source registration in one CPU's lane.
  public func schedulerSource(on cpu: Int) -> DeepDeadlineKey? {
    schedulerBinding(on: cpu)?.key
  }

  /// The exact sleep-queue registration binding in one CPU's lane. Its
  /// center token is the processor sleep queue's nonzero construction
  /// identity, as typed system-clock migration and mutation require.
  public func sleepTimerBinding(on cpu: Int) -> DeepSystemClockRefreshBinding? {
    guard cpu >= 0, cpu < sleepTimerSourceStorage.count,
      let key = sleepTimerSourceStorage[cpu],
      let lane = lane(on: cpu)
    else { return nil }
    return kernelSchedulerSleepTimerDeadlineBinding(
      cpu: cpu, key: key, lane: lane.pointee)
  }

  /// Both identity-validated scheduler registrations in one CPU's lane.
  public func schedulerSources(on cpu: Int) -> KernelSchedulerDeepDeadlineSources? {
    guard cpu >= 0, cpu < schedulerSourceStorage.count,
      cpu < sleepTimerSourceStorage.count,
      let executionKey = schedulerSourceStorage[cpu],
      let sleepKey = sleepTimerSourceStorage[cpu],
      let lane = lane(on: cpu)
    else { return nil }
    return KernelSchedulerDeepDeadlineSources(
      cpu: cpu, executionKey: executionKey, sleepTimerKey: sleepKey,
      lane: lane.pointee)
  }

  /// Withdraw the scheduler registration of an evacuated CPU on that CPU and
  /// repair its comparator in the same operation. Nil means the CPU is absent
  /// or its stored registration no longer proves the scheduler identity; a
  /// non-nil false mutation means the evacuation report does not prove the
  /// processor empty. The stored key intentionally remains in place after a
  /// successful withdrawal as the dead generation this CPU used, never as
  /// evidence that can be republished.
  public func withdrawEvacuatedScheduler<Hardware: DeepDeadlineTimerHardware>(
    on cpu: Int, evacuation: KernelSchedulerEvacuation,
    clock: SystemClocks, hardware: inout Hardware
  ) -> DeepTimerReplanResult<Bool>? {
    guard let sources = schedulerSources(on: cpu), let lane = lane(on: cpu)
    else { return nil }
    return withdrawEvacuatedKernelSchedulerDeadlineSourcesAndReplan(
      lane: &lane.pointee, sources: sources, evacuation: evacuation,
      clock: clock, hardware: &hardware)
  }

  /// Foreign-CPU form of evacuated scheduler withdrawal. The hotplug
  /// controller cannot write an absent owner's architectural comparator, so
  /// the exact center evidence is returned for the platform's kick decision
  /// rather than silently dropping uncertainty or conversion failure.
  public func withdrawEvacuatedSchedulerFromRemote(
    on cpu: Int, evacuation: KernelSchedulerEvacuation,
    clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool>? {
    guard let sources = schedulerSources(on: cpu), let lane = lane(on: cpu)
    else { return nil }
    return withdrawEvacuatedKernelSchedulerDeadlineSourcesAndRemoteNeed(
      lane: &lane.pointee, sources: sources, evacuation: evacuation,
      clock: clock, counter: counter)
  }

  /// Restore one CPU's scheduler registration pair after a withdrawn lane
  /// returns to service. If both existing stored keys are still live and
  /// identity-valid the pair is reused; otherwise new center generations are
  /// registered under the same processor identities and replace the dead stored
  /// keys. Nil means the CPU is absent, the fixed center cannot accept the
  /// replacement pair, or exactly half of the old pair survives — conflicting
  /// evidence that must not gain a duplicate projection beside it. The new
  /// registrations carry no wake until the CPU's first scheduler settle
  /// publishes them. A replacement pair also discards the lane's comparator
  /// belief: evacuation withdrawal is part of a CPU-offline transition, after
  /// which hardware may have lost the compare even when the remote withdrawal
  /// path could not touch it. The next program therefore writes from proven
  /// center state instead of trusting a stale word.
  @discardableResult
  public func restoreScheduler(on cpu: Int) -> KernelSchedulerDeepDeadlineSources? {
    guard cpu >= 0, cpu < schedulerSourceStorage.count, let lane = lane(on: cpu)
    else { return nil }
    if let live = schedulerSources(on: cpu) { return live }
    // Restoration is a pair transaction. A half-live composition is
    // conflicting center evidence, never authorization to register a second
    // execution or sleep projection beside the surviving one.
    guard schedulerBinding(on: cpu) == nil, sleepTimerBinding(on: cpu) == nil
    else { return nil }
    guard let replacement = restoreKernelSchedulerDeadlineSourcesAfterHardwareLoss(
      lane: &lane.pointee, cpu: cpu)
    else { return nil }
    schedulerSourceStorage[cpu] = replacement.execution.key
    sleepTimerSourceStorage[cpu] = replacement.sleepTimer.key
    return replacement
  }
}

/// A hosted kernel owner that pins its per-CPU deep-timer lanes as part of
/// boot. Supplying the one composition installs the scheduler platform's
/// lane lookup, identity-validated scheduler source and hotplug withdrawal
/// and restoration hooks without copying the fragile owner/hardware wiring
/// into every kernel owner.
///
/// The owner still answers `deepTimerClocks` itself: the clock object is a
/// kernel timekeeping composition, not part of these lanes. Lane mutation
/// serialization is unchanged. The owner form of hotplug withdrawal runs on
/// the outgoing processor and may write its architectural comparator; the
/// remote form only samples center and kick evidence, exactly as the deep
/// timer contract requires.
public protocol HostedKernelDeepTimerOwner: HostedKernelSchedulerOwner {
  /// Boot-owned lanes whose lifetime covers every scheduler CPU.
  static var timerLanes: HostedKernelTimerLanes { get }
}

extension HostedKernelDeepTimerOwner {
  @_semantics("tarwin.context.any")
  public static func deepTimerLane(on cpu: Int) -> UnsafeMutablePointer<DeepTimerLane>? {
    timerLanes.lane(on: cpu)
  }

  @_semantics("tarwin.context.any")
  public static func deepTimerSchedulerSource(on cpu: Int) -> DeepDeadlineKey? {
    timerLanes.schedulerSource(on: cpu)
  }

  @_semantics("tarwin.context.any")
  public static func deepTimerSleepTimerSource(on cpu: Int) -> DeepDeadlineKey? {
    timerLanes.sleepTimerBinding(on: cpu)?.key
  }

  @_semantics("tarwin.context.any")
  public static func withdrawEvacuatedDeepTimerSchedulerOnOwner(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation, clock: SystemClocks
  ) -> DeepTimerReplanResult<Bool>? {
    var hardware = HostedKernelDeadlineHardware<Self>(machine: machine)
    return timerLanes.withdrawEvacuatedScheduler(
      on: cpu, evacuation: evacuation, clock: clock, hardware: &hardware)
  }

  @_semantics("tarwin.context.any")
  public static func withdrawEvacuatedDeepTimerSchedulerFromRemote(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation,
    clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool>? {
    timerLanes.withdrawEvacuatedSchedulerFromRemote(
      on: cpu, evacuation: evacuation, clock: clock, counter: counter)
  }

  @_semantics("tarwin.context.any")
  public static func restoreDeepTimerScheduler(on cpu: Int) -> KernelSchedulerDeepDeadlineSources? {
    timerLanes.restoreScheduler(on: cpu)
  }
}
