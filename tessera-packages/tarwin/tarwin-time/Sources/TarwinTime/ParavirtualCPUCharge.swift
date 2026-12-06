// Section 23.7 guest-side CPU-time accounting composition. Steal-time
// accounting by itself partitions a scheduler interval into ran and stolen
// nanoseconds; it does not define the counter that `ThreadCPUTime`,
// `ProcessCPUTime` and the CPU-time timer queues consume. This file defines
// that counter. It is a per-vCPU charge cursor measured in nanoseconds at a
// nominal frequency of one billion hertz. The cursor advances only for time
// the host actually ran the virtual CPU while a thread occupied it. It does
// not advance for host steal time and does not advance across idle
// intervals, so stolen or idle time cannot later be charged to the next
// thread merely because its run began after them.
//
// The composition deliberately produces a counter rather than charging
// thread objects itself: scheduler serialization, donation identity and
// process membership remain scheduler facts. The returned cursor is the
// counter sample supplied to the existing `ProcessCPUTime.begin/end` and
// live-accounting closures. Frequency conversion remains exact because the
// counter unit already is the nanosecond unit in which steal records are
// specified.

/// Which kind of execution occupied a virtual CPU for the whole scheduler
/// interval being accounted. The scheduler knows this at every context or
/// idle boundary; the time package does not infer it from the preemption
/// payload, because even a running virtual CPU may be executing its idle
/// context rather than a chargeable thread.
public enum ParavirtualCPUOccupancy: Equatable, Sendable {
  /// A chargeable scheduling subject occupied the lane for the entire
  /// interval. Donation is represented by the scheduler's accounting subject,
  /// not by a different occupancy case.
  case thread
  /// No thread may be charged for the runnable part of this interval.
  case idle
}

/// One successfully accounted scheduler interval. `elapsed` is the lane
/// monotonic interval consumed by this boundary. `ran` is the part the host
/// ran the virtual CPU; `stolen` is the part charged to no thread. For
/// `.thread` occupancy `ran` has already been added to `chargeable`; for
/// `.idle` occupancy it has not. `chargeable` is always the post-boundary
/// cursor sample, suitable for closing an accounting run or starting the
/// next one under the same scheduler serialization.
public struct ParavirtualCPUChargeSample: Equatable, Sendable {
  public let cpu: UInt64
  public let occupancy: ParavirtualCPUOccupancy
  public let elapsed, ran, stolen, chargeable: UInt64

  @_semantics("tarwin.context.any")
  public init(
    cpu: UInt64, occupancy: ParavirtualCPUOccupancy,
    elapsed: UInt64, ran: UInt64, stolen: UInt64, chargeable: UInt64
  ) {
    self.cpu = cpu
    self.occupancy = occupancy
    self.elapsed = elapsed
    self.ran = ran
    self.stolen = stolen
    self.chargeable = chargeable
  }
}

/// Exact result of one charge-counter boundary. `.unavailable` consumes no
/// monotonic or steal interval and is not terminal. Monotonic regression,
/// lifetime-stolen regression and charge-cursor exhaustion are corruption of
/// evidence the scheduler cannot repair; after the first such result the
/// lane answers `.corrupted` rather than resuming with a partial epoch.
public enum ParavirtualCPUChargeOutcome: Equatable, Sendable {
  case advanced(ParavirtualCPUChargeSample)
  case unavailable
  case monotonicRegressed(previous: UInt64, current: UInt64)
  case stealRegressed(previous: UInt64, current: UInt64)
  case chargeExhausted
  case corrupted
}

/// One virtual CPU's nanosecond charge counter. Construction establishes
/// both baselines in the same accounting epoch: the host stolen total before
/// this point is pre-accounting history, and the supplied monotonic instant
/// is the first unconsumed boundary. The charge cursor starts at zero for
/// the scheduler accounting epoch; it is a relative counter, not a wall
/// clock.
///
/// Serialize every boundary for one lane with the scheduler transitions whose
/// occupancy it accounts. Interleaving two independent accounting users would
/// make each consume part of the same monotonic interval; the type preserves
/// exact evidence but intentionally does not hide that serialization rule.
public struct ParavirtualCPUChargeLane: Sendable {
  private var accountant: ParavirtualStealAccountant
  private let cpu: UInt64
  private var monotonic: UInt64
  private var chargeable: UInt64 = 0
  private var corrupted = false

  /// The nominal frequency of every charge cursor produced by this type.
  /// Use this frequency when constructing `ProcessCPUTime` over charge
  /// cursor samples; conversion is then exact identity arithmetic.
  @_semantics("tarwin.context.any")
  public static var frequency: UInt64 { 1_000_000_000 }

  /// Start the lane accounting epoch. Nil means the steal record offered no
  /// consistent baseline sample; the caller must retry before using the lane
  /// or select the architectural fallback rather than inventing a zero
  /// theft baseline.
  @_semantics("tarwin.context.any")
  public init?(lane: ParavirtualStealLane, at monotonic: UInt64, barrier: () -> Void) {
    guard let accountant = ParavirtualStealAccountant(lane: lane, barrier: barrier)
    else { return nil }
    self.accountant = accountant
    cpu = lane.cpu
    self.monotonic = monotonic
  }

  /// Current post-boundary charge cursor. This read-only sample is the value
  /// live process accounting uses for a lane with no boundary to account.
  @_semantics("tarwin.context.any")
  public var chargeCounter: UInt64 { chargeable }

  /// Preview the interval from the previous successfully consumed monotonic
  /// boundary to `now` without consuming it. The result uses the same
  /// steal-time partition and occupancy rules as `account`, but all state
  /// changes happen only in a private copy of the accountant. A preview can
  /// therefore answer live CPU-clock queries inside a long uninterrupted run
  /// without making the later scheduler boundary drop or double-charge any
  /// part of the interval.
  ///
  /// Because nothing is consumed, corruption outcomes are exact evidence for
  /// this preview but do not themselves terminate the lane. The first real
  /// boundary that observes the same evidence terminates it through
  /// `account`. A caller must not use a preview as a substitute for boundary
  /// accounting: the unconsumed monotonic interval remains owed to the next
  /// scheduler transition.
  @_semantics("tarwin.context.any")
  public func preview(
    occupancy: ParavirtualCPUOccupancy, at now: UInt64, barrier: () -> Void
  ) -> ParavirtualCPUChargeOutcome {
    guard !corrupted else { return .corrupted }
    guard now >= monotonic else {
      return .monotonicRegressed(previous: monotonic, current: now)
    }
    let elapsed = now - monotonic
    var probe = accountant
    switch probe.account(elapsed: elapsed, barrier: barrier) {
    case .accounted(let ran, let stolen):
      var projected = chargeable
      if occupancy == .thread {
        guard ran <= UInt64.max - chargeable else { return .chargeExhausted }
        projected = chargeable + ran
      }
      return .advanced(ParavirtualCPUChargeSample(
        cpu: cpu, occupancy: occupancy, elapsed: elapsed,
        ran: ran, stolen: stolen, chargeable: projected))
    case .unavailable:
      return .unavailable
    case .regressed(let previous, let current):
      return .stealRegressed(previous: previous, current: current)
    case .corrupted:
      return .corrupted
    }
  }

  /// Account the interval from the previous successfully consumed monotonic
  /// boundary to `now`. `occupancy` must describe the whole interval. A
  /// `.thread` interval advances the charge cursor by exactly the host-run
  /// portion and returns that post-boundary cursor; an `.idle` interval
  /// consumes the same host evidence without advancing the cursor.
  ///
  /// A torn steal sample returns `.unavailable` after consuming nothing. A
  /// later retry must pass a monotonic instant measured from the same old
  /// boundary, because the unpartitioned interval is still unconsumed. If
  /// the scheduler cannot defer its transition that long it must make its
  /// fallback explicit; this type never guesses a division.
  @_semantics("tarwin.context.any")
  public mutating func account(
    occupancy: ParavirtualCPUOccupancy, at now: UInt64, barrier: () -> Void
  ) -> ParavirtualCPUChargeOutcome {
    guard !corrupted else { return .corrupted }
    guard now >= monotonic else {
      corrupted = true
      return .monotonicRegressed(previous: monotonic, current: now)
    }
    let elapsed = now - monotonic
    let priorAccountant = accountant
    let outcome = accountant.account(elapsed: elapsed, barrier: barrier)
    switch outcome {
    case .accounted(let ran, let stolen):
      var nextChargeable = chargeable
      if occupancy == .thread {
        guard ran <= UInt64.max - chargeable else {
          accountant = priorAccountant
          corrupted = true
          return .chargeExhausted
        }
        nextChargeable = chargeable + ran
      }
      monotonic = now
      chargeable = nextChargeable
      return .advanced(ParavirtualCPUChargeSample(
        cpu: cpu, occupancy: occupancy, elapsed: elapsed,
        ran: ran, stolen: stolen, chargeable: chargeable))
    case .unavailable:
      return .unavailable
    case .regressed(let previous, let current):
      corrupted = true
      return .stealRegressed(previous: previous, current: current)
    case .corrupted:
      corrupted = true
      return .corrupted
    }
  }
}

/// Initialized storage for one machine lane slot. The machine table is fixed
/// capacity and uses caller-pinned memory exactly like the rest of the time
/// package; admission replaces the empty state in place and never allocates.
public struct ParavirtualCPUChargeSlot: Sendable {
  fileprivate var lane: ParavirtualCPUChargeLane?

  @_semantics("tarwin.context.any")
  public init() {}
}

/// Exact lane-admission answer. `.laneMismatch` means the proven steal lane
/// names a different virtual CPU than the slot being bound; `.duplicate`
/// means a lane already exists there. Both are refused before reading the
/// record for a new baseline.
public enum ParavirtualCPUChargeAdmission: Equatable, Sendable {
  case admitted
  case invalidCPU
  case laneMismatch
  case duplicate
  case unavailable
}

/// Exact machine-table answer for one scheduler boundary. Invalid shape and
/// absent admission are distinct from a lane's transient `.unavailable`,
/// because only the latter may be retried against the same unconsumed
/// accounting interval.
public enum ParavirtualCPUChargeBoundary: Equatable, Sendable {
  case outcome(ParavirtualCPUChargeOutcome)
  case invalidCPU
  case unadmitted
}

/// Fixed-capacity machine table of per-vCPU charge lanes. Slot index is the
/// scheduler CPU identity. The table itself performs no hypercalls and no
/// allocation; it exists so admission identity, boundary serialization and
/// the live-sample closure used by process accounting all agree on the same
/// lane ownership.
@safe
public struct ParavirtualCPUChargeMachine: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<ParavirtualCPUChargeSlot>

  // Invariant: initializes every caller-owned slot in place. The caller
  // vouches that the backing is pinned and exclusively held for the machine
  // table's whole lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(storage: UnsafeMutableBufferPointer<ParavirtualCPUChargeSlot>) {
    guard !storage.isEmpty else { return nil }
    unsafe self.slots = unsafe storage
    for i in storage.indices { unsafe storage[i] = ParavirtualCPUChargeSlot() }
  }

  @_semantics("tarwin.context.any")
  public var cpuCount: Int { unsafe slots.count }

  /// Bind one proven steal lane to its matching CPU slot and start its
  /// accounting epoch. Admission validates CPU shape and lane identity
  /// before constructing the baseline; a duplicate is left untouched.
  // Invariant: `slots` is the exclusively owned backing accepted by init.
  // The index is checked against `slots.indices` before use.
  @_semantics("tarwin.context.any")
  public mutating func admit(
    cpu: Int, lane: ParavirtualStealLane, at monotonic: UInt64, barrier: () -> Void
  ) -> ParavirtualCPUChargeAdmission {
    guard unsafe slots.indices.contains(cpu) else { return .invalidCPU }
    guard lane.cpu == UInt64(cpu) else { return .laneMismatch }
    guard unsafe slots[cpu].lane == nil else { return .duplicate }
    guard let chargeLane = ParavirtualCPUChargeLane(
      lane: lane, at: monotonic, barrier: barrier)
    else { return .unavailable }
    unsafe slots[cpu].lane = chargeLane
    return .admitted
  }

  /// Account one scheduler boundary on an admitted lane. This is mutating
  /// because the monotonic boundary, stolen baseline and charge cursor all
  /// advance together when accounting succeeds.
  // Invariant: as `admit`.
  @_semantics("tarwin.context.any")
  public mutating func account(
    cpu: Int, occupancy: ParavirtualCPUOccupancy, at monotonic: UInt64,
    barrier: () -> Void
  ) -> ParavirtualCPUChargeBoundary {
    guard unsafe slots.indices.contains(cpu) else { return .invalidCPU }
    guard var lane = unsafe slots[cpu].lane else { return .unadmitted }
    let outcome = lane.account(occupancy: occupancy, at: monotonic, barrier: barrier)
    unsafe slots[cpu].lane = lane
    return .outcome(outcome)
  }

  /// Preview one scheduler-accounting interval without consuming it. This is
  /// the exact-evidence form used by clock and timer code that must
  /// distinguish a torn host sample, corruption and ordinary projection;
  /// unlike `account` it leaves the lane's monotonic and steal baselines
  /// untouched even when the projection succeeds.
  // Invariant: as `admit`.
  @_semantics("tarwin.context.any")
  public func preview(
    cpu: Int, occupancy: ParavirtualCPUOccupancy, at monotonic: UInt64,
    barrier: () -> Void
  ) -> ParavirtualCPUChargeBoundary {
    guard unsafe slots.indices.contains(cpu) else { return .invalidCPU }
    guard let lane = unsafe slots[cpu].lane else { return .unadmitted }
    return .outcome(lane.preview(occupancy: occupancy, at: monotonic, barrier: barrier))
  }

  /// Read-only committed charge cursor sample for scheduler-boundary
  /// accounting. This is the value to pass to `ProcessCPUTime.begin` or
  /// `end` after the corresponding charge boundary has been accounted. It is
  /// deliberately not a live projection: boundary mutations must consume the
  /// same interval they commit, never a speculative sample made earlier.
  // Invariant: as `admit`.
  @_semantics("tarwin.context.any")
  public func sample(cpu: Int) -> UInt64? {
    guard unsafe slots.indices.contains(cpu) else { return nil }
    return unsafe slots[cpu].lane?.chargeCounter
  }

  /// Live charge-cursor sample for a lane currently occupied by a chargeable
  /// thread. Because CPU clocks are nondecreasing, this is not a speculative
  /// preview: under the same scheduler serialization as the process snapshot
  /// it consumes the interval up to `monotonic` as `.thread` occupancy. That
  /// commits host-run and stolen evidence exactly once, so a later preempting
  /// publication cannot make an already returned live clock value move
  /// backwards. The following scheduler boundary continues from this live
  /// boundary rather than dropping or double-charging the first part of the
  /// run.
  ///
  /// Use this in the `(Int) -> UInt64?` sampler supplied to
  /// `ProcessCPUTime.threadNanoseconds` or `processAccounting` only when the
  /// sampled lane is active with a chargeable thread. Idle lanes must be
  /// accounted with explicit `.idle` occupancy instead. Invalid CPUs,
  /// unadmitted lanes, torn steal records and corruption evidence have no
  /// sample.
  // Invariant: as `admit`.
  @_semantics("tarwin.context.any")
  public mutating func activeThreadSample(
    cpu: Int, at monotonic: UInt64, barrier: () -> Void
  ) -> UInt64? {
    guard unsafe slots.indices.contains(cpu), var lane = unsafe slots[cpu].lane
    else { return nil }
    let outcome = lane.account(occupancy: .thread, at: monotonic, barrier: barrier)
    unsafe slots[cpu].lane = lane
    guard case .advanced(let sample) = outcome else { return nil }
    return sample.chargeable
  }
}
