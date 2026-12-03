// Compiled only by bootstrap-stack.sh: instantiates the generic scheduler
// heart and the coordinator's operations so the frames of their
// specializations are measured with the module's own.
import TarwinSched

struct FrameMachine: SchedulerMachine {
  var switches: UInt64 = 0
  mutating func save(thread: UInt64) { switches &+= 1 }
  mutating func restore(thread: UInt64) { switches &+= 1 }
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func enterIdle() {}
  mutating func enterIdle(state: Int?) {}
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

/// What a per-CPU area is to the kernel: the heart is a stored property, so
/// its initializer writes the queue where it will live.
struct Area: ~Copyable {
  var heart: SchedulerHeart<FrameMachine>
  var started: UInt64

  init(now: UInt64) {
    heart = SchedulerHeart(now: now, identity: 1, machine: FrameMachine())
    started = now
  }

  init(now: UInt64, extending slots: UnsafeMutableBufferPointer<SchedulerQueueSlot>) {
    heart = unsafe SchedulerHeart(now: now, identity: 2, machine: FrameMachine(), extending: slots)
    started = now
  }
}

nonisolated(unsafe) var area = Area(now: 0)
nonisolated(unsafe) var extendedArea = Area(
  now: 0, extending: UnsafeMutableBufferPointer(start: nil, count: 0))

@_cdecl("stack_frames_create")
public func create(_ id: UInt64) -> Bool {
  area.heart.create(id: id, qos: SchedClass.normal)
    && extendedArea.heart.create(id: id, qos: SchedClass.normal)
}

struct FrameFrequencyHardware: SchedulerFrequencyHardware {
  var requests: UInt64 = 0
  mutating func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    requests &+= 1
    return now
  }
}

nonisolated(unsafe) var frequencyControl = ClusterFrequencyControl()
nonisolated(unsafe) var frequencyHardware = FrameFrequencyHardware()

/// Composing the coordinator where it will live, as a kernel does at boot.
@_cdecl("stack_frames_compose")
public func compose(
  _ rawCoordinator: UnsafeMutableRawPointer, _ rawCPUs: UnsafeRawPointer, _ cpuCount: Int,
  _ rawCells: UnsafeMutableRawPointer, _ cellCount: Int
) -> Bool {
  let cpus = unsafe rawCPUs.assumingMemoryBound(to: SchedulerCPUReference<FrameMachine>.self)
  let cells = unsafe rawCells.assumingMemoryBound(to: SchedulerPlacementCell.self)
  guard
    let board = unsafe SchedulerPlacementBoard(
      storage: UnsafeMutableBufferPointer(start: cells, count: cellCount), cpus: cpuCount)
  else { return false }
  return unsafe SchedulerSMPCoordinator.compose(
    at: rawCoordinator.assumingMemoryBound(to: SchedulerSMPCoordinator<FrameMachine>.self),
    cpus: UnsafeBufferPointer(start: cpus, count: cpuCount), board: board)
}

/// One frequency pass as the kernel's timer path makes it, over buffers
/// the caller owns and the coordinator composed above.
@_cdecl("stack_frames_frequency_pass")
public func frequencyPass(
  _ rawCoordinator: UnsafeRawPointer, _ cpuCount: Int, _ rawSamples: UnsafeMutableRawPointer,
  _ rawPoints: UnsafeRawPointer, _ pointCount: Int, _ now: UInt64
) -> Bool {
  let coordinator = unsafe rawCoordinator.assumingMemoryBound(
    to: SchedulerSMPCoordinator<FrameMachine>.self)
  let samples = unsafe rawSamples.assumingMemoryBound(to: SchedulerCPUUtilizationSample?.self)
  let points = unsafe rawPoints.assumingMemoryBound(to: FrequencyPoint.self)
  guard
    let policy = FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0)
  else { return false }
  let step = unsafe coordinator.pointee.runClusterFrequencyPass(
    cluster: 0, now: now,
    utilizationSamples: UnsafeMutableBufferPointer(start: samples, count: cpuCount),
    workIntervalPpb: 0, points: UnsafeBufferPointer(start: points, count: pointCount),
    thermalCeilingHz: .max, boostPolicy: policy, control: &frequencyControl,
    hardware: &frequencyHardware)
  return step.outcome != .noPoint
}

/// A cluster's thermal class caps as the thermal pass states them, and the
/// reschedule each named CPU then takes on its own heart.
@_cdecl("stack_frames_cluster_throttle")
public func clusterThrottle(
  _ rawCoordinator: UnsafeRawPointer, _ rawHeart: UnsafeMutableRawPointer, _ now: UInt64
) -> Int {
  let coordinator = unsafe rawCoordinator.assumingMemoryBound(
    to: SchedulerSMPCoordinator<FrameMachine>.self)
  let heart = unsafe rawHeart.assumingMemoryBound(to: SchedulerHeart<FrameMachine>.self)
  var named = 0
  let policy = ThermalThrottlePolicy(windowNS: 1_000_000, backgroundCapPpb: 0)
  guard
    let step = unsafe coordinator.pointee.applyThermalThrottle(
      cluster: 0, policy: policy, now: now, reschedule: { _ in named += 1 })
  else { return -1 }
  _ = unsafe heart.pointee.applyThermalThrottlePolicy(policy, now: now)
  return step.complete ? named : -1
}

/// What a thread's owner tells the balancer of a ready thread it may move.
@inline(never)
func framePlacement(_ thread: UInt64, _ migration: BootstrapCPU.Migration) -> SchedulerThreadPlacement {
  SchedulerThreadPlacement(
    job: thread | 1, requiredFeatures: 0, demand: 0, jobUsedPpb: 0,
    jobLimitPpb: 1_000_000_000, entitled: false)
}

/// The machine side of a migration: the frame stays where it is here.
@inline(never)
func frameMigrate(_ thread: UInt64, _ from: Int, _ to: Int) -> Bool { from != to }

/// A wake-up as the kernel's wake path makes it: the coordinator, the
/// environments and the cluster ledger are the caller's.
@_cdecl("stack_frames_wake")
public func wake(
  _ rawCoordinator: UnsafeRawPointer, _ rawEnvironments: UnsafeRawPointer, _ cpuCount: Int,
  _ rawLedger: UnsafeMutableRawPointer, _ thread: UInt64, _ resident: Int, _ now: UInt64
) -> Bool {
  let coordinator = unsafe rawCoordinator.assumingMemoryBound(
    to: SchedulerSMPCoordinator<FrameMachine>.self)
  let environments = unsafe rawEnvironments.assumingMemoryBound(to: SchedulerCPUEnvironment.self)
  let ledger = unsafe rawLedger.assumingMemoryBound(to: DeadlineClusterLedger.self)
  let outcome = unsafe coordinator.pointee.wake(
    thread: thread, resident: resident, now: now, job: 1, requiredFeatures: 0, demand: 0,
    jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: false,
    environments: UnsafeBufferPointer(start: environments, count: cpuCount),
    ledger: &ledger.pointee, migrateMachineFrame: frameMigrate)
  if case .rejected = outcome { return false }
  return true
}

/// An idle processor asking for work, as the idle path does.
@_cdecl("stack_frames_idle_pull")
public func idlePull(
  _ rawCoordinator: UnsafeRawPointer, _ rawEnvironments: UnsafeRawPointer, _ cpuCount: Int,
  _ rawLedger: UnsafeMutableRawPointer, _ idleCPU: Int, _ now: UInt64
) -> Bool {
  let coordinator = unsafe rawCoordinator.assumingMemoryBound(
    to: SchedulerSMPCoordinator<FrameMachine>.self)
  let environments = unsafe rawEnvironments.assumingMemoryBound(to: SchedulerCPUEnvironment.self)
  let ledger = unsafe rawLedger.assumingMemoryBound(to: DeadlineClusterLedger.self)
  let outcome = unsafe coordinator.pointee.pullIntoIdleCPU(
    idleCPU, now: now, environments: UnsafeBufferPointer(start: environments, count: cpuCount),
    ledger: &ledger.pointee, placement: framePlacement, migrateMachineFrame: frameMigrate)
  if case .rejected = outcome { return false }
  return true
}

/// One periodic balance of a cluster, as the balance timer makes it.
@_cdecl("stack_frames_balance")
public func balance(
  _ rawCoordinator: UnsafeRawPointer, _ rawEnvironments: UnsafeRawPointer, _ cpuCount: Int,
  _ rawLedger: UnsafeMutableRawPointer, _ cluster: UInt32, _ now: UInt64
) -> Bool {
  let coordinator = unsafe rawCoordinator.assumingMemoryBound(
    to: SchedulerSMPCoordinator<FrameMachine>.self)
  let environments = unsafe rawEnvironments.assumingMemoryBound(to: SchedulerCPUEnvironment.self)
  let ledger = unsafe rawLedger.assumingMemoryBound(to: DeadlineClusterLedger.self)
  let outcome = unsafe coordinator.pointee.balanceCluster(
    cluster, now: now, environments: UnsafeBufferPointer(start: environments, count: cpuCount),
    ledger: &ledger.pointee, placement: framePlacement, migrateMachineFrame: frameMigrate)
  if case .rejected = outcome { return false }
  return true
}

/// The thread operations that reach a queue through its owner's CPU.
@_cdecl("stack_frames_thread_operations")
public func threadOperations(
  _ rawCoordinator: UnsafeRawPointer, _ rawLedger: UnsafeMutableRawPointer, _ thread: UInt64,
  _ resident: Int, _ now: UInt64
) -> Bool {
  let coordinator = unsafe rawCoordinator.assumingMemoryBound(
    to: SchedulerSMPCoordinator<FrameMachine>.self)
  let ledger = unsafe rawLedger.assumingMemoryBound(to: DeadlineClusterLedger.self)
  var accepted = true
  if case .rejected = unsafe coordinator.pointee.createDeadline(
    thread: thread, cpu: resident, budget: 1_000_000, period: 10_000_000, deadline: 10_000_000,
    jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true, ledger: &ledger.pointee)
  { accepted = false }
  if case .rejected = unsafe coordinator.pointee.reclassifyDeadline(
    thread: thread, resident: resident, budget: 2_000_000, period: 10_000_000,
    deadline: 10_000_000, now: now, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true,
    ledger: &ledger.pointee)
  { accepted = false }
  if case .rejected = unsafe coordinator.pointee.reclassify(
    thread: thread, resident: resident, qos: SchedClass.normal, now: now, ledger: &ledger.pointee)
  { accepted = false }
  if case .rejected = unsafe coordinator.pointee.removeThread(
    thread, resident: resident, now: now, ledger: &ledger.pointee)
  { accepted = false }
  return accepted
}

struct FrameClock: SchedulerTargetClock {
  var ticks: UInt64 = 0
  mutating func monotonicNow() -> UInt64 {
    ticks &+= 1
    return ticks
  }
  mutating func sharesProcess(_ from: UInt64, _ to: UInt64) -> Bool { from & 1 == to & 1 }
}

nonisolated(unsafe) var meterWords = InlineArray<2048, UInt64>(repeating: 0)
nonisolated(unsafe) var otherMeterWords = InlineArray<2048, UInt64>(repeating: 0)

// Invariant (both uses below): the words are a global of this image, so
// the pointer taken to them stays valid after the closure returns.
func frameMeter(_ words: inout InlineArray<2048, UInt64>) -> SchedulerTargetMeter? {
  withUnsafeMutablePointer(to: &words) { words in
    unsafe SchedulerTargetMeter(
      storage: UnsafeMutableBufferPointer(
        start: UnsafeMutableRawPointer(words).assumingMemoryBound(to: UInt64.self), count: 2048))
  }
}

/// A per-CPU area whose machine measures the section 12.11 targets.
struct MeteredArea: ~Copyable {
  var heart: SchedulerHeart<SchedulerTargetMachine<FrameMachine, FrameClock>>
  let meter: SchedulerTargetMeter

  init(meter: SchedulerTargetMeter) {
    self.meter = meter
    heart = SchedulerHeart(
      now: 0, identity: 3,
      machine: SchedulerTargetMachine(machine: FrameMachine(), clock: FrameClock(), meter: meter))
  }
}

nonisolated(unsafe) var meteredArea = MeteredArea(meter: frameMeter(&meterWords)!)

/// The section 12.11 meter as a kernel uses it: laid over storage the
/// kernel pins, written by the machine of a heart composed where it lives,
/// added to another CPU's and read into a report.
@_cdecl("stack_frames_target_meter")
public func targetMeter(_ now: UInt64) -> UInt64 {
  guard let other = frameMeter(&otherMeterWords),
    meteredArea.heart.create(id: 1, qos: SchedClass.interactive),
    meteredArea.heart.create(id: 2, qos: SchedClass.interactive)
  else { return 0 }
  _ = meteredArea.heart.wake(1, now: now, owedAt: 0)
  _ = meteredArea.heart.wake(2, now: now)
  _ = meteredArea.heart.dispatch(now: now &+ 10_000_000)
  other.add(meteredArea.meter)
  let report = other.report()
  return UInt64(report.misses(of: .specified).rawValue) &+ (report.interactiveWake99 ?? 0)
}
