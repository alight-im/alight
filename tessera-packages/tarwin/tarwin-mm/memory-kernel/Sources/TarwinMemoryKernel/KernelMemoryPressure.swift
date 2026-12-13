import KCore
import Synchronization
import TarwinMM
import TarwinMMReclaim
import TarwinMMVirtReclaim
import TarwinSync

/// What the memory-pressure thread needs of the machine beyond what the
/// Memory calls need: the pieces of the kernel that are not tarwin-mm's
/// (Tarwin section 36.1).
public protocol MemoryPressureHost: MemoryCallMachine {
  /// Queue the System channel event `memoryPressure` with this level for the
  /// process `koid` names (Tarwin section 13.10 rule 2). false when the
  /// event could not be queued; the pass is repeated then.
  @_semantics("tarwin.context.sleepable")
  func deliverMemoryPressure(_ state: MemoryPressureState, toProcess koid: UInt64) -> Bool

  /// Terminate the process `koid` names for jetsam and return once its
  /// memory has been released (its address space torn down and the memory
  /// space settled). false: the process had already ended for another
  /// reason. Called by the pressure thread holding its own turn and no
  /// other lock; it must not read or acknowledge jetsam events.
  @_semantics("tarwin.context.sleepable")
  func terminateForMemory(_ koid: UInt64, reason: JetsamReason) -> Bool

  /// Whether the calling thread must stop waiting for reclamation (it is
  /// being terminated).
  @_semantics("tarwin.context.any")
  func reclamationWaitInterrupted() -> Bool

  /// Collect processor-walked access evidence into the memory object space
  /// for the aging epoch about to run. Called with the memory lock held in
  /// the pressure thread. In the wired measured composition the pass clock
  /// asks for evidence only when it is opening an epoch, and false refuses
  /// the whole pass before aging, reclamation or maintenance. A compatibility
  /// composition that still owns aging outside that pass calls this before
  /// each explicit or automatic aging epoch; false skips that epoch rather
  /// than aging hot memory blind. A composition with translation tables
  /// implements this as
  /// `KernelMemorySpace.collectMemoryAccesses(translations:)`, and one
  /// without processor-walked user tables answers true.
  @_semantics("tarwin.context.sleepable")
  func collectMemoryAccesses() -> Bool

  /// Tarwin section 13.10 rule 5: free memory is at or below the critical
  /// threshold, nothing is left to reclaim and only system-critical
  /// processes remain. Panics with the diagnostic.
  @_semantics("tarwin.context.any")
  func panicOnlySystemCriticalProcessesRemain() -> Never
}

/// One process as the pressure thread knows it.
@safe
public struct PressureProcessRecord: ~Copyable {
  static var free: UInt8 { 0 }
  static var live: UInt8 { 1 }
  static var retired: UInt8 { 2 }
  // Under the gate.
  var state: UInt8 = 0
  /// Distinguishes this slot's tenants.
  var generation: UInt32 = 1
  var koid: UInt64 = 0
  var band: UInt8 = 0
  var bytes: UInt64 = 0
  /// Membership in the chain of records the pressure thread has not looked
  /// at since they last changed, and the free chain.
  var changed = false
  var next = -1
  // The pressure thread's, under its turn.
  /// The process's place in the victim index while it is jetsam-eligible.
  var victim: PressureVictimToken?
  /// Jetsam terminated the process (or found it already gone); it is never
  /// a candidate again and waits only for `retire`.
  var ended = false
  /// Membership in the list of processes over the footprint limit whose
  /// termination waits for room in the jetsam event ledger.
  var limitQueued = false
  var limitPrevious = -1
  var limitNext = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// Names one admitted process to `KernelMemoryPressure`.
public struct PressureProcessToken: Equatable, Sendable {
  let slot: Int
  let generation: UInt32
}

/// The state only the pressure thread changes, and the reclamation tickets.
/// The caller allocates one, pinned, and hands it to `KernelMemoryPressure`.
public struct KernelMemoryPressureState: ~Copyable {
  var service: MemoryPressureService
  var victims: PressureVictimIndex
  var events: JetsamEventLedger
  var tickets = ReclamationTickets()
  var limitHead = -1
  /// Pass-count compressed-memory aging clock (decision RC-026). Only the
  /// pressure thread advances it, under its turn. Compositions that publish
  /// `agingWatermarks` to `KernelMemoryPressure` therefore age by the measured
  /// pressure cadence without needing a second timer domain; explicit
  /// `kickAgingEpoch` notices remain distinct from one another while a notice
  /// coincident with a clock epoch names that same physical epoch.
  var agingClock = AgingClock()
  /// Whether the latest owner-aware recompression quantum spent its budget
  /// without exhausting cold LZ4 owners. Only the pressure thread, under its
  /// turn, consumes or publishes this continuation state.
  var compactionWorkPending = false
  /// Victim-shard evacuation continuation of the compressed pool. The victim
  /// index is valid only while `evacuationWorkPending` is true; keeping it
  /// here lets the next bounded pass finish the same evacuation rather than
  /// selecting a newer low-utilization shard and never emptying either one.
  var evacuationWorkPending = false
  var evacuationVictim = -1
  /// Issuing segment identity of `evacuationVictim`; zero only while no
  /// evacuation continuation is pending. A shard number alone is ambiguous in
  /// a multi-segment compressed pool.
  var evacuationVictimSegmentIdentity: UInt64 = 0
  /// The last free-memory byte count sampled through
  /// `KernelMemoryPressure.sampleFreeMemory`. This word is written only
  /// while the memory lock serializes the sampling edge; it is not pressure
  /// thread state in the sense of the turn because the sampling edge itself
  /// is what compares one serialized memory mutation point with the next.
  /// `.max` is the empty initial observation: a first sample below a pressure
  /// boundary is a real downward crossing and wakes the thread.
  var freeMemoryObserved: UInt64 = .max
  /// Evidence of the measured virt pressure-maintenance pass of the step
  /// currently running, valid only under the pressure thread's turn and only
  /// in compositions that wire `KernelMemoryReclaimOwnership`. The pass runs
  /// before the service step so aging, reclamation and maintenance share one
  /// physical epoch; the service's reclaim port then reads this stored
  /// outcome rather than executing a second, independent memory mutation in
  /// the same step. nil in a step means the pass did not run, which is never
  /// reclamation exhaustion.
  var measuredPass: KernelMemoryMeasuredPassReport?
  /// The mechanism the service is told this step's pass selected: the first
  /// productive rung in cost order when memory was freed, the first rung
  /// that still has candidates when production was blocked rather than
  /// absent (retried, never escalated past, decision RC-013), or `.exhausted`
  /// exactly when no rung can produce memory. `measuredPass.produced` is the
  /// separate production evidence; the mechanism alone never conflates those
  /// two meanings at the service boundary.
  var measuredMechanism: ReclaimMechanism?

  /// `victimSlots` holds one slot for each process record handed to
  /// `KernelMemoryPressure`; `events` is the jetsam evidence kept until its
  /// reader acknowledges it. Both are the caller's for the life of the
  /// kernel and reached through nothing else.
  public init(
    thresholds: MemoryPressureThresholds,
    victimSlots: UnsafeMutableBufferPointer<PressureVictimSlot>,
    events: UnsafeMutableBufferPointer<JetsamEvent>
  ) {
    service = MemoryPressureService(thresholds: thresholds)
    victims = unsafe PressureVictimIndex(slots: victimSlots)  // Invariant: the victim slots are composition-pinned storage, alive for the kernel lifetime and exclusively owned here.
    self.events = unsafe JetsamEventLedger(entries: events)  // Invariant: the event entries are composition-pinned storage, alive for the kernel lifetime and exclusively owned here.
  }
}

/// Exact evidence of one compressed-pool victim-shard evacuation pass,
/// copied into the pressure step's sendable report. Movement preserves every
/// compressed-page identity; these counts describe cost, progress and whether
/// capacity rather than the victim list stopped the bounded pass.
public struct KernelMemoryEvacuationReport: Equatable, Sendable {
  public let attempted: UInt32
  public let moved: UInt32
  public let failed: UInt32
  public let bytesMoved: UInt64
  public let exhaustedVictim: Bool
  public let targetExhausted: Bool

  init(_ report: CompressedShardEvacuationReport) {
    attempted = report.attempted
    moved = report.moved
    failed = report.failed
    bytesMoved = report.bytesMoved
    exhaustedVictim = report.exhaustedVictim
    targetExhausted = report.targetExhausted
  }
}

/// Exact evidence of one serialized free-memory sample taken for pressure
/// notification. The pressure service's two entry thresholds and its two
/// relief boundaries are reported independently because their ordering is a
/// machine-policy fact rather than a nesting guarantee: `relief` may make a
/// relief boundary lie on either side of the other entry threshold.
public struct KernelFreeMemoryObservation: Equatable, Sendable {
  /// Free ordinary memory in bytes at the serialized sample point.
  public let freeBytes: UInt64
  /// Whether the sample crossed the critical-entry boundary in either
  /// direction since the previous observation.
  public let crossedCritical: Bool
  /// Whether the sample crossed the warning-entry boundary in either
  /// direction since the previous observation.
  public let crossedWarning: Bool
  /// Whether the sample crossed the critical-pressure relief boundary in
  /// either direction since the previous observation.
  public let crossedCriticalRelief: Bool
  /// Whether the sample crossed the warning-pressure relief boundary in
  /// either direction since the previous observation.
  public let crossedWarningRelief: Bool

  public init(
    freeBytes: UInt64, crossedCritical: Bool, crossedWarning: Bool,
    crossedCriticalRelief: Bool, crossedWarningRelief: Bool
  ) {
    self.freeBytes = freeBytes
    self.crossedCritical = crossedCritical
    self.crossedWarning = crossedWarning
    self.crossedCriticalRelief = crossedCriticalRelief
    self.crossedWarningRelief = crossedWarningRelief
  }

  /// Whether the pressure thread was woken for this sample.
  public var crossedBoundary: Bool {
    crossedCritical || crossedWarning || crossedCriticalRelief || crossedWarningRelief
  }
}

/// What one step of the pressure thread did.
public struct KernelMemoryPressureStep: Equatable, Sendable {
  /// Process records looked at because they changed.
  public let settled: Int
  /// Processes terminated for exceeding the footprint limit (Tarwin section
  /// 13.10 rule 4).
  public let overLimit: Int
  public let pressure: MemoryPressureStepReport
  /// Whether this step opened one aging epoch — from the pass-count clock or
  /// one explicit notice — and advanced compressed-memory coldness before the
  /// reclaim rung (section 13.6 and decision RC-026).
  public let aged: Bool
  /// The bounded owner-aware recompression quantum taken in this step, if
  /// any. Aging starts that maintenance; a full prior quantum continues it
  /// without waiting for another aging epoch.
  public let compaction: BackgroundCompactionOutcome?
  /// Exact owner-aware conversion evidence of that compaction batch. The
  /// bounded executor can retire as many as 32 cold LZ4 owners in one aging
  /// maintenance step; this report preserves how many it attempted, converted
  /// and whether it stopped at a failure rather than compressing that scale
  /// evidence into the single summary outcome above.
  public let compactionReport: ObjectRecompressionBatchReport?
  /// Aging-epoch notices still waiting after this step.
  public let maintenancePending: Bool
  /// Whether the scan caused by lowering the footprint limit still has a
  /// process it can terminate. A scan blocked only by a full jetsam-event
  /// ledger is not pending work for the run loop: acknowledging an event
  /// wakes it again.
  public let footprintLimitScanPending: Bool

  /// Whether a full compaction quantum ended before the cold-owner index was
  /// exhausted. The pressure thread treats that as pending bounded maintenance:
  /// it handles changed processes and pressure first, then spends another
  /// fixed quantum rather than either spinning inside one memory-lock hold or
  /// abandoning cold LZ4 memory until another aging epoch.
  public let compactionWorkRemains: Bool
  /// The bounded victim-shard evacuation taken in this step, if any. Moving a
  /// compressed block preserves its identity, so object owners need no
  /// retargeting; the report is exact evidence of movement, failure and pool
  /// capacity rather than a success boolean.
  public let evacuation: KernelMemoryEvacuationReport?
  /// The byte shard being emptied by `evacuation`, or nil when no evacuation
  /// ran. A continuation keeps the same victim until it is empty or blocked.
  public let evacuationVictim: Int?
  /// Exact compressed-pool segment identity containing `evacuationVictim`.
  /// The shard number is not self-describing in a multi-segment pool.
  public let evacuationSegmentIdentity: UInt64?
  /// Whether a full victim-evacuation quantum ended with unattempted movable
  /// occupants still in the victim. Capacity-blocked or failed movement is not
  /// treated as immediately repeatable work.
  public let evacuationWorkRemains: Bool

  /// Exact evidence of this step's measured virt pressure-maintenance pass in
  /// a composition wiring `KernelMemoryReclaimOwnership`: aging, planning,
  /// per-rung production and continuation, in one pass whose serialized epoch
  /// the reclamation ladder and background maintenance shared. nil in the
  /// compatibility composition or when backing ownership was absent, in which
  /// case the legacy batch fields above carry the step's maintenance evidence.
  public let measuredPass: KernelMemoryMeasuredPassReport?

  /// Whether the thread has nothing to do until it is woken. A step that only
  /// aged or compacted rests; one that left aging epochs, compaction quanta or
  /// footprint-limit terminations pending does not.
  public var rests: Bool {
    pressure.rests && settled == 0 && !maintenancePending && !compactionWorkRemains
      && !evacuationWorkRemains && !footprintLimitScanPending
  }
}

/// The compressed-pool byte shard whose evacuation repays the most storage:
/// the non-empty shard with the lowest utilization, but only when that
/// utilization is at or below half. Every shard of one segment has the same
/// byte capacity, so greatest free bytes is exact lowest utilization and the
/// fixed shard geometry — never compressed-block or object history — is the
/// whole scan. Empty shards are already reclaimed storage, and a one-shard
/// pool has no evacuation target at all.
private func compressedPoolEvacuationVictim(
  pool: borrowing CompressedSegment
) -> Int? {
  if pool.hasEvacuationVictimIndex() { return pool.evacuationVictim() }
  // Compatibility form for pool instances built before victim-heap metadata
  // existed. Production pools carry that metadata and answer from the heap
  // root above; this scan remains bounded by fixed shard geometry.
  var shardCount = 0
  var victim = -1
  var victimFree = -1
  var shard = 0
  while let used = pool.shardUsedBytes(shard),
    let free = pool.shardFreeBytes(shard),
    let occupancy = pool.shardOccupancyCount(shard)
  {
    shardCount += 1
    let capacity = used + free
    if occupancy != 0, capacity != 0, used <= capacity / 2, free > victimFree {
      victim = shard
      victimFree = free
    }
    shard += 1
  }
  guard shardCount > 1 else { return nil }
  return victim >= 0 ? victim : nil
}

/// One segment's evacuation candidate with the free storage its evacuation
/// would repay. `compressedPoolEvacuationVictim` has already applied the
/// at-or-below-half utilization threshold inside that segment.
private func compressedPoolEvacuationCandidate(
  pool: borrowing CompressedSegment
) -> (shard: Int, free: UInt64)? {
  guard let shard = compressedPoolEvacuationVictim(pool: pool),
    let free = pool.shardFreeBytes(shard), free >= 0
  else { return nil }
  return (shard, UInt64(free))
}

/// Greatest-repayment evacuation victim across the fixed compressed-pool
/// population. Selection scans fixed segment records and each segment's fixed
/// shard geometry/heap metadata only. Ties keep wiring order, with the primary
/// first, so continuation and reporting are deterministic rather than a scan
/// of compressed-block history.
@safe
private func compressedPoolPopulationEvacuationVictim(
  primary: borrowing CompressedSegment,
  primaryIdentity: UInt64,
  population: CompressedPoolReferences?
) -> (segmentIdentity: UInt64, shard: Int)? {
  var best: (segmentIdentity: UInt64, shard: Int, free: UInt64)? = nil
  if let candidate = compressedPoolEvacuationCandidate(pool: primary) {
    best = (primaryIdentity, candidate.shard, candidate.free)
  }
  guard let population else {
    guard let best else { return nil }
    return (best.segmentIdentity, best.shard)
  }
  for index in population.indices {
    guard let reference = population.reference(index) else { continue }
    let segment = unsafe reference.segment  // Invariant: population wiring pins this segment for the composition lifetime.
    let identity = unsafe segment.pointee.identity  // Invariant: population wiring pins this segment for the composition lifetime.
    if identity == primaryIdentity { continue }
    guard let candidate = unsafe compressedPoolEvacuationCandidate(pool: segment.pointee)
    else { continue }
    if let current = best {
      if candidate.free > current.free {
        best = (identity, candidate.shard, candidate.free)
      }
    } else {
      best = (identity, candidate.shard, candidate.free)
    }
  }
  guard let best else { return nil }
  return (best.segmentIdentity, best.shard)
}

/// The exact composition segment that issued `identity`. Missing identity is
/// invariant failure evidence: maintenance never substitutes another segment
/// because compressed-page ownership is part of the backing identity.
@safe
private func compressedPoolSegment(
  forIdentity identity: UInt64,
  primary: UnsafeMutablePointer<CompressedSegment>,
  population: CompressedPoolReferences?
) -> UnsafeMutablePointer<CompressedSegment>? {
  if unsafe primary.pointee.identity == identity { return unsafe primary }  // Invariant: the composition pins the primary segment for its lifetime.
  return unsafe population?.pool(forIdentity: identity)
}

/// The kernel's memory-pressure thread over `KernelMemorySpace` (Tarwin
/// sections 13.10 and 14.5; decision MM-224): the processes jetsam chooses
/// among, the footprint limit, the pressure levels processes are told, the
/// reclamation steps and the allocations that wait for them.
///
/// Processes. The task layer admits each process with its jetsam band and
/// states band and footprint changes as they happen, from any context: a
/// change is a store under a spin lock and a link into a chain. The pressure
/// thread applies the chain to the victim index at the start of each step,
/// so the index has one writer and a change costs its caller nothing that
/// grows with the number of processes.
///
/// The thread. `run` is its body. A step holds the thread's turn (a sleeping
/// mutex): it applies the changed records, terminates a process found over
/// the footprint limit, then runs one `MemoryPressureService.step`. The
/// readers of jetsam events take the same turn.
///
/// Waiting. The thread sleeps on a wake count that every `kick` advances; a
/// kick that arrives during a step is seen when the step ends. Allocations
/// wait on a count that every answer advances.
///
/// Threshold observation. `sampleFreeMemory` is the exact memory-owner edge
/// at which free-memory samples are compared: Memory calls and waiting fault
/// entries sample it around their backing mutations, composition timers may
/// sample it directly for a reading period, and each pressure step closes by
/// synchronizing the baseline with memory the step itself read or reclaimed.
/// The comparison is therefore never a pair of racy allocation-path snapshots
/// and a persistent crossing cannot be hidden behind pressure-thread
/// reclamation.
///
/// Storage is the caller's, pinned for the life of the kernel; the value
/// itself is pinned and reached through a pointer. Nothing here allocates.
@safe
public struct KernelMemoryPressure<Lock: KernelSleepLockBackend>: ~Copyable, @unchecked Sendable {
  let memory: UnsafeMutablePointer<KernelMemorySpace<Lock>>
  let state: UnsafeMutablePointer<KernelMemoryPressureState>
  /// The object space's immutable page size, captured before this pressure
  /// value is published. Aging needs it on every legacy-clock pass and must
  /// not take the memory lock merely to reread immutable geometry.
  let memoryPageSize: UInt64
  let device: SwapDeviceClass
  let compressionColdThreshold: UInt8
  let recompressionColdThreshold: UInt8
  let swapColdThreshold: UInt8
  /// Reclaim watermarks, in free pages, for the pressure-pass aging cadence.
  /// nil is the compatibility manual-clock form: only `kickAgingEpoch` opens
  /// an epoch. Production composition passes the same machine watermarks it
  /// uses for reclaim planning so increasing pressure accelerates aging
  /// exactly as RC-026 requires.
  let agingWatermarks: ReclaimWatermarks?
  /// The pinned ownership of the measured virt pressure-maintenance pass, or
  /// nil in the compatibility composition whose reclamation is the legacy
  /// one-mechanism `reclaimStep` and whose aging and maintenance are the
  /// hand-rolled quanta below. Production composition wires this together
  /// with `agingWatermarks`: the pass then owns aging, the ordered ladder
  /// and background maintenance in one serialized epoch, and the legacy
  /// aging and maintenance blocks of the step never run beside it.
  let reclaimOwnership: UnsafePointer<KernelMemoryReclaimOwnership>?

  private let backend: Lock
  private let turn: KCore.KernelMutex<Lock>
  private let gate = KernelSpinLock()
  private let records: MemorySlab<PressureProcessRecord>
  private let freeHead = Atomic<Int>(-1)
  private let changedHead = Atomic<Int>(-1)
  private let admitted = Atomic<Int>(0)
  private let limit = Atomic<UInt64>(.max)
  /// Counts footprint-limit decreases. The pressure thread compares it with
  /// the scan it last completed, so one policy publication can never be lost
  /// against the scan's completion store.
  private let footprintLimitScans = KernelAtomicUInt64(0)
  private let footprintLimitScansDone = KernelAtomicUInt64(0)
  private let wakes = KernelAtomicUInt64(0)
  private let answers = KernelAtomicUInt64(0)
  /// Aging-epoch notices not yet consumed. The composition's timer adds one;
  /// the pressure thread consumes at most one in a step.
  private let agingEpochs = KernelAtomicUInt64(0)

  /// `memory` and `state` are pinned and outlive this value; `state` and
  /// `records` are reached through nothing else. `state` was made with one
  /// victim slot for each of `records`. `device` and the three coldness
  /// thresholds are what reclamation and aging maintenance are given: cold
  /// resident pages compress, only coldest LZ4 blocks recompress, and only
  /// coldest compressed blocks swap. nil when `records` is empty.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init?(
    memory: UnsafeMutablePointer<KernelMemorySpace<Lock>>,
    state: UnsafeMutablePointer<KernelMemoryPressureState>,
    records: UnsafeMutableBufferPointer<PressureProcessRecord>,
    device: SwapDeviceClass, compressionColdThreshold: UInt8,
    recompressionColdThreshold: UInt8, swapColdThreshold: UInt8, backend: Lock,
    agingWatermarks: ReclaimWatermarks? = nil,
    reclaimOwnership: UnsafePointer<KernelMemoryReclaimOwnership>? = nil
  ) {
    guard let slab = unsafe MemorySlab(records) else { return nil }
    unsafe self.memory = memory
    unsafe self.state = state
    // The memory space is pinned but not yet published through this pressure
    // value, so its immutable object-space geometry can be captured once here
    // without competing with memory-owner mutation.
    memoryPageSize = unsafe UInt64(memory.pointee.memory.objects.pageSize)
    self.device = device
    self.compressionColdThreshold = compressionColdThreshold
    self.recompressionColdThreshold = recompressionColdThreshold
    self.swapColdThreshold = swapColdThreshold
    self.agingWatermarks = agingWatermarks
    unsafe self.reclaimOwnership = reclaimOwnership
    self.backend = backend
    turn = KCore.KernelMutex(backend: backend)
    self.records = slab
    for index in 0..<slab.count {
      var record = PressureProcessRecord()
      record.next = index + 1 < slab.count ? index + 1 : -1
      slab.initialize(index, to: record)
    }
    freeHead.store(0, ordering: .relaxed)
  }

  /// Compatibility form for compositions written before the coldness classes
  /// were separate: one boundary is applied to every mechanism. New kernel
  /// composition uses the `ColdnessThresholds` form below so compressed
  /// memory is neither recompressed nor swapped at merely compression-cold
  /// ages.
  // Invariant: as for the exact-threshold initializer above.
  @_semantics("tarwin.context.any")
  public init?(
    memory: UnsafeMutablePointer<KernelMemorySpace<Lock>>,
    state: UnsafeMutablePointer<KernelMemoryPressureState>,
    records: UnsafeMutableBufferPointer<PressureProcessRecord>,
    device: SwapDeviceClass, coldThreshold: UInt8, backend: Lock
  ) {
    unsafe self.init(
      memory: memory, state: state, records: records, device: device,
      compressionColdThreshold: coldThreshold, recompressionColdThreshold: coldThreshold,
      swapColdThreshold: coldThreshold, backend: backend)
  }

  /// The pressure thread's production coldness, aging and measured-pass
  /// policy: `cold` gates resident compression, `coldest` gates both zstd
  /// recompression and swap, `agingWatermarks` is the free-page watermark
  /// triple of the machine's reclaim ladder, and `reclaimOwnership` is the
  /// pinned virt-pass ownership of `KernelMemoryReclaimOwnership`. Requiring
  /// the watermarks and ownership together in this production form makes the
  /// measured pass part of composition rather than an optional integration
  /// that can be forgotten while the compatibility mechanism step silently
  /// remains in use.
  // Invariant: as for the exact-threshold initializer above; additionally
  // `reclaimOwnership` is pinned for the life of the kernel and names storage
  // reached only inside the memory owner's serialization.
  @_semantics("tarwin.context.any")
  public init?(
    memory: UnsafeMutablePointer<KernelMemorySpace<Lock>>,
    state: UnsafeMutablePointer<KernelMemoryPressureState>,
    records: UnsafeMutableBufferPointer<PressureProcessRecord>,
    device: SwapDeviceClass, coldness: ColdnessThresholds, backend: Lock,
    agingWatermarks: ReclaimWatermarks,
    reclaimOwnership: UnsafePointer<KernelMemoryReclaimOwnership>
  ) {
    unsafe self.init(
      memory: memory, state: state, records: records, device: device,
      compressionColdThreshold: coldness.cold, recompressionColdThreshold: coldness.coldest,
      swapColdThreshold: coldness.coldest, backend: backend, agingWatermarks: agingWatermarks,
      reclaimOwnership: reclaimOwnership)
  }

  /// Processes admitted and not yet retired.
  public var processCount: Int { admitted.load(ordering: .relaxed) }

  // MARK: Processes

  /// Link a record into the chain the pressure thread applies. Under the
  /// gate.
  @_semantics("tarwin.context.any")
  private func noteChanged(_ slot: Int) {
    guard !records[slot].changed else { return }
    records[slot].changed = true
    records[slot].next = changedHead.load(ordering: .relaxed)
    changedHead.store(slot, ordering: .releasing)
  }

  @_semantics("tarwin.context.any")
  private func isLive(_ token: PressureProcessToken) -> Bool {
    UInt(bitPattern: token.slot) < UInt(bitPattern: records.count)
      && records[token.slot].state == PressureProcessRecord.live
      && records[token.slot].generation == token.generation
  }

  /// A process exists: `koid` is its kernel object identifier, `band` its
  /// jetsam band (0 cached … 5 foreground, 6 system-critical, which is
  /// never a victim) and `bytes` its footprint. nil when every record is
  /// in use or `koid` is zero. The process is a candidate from the pressure
  /// thread's next step.
  @_semantics("tarwin.context.any")
  public func admit(koid: UInt64, band: UInt8, bytes: UInt64) -> PressureProcessToken? {
    guard koid != 0, band <= 6 else { return nil }
    gate.lock()
    let slot = freeHead.load(ordering: .relaxed)
    guard slot != -1 else {
      gate.unlock()
      // Records of processes that have ended come back when the thread
      // next runs.
      kick()
      return nil
    }
    freeHead.store(records[slot].next, ordering: .relaxed)
    records[slot].state = PressureProcessRecord.live
    records[slot].koid = koid
    records[slot].band = band
    records[slot].bytes = bytes
    records[slot].next = -1
    let token = PressureProcessToken(slot: slot, generation: records[slot].generation)
    noteChanged(slot)
    gate.unlock()
    admitted.wrappingAdd(1, ordering: .relaxed)
    if exceedsFootprint(band, bytes: bytes, limit: limit.load(ordering: .relaxed)) { kick() }
    return token
  }

  /// The process's jetsam band is now `band`. false when the token names no
  /// admitted process or the band does not exist.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func setBand(_ token: PressureProcessToken, to band: UInt8) -> Bool {
    guard band <= 6 else { return false }
    gate.lock()
    guard isLive(token) else {
      gate.unlock()
      return false
    }
    let bytes = records[token.slot].bytes
    if records[token.slot].band != band {
      records[token.slot].band = band
      noteChanged(token.slot)
    }
    gate.unlock()
    if exceedsFootprint(band, bytes: bytes, limit: limit.load(ordering: .relaxed)) { kick() }
    return true
  }

  /// The process's footprint (Tarwin section 13.13, every term) is now
  /// `bytes`. The pressure thread is woken only when that is over the
  /// limit. false when the token names no admitted process.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func setFootprint(_ token: PressureProcessToken, to bytes: UInt64) -> Bool {
    gate.lock()
    guard isLive(token) else {
      gate.unlock()
      return false
    }
    let band = records[token.slot].band
    if records[token.slot].bytes != bytes {
      records[token.slot].bytes = bytes
      noteChanged(token.slot)
    }
    gate.unlock()
    if exceedsFootprint(band, bytes: bytes, limit: limit.load(ordering: .relaxed)) { kick() }
    return true
  }

  /// The process has ended, for whatever reason. Its record is free again
  /// once the pressure thread has taken it out of the victim index. false
  /// when the token names no admitted process.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func retire(_ token: PressureProcessToken) -> Bool {
    gate.lock()
    guard isLive(token) else {
      gate.unlock()
      return false
    }
    records[token.slot].state = PressureProcessRecord.retired
    noteChanged(token.slot)
    gate.unlock()
    admitted.wrappingSubtract(1, ordering: .relaxed)
    kick()
    return true
  }

  /// What the pressure thread was last told of the process: nil when the
  /// token names no admitted process.
  @_semantics("tarwin.context.any")
  public func stated(_ token: PressureProcessToken) -> PressureCandidate? {
    gate.lock()
    defer { gate.unlock() }
    guard isLive(token) else { return nil }
    return PressureCandidate(
      koid: records[token.slot].koid, band: records[token.slot].band,
      bytes: records[token.slot].bytes)
  }

  // MARK: The footprint limit

  /// The footprint limit of this device class (Tarwin section 13.10 rule
  /// 4), which system policy sets; `UInt64.max` is no limit. Lowering the
  /// limit wakes one bounded scan of the victim-order trees, so a process
  /// already over the new limit is terminated even when its footprint never
  /// changes again.
  @_semantics("tarwin.context.any")
  public func setFootprintLimit(_ bytes: UInt64) {
    while true {
      let old = limit.load(ordering: .relaxed)
      guard old != bytes else { return }
      let exchanged = limit.compareExchange(
        expected: old, desired: bytes, ordering: .sequentiallyConsistent)
      guard exchanged.exchanged else { continue }
      guard bytes < old else { return }
      _ = footprintLimitScans.wrappingAddSeqCst(1)
      kick()
      return
    }
  }

  public var footprintLimit: UInt64 { limit.load(ordering: .relaxed) }

  // MARK: Waking

  /// Wake the pressure thread: free memory crossed a threshold, or the
  /// period for a new reading elapsed. Callable from any context.
  // Invariant: The address is that of this value's own word; the value is
  // pinned (the type's contract), and the backend uses the address as a
  // wait-queue key.
  @_semantics("tarwin.context.any")
  public func kick() {
    _ = wakes.wrappingAddSeqCst(1)
    _ = unsafe backend.wake(wordAddress: wakes.waitQueueAddress, count: UInt32.max)
  }

  /// Sample free ordinary memory at one serialized memory-owner point and
  /// wake the pressure thread if the sample crossed any pressure boundary
  /// since the previous sample. This is the composition edge for MM-224's
  /// threshold notice: memory-mutating operations call it after a bounded
  /// batch of mutations (or inside the memory lock, where `serialized`
  /// re-enters), and the composition's reading-period timer calls the same
  /// edge when it fires. One call therefore carries both the exact current
  /// reading and the crossing evidence rather than requiring the composition
  /// to duplicate the service's warning/critical/relief arithmetic.
  ///
  /// The comparison is of the memory owner's serialized states, not of two
  /// racy lockless reads. Because the memory lock serializes every sample and
  /// every mutation the sample describes, concurrent callers cannot invert
  /// the previous/current pair. A transitory crossing that both begins and
  /// ends between two samples is not reported: at every serialized sample
  /// point the pressure state is exactly the current one, and there is no
  /// live allocation waiting on the intermediate value. A persistent crossing
  /// cannot be missed, because the previous sample is updated only inside
  /// this same serialization.
  ///
  /// The first sample is compared against the empty observation `.max`, so
  /// composing memory that is already below a boundary when observation is
  /// installed wakes the pressure thread rather than leaving pressure
  /// unnoticed until it changes again. The result is nil when the calling
  /// context cannot take the memory lock; no sample is consumed then.
  // Invariant: `memory` and `state` are the pinned objects the initializer
  // was promised. The sample word is accessed only under the memory lock by
  // this method, while the pressure thread never reads it.
  @_semantics("tarwin.context.sleepable")
  public func sampleFreeMemory() -> KernelFreeMemoryObservation? {
    unsafe memory.pointee.serialized {
      let pages = unsafe UInt64(memory.pointee.memory.objects.freeOrdinaryPages())  // Invariant: memory is the pinned memory space, alive for the kernel lifetime; the access is of its live state under the memory lock.
      let product = pages.multipliedReportingOverflow(by: memoryPageSize)
      let free = product.overflow ? UInt64.max : product.partialValue
      let previous = unsafe state.pointee.freeMemoryObserved  // Invariant: state is the pinned pressure state, alive for the kernel lifetime; this word is accessed only under the memory lock as documented.
      let thresholds = unsafe state.pointee.service.thresholds  // Invariant: as above; thresholds are immutable service configuration.
      let criticalRelief = thresholds.critical + thresholds.relief
      let warningRelief = thresholds.warning + thresholds.relief
      let observation = KernelFreeMemoryObservation(
        freeBytes: free,
        crossedCritical: (previous <= thresholds.critical) != (free <= thresholds.critical),
        crossedWarning: (previous <= thresholds.warning) != (free <= thresholds.warning),
        crossedCriticalRelief: (previous <= criticalRelief) != (free <= criticalRelief),
        crossedWarningRelief: (previous <= warningRelief) != (free <= warningRelief))
      unsafe state.pointee.freeMemoryObserved = free  // Invariant: as for the read above; publication follows the crossing comparison in the same serialized edge.
      if observation.crossedBoundary { kick() }
      return observation
    }
  }

  /// Wake the pressure thread for one additional compressed-memory aging
  /// epoch. Production compositions normally publish `agingWatermarks` and let
  /// the pressure-pass clock open epochs; this entry remains the manual or
  /// event-driven form. Notices are never coalesced with one another; when one
  /// arrives in the same pass as a clock epoch it names that epoch rather than
  /// queueing forever behind a critical clock. Other threshold, reclamation
  /// and process notices use `kick` and do not age memory merely because they
  /// happened. Callable from any context.
  // Invariant: The addresses are those of this value's own words; the value
  // is pinned (the type's contract), and the backend uses them as wait-queue
  // keys.
  @_semantics("tarwin.context.any")
  public func kickAgingEpoch() {
    _ = agingEpochs.wrappingAddSeqCst(1)
    kick()
  }

  // MARK: Waiting allocations (section 14.5)

  /// Taken before an allocation attempt (`ReclamationTickets.mark`).
  // Invariant: `state` is the pinned state the initializer was promised;
  // the gate makes the access to its tickets exclusive.
  @_semantics("tarwin.context.any")
  public func reclamationMark() -> UInt64 {
    gate.lock()
    defer { gate.unlock() }
    return unsafe state.pointee.tickets.mark()
  }

  /// A failed attempt asks for reclamation and wakes the pressure thread.
  // Invariant: As for `reclamationMark`.
  @_semantics("tarwin.context.any")
  public func requestReclamation(since mark: UInt64) -> ReclamationTicket {
    gate.lock()
    let ticket = unsafe state.pointee.tickets.request(since: mark)
    gate.unlock()
    kick()
    return ticket
  }

  /// Block the calling thread until the ticket has an outcome.
  // Invariant: As for `reclamationMark`; the wait word is this pinned
  // value's own.
  @_semantics("tarwin.context.sleepable")
  public func waitForReclamation<Host: MemoryPressureHost>(
    _ ticket: ReclamationTicket, host: Host
  ) -> ReclamationWaitOutcome {
    while true {
      // Read before the outcome: an answer given after this read changes
      // the word, so the wait below does not sleep through it.
      let seen = answers.loadSeqCst()
      gate.lock()
      let outcome = unsafe state.pointee.tickets.outcome(ticket)
      gate.unlock()
      if let outcome { return outcome }
      if host.reclamationWaitInterrupted() { return .interrupted }
      _ = unsafe backend.wait64(wordAddress: answers.waitQueueAddress, expected: seen)
    }
  }

  // Invariant: As for `reclamationMark`.
  @_semantics("tarwin.context.any")
  fileprivate func reclamationRequests() -> UInt64 {
    gate.lock()
    defer { gate.unlock() }
    return unsafe state.pointee.tickets.requested
  }

  // Invariant: As for `reclamationMark`; the wake word is this pinned
  // value's own.
  @_semantics("tarwin.context.any")
  fileprivate func answerReclamation(through: UInt64, freed: Bool) {
    gate.lock()
    let changed = unsafe state.pointee.tickets.answer(through: through, freed: freed)
    gate.unlock()
    guard changed else { return }
    _ = answers.wrappingAddSeqCst(1)
    _ = unsafe backend.wake(wordAddress: answers.waitQueueAddress, count: UInt32.max)
  }

  // MARK: Jetsam events

  /// The jetsam event with this serial, while its reader has not
  /// acknowledged it. nil also when the caller is not a thread that may
  /// sleep.
  // Invariant: `state` is the pinned state the initializer was promised;
  // the turn makes the access to its ledger exclusive.
  @_semantics("tarwin.context.sleepable")
  public func jetsamEvent(_ serial: UInt64) -> JetsamEvent? {
    guard turn.lock() else { return nil }
    defer { turn.unlock() }
    return unsafe state.pointee.events.event(serial)
  }

  /// The oldest event not yet acknowledged, where the reader resumes.
  // Invariant: As for `jetsamEvent`.
  @_semantics("tarwin.context.sleepable")
  public func oldestJetsamSerial() -> UInt64? {
    guard turn.lock() else { return nil }
    defer { turn.unlock() }
    return unsafe state.pointee.events.oldestSerial()
  }

  /// The reader has taken every event up to and including `serial`. Returns
  /// the number released; a termination that waited for room in the ledger
  /// proceeds.
  // Invariant: As for `jetsamEvent`.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public func acknowledgeJetsam(through serial: UInt64) -> Int {
    guard turn.lock() else { return 0 }
    let released = unsafe state.pointee.events.acknowledge(through: serial)
    turn.unlock()
    if released > 0 { kick() }
    return released
  }

  // MARK: The thread

  // Invariant: `state` is the pinned state the initializer was promised,
  // under the turn.
  @_semantics("tarwin.context.any")
  private func unlinkLimit(_ slot: Int) {
    guard records[slot].limitQueued else { return }
    let previous = records[slot].limitPrevious
    let next = records[slot].limitNext
    if previous == -1 { unsafe state.pointee.limitHead = next } else { records[previous].limitNext = next }
    if next != -1 { records[next].limitPrevious = previous }
    records[slot].limitQueued = false
    records[slot].limitPrevious = -1
    records[slot].limitNext = -1
  }

  // Invariant: As for `unlinkLimit`.
  @_semantics("tarwin.context.any")
  private func linkLimit(_ slot: Int) {
    let head = unsafe state.pointee.limitHead
    records[slot].limitQueued = true
    records[slot].limitPrevious = -1
    records[slot].limitNext = head
    if head != -1 { records[head].limitPrevious = slot }
    unsafe state.pointee.limitHead = slot
  }

  /// The largest process in the first band that has any member over the
  /// current footprint limit. Because each band tree is footprint ordered,
  /// inspecting its rightmost member proves the whole band without scanning
  /// the process population. Under the turn.
  // Invariant: `state` is the pinned state the initializer was promised,
  // under the turn.
  @_semantics("tarwin.context.any")
  private func footprintLimitVictim() -> (candidate: PressureCandidate, limit: UInt64)? {
    let current = limit.load(ordering: .sequentiallyConsistent)
    guard current != .max else { return nil }
    var band: UInt8 = 0
    while band < 6 {
      if let candidate = unsafe state.pointee.victims.largest(in: band),
        exceedsFootprint(candidate.band, bytes: candidate.bytes, limit: current)
      {
        return (candidate, current)
      }
      band += 1
    }
    return nil
  }

  /// Enforce at most one termination discovered because the footprint limit
  /// was lowered. Returns whether more scan work can make progress now. The
  /// scan generation is completed only when no victim-index member is over
  /// the current limit; a full event ledger leaves it unfinished for the
  /// acknowledgement kick rather than spinning the pressure thread.
  // Invariant: `state` is the pinned state the initializer was promised,
  // under the turn.
  @_semantics("tarwin.context.sleepable")
  private func enforceLoweredFootprintLimit<Host: MemoryPressureHost>(
    host: Host
  ) -> (terminated: Int, pending: Bool) {
    let generation = footprintLimitScans.loadSeqCst()
    guard generation != footprintLimitScansDone.loadSeqCst() else { return (0, false) }
    var terminated = 0
    if let found = footprintLimitVictim(),
      unsafe state.pointee.events.canRecord(
        koid: found.candidate.koid, band: found.candidate.band),
      let victim = unsafe state.pointee.victims.removeLargest(in: found.candidate.band)
    {
      // The limit is the one that classified the victim. A concurrent policy
      // publication is ordered after this scan step; reloading it here could
      // otherwise consume victim-index membership without terminating.
      let outcome = unsafe enforceFootprintLimit(
        victim, limit: found.limit, events: &state.pointee.events
      ) { process in host.terminateForMemory(process.koid, reason: .footprintLimit) }
      if case .terminated = outcome { terminated = 1 }
    }
    guard let next = footprintLimitVictim() else {
      footprintLimitScansDone.storeSeqCst(generation)
      return (terminated, false)
    }
    return (
      terminated,
      unsafe state.pointee.events.canRecord(koid: next.candidate.koid, band: next.candidate.band)
    )
  }

  /// Bring the victim index to what one record now says and enforce the
  /// footprint limit on it. Returns whether the process was terminated for
  /// its footprint. Under the turn.
  // Invariant: `state` is the pinned state the initializer was promised,
  // under the turn; a record's thread-owned fields are read and written
  // only here.
  @_semantics("tarwin.context.sleepable")
  private func settle<Host: MemoryPressureHost>(_ slot: Int, host: Host) -> Bool {
    gate.lock()
    let recordState = records[slot].state
    let candidate = PressureCandidate(
      koid: records[slot].koid, band: records[slot].band, bytes: records[slot].bytes)
    gate.unlock()
    unlinkLimit(slot)

    if recordState == PressureProcessRecord.retired {
      if let token = records[slot].victim { unsafe state.pointee.victims.remove(token) }
      records[slot].victim = nil
      records[slot].ended = false
      gate.lock()
      // A record changed while it was being retired cannot exist: `retire`
      // is the last thing its token does.
      records[slot].state = PressureProcessRecord.free
      records[slot].generation &+= 1
      records[slot].changed = false
      records[slot].next = freeHead.load(ordering: .relaxed)
      freeHead.store(slot, ordering: .relaxed)
      gate.unlock()
      return false
    }
    guard recordState == PressureProcessRecord.live, !records[slot].ended else { return false }

    if candidate.band < 6 {
      if let token = records[slot].victim {
        if unsafe !state.pointee.victims.update(token, band: candidate.band, bytes: candidate.bytes) {
          // Only jetsam takes a process out of the index behind its
          // record: the process was chosen as a victim.
          records[slot].victim = nil
          records[slot].ended = true
          return false
        }
      } else {
        records[slot].victim = unsafe state.pointee.victims.insert(
          koid: candidate.koid, band: candidate.band, bytes: candidate.bytes)
      }
    } else if let token = records[slot].victim {
      unsafe state.pointee.victims.remove(token)
      records[slot].victim = nil
    }

    let outcome = unsafe enforceFootprintLimit(
      candidate, limit: limit.load(ordering: .relaxed), events: &state.pointee.events
    ) { victim in host.terminateForMemory(victim.koid, reason: .footprintLimit) }
    switch outcome {
    case .withinLimit:
      return false
    case .terminated, .terminationDidNotApply:
      if let token = records[slot].victim { unsafe state.pointee.victims.remove(token) }
      records[slot].victim = nil
      records[slot].ended = true
      if case .terminated = outcome { return true }
      return false
    case .eventRecordingFailed:
      // Section 13.10 rule 4 requires the event, so the termination waits
      // for the reader to make room (`acknowledgeJetsam`).
      linkLimit(slot)
      return false
    }
  }

  /// One iteration of the pressure thread: apply the processes that
  /// changed, terminate those over the footprint limit, then signal,
  /// reclaim once or jetsam once, and answer the allocations that were
  /// waiting. nil when the caller is not a thread that may sleep.
  ///
  /// The work besides signalling is the records that changed since the last
  /// step plus the fixed six band tree spines of a footprint-limit scan; it
  /// is never proportional to accumulated process history.
  // Invariant: `state` is the pinned state the initializer was promised,
  // under the turn; its service, index and ledger are separate fields, so
  // the three accesses the service's step is given do not overlap.
  @_semantics("tarwin.context.sleepable")
  public func step<Host: MemoryPressureHost>(host: Host) -> KernelMemoryPressureStep?
  where Host.MemoryLock == Lock {
    guard turn.lock() else { return nil }
    defer { turn.unlock() }
    var settled = 0
    var overLimit = 0

    // Terminations that waited for room in the event ledger.
    while true {
      let slot = unsafe state.pointee.limitHead
      guard slot != -1 else { break }
      gate.lock()
      let koid = records[slot].koid
      let band = records[slot].band
      let waits = records[slot].state == PressureProcessRecord.live && !records[slot].changed
      gate.unlock()
      guard waits, band < 6 else {
        // The record changed (it is on the changed chain, which settles
        // it below) or its process left the victims: it waits no longer.
        unlinkLimit(slot)
        continue
      }
      guard unsafe state.pointee.events.canRecord(koid: koid, band: band) else { break }
      settled += 1
      if settle(slot, host: host) { overLimit += 1 }
    }

    // The records that changed, detached at once: one changed again while
    // the chain is walked joins the next step's chain.
    gate.lock()
    var slot = changedHead.load(ordering: .relaxed)
    changedHead.store(-1, ordering: .relaxed)
    gate.unlock()
    while slot != -1 {
      gate.lock()
      let next = records[slot].next
      records[slot].changed = false
      records[slot].next = -1
      gate.unlock()
      settled += 1
      if settle(slot, host: host) { overLimit += 1 }
      slot = next
    }

    let loweredLimit = enforceLoweredFootprintLimit(host: host)
    overLimit += loweredLimit.terminated

    // A composition with wired virt pass ownership runs the measured
    // pressure-maintenance pass as this step's memory work: pass-count aging,
    // the ordered reclamation ladder and the shared-epoch maintenance quantum
    // in one serialized composition, before the service reads free memory and
    // asks its reclaim port. The legacy aging clock and hand-rolled
    // maintenance below then never run beside it: `takeEpoch` stays false and
    // the continuation state the legacy quanta consume is never published.
    let wiredOwnership = unsafe reclaimOwnership
    let wiredPass = unsafe wiredOwnership != nil && agingWatermarks != nil
    var measuredSummary: KernelMemoryMeasuredPassReport? = nil
    if wiredPass, let ownership = unsafe wiredOwnership, let watermarks = agingWatermarks,
      let thresholds = ColdnessThresholds(cold: compressionColdThreshold, coldest: swapColdThreshold)
    {
      // Access evidence is collected by the pass itself inside the memory
      // serialization, after its clock and live free-page count prove that
      // an aging epoch is opening. Between epochs no scan runs; at an epoch
      // a collection refusal blocks mutation, and that refusal is never
      // reclamation exhaustion, so jetsam cannot escalate on a collection
      // failure.
      if let pass = unsafe memory.pointee.virtPressureMaintenancePass(
        ownership: ownership.pointee, watermarks: watermarks,
        swapEnabled: swapAllowed(device), thresholds: thresholds,
        collectAgingEvidence: { host.collectMemoryAccesses() },
        translations: host.translations,
        invalidateDevice: { device, pasid, base, size in
          host.invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
        }
      ) {
        let outcome = pass.reclaim.outcome
        let stateRecompressionContinuation = unsafe ownership.pointee.state.pointee
          .recompressionContinuationPending
        let stateEvacuationContinuation = unsafe ownership.pointee.state.pointee
          .evacuationContinuationPending
        let summary = KernelMemoryMeasuredPassReport(
          ranAgingEpoch: pass.reclaim.ranAgingEpoch, goal: pass.reclaim.plan.goal,
          purged: outcome.purged, evicted: outcome.evicted,
          compressed: outcome.compressed, swapped: outcome.swapped,
          freePagesAfter: pass.reclaim.freePagesAfter,
          recompressionContinuationPending: pass.recompression?.continuationPending
            ?? stateRecompressionContinuation,
          evacuationContinuationPending: stateEvacuationContinuation)
        measuredSummary = summary
        let mechanism: ReclaimMechanism?
        if let productive = summary.firstProductiveMechanism {
          mechanism = productive
        } else {
          // Nothing was produced. Whether that is exhaustion or merely
          // blocked memory is the exact candidate evidence of the same
          // serialization (decision RC-013): a rung that still has
          // candidates is retried by reporting it, never escalated past,
          // while only a machine with no candidacy at all is exhausted.
          mechanism = unsafe memory.pointee.serialized {
            let availability = unsafe virtReclaimAvailability(
              space: memory.pointee.memory.objects,
              directory: ownership.pointee.directory.pointee,
              thresholds: thresholds, swapEnabled: swapAllowed(device))
            if availability.purgeVolatile.candidates != 0 { return .purgeVolatile }
            if availability.evictCleanFile.candidates != 0 { return .evictCleanFile }
            if availability.compressAnonymous.candidates != 0 { return .compress }
            if swapAllowed(device), availability.swapCompressed.candidates != 0 { return .swap }
            return .exhausted
          } ?? nil
        }
        unsafe state.pointee.measuredPass = summary
        unsafe state.pointee.measuredMechanism = mechanism
        // Compression, purge and swap inside the pass changed the footprint
        // of every process mapping the pages. Pool accounting itself was
        // republished before the pass released the memory-owner serialization.
        unsafe memory.pointee.takeFootprintChanges { slot, map, bytes in
          host.memoryFootprintChanged(slot: slot, addressSpace: map, bytes: bytes)
        }
      } else {
        unsafe state.pointee.measuredPass = nil
        unsafe state.pointee.measuredMechanism = nil
      }
    }

    // RC-026's aging clock counts pressure-thread passes, not wall-clock
    // timer events. Advance it before the availability snapshot and reclaim
    // so the epoch's cooling is visible to compression candidacy in this very
    // pass. The first pass opens an epoch; thereafter critical memory ages on
    // every pass, warning memory every second pass and relaxed memory every
    // fourth pass. A compatibility composition without watermarks keeps the
    // purely manual `kickAgingEpoch` clock. In the wired composition the
    // pass's own clock is the only aging owner and this clock never advances.
    var automaticEpoch = false
    if !wiredPass, let agingWatermarks {
      let freePages = memoryPageSize == 0 ? 0 : freeMemory() / memoryPageSize
      automaticEpoch = unsafe state.pointee.agingClock.advance(
        freePages: freePages, watermarks: agingWatermarks)
    }

    // Consume at most one explicit notice in a pass. If the clock already
    // opened this pass's epoch the notice names that same epoch; otherwise it
    // opens one itself. This cannot starve behind a permanent critical clock,
    // while notices remain distinct from one another.
    var consumedNotice = false
    while !consumedNotice {
      let pending = agingEpochs.loadSeqCst()
      guard pending != 0 else { break }
      consumedNotice = agingEpochs.compareExchangeSeqCst(expected: pending, desired: pending - 1).exchanged
    }
    // In the wired composition the pass clock is the only aging owner: an
    // explicit notice is consumed so the counter cannot accumulate, but it
    // cannot inject an epoch beside the pass.
    let takeEpoch = !wiredPass && (automaticEpoch || consumedNotice)

    // Aging itself is also before reclaim. Cooling only in post-pass
    // maintenance would make the compression rung read stale hot ages and
    // could send a just-compressed block into background maintenance in the
    // same pass. Access-evidence collection is deliberately inside the same
    // memory-owner serialization as the halving: a failed collection skips
    // the epoch rather than aging blind. The wired pass already aged inside
    // its own serialized epoch when its clock opened one.
    var aged = measuredSummary?.ranAgingEpoch ?? false
    if takeEpoch {
      aged = unsafe memory.pointee.serialized {
        guard host.collectMemoryAccesses() else { return false }
        return unsafe memory.pointee.memory.ageMemoryColdness()
      } ?? false
    }

    var machine = PressureStepMachine(pressure: self, host: host)
    let report = unsafe state.pointee.service.step(
      machine: &machine, victims: &state.pointee.victims, events: &state.pointee.events)
    if overLimit > 0 && !report.freed {
      // The memory of a process terminated for its footprint is free:
      // waiting allocations try again.
      answerReclamation(through: 0, freed: true)
    }

    var compaction: BackgroundCompactionOutcome? = nil
    var compactionReport: ObjectRecompressionBatchReport? = nil
    var compactionWorkRemains = false
    var evacuation: KernelMemoryEvacuationReport? = nil
    var evacuationVictim: Int? = nil
    var evacuationSegmentIdentity: UInt64? = nil
    var evacuationWorkRemains = false
    let continueCompaction = unsafe state.pointee.compactionWorkPending
    let continueEvacuation = unsafe state.pointee.evacuationWorkPending
    let continuedEvacuationVictim = unsafe state.pointee.evacuationVictim
    let continuedEvacuationVictimSegmentIdentity = unsafe state.pointee
      .evacuationVictimSegmentIdentity
    compactionWorkRemains = continueCompaction
    evacuationWorkRemains = continueEvacuation
    if takeEpoch || continueCompaction || continueEvacuation {
      let maintenance: (
        aged: Bool, outcome: BackgroundCompactionOutcome?,
        report: ObjectRecompressionBatchReport?, workPending: Bool,
        evacuation: CompressedShardEvacuationReport?, evacuationVictim: Int,
        evacuationSegmentIdentity: UInt64, evacuationPending: Bool
      )? = unsafe memory.pointee.serialized {
        // The epoch's access collection and halving completed before the
        // reclaim rung above. Maintenance in this second serialization only
        // spends the epoch's bounded recompression/evacuation quantum; it
        // must not halve the same memory twice.
        let didAge = aged
        var outcome: BackgroundCompactionOutcome? = nil
        var batchReport: ObjectRecompressionBatchReport? = nil
        var workPending = false
        var evacuationReport: CompressedShardEvacuationReport? = nil
        var evacuationVictim = -1
        var evacuationSegmentIdentity: UInt64 = 0
        var evacuationPending = false
        var blocksRemaining = recompressionExecutionLimit()
        var mayEvacuate = true
        // An aging epoch starts one fixed owner-aware recompression quantum,
        // and a full prior quantum continues in this step without waiting for
        // another epoch. The reclaim executor owns the exact cursor/failure
        // rules; the pressure thread only supplies the composition's pinned
        // pool, scratch and codec workspace under the memory lock.
        if didAge || continueCompaction {
          if let providers = unsafe memory.pointee.memory.backingProviders {
            let batch = unsafe executeObjectRecompressionBatch(
              space: memory.pointee.memory.objects,
              pool: &providers.compressedPool.pointee,
              coldThreshold: recompressionColdThreshold,
              blocks: recompressionExecutionLimit(),
              scratch: providers.frameScratch,
              table: &providers.matchTable.pointee,
              workspace: &providers.zstdWorkspace.pointee,
              compressedPools: providers.compressedPools)
            if batch.recompressed != 0 {
              outcome = .recompressed
            } else if batch.failed != 0 {
              outcome = .failed
            } else {
              outcome = .noCandidate
            }
            workPending = objectRecompressionBatchWorkRemains(
              batch, budget: recompressionExecutionLimit())
            batchReport = batch
            blocksRemaining = batch.attempted >= blocksRemaining
              ? 0 : blocksRemaining - batch.attempted
            mayEvacuate = batch.failed == 0 && !workPending
          } else {
            outcome = .noComposition
            mayEvacuate = false
          }
        }
        // Recompression has priority because it shrinks blocks in place. What
        // it leaves of the same fixed 32-operation maintenance quantum may
        // empty one low-utilization byte shard into best-fit targets; movement
        // preserves compressed identities, so no object-owner retargeting or
        // translation work is needed. A failure or an unfinished recompression
        // quantum takes the whole step rather than hiding it behind movement.
        if mayEvacuate, didAge || continueEvacuation, blocksRemaining != 0,
          let providers = unsafe memory.pointee.memory.backingProviders
        {
          let victim: Int
          let victimIdentity: UInt64
          if continueEvacuation {
            victim = continuedEvacuationVictim
            victimIdentity = continuedEvacuationVictimSegmentIdentity
          } else if let selected = unsafe compressedPoolPopulationEvacuationVictim(
            primary: providers.compressedPool.pointee,
            primaryIdentity: providers.compressedPool.pointee.identity,
            population: providers.compressedPools)
          {
            victim = selected.shard
            victimIdentity = selected.segmentIdentity
          } else {
            victim = -1
            victimIdentity = 0
          }
          if victim >= 0,
            let segment = unsafe compressedPoolSegment(
              forIdentity: victimIdentity, primary: providers.compressedPool,
              population: providers.compressedPools)
          {
            let moved = unsafe segment.pointee.evacuateShard(
              victim: victim, blocks: blocksRemaining)  // Invariant: exact ownership lookup returns composition-pinned segment storage for this serialized movement.
            evacuationReport = moved
            evacuationVictim = victim
            evacuationSegmentIdentity = victimIdentity
            let effective = blocksRemaining < compactionExecutionLimit()
              ? blocksRemaining : compactionExecutionLimit()
            // Only a clean full-budget pass continues immediately: moved
            // occupants leave the victim list, so the next pass resumes with
            // unattempted occupants. A failed occupant would be reselected
            // before them, and capacity exhaustion is not cured by spinning.
            evacuationPending = moved.attempted == effective && !moved.exhaustedVictim
              && moved.failed == 0
          }
        }
        // Owner-aware recompression runs against the object space and pool
        // directly so it can use the batch executor's exact victim ordering.
        // That bypasses the composition methods whose deferred publication
        // keeps pool-directory accounting synchronized, so republish the
        // maintained absolute totals before this serialized maintenance edge
        // ends. Evacuation does not change live bytes or block cardinality,
        // but the republication is constant-time and harmless after movement.
        unsafe memory.pointee.memory.republishCompressedPoolAccounting()
        return (
          aged: didAge, outcome: outcome, report: batchReport, workPending: workPending,
          evacuation: evacuationReport, evacuationVictim: evacuationVictim,
          evacuationSegmentIdentity: evacuationSegmentIdentity,
          evacuationPending: evacuationPending)
      }
      if let maintenance {
        aged = maintenance.aged
        compaction = maintenance.outcome
        compactionReport = maintenance.report
        compactionWorkRemains = maintenance.workPending
        evacuationWorkRemains = maintenance.evacuationPending
        unsafe state.pointee.compactionWorkPending = maintenance.workPending
        unsafe state.pointee.evacuationWorkPending = maintenance.evacuationPending
        unsafe state.pointee.evacuationVictim = maintenance.evacuationPending
          ? maintenance.evacuationVictim : -1
        unsafe state.pointee.evacuationVictimSegmentIdentity = maintenance.evacuationPending
          ? maintenance.evacuationSegmentIdentity : 0
        if let moved = maintenance.evacuation {
          evacuation = KernelMemoryEvacuationReport(moved)
          evacuationVictim = maintenance.evacuationVictim >= 0 ? maintenance.evacuationVictim : nil
          evacuationSegmentIdentity = maintenance.evacuationSegmentIdentity == 0
            ? nil : maintenance.evacuationSegmentIdentity
        }
        // Recompression changes the compressed-size term of the footprint of
        // every process that maps the page (section 13.13). Victim evacuation
        // preserves both identity and size, so it has no footprint effect.
        unsafe memory.pointee.takeFootprintChanges { slot, map, bytes in
          host.memoryFootprintChanged(slot: slot, addressSpace: map, bytes: bytes)
        }
      }
    }
    if let measuredSummary {
      // In the wired composition the pass's own continuation evidence decides
      // whether bounded maintenance is owed a later quantum. The legacy
      // batch fields stay nil because no hand-rolled quantum ran beside the
      // pass; the summary carries the exact pass counts instead.
      compactionWorkRemains = measuredSummary.recompressionContinuationPending
      evacuationWorkRemains = measuredSummary.evacuationContinuationPending
    }
    // Reclamation is itself a serialized memory-mutation edge. Sampling it
    // keeps the observation baseline synchronized with memory the pressure
    // thread freed rather than comparing a later allocation with the low
    // watermark that first started reclamation; when the freed memory crosses
    // a relief boundary the resulting kick also gives the service the fresh
    // reading it needs to leave the pressure level.
    _ = sampleFreeMemory()
    return KernelMemoryPressureStep(
      settled: settled, overLimit: overLimit, pressure: report,
      aged: aged, compaction: compaction, compactionReport: compactionReport,
      maintenancePending: agingEpochs.loadSeqCst() != 0,
      footprintLimitScanPending: loweredLimit.pending,
      compactionWorkRemains: compactionWorkRemains,
      evacuation: evacuation, evacuationVictim: evacuationVictim,
      evacuationSegmentIdentity: evacuationSegmentIdentity,
      evacuationWorkRemains: evacuationWorkRemains,
      measuredPass: measuredSummary)
  }

  /// The body of the pressure thread (Tarwin section 14.5: jetsam "runs in
  /// its own kernel thread"). It never returns. The thread sleeps when a
  /// step had nothing to free and nothing changed, until `kick`.
  // Invariant: The wait word is this pinned value's own.
  @_semantics("tarwin.context.sleepable")
  public func run<Host: MemoryPressureHost>(host: Host) -> Never where Host.MemoryLock == Lock {
    while true {
      // Read before the step: a kick during the step changes the word, so
      // the wait below does not sleep through it.
      let seen = wakes.loadSeqCst()
      guard let report = step(host: host) else {
        preconditionFailure("the memory-pressure thread is not a thread that may sleep")
      }
      if report.pressure.work == .misconfigured { host.panicOnlySystemCriticalProcessesRemain() }
      if report.rests {
        _ = unsafe backend.wait64(wordAddress: wakes.waitQueueAddress, expected: seen)
      }
    }
  }

  // MARK: What the service's step reads

  /// Free ordinary memory in bytes. Without the memory lock (the caller is
  /// not a thread that may sleep) nothing is known, which is not pressure.
  // Invariant: `memory` is the pinned memory space the initializer was
  // promised.
  @_semantics("tarwin.context.sleepable")
  fileprivate func freeMemory() -> UInt64 {
    let free: UInt64? = unsafe memory.pointee.serialized {
      let pages = unsafe UInt64(memory.pointee.memory.objects.freeOrdinaryPages())
      let size = unsafe UInt64(memory.pointee.memory.objects.pageSize)
      return pages.multipliedReportingOverflow(by: size).partialValue
    }
    return free ?? .max
  }

  /// Exact production evidence for the mechanism `reclaim` just reported in
  /// this pressure-thread turn. The legacy object-space step returns a
  /// non-exhausted mechanism only when that mechanism produced backing. The
  /// measured virt pass can instead report the first candidate-bearing rung
  /// after bounded work produced nothing (RC-013 means evidence); that
  /// distinction must reach the pressure service because retryable means is
  /// neither freed memory nor exhaustion.
  // Invariant: `state` is the pinned caller-owned pressure state the
  // initializer was promised, read only inside the pressure thread's turn.
  @_semantics("tarwin.context.any")
  fileprivate func reclaimProduced(_ mechanism: ReclaimMechanism) -> Bool {
    guard unsafe reclaimOwnership != nil && agingWatermarks != nil else { return true }
    guard mechanism != .exhausted, let pass = unsafe state.pointee.measuredPass else { return false }
    return pass.produced != 0
  }

  // Invariant: As for `freeMemory`.
  @_semantics("tarwin.context.sleepable")
  fileprivate func reclaim<Host: MemoryPressureHost>(host: Host) -> ReclaimMechanism?
  where Host.MemoryLock == Lock {
    // In the wired composition this step's measured pass already ran before
    // the service step: aging, the ordered ladder and maintenance are one
    // serialized epoch, and this port is the pass's exact outcome evidence
    // rather than a second memory mutation. nil means the pass itself could
    // not run, which the service must never read as exhaustion.
    if unsafe reclaimOwnership != nil && agingWatermarks != nil {
      return unsafe state.pointee.measuredMechanism
    }
    let step = unsafe memory.pointee.reclaimStep(
      device: device, compressionColdThreshold: compressionColdThreshold,
      swapColdThreshold: swapColdThreshold, translations: host.translations,
      director: host.virtFaultDirector,
      invalidateDevice: { device, pasid, base, size in
        host.invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
      })
    // A page that was compressed, swapped or purged changed the footprint
    // of the processes that map it.
    unsafe memory.pointee.takeFootprintChanges { slot, map, bytes in
      host.memoryFootprintChanged(slot: slot, addressSpace: map, bytes: bytes)
    }
    return step
  }
}

/// `MemoryPressureService.step`'s view of the kernel for one step.
@safe
private struct PressureStepMachine<Lock: KernelSleepLockBackend, Host: MemoryPressureHost>:
  MemoryPressureMachine
where Host.MemoryLock == Lock {
  let pressure: UnsafePointer<KernelMemoryPressure<Lock>>
  let host: Host

  // Invariant: `pressure` is the kernel's pinned value, which holds atomic
  // words and so is always passed by its own address: the address taken
  // here is that pinned address, and the step that made this machine holds
  // the borrow for as long as the machine lives.
  @_semantics("tarwin.context.any")
  init(pressure: borrowing KernelMemoryPressure<Lock>, host: Host) {
    unsafe self.pressure = withUnsafePointer(to: pressure) { unsafe $0 }
    self.host = host
  }

  // Invariant (each method below): `pressure` is the pinned value whose
  // step made this machine and outlives it.
  mutating func freeMemory() -> UInt64 { unsafe pressure.pointee.freeMemory() }  // Invariant: pressure is the composition-pinned pressure object, alive for the kernel lifetime; the access is of its live state.
  mutating func reclaim() -> ReclaimMechanism? { unsafe pressure.pointee.reclaim(host: host) }  // Invariant: pressure is the composition-pinned pressure object, alive for the kernel lifetime; the access is of its live state.
  mutating func reclaimProduced(_ mechanism: ReclaimMechanism) -> Bool {
    unsafe pressure.pointee.reclaimProduced(mechanism)  // Invariant: pressure is the composition-pinned pressure object, alive for the kernel lifetime; the access is of its live state.
  }
  mutating func deliver(_ state: MemoryPressureState, to koid: UInt64) -> Bool {
    host.deliverMemoryPressure(state, toProcess: koid)
  }
  mutating func terminate(_ victim: PressureCandidate) -> Bool {
    host.terminateForMemory(victim.koid, reason: .memoryPressure)
  }
  mutating func reclamationRequests() -> UInt64 { unsafe pressure.pointee.reclamationRequests() }  // Invariant: pressure is the composition-pinned pressure object, alive for the kernel lifetime; the access is of its live state.
  mutating func answerReclamation(through: UInt64, freed: Bool) {
    unsafe pressure.pointee.answerReclamation(through: through, freed: freed)  // Invariant: pressure is the composition-pinned pressure object, alive for the kernel lifetime; the access is of its live state.
  }
  /// The kernel's `run` parks; the service's own `run` is not used.
  mutating func park() {}
  mutating func panicMisconfigured() -> Never { host.panicOnlySystemCriticalProcessesRemain() }
}

/// A Sleepable allocation's wait (Tarwin section 14.5) over the kernel's
/// pressure thread: what `allocate(in:machine:attempt:)` and
/// `allocateWaitingForReclamation` are given.
@safe
public struct KernelReclamationWait<Lock: KernelSleepLockBackend, Host: MemoryPressureHost>:
  ReclamationWaitMachine
where Host.MemoryLock == Lock {
  let pressure: UnsafePointer<KernelMemoryPressure<Lock>>
  public let host: Host

  /// `pressure` is the kernel's pinned pressure state.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(pressure: UnsafePointer<KernelMemoryPressure<Lock>>, host: Host) {
    unsafe self.pressure = pressure
    self.host = host
  }

  // Invariant (each method below): `pressure` is pinned for the life of
  // the kernel by the initializer's contract.
  public mutating func reclamationMark() -> UInt64 { unsafe pressure.pointee.reclamationMark() }  // Invariant: pressure is the composition-pinned pressure object, alive for the kernel lifetime; the access is of its live state.
  public mutating func requestReclamation(since mark: UInt64) -> ReclamationTicket {
    unsafe pressure.pointee.requestReclamation(since: mark)  // Invariant: pressure is the composition-pinned pressure object, alive for the kernel lifetime; the access is of its live state.
  }
  public mutating func waitForReclamation(_ ticket: ReclamationTicket) -> ReclamationWaitOutcome {
    unsafe pressure.pointee.waitForReclamation(ticket, host: host)  // Invariant: pressure is the composition-pinned pressure object, alive for the kernel lifetime; the access is of its live state.
  }
}
