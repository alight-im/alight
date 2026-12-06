/// One lifetime per thread KOID. These clocks measure the accounting subject
/// presented by the scheduler switch boundary. That subject is normally the
/// executing thread; during synchronous-IPC donation it is the caller whose
/// scheduling context is paying for the server execution.
public struct ThreadCPUTime: ~Copyable {
  public let id, process: UInt64
  fileprivate var completed: UInt64 = 0
  fileprivate var lane: Int?

  @_semantics("tarwin.context.any")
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
  @_semantics("tarwin.context.any")
  public init() {}
}

/// One open CPU-accounting run. The token is kernel-internal evidence: its
/// subject and lane are public so fixed scheduler directories can resolve the
/// matching caller-owned clocks, while `ProcessCPUTime.end` still validates
/// the process, thread, lane and epoch before committing any time.
public struct CPUTimeRun: Equatable, Sendable {
  public let process, thread, epoch: UInt64
  public let cpu: Int
}

/// One consistent snapshot of a process CPU clock and the number of lanes
/// presently consuming it. Timer programming needs both facts from the same
/// scan: converting a ProcessCpu checkpoint as if one thread were running
/// while several are executing would program the architectural comparator
/// after the process clock has already crossed the checkpoint.
public struct ProcessCPUAccountingSample: Equatable, Sendable {
  public let nanoseconds: UInt64
  public let activeConsumers: UInt64

  @_semantics("tarwin.context.any")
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
@safe
public struct ProcessCPUTime: ~Copyable {
  private let lanes: UnsafeMutableBufferPointer<CPUTimeLane>
  public let id: UInt64
  private let frequency: UInt64
  private var completedTicks: UInt64 = 0
  private var activeHead = -1
  private var activeCount: UInt64 = 0

  // Invariant: Stores the caller's lane buffer and initializes each of its
  // elements through the buffer's own indices. The caller vouches that the
  // buffer is exclusively borrowed for this object's lifetime.
  @_semantics("tarwin.context.any")
  public init?(id: UInt64, frequency: UInt64, lanes: UnsafeMutableBufferPointer<CPUTimeLane>) {
    guard id != 0, frequency != 0, !lanes.isEmpty else { return nil }
    self.id = id
    self.frequency = frequency
    unsafe self.lanes = unsafe lanes
    for i in lanes.indices { unsafe lanes[i] = CPUTimeLane() }
  }

  /// Commit at an actual execution boundary, not when a thread becomes ready.
  // Invariant: `lanes` is the lane buffer the initializer took, exclusively
  // borrowed for this object's lifetime. `cpu` is checked against
  // `lanes.indices` before any lane is read, and `activeHead` is either -1 or
  // a lane index this type linked.
  @_semantics("tarwin.context.any")
  public mutating func begin(_ thread: inout ThreadCPUTime, on cpu: Int, counter: UInt64) -> CPUTimeRun? {
    guard thread.process == id, thread.lane == nil, unsafe lanes.indices.contains(cpu),
      unsafe lanes[cpu].thread == 0, unsafe lanes[cpu].epoch != .max, unsafe counter >= lanes[cpu].sample,
      activeCount < .max
    else { return nil }
    unsafe lanes[cpu].epoch += 1
    unsafe lanes[cpu].sample = counter
    unsafe lanes[cpu].thread = thread.id
    unsafe lanes[cpu].activePrevious = -1
    unsafe lanes[cpu].activeNext = activeHead
    if activeHead != -1 { unsafe lanes[activeHead].activePrevious = cpu }
    activeHead = cpu
    activeCount += 1
    thread.lane = cpu
    return unsafe CPUTimeRun(process: id, thread: thread.id, epoch: lanes[cpu].epoch, cpu: cpu)
  }

  // Invariant: `lanes` is the lane buffer the initializer took, exclusively
  // borrowed for this object's lifetime. Only `end` calls this, after
  // checking `cpu` against `lanes.indices`; the previous and next links are
  // -1 or lane indices that `begin` linked.
  @_semantics("tarwin.context.any")
  private mutating func deactivateLane(_ cpu: Int) {
    let previous = unsafe lanes[cpu].activePrevious
    let next = unsafe lanes[cpu].activeNext
    if previous == -1 {
      activeHead = next
    } else {
      unsafe lanes[previous].activeNext = next
    }
    if next != -1 { unsafe lanes[next].activePrevious = previous }
    unsafe lanes[cpu].activePrevious = -1
    unsafe lanes[cpu].activeNext = -1
    activeCount -= 1
  }

  // Invariant: `lanes` is the lane buffer the initializer took, exclusively
  // borrowed for this object's lifetime. `cpu` is checked against
  // `lanes.indices` before any lane is read.
  @_semantics("tarwin.context.any")
  public mutating func end(_ run: CPUTimeRun, thread: inout ThreadCPUTime, counter: UInt64) -> Bool {
    let cpu = run.cpu
    guard run.process == id, thread.process == id, thread.id == run.thread,
      thread.lane == cpu, unsafe lanes.indices.contains(cpu), unsafe lanes[cpu].thread == thread.id,
      unsafe run.epoch == lanes[cpu].epoch, unsafe counter >= lanes[cpu].sample, activeCount != 0
    else { return false }
    let delta = unsafe counter - lanes[cpu].sample
    guard delta <= .max - thread.completed, unsafe delta <= .max - lanes[cpu].completed,
      delta <= .max - completedTicks
    else { return false }
    unsafe lanes[cpu].completed += delta
    completedTicks += delta
    unsafe lanes[cpu].sample = counter
    unsafe lanes[cpu].thread = 0
    deactivateLane(cpu)
    thread.completed += delta
    thread.lane = nil
    return true
  }

  // Invariant: `lanes` is the lane buffer the initializer took, exclusively
  // borrowed for this object's lifetime. Only `threadNanoseconds` calls this,
  // after checking `cpu` against `lanes.indices`.
  @_semantics("tarwin.context.any")
  private func delta(on cpu: Int, sample: (Int) -> UInt64?) -> UInt64? {
    if unsafe lanes[cpu].thread == 0 { return 0 }
    guard let now = sample(cpu), unsafe now >= lanes[cpu].sample else { return nil }
    return unsafe now - lanes[cpu].sample
  }

  /// Samples are from the indicated CPU under the same snapshot; never
  /// subtract one CPU's counter from another. Convert only after summing ticks.
  // Invariant: `lanes` is the lane buffer the initializer took, exclusively
  // borrowed for this object's lifetime. `cpu` is checked against
  // `lanes.indices` before the lane is read.
  @_semantics("tarwin.context.any")
  public func threadNanoseconds(_ thread: borrowing ThreadCPUTime, sample: (Int) -> UInt64?) -> UInt64? {
    guard thread.process == id else { return nil }
    var total = thread.completed
    if let cpu = thread.lane {
      guard unsafe lanes.indices.contains(cpu), unsafe lanes[cpu].thread == thread.id,
        let live = delta(on: cpu, sample: sample), live <= .max - total else { return nil }
      total += live
    }
    return ns(total)
  }

  @_semantics("tarwin.context.any")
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
  // Invariant: `lanes` is the lane buffer the initializer took, exclusively
  // borrowed for this object's lifetime. Each visited index is checked
  // against `lanes.indices` before its lane is read, and the walk is bounded
  // by `activeCount`.
  @_semantics("tarwin.context.any")
  public func processAccounting(sample: (Int) -> UInt64?) -> ProcessCPUAccountingSample? {
    var total = completedTicks
    var active: UInt64 = 0
    var cpu = activeHead
    while cpu != -1, active < activeCount {
      guard unsafe lanes.indices.contains(cpu), unsafe lanes[cpu].thread != 0,
        let now = sample(cpu), unsafe now >= lanes[cpu].sample
      else { return nil }
      let live = unsafe now - lanes[cpu].sample
      guard live <= .max - total else { return nil }
      total += live
      active += 1
      cpu = unsafe lanes[cpu].activeNext
    }
    guard active == activeCount, cpu == -1 else { return nil }
    guard let nanoseconds = ns(total) else { return nil }
    return ProcessCPUAccountingSample(
      nanoseconds: nanoseconds, activeConsumers: active)
  }

  @_semantics("tarwin.context.any")
  private func ns(_ ticks: UInt64) -> UInt64? {
    let value = counterDuration(ticks, frequency: frequency)
    return value.valid ? value.ns : nil
  }
}
