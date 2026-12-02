/// One lifetime per thread KOID. These clocks measure the accounting subject
/// presented by the scheduler switch boundary. That subject is normally the
/// executing thread; during synchronous-IPC donation it is the caller whose
/// scheduling context is paying for the server execution.
public struct ThreadCPUTime: ~Copyable {
  public let id, process: UInt64
  fileprivate var completed: UInt64 = 0
  fileprivate var lane: Int?

  public init?(id: UInt64, process: UInt64) {
    guard id != 0, process != 0 else { return nil }
    self.id = id
    self.process = process
  }
}

/// Private, initialized storage, one lane per logical CPU available to the process.
/// Active lanes also form an intrusive doubly linked list. The list is index
/// storage inside the caller-owned lane records, so committing or ending a run
/// does not scan unrelated CPUs to maintain exact process accounting.
public struct CPUTimeLane {
  fileprivate var completed: UInt64 = 0, sample: UInt64 = 0
  fileprivate var thread: UInt64 = 0, epoch: UInt64 = 0
  fileprivate var activePrevious = -1, activeNext = -1
  public init() {}
}

public struct CPUTimeRun {
  fileprivate let process, thread, epoch: UInt64
  fileprivate let cpu: Int
}

/// One consistent snapshot of a process CPU clock and the number of lanes
/// presently consuming it. Timer programming needs both facts from the same
/// scan: converting a ProcessCpu checkpoint as if one thread were running
/// while several are executing would program the architectural comparator
/// after the process clock has already crossed the checkpoint.
public struct ProcessCPUAccountingSample: Equatable, Sendable {
  public let nanoseconds: UInt64
  public let activeConsumers: UInt64

  public init(nanoseconds: UInt64, activeConsumers: UInt64) {
    self.nanoseconds = nanoseconds
    self.activeConsumers = activeConsumers
  }
}

/// Scheduler serializes each transition and snapshot. All counters have the
/// same invariant frequency; their origins may differ. Stop active runs
/// before idle, parking or suspend. Counter samples for a lane must remain
/// nondecreasing across those transitions.
/// KOIDs are kernel-owned and not reused. The lane buffer is exclusively
/// borrowed for the full lifetime of this object.
public struct ProcessCPUTime: ~Copyable {
  private let lanes: UnsafeMutableBufferPointer<CPUTimeLane>
  private let id, frequency: UInt64
  private var completedTicks: UInt64 = 0
  private var activeHead = -1
  private var activeCount: UInt64 = 0

  public init?(id: UInt64, frequency: UInt64, lanes: UnsafeMutableBufferPointer<CPUTimeLane>) {
    guard id != 0, frequency != 0, !lanes.isEmpty else { return nil }
    self.id = id
    self.frequency = frequency
    self.lanes = lanes
    for i in lanes.indices { lanes[i] = CPUTimeLane() }
  }

  /// Commit at an actual execution boundary, not when a thread becomes ready.
  public mutating func begin(_ thread: inout ThreadCPUTime, on cpu: Int, counter: UInt64) -> CPUTimeRun? {
    guard thread.process == id, thread.lane == nil, lanes.indices.contains(cpu),
      lanes[cpu].thread == 0, lanes[cpu].epoch != .max, counter >= lanes[cpu].sample,
      activeCount < .max
    else { return nil }
    lanes[cpu].epoch += 1
    lanes[cpu].sample = counter
    lanes[cpu].thread = thread.id
    lanes[cpu].activePrevious = -1
    lanes[cpu].activeNext = activeHead
    if activeHead != -1 { lanes[activeHead].activePrevious = cpu }
    activeHead = cpu
    activeCount += 1
    thread.lane = cpu
    return CPUTimeRun(process: id, thread: thread.id, epoch: lanes[cpu].epoch, cpu: cpu)
  }

  private mutating func deactivateLane(_ cpu: Int) {
    let previous = lanes[cpu].activePrevious
    let next = lanes[cpu].activeNext
    if previous == -1 {
      activeHead = next
    } else {
      lanes[previous].activeNext = next
    }
    if next != -1 { lanes[next].activePrevious = previous }
    lanes[cpu].activePrevious = -1
    lanes[cpu].activeNext = -1
    activeCount -= 1
  }

  public mutating func end(_ run: CPUTimeRun, thread: inout ThreadCPUTime, counter: UInt64) -> Bool {
    let cpu = run.cpu
    guard run.process == id, thread.process == id, thread.id == run.thread,
      thread.lane == cpu, lanes.indices.contains(cpu), lanes[cpu].thread == thread.id,
      run.epoch == lanes[cpu].epoch, counter >= lanes[cpu].sample, activeCount != 0
    else { return false }
    let delta = counter - lanes[cpu].sample
    guard delta <= .max - thread.completed, delta <= .max - lanes[cpu].completed,
      delta <= .max - completedTicks
    else { return false }
    lanes[cpu].completed += delta
    completedTicks += delta
    lanes[cpu].sample = counter
    lanes[cpu].thread = 0
    deactivateLane(cpu)
    thread.completed += delta
    thread.lane = nil
    return true
  }

  private func delta(on cpu: Int, sample: (Int) -> UInt64?) -> UInt64? {
    if lanes[cpu].thread == 0 { return 0 }
    guard let now = sample(cpu), now >= lanes[cpu].sample else { return nil }
    return now - lanes[cpu].sample
  }

  /// Samples are from the indicated CPU under the same snapshot; never
  /// subtract one CPU's counter from another. Convert only after summing ticks.
  public func threadNanoseconds(_ thread: borrowing ThreadCPUTime, sample: (Int) -> UInt64?) -> UInt64? {
    guard thread.process == id else { return nil }
    var total = thread.completed
    if let cpu = thread.lane {
      guard lanes.indices.contains(cpu), lanes[cpu].thread == thread.id,
        let live = delta(on: cpu, sample: sample), live <= .max - total else { return nil }
      total += live
    }
    return ns(total)
  }

  public func processNanoseconds(sample: (Int) -> UInt64?) -> UInt64? {
    processAccounting(sample: sample)?.nanoseconds
  }

  /// Snapshot process consumption and consumer concurrency under the same
  /// scheduler serialization. Inactive lanes neither sample their counters
  /// nor count as consumers. Completed time is already aggregated at run
  /// boundaries, and the active-lane list makes the live part proportional to
  /// the number of this process's executing threads rather than the number of
  /// CPUs in the machine. Every per-lane live sample must be nondecreasing;
  /// any backwards sample, broken link or unrepresentable sum invalidates the
  /// whole result rather than producing a partially ordered clock.
  public func processAccounting(sample: (Int) -> UInt64?) -> ProcessCPUAccountingSample? {
    var total = completedTicks
    var active: UInt64 = 0
    var cpu = activeHead
    while cpu != -1, active < activeCount {
      guard lanes.indices.contains(cpu), lanes[cpu].thread != 0,
        let now = sample(cpu), now >= lanes[cpu].sample
      else { return nil }
      let live = now - lanes[cpu].sample
      guard live <= .max - total else { return nil }
      total += live
      active += 1
      cpu = lanes[cpu].activeNext
    }
    guard active == activeCount, cpu == -1 else { return nil }
    guard let nanoseconds = ns(total) else { return nil }
    return ProcessCPUAccountingSample(
      nanoseconds: nanoseconds, activeConsumers: active)
  }

  private func ns(_ ticks: UInt64) -> UInt64? {
    let value = counterDuration(ticks, frequency: frequency)
    return value.valid ? value.ns : nil
  }
}
