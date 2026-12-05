import KCore
import TarwinCallKernel
import TarwinMemoryKernel

/// One bounded lifecycle maintenance round. The drain counters are costs of
/// work actually performed, not of queue entries merely examined; callers use
/// them to decide whether the worker must run again before idling.
public struct LifecycleWorkerReport: Sendable, Equatable {
  public var standing = LifecycleStandingDrain()
  public var terminations = LifecycleTerminationDrain()
  public var footprintViolations = LifecycleFootprintViolationDrain()
  public var memoryReleaseRetries = LifecycleMemoryReleaseDrain()
  /// Retired process generations whose address-space teardown has not
  /// completed. This is lifecycle work even when the release entered the
  /// memory manager successfully and therefore occupies no retry chain.
  public var memoryTeardownsRemaining = false
  public var memorySettlePasses = 0

  public init() {}

  public var hasRemainingWork: Bool {
    standing.remaining || terminations.remaining || footprintViolations.remaining
      || memoryReleaseRetries.remaining || memoryTeardownsRemaining
  }
}

/// The policy consumer of a worker whose kernel has no scheduler/I/O
/// projection listener. This is explicit rather than a missing consumer:
/// composition tests and bootstrap fragments use it, while a full kernel
/// passes its real consumer to the consumer-taking rounds below.
private struct LifecycleDroppedPolicyConsumer: LifecyclePolicyConsumer {
  mutating func apply(_ policy: LifecycleProcessPolicy, process: UInt64) {}
  mutating func remove(process: UInt64) {}
}

/// The sleepable worker edge of task lifecycle composition. Interrupts and
/// call paths only enqueue standing level state or exact termination facts;
/// this worker is the one place that drains their projections, resolves
/// deferred job-footprint violations, retries address-space releases that
/// never entered the memory manager and settles queued teardown. Every drain
/// is explicitly bounded so the worker can run beneath a memory or scheduling
/// deadline and cannot be captured by a continually refilled queue. It is
/// unsafe to use because it stores the composition's pinned task, registry
/// and memory-space addresses; the caller owns their lifetimes for the worker's whole use.
@unsafe public struct LifecycleWorker<Lock: KernelSleepLockBackend, Machine: MemoryCallMachine>
where Machine.MemoryLock == Lock {
  public var registry: UnsafeMutablePointer<TaskLifecycleRegistry<Lock>>
  public var tasks: UnsafeMutablePointer<KernelTaskSpace>
  public var memory: UnsafePointer<KernelMemorySpace<Lock>>
  public var machine: Machine

  @_semantics("tarwin.context.any")
  public init(
    registry: UnsafeMutablePointer<TaskLifecycleRegistry<Lock>>,
    tasks: UnsafeMutablePointer<KernelTaskSpace>,
    memory: UnsafePointer<KernelMemorySpace<Lock>>,
    machine: Machine
  ) {
    unsafe self.registry = registry
    unsafe self.tasks = tasks
    unsafe self.memory = memory
    unsafe self.machine = machine
  }

  /// Run one round, publishing every standing projection the drain applies
  /// to `consumer`. `maximum` bounds each intrusive queue independently;
  /// memory settle itself is the memory manager's pending-work edge. Memory
  /// teardown completions reach the registry through
  /// `MemoryCallMachine.addressSpaceReleased` rather than a return count.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public mutating func run<Consumer: LifecyclePolicyConsumer & ~Copyable>(
    maximum: Int, consumer: inout Consumer
  ) -> LifecycleWorkerReport {
    var report = LifecycleWorkerReport()
    report.standing = unsafe registry.pointee.drainStandingKicks(
      tasks: tasks, maximum: maximum, machine: machine, consumer: &consumer)
    report.terminations = unsafe registry.pointee.drainTerminations(
      maximum: maximum, consumer: &consumer)
    report.footprintViolations = unsafe registry.pointee.drainFootprintViolations(
      tasks: tasks, maximum: maximum, machine: machine)
    report.memoryReleaseRetries = unsafe registry.pointee.drainMemoryReleaseRetries(maximum: maximum)
    unsafe KernelMemorySpace<Lock>.settle(memory, machine: machine)
    report.memorySettlePasses = 1
    // Each drain's `remaining` is the state of its own chain at the moment
    // that drain finished. Later work in the same round can enqueue onto a
    // chain whose drain already ran: a footprint violation that still cannot
    // enter job accounting terminates its process, and the termination edge
    // links the death publication only after the termination drain's flag was
    // taken. The round report is the caller's rerun evidence, so it states
    // the end-of-round chains exactly; each predicate is one constant-time
    // chain-head read under the gate.
    report.standing.remaining = unsafe registry.pointee.hasStandingKicks()
    report.terminations.remaining = unsafe registry.pointee.hasTerminations()
    report.footprintViolations.remaining = unsafe registry.pointee.hasFootprintViolations()
    report.memoryReleaseRetries.remaining = unsafe registry.pointee.hasMemoryReleaseRetries()
    report.memoryTeardownsRemaining = unsafe registry.pointee.hasMemoryTeardowns()
    return report
  }

  /// Run one round without a policy listener. This preserves the bootstrap
  /// form of the worker; production composition uses the consumer-taking
  /// round so scheduler and I/O state cannot silently diverge from the
  /// standing lifecycle applies to memory pressure.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public mutating func run(maximum: Int) -> LifecycleWorkerReport {
    var dropped = LifecycleDroppedPolicyConsumer()
    return unsafe run(maximum: maximum, consumer: &dropped)
  }

  private mutating func accumulate(
    _ round: LifecycleWorkerReport, into total: inout LifecycleWorkerReport
  ) {
    total.memorySettlePasses += round.memorySettlePasses
    total.standing.popped += round.standing.popped
    total.standing.applied += round.standing.applied
    total.standing.missing += round.standing.missing
    total.standing.terminationRequested += round.standing.terminationRequested
    total.terminations.popped += round.terminations.popped
    total.footprintViolations.popped += round.footprintViolations.popped
    total.footprintViolations.resolved += round.footprintViolations.resolved
    total.footprintViolations.terminationRequested += round.footprintViolations.terminationRequested
    total.footprintViolations.missing += round.footprintViolations.missing
    total.memoryReleaseRetries.popped += round.memoryReleaseRetries.popped
    total.memoryReleaseRetries.releaseQueued += round.memoryReleaseRetries.releaseQueued
    total.memoryReleaseRetries.stillPending += round.memoryReleaseRetries.stillPending
  }

  /// Run consumer-publishing rounds until no lifecycle-owned work remains or
  /// `maximumRounds` is exhausted. The round cap is part of the worker
  /// contract: there is no hidden unbounded loop in the kernel composition.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public mutating func runUntilIdle<Consumer: LifecyclePolicyConsumer & ~Copyable>(
    maximum: Int, maximumRounds: Int, consumer: inout Consumer
  ) -> LifecycleWorkerReport {
    var total = LifecycleWorkerReport()
    var rounds = 0
    while rounds < maximumRounds {
      let round = unsafe run(maximum: maximum, consumer: &consumer)
      rounds += 1
      unsafe accumulate(round, into: &total)
      if !(round.standing.remaining || round.terminations.remaining
        || round.footprintViolations.remaining || round.memoryReleaseRetries.remaining
        || round.memoryTeardownsRemaining)
      {
        return total
      }
    }
    total.standing.remaining = unsafe registry.pointee.hasStandingKicks()
    total.terminations.remaining = unsafe registry.pointee.hasTerminations()
    total.footprintViolations.remaining = unsafe registry.pointee.hasFootprintViolations()
    total.memoryReleaseRetries.remaining = unsafe registry.pointee.hasMemoryReleaseRetries()
    total.memoryTeardownsRemaining = unsafe registry.pointee.hasMemoryTeardowns()
    return total
  }

  /// The no-listener form of `runUntilIdle`, for bootstrap fragments that
  /// deliberately have no scheduler/I/O projection.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public mutating func runUntilIdle(maximum: Int, maximumRounds: Int) -> LifecycleWorkerReport {
    var dropped = LifecycleDroppedPolicyConsumer()
    return unsafe runUntilIdle(
      maximum: maximum, maximumRounds: maximumRounds, consumer: &dropped)
  }
}
