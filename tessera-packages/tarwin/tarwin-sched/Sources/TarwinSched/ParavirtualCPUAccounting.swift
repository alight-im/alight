import TarwinTime

/// Architecture ordering evidence required before each half of a consistent
/// paravirtual steal-record read. The scheduler does not know whether the
/// correct primitive is a locked operation, an AArch64 barrier, an RISC-V
/// fence or a hosted memory ordering already provided by the machine model;
/// the composition supplies that knowledge as a zero-sized conforming type.
///
/// The barrier is called only inside serialized scheduler accounting
/// boundaries. It must be bounded, allocation-free, non-sleeping and correct
/// for the host-shared steal-record memory ordered by the architecture's
/// paravirtual contract.
public protocol SchedulerParavirtualMemoryBarrier {
  @_semantics("tarwin.context.any")
  static func memoryBarrier()
}

/// Exact reason a paravirtual scheduler accounting boundary refused. The
/// scheduler machine already treats every nil or false binding answer as an
/// accounting failure; this evidence distinguishes an object-graph binding
/// failure from transiently unavailable host evidence, terminal charge-lane
/// corruption and the irreversible case in which host time was consumed but
/// the process clock rejected its run.
public enum SchedulerParavirtualAccountingFailure: Equatable, Sendable {
  /// The thread/run did not resolve to one inactive or active pinned clock
  /// binding as appropriate. No steal or process-clock state was mutated.
  case bindingRefused(thread: UInt64)
  /// Opening a run could not produce an exact charge cursor. The time
  /// package preserves whether this was unavailable host evidence, machine
  /// misuse or terminal corruption.
  case beginChargeRefused(thread: UInt64, refusal: ParavirtualCPUAccountingRefusal)
  /// The uncharged handoff interval was consumed exactly, but the process
  /// clock refused to open the run. This cannot be rolled back.
  case beginProcessClockRefused(thread: UInt64, sample: ParavirtualCPUChargeSample)
  /// Closing a run could not produce an exact charge cursor. The process
  /// run remains open and the scheduler accounting epoch is failed.
  case endChargeRefused(thread: UInt64, refusal: ParavirtualCPUAccountingRefusal)
  /// The executing interval was partitioned exactly, but the process clock
  /// refused the run token. Consumed host evidence cannot be replayed.
  case endProcessClockRefused(thread: UInt64, sample: ParavirtualCPUChargeSample)
}

/// Pinned machine-wide state behind the paravirtual CPU-accounting binding.
///
/// One instance is shared by every processor's scheduler-machine adapter.
/// The state is deliberately machine-wide rather than per processor because
/// a binding has to resolve the same kernel thread after migration and the
/// charge machine owns one lane table for the virtual machine. Serialization
/// is the kernel scheduler lock: every public mutating operation here must be
/// invoked inside that lock or an equivalently strong machine composition
/// critical section. The type performs no allocation and stores no closure.
///
/// `directory` is normally `FixedCPUAccountingBinding` over kernel-owned
/// thread/process clock storage. `chargeMachine` is admitted with one proven
/// `ParavirtualStealLane` per virtual CPU. Process clocks using this state
/// must be constructed with `ParavirtualCPUChargeLane.frequency`: the cursor
/// exposed to `ProcessCPUTime` is already in nanoseconds, so conversion is
/// exact identity arithmetic.
public struct ParavirtualSchedulerCPUAccountingState: ~Copyable {
  private var directory: FixedCPUAccountingBinding
  private var chargeMachine: ParavirtualCPUChargeMachine
  /// First failure observed at a scheduler accounting boundary. Once present
  /// all later begin/end operations refuse as well: the machine adapter has
  /// already latched the epoch as failed, and continuing with later intervals
  /// would manufacture a partial clock ordered after missing evidence.
  public private(set) var accountingFailure: SchedulerParavirtualAccountingFailure?

  @_semantics("tarwin.context.any")
  public init(
    directory: consuming FixedCPUAccountingBinding,
    chargeMachine: consuming ParavirtualCPUChargeMachine
  ) {
    self.directory = directory
    self.chargeMachine = chargeMachine
  }

  /// Register one thread's pinned process and thread clocks. The semantics
  /// and lifetime obligations are exactly those of
  /// `FixedCPUAccountingBinding.bind`; this forwarding operation exists so a
  /// machine composition does not need simultaneous mutable access to the
  /// directory inside the state.
  @_semantics("tarwin.context.any")
  @unsafe @discardableResult
  public mutating func bind(
    thread: UInt64, process: UInt64,
    threadClock: UnsafeMutablePointer<ThreadCPUTime>,
    processClock: UnsafeMutablePointer<ProcessCPUTime>
  ) -> Bool {
    unsafe directory.bind(
      thread: thread, process: process,
      threadClock: threadClock, processClock: processClock)
  }

  /// Remove an inactive binding after the object graph has finished the
  /// thread's final accounting run.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func unbind(thread: UInt64) -> Bool {
    directory.unbind(thread: thread)
  }

  /// Admit one proven steal lane to the machine-wide charge table. Admission
  /// is the start of that virtual CPU's accounting epoch; stolen time before
  /// the successful baseline sample is pre-accounting host history and is
  /// never charged into a thread.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func admit(
    cpu: Int, lane: ParavirtualStealLane, at monotonic: UInt64,
    barrier: () -> Void
  ) -> ParavirtualCPUChargeAdmission {
    chargeMachine.admit(cpu: cpu, lane: lane, at: monotonic, barrier: barrier)
  }

  /// Invoke an operation on the pinned charge machine under the caller's
  /// scheduler serialization. This is the live-sampling edge used by
  /// ThreadCpu/ProcessCpu timer publication: deep timekeeping can call
  /// `sampleThreadCPUTime` or `sampleProcessCPUAccounting` without taking a
  /// second copy of a noncopyable machine or weakening ownership.
  ///
  /// The closure is non-escaping and must not re-enter scheduler accounting.
  /// It runs only while this state is already mutably borrowed, so the same
  /// serialization covers charge-lane mutation and the surrounding clock or
  /// comparator publication.
  @_semantics("tarwin.context.any")
  public mutating func withChargeMachine<Result>(
    _ body: (inout ParavirtualCPUChargeMachine) -> Result
  ) -> Result {
    body(&chargeMachine)
  }

  /// Number of virtual CPU lanes the pinned charge table can represent.
  @_semantics("tarwin.context.any")
  public var cpuCount: Int { chargeMachine.cpuCount }

  /// Open one run through the charge cursor at the serialized scheduler
  /// boundary `monotonic`.
  ///
  /// The interval since the previous boundary on `cpu` is first consumed as
  /// uncharged `.idle` scheduler handoff or idle time. Only then is the
  /// process run opened at the post-boundary cursor. A stolen interval can
  /// therefore never be included in the next thread's baseline, and host-run
  /// time that did not execute this thread cannot be charged to it.
  // Invariant: caller serialization is the machine-wide scheduler lock.
  // Directory and charge-table mutation are one transaction boundary; no
  // allocation or escaping closure occurs here.
  @_semantics("tarwin.context.any")
  public mutating func begin(
    thread: UInt64, cpu: Int, at monotonic: UInt64, barrier: () -> Void
  ) -> CPUTimeRun? {
    guard accountingFailure == nil else { return nil }
    // A torn consistent-copy read consumed no host or process-clock state,
    // so the same boundary may be retried at the same Monotonic instant. The
    // fixed bound keeps a hostile or continuously publishing host from
    // expanding the scheduler's preemption-off window without limit.
    var outcome = directory.beginParavirtual(
      thread: thread, cpu: cpu, at: monotonic,
      chargeMachine: &chargeMachine, barrier: barrier)
    var retries = 0
    while retries < 7, let current = outcome, case .chargeRefused(.unavailable) = current {
      retries += 1
      outcome = directory.beginParavirtual(
        thread: thread, cpu: cpu, at: monotonic,
        chargeMachine: &chargeMachine, barrier: barrier)
    }
    guard let outcome else {
      accountingFailure = .bindingRefused(thread: thread)
      return nil
    }
    switch outcome {
    case .begun(_, let run):
      return run
    case .chargeRefused(let refusal):
      accountingFailure = .beginChargeRefused(thread: thread, refusal: refusal)
    case .processClockRefused(let sample):
      accountingFailure = .beginProcessClockRefused(thread: thread, sample: sample)
    }
    return nil
  }

  /// Close one exact run at the serialized scheduler boundary `monotonic`.
  ///
  /// The interval since the previous charge boundary is accounted as
  /// `.thread` occupancy before the process clock closes the run. Its
  /// host-stolen portion advances no process or thread clock; only the
  /// host-run portion reaches the exact cursor passed to `ProcessCPUTime`.
  // Invariant: as `begin`; `run` is the token this state opened and remains
  // validated independently by the process clock before any time is committed.
  @_semantics("tarwin.context.any")
  public mutating func end(
    _ run: CPUTimeRun, at monotonic: UInt64, barrier: () -> Void
  ) -> Bool {
    guard accountingFailure == nil else { return false }
    // As at begin, only `.unavailable` is retried and only because the time
    // package proves it consumed no part of the boundary. Terminal corruption
    // and process-clock refusal are never hidden by another attempt.
    var outcome = directory.endParavirtual(
      run, at: monotonic, chargeMachine: &chargeMachine, barrier: barrier)
    var retries = 0
    while retries < 7, let current = outcome, case .chargeRefused(.unavailable) = current {
      retries += 1
      outcome = directory.endParavirtual(
        run, at: monotonic, chargeMachine: &chargeMachine, barrier: barrier)
    }
    guard let outcome else {
      accountingFailure = .bindingRefused(thread: run.thread)
      return false
    }
    switch outcome {
    case .ended:
      return true
    case .chargeRefused(let refusal):
      accountingFailure = .endChargeRefused(thread: run.thread, refusal: refusal)
    case .processClockRefused(let sample):
      accountingFailure = .endProcessClockRefused(thread: run.thread, sample: sample)
    }
    return false
  }
}

/// Copyable handle used by each processor's scheduler machine to reach the
/// one pinned machine-wide paravirtual accounting state. Copying the handle
/// copies no accounting state and duplicates no run token, clock ownership or
/// steal lane; it merely names the same caller-pinned state. That sharing is
/// correct only because every call is serialized by the kernel scheduler
/// lock. The handle is `@unchecked Sendable` for exactly that machine
/// invariant, not because the state itself is synchronised internally.
///
/// The `counter` argument of the `SchedulerCPUAccountingBinding` methods is
/// reinterpreted by this adapter as the scheduler boundary's Monotonic
/// nanosecond instant. It is not committed directly to `ProcessCPUTime`:
/// beginning first consumes the intervening uncharged handoff interval, and
/// ending first partitions the finishing interval into host-run and stolen
/// time. The process clock receives only the resulting exact charge cursor.
@safe
public struct ParavirtualSchedulerCPUAccountingBinding<Barrier: SchedulerParavirtualMemoryBarrier>:
  SchedulerCPUAccountingBinding, @unchecked Sendable
{
  private let state: UnsafeMutablePointer<ParavirtualSchedulerCPUAccountingState>

  /// Pin the state this handle names. The caller vouches that the pointed
  /// state remains initialized, pinned and privately owned for the whole
  /// kernel lifetime and that every use of every handle to it occurs under
  /// the machine-wide scheduler serialization.
  // Invariant: stores only the caller-pinned state address; all mutation is
  // performed through the state methods so accounting evidence has one owner.
  @_semantics("tarwin.context.any")
  @unsafe public init(
    state: UnsafeMutablePointer<ParavirtualSchedulerCPUAccountingState>
  ) {
    unsafe self.state = unsafe state
  }

  /// The first exact boundary failure recorded by the shared state.
  @_semantics("tarwin.context.any")
  public var accountingFailure: SchedulerParavirtualAccountingFailure? {
    unsafe state.pointee.accountingFailure
  }

  /// Register one thread through the shared pinned state. Normally object
  /// creation performs this once before admitting the thread to scheduling.
  @_semantics("tarwin.context.any")
  @unsafe @discardableResult
  public mutating func bind(
    thread: UInt64, process: UInt64,
    threadClock: UnsafeMutablePointer<ThreadCPUTime>,
    processClock: UnsafeMutablePointer<ProcessCPUTime>
  ) -> Bool {
    unsafe state.pointee.bind(
      thread: thread, process: process,
      threadClock: threadClock, processClock: processClock)
  }

  /// Remove an inactive thread binding through the shared pinned state.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func unbind(thread: UInt64) -> Bool {
    unsafe state.pointee.unbind(thread: thread)
  }

  /// Invoke one serialized operation on the shared charge machine. This is
  /// the per-processor handle form of the state's deep-timer live-sampling
  /// edge; the closure remains non-escaping and must not re-enter accounting.
  @_semantics("tarwin.context.any")
  public mutating func withChargeMachine<Result>(
    _ body: (inout ParavirtualCPUChargeMachine) -> Result
  ) -> Result {
    unsafe state.pointee.withChargeMachine(body)
  }

  /// Number of virtual CPU lanes in the shared machine table.
  @_semantics("tarwin.context.any")
  public var cpuCount: Int { unsafe state.pointee.cpuCount }

  /// Admit one proven steal lane through the shared pinned state.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func admit(
    cpu: Int, lane: ParavirtualStealLane, at monotonic: UInt64
  ) -> ParavirtualCPUChargeAdmission {
    unsafe state.pointee.admit(
      cpu: cpu, lane: lane, at: monotonic, barrier: { Barrier.memoryBarrier() })
  }

  @_semantics("tarwin.context.any")
  public mutating func begin(thread: UInt64, cpu: Int, counter: UInt64) -> CPUTimeRun? {
    unsafe state.pointee.begin(
      thread: thread, cpu: cpu, at: counter, barrier: { Barrier.memoryBarrier() })
  }

  @_semantics("tarwin.context.any")
  public mutating func end(_ run: CPUTimeRun, counter: UInt64) -> Bool {
    unsafe state.pointee.end(
      run, at: counter, barrier: { Barrier.memoryBarrier() })
  }
}
