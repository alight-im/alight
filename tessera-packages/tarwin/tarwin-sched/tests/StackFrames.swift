// Compiled only by bootstrap-stack.sh: instantiates the generic scheduler
// heart and the coordinator's frequency pass so the frames of their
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
