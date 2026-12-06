// Section 23.7 paravirtual CPU accounting joined to the section 17.1 CPU
// clocks. `ParavirtualCPUChargeMachine` knows how host-run and stolen time
// form a per-vCPU cursor; `ProcessCPUTime` knows which scheduling subject a
// run token belongs to. Neither type alone is a correct scheduler boundary:
// using the raw architectural counter charges host-preempted time, while
// consuming the charge cursor without the process clock's validation would
// bypass the exact run-token, lane and epoch checks. The operations in this
// file are the only supported join of those two pieces on a paravirtual
// machine.
//
// The ordering is deliberate. Ending a thread first accounts the interval
// that is finishing as `.thread` occupancy, then closes exactly the run
// token at the post-boundary cursor. Beginning a thread first consumes the
// scheduler handoff, idle or kernel-only interval as uncharged `.idle`
// occupancy, then opens the new run at the post-boundary cursor. Live clock
// samples use one caller-supplied monotonic instant for every lane, so a
// process snapshot cannot be assembled from different times on different
// virtual CPUs.

/// Why a scheduler accounting transition could not obtain an exact charge
/// cursor. `.unavailable` is the only transient case: a torn host record
/// consumed no interval, so the same transition may be retried with the same
/// monotonic instant. The regression, exhaustion and corruption cases are
/// terminal evidence about the lane's accounting epoch. `.invalidCPU` means
/// the scheduler supplied a CPU outside the fixed machine table;
/// `.unadmitted` means no proven steal lane has been bound there.
public enum ParavirtualCPUAccountingRefusal: Equatable, Sendable {
  case invalidCPU
  case unadmitted
  case unavailable
  case monotonicRegressed(previous: UInt64, current: UInt64)
  case stealRegressed(previous: UInt64, current: UInt64)
  case chargeExhausted
  case corrupted
}

/// Outcome of closing one active thread run at a paravirtual scheduler
/// boundary. A `.processClockRefused` result is terminal accounting
/// corruption even though the host interval was measured exactly: the charge
/// cursor has already consumed evidence that cannot be replayed, so the
/// scheduler must latch its accounting failure rather than retrying the run
/// or silently dropping the time.
public enum ParavirtualCPUThreadEnd: Equatable, Sendable {
  /// The charge boundary advanced and `ProcessCPUTime.end` accepted the run.
  /// The associated sample's `chargeable` value is the exact counter word
  /// committed to the process and thread clocks.
  case ended(ParavirtualCPUChargeSample)
  /// No exact charge cursor existed. No process-clock state was mutated.
  case chargeRefused(ParavirtualCPUAccountingRefusal)
  /// The host interval was consumed exactly, but the process clock rejected
  /// the run token, thread identity, lane epoch or arithmetic. The sample is
  /// retained as evidence of the irreversible boundary.
  case processClockRefused(ParavirtualCPUChargeSample)
}

/// Outcome of opening one thread run after the uncharged scheduler handoff
/// or idle interval has been consumed. As with run close, a process-clock
/// refusal after successful charging is terminal accounting corruption; it
/// is not a transient failure and must not be retried as though the host
/// interval were still unconsumed.
public enum ParavirtualCPUThreadBegin: Equatable, Sendable {
  /// The handoff interval was consumed and `ProcessCPUTime.begin` opened the
  /// returned run at the sample's post-boundary charge cursor.
  case begun(ParavirtualCPUChargeSample, CPUTimeRun)
  /// No exact charge cursor existed. No process-clock state was mutated.
  case chargeRefused(ParavirtualCPUAccountingRefusal)
  /// The handoff interval was consumed exactly, but the process clock
  /// rejected the subject, lane or cursor arithmetic.
  case processClockRefused(ParavirtualCPUChargeSample)
}

extension ParavirtualCPUChargeMachine {
  @_semantics("tarwin.context.any")
  private static func accountingRefusal(
    for boundary: ParavirtualCPUChargeBoundary
  ) -> ParavirtualCPUAccountingRefusal? {
    switch boundary {
    case .invalidCPU: return .invalidCPU
    case .unadmitted: return .unadmitted
    case .outcome(.unavailable): return .unavailable
    case .outcome(.monotonicRegressed(let previous, let current)):
      return .monotonicRegressed(previous: previous, current: current)
    case .outcome(.stealRegressed(let previous, let current)):
      return .stealRegressed(previous: previous, current: current)
    case .outcome(.chargeExhausted): return .chargeExhausted
    case .outcome(.corrupted): return .corrupted
    case .outcome(.advanced): return nil
    }
  }

  /// Close the active run occupying `run.cpu` at the serialized scheduler
  /// execution boundary whose monotonic instant is `monotonic`.
  ///
  /// The interval since the previous successful charge boundary is accounted
  /// as `.thread` occupancy before the process clock is mutated. Its host-run
  /// portion is therefore included exactly once in the cursor passed to
  /// `ProcessCPUTime.end`; its stolen portion is charged to no thread. The
  /// caller must invoke this at the actual end of execution, not when the
  /// thread merely becomes ready or when a scheduler data structure is
  /// rearranged.
  ///
  /// `.unavailable` consumes nothing and leaves the run open for a retry at
  /// the same monotonic instant. Every other refusal either identifies a
  /// machine-shape error or terminal evidence corruption. In particular,
  /// `.processClockRefused` cannot be rolled back because host time has
  /// already been partitioned; the scheduler must treat its accounting epoch
  /// as failed.
  @_semantics("tarwin.context.any")
  public mutating func endThreadAccounting(
    process: inout ProcessCPUTime, thread: inout ThreadCPUTime, run: CPUTimeRun,
    at monotonic: UInt64, barrier: () -> Void
  ) -> ParavirtualCPUThreadEnd {
    let boundary = account(
      cpu: run.cpu, occupancy: .thread, at: monotonic, barrier: barrier)
    guard case .outcome(.advanced(let sample)) = boundary else {
      return .chargeRefused(Self.accountingRefusal(for: boundary) ?? .corrupted)
    }
    guard process.end(run, thread: &thread, counter: sample.chargeable) else {
      return .processClockRefused(sample)
    }
    return .ended(sample)
  }

  /// Open a thread run on `cpu` after consuming the interval since the prior
  /// boundary as uncharged `.idle` occupancy.
  ///
  /// This operation is for the incoming side of a scheduler switch or for
  /// the first thread after idle. The interval it consumes is scheduler
  /// handoff, kernel-only or idle time: it must never become part of the new
  /// thread's baseline. The thread's own execution is accounted later by
  /// `endThreadAccounting` or by a coherent live sample while it remains the
  /// active occupant.
  ///
  /// A transient torn steal sample leaves the incoming run unopened. A
  /// process-clock refusal after successful charging is terminal accounting
  /// corruption for the same irreversibility reason documented on
  /// `ParavirtualCPUThreadEnd`.
  @_semantics("tarwin.context.any")
  public mutating func beginThreadAccounting(
    process: inout ProcessCPUTime, thread: inout ThreadCPUTime, cpu: Int,
    at monotonic: UInt64, barrier: () -> Void
  ) -> ParavirtualCPUThreadBegin {
    let boundary = account(cpu: cpu, occupancy: .idle, at: monotonic, barrier: barrier)
    guard case .outcome(.advanced(let sample)) = boundary else {
      return .chargeRefused(Self.accountingRefusal(for: boundary) ?? .corrupted)
    }
    guard let run = process.begin(&thread, on: cpu, counter: sample.chargeable) else {
      return .processClockRefused(sample)
    }
    return .begun(sample, run)
  }

  /// Read a thread CPU clock through one coherent paravirtual charge sample.
  ///
  /// `ProcessCPUTime.threadNanoseconds` may need a live lane cursor when the
  /// thread is active. This operation supplies `activeThreadSample` with the
  /// same monotonic instant the caller uses for the surrounding scheduler
  /// serialization. It therefore commits host-run evidence up to that instant
  /// exactly once while leaving the process clock's own run baseline in
  /// control of what is eventually committed. Inactive threads use their
  /// completed clock value and do not manufacture a lane sample.
  ///
  /// Nil has the existing process-clock meaning: the thread does not belong
  /// to the process, a lane sample is unavailable or corrupt, or the total is
  /// not representable. The exact charge-boundary reason remains available to
  /// scheduler boundary operations; clock reads deliberately collapse them
  /// because a clock either has a value or it does not.
  @_semantics("tarwin.context.any")
  public mutating func sampleThreadCPUTime(
    process: borrowing ProcessCPUTime, thread: borrowing ThreadCPUTime,
    at monotonic: UInt64, barrier: () -> Void
  ) -> UInt64? {
    process.threadNanoseconds(thread) { cpu in
      self.activeThreadSample(cpu: cpu, at: monotonic, barrier: barrier)
    }
  }

  /// Read process consumption and consumer concurrency through charge cursor
  /// samples taken at one monotonic instant.
  ///
  /// `ProcessCPUTime.processAccounting` walks only lanes active for this
  /// process. For each one this operation supplies the live charge cursor at
  /// the same caller-selected monotonic instant. That is the coherence rule a
  /// ProcessCpu timer projection needs: the consumed nanoseconds and active
  /// consumer count describe one scheduler serialization, never independently
  /// sampled times on different virtual CPUs. Lanes without an active thread
  /// of this process are not sampled; their uncharged idle intervals remain
  /// owed to the explicit scheduler boundary that later observes them.
  ///
  /// The sampler is mutating because accounting live time advances the
  /// charge lane's monotonic baseline. It does not rewrite the process
  /// clock's run baseline, so a later end boundary still commits the whole
  /// exact cursor delta for the run while host evidence cannot be consumed
  /// twice.
  @_semantics("tarwin.context.any")
  public mutating func sampleProcessCPUAccounting(
    process: borrowing ProcessCPUTime, at monotonic: UInt64, barrier: () -> Void
  ) -> ProcessCPUAccountingSample? {
    process.processAccounting { cpu in
      self.activeThreadSample(cpu: cpu, at: monotonic, barrier: barrier)
    }
  }
}
