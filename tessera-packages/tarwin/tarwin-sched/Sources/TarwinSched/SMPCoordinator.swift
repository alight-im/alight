/// Dynamic platform state for one logical CPU. The scheduler coordinator
/// combines this snapshot with the per-CPU heart's own idle and runnable-load
/// state; the caller produces both under the same scheduler composition lock.
public struct SchedulerCPUEnvironment: Equatable, Sendable {
  public let online: Bool
  public let thermalHeadroom: Bool
  public let runningSiblingJob: UInt64

  @_semantics("tarwin.context.any")
  public init(online: Bool, thermalHeadroom: Bool, runningSiblingJob: UInt64) {
    self.online = online
    self.thermalHeadroom = thermalHeadroom
    self.runningSiblingJob = runningSiblingJob
  }
}

/// Exact energy evidence for one wake demand on one placement class. The
/// values come from the machine's normalized performance-state table when it
/// has one: `machineCapacityPpb` is invariant work capacity in the machine-wide
/// scale and `energyCost` is the model's cost at the least-energy state that
/// meets the demand under the present thermal ceiling. An over-demand result
/// names the greatest available capacity exactly as section 12.6's fallback
/// requires. The scheduler does not invent missing evidence; when a CPU has
/// no table the platform answers nil and its static capacity/energy summary
/// remains the ranking evidence.
public struct SchedulerWakeEnergyEvaluation: Equatable, Sendable {
  public let meetsDemand: Bool
  public let machineCapacityPpb: UInt32
  public let energyCost: UInt32

  @_semantics("tarwin.context.any")
  public init(meetsDemand: Bool, machineCapacityPpb: UInt32, energyCost: UInt32) {
    self.meetsDemand = meetsDemand
    self.machineCapacityPpb = machineCapacityPpb
    self.energyCost = energyCost
  }

  /// Whether the result is internally consistent for `demandPpb`. Invalid
  /// evidence is refused rather than allowed to manufacture an energy-optimal
  /// placement class.
  @_semantics("tarwin.context.any")
  public func isValid(forDemand demandPpb: UInt32) -> Bool {
    machineCapacityPpb != 0 && meetsDemand == (machineCapacityPpb >= demandPpb)
  }
}

/// A stable reference to one per-CPU scheduler heart and its fixed hardware
/// placement properties. The referenced heart is per-CPU or otherwise pinned
/// memory whose lifetime covers the coordinator. Unchecked sendability is
/// that caller-owned-memory boundary; all mutation is serialized by the
/// caller's scheduler composition lock.
@safe
public struct SchedulerCPUReference<Machine: SchedulerMachine & ~Copyable>: @unchecked Sendable {
  public let heart: UnsafeMutablePointer<SchedulerHeart<Machine>>
  public let cluster: UInt32
  public let features: UInt64
  public let capacity: UInt32
  public let energy: UInt32
  public let efficiency: Bool
  public let isolatedSiblings: Bool
  /// The exact energy-evaluation class the composition assigned at boot.
  /// CPUs may share one value only when every input to their normalized
  /// performance-state evaluation is equivalent, including table content and
  /// their frequency cluster. Zero is the unrefined class used when no
  /// energy evaluation is composed.
  public let energyPlacementClass: UInt16

  // Invariant: Stores the pointer without dereferencing it. The composition
  // that builds the reference keeps the heart alive and serialized under its
  // scheduler lock for as long as the reference is used.
  @_semantics("tarwin.context.any")
  public init(
    heart: UnsafeMutablePointer<SchedulerHeart<Machine>>, cluster: UInt32,
    features: UInt64, capacity: UInt32, energy: UInt32, efficiency: Bool,
    isolatedSiblings: Bool, energyPlacementClass: UInt16 = 0
  ) {
    unsafe self.heart = unsafe heart
    self.cluster = cluster
    self.features = features
    self.capacity = capacity
    self.energy = energy
    self.efficiency = efficiency
    self.isolatedSiblings = isolatedSiblings
    self.energyPlacementClass = energyPlacementClass
  }
}

/// Process placement and admission metadata for one periodic-balancing
/// candidate. The run queue deliberately does not duplicate job ownership or
/// image-feature state; the caller resolves both from the selected thread's
/// process under the same composition lock. `jobUsedPpb` excludes the
/// candidate's own reservation, matching run-queue migration preflight.
public struct SchedulerThreadPlacement: Equatable, Sendable {
  public let job: UInt64
  public let requiredFeatures: UInt64
  public let demand: UInt32
  public let jobUsedPpb: UInt64
  public let jobLimitPpb: UInt64
  public let entitled: Bool

  @_semantics("tarwin.context.any")
  public init(
    job: UInt64, requiredFeatures: UInt64, demand: UInt32,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool
  ) {
    self.job = job
    self.requiredFeatures = requiredFeatures
    self.demand = demand
    self.jobUsedPpb = jobUsedPpb
    self.jobLimitPpb = jobLimitPpb
    self.entitled = entitled
  }

  /// Apply one work interval's history-derived core demand as a floor for a
  /// balancing candidate. This is the placement-closure form of the wake
  /// composition: the candidate must be a live interval member, and the
  /// interval floor never erases the caller's independent demand, admission
  /// or feature metadata.
  @_semantics("tarwin.context.any")
  public func withWorkIntervalDemand(
    thread: UInt64, interval: borrowing WorkInterval, now: UInt64
  ) -> Self? {
    guard interval.containsMember(thread) else { return nil }
    return SchedulerThreadPlacement(
      job: job, requiredFeatures: requiredFeatures,
      demand: max(demand, interval.demand(thread, now: now)),
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
  }
}

public enum SchedulerWakeRejection: Equatable, Sendable {
  case invalidRequest
  case invalidConfiguration
  case unknownThread
  case notRunnable(cpu: Int)
  case noEligibleCPU
  case snapshotFailed(cpu: Int)
  case machineFrameMigrationFailed(from: Int, to: Int)
  case queueMigrationFailed(from: Int, to: Int)
  case wakeRejected(cpu: Int)
}

public enum SchedulerBalanceRejection: Equatable, Sendable {
  case invalidConfiguration
  case invalidPlacement
  case noBalancingCandidate
  case noMigratableThread(cpu: Int)
  case snapshotFailed(cpu: Int)
  case noUsefulMigration
  case destinationNotIdle(cpu: Int)
  case destinationRejected(cpu: Int)
  case machineFrameMigrationFailed(from: Int, to: Int)
  case queueMigrationFailed(from: Int, to: Int)
}

public enum SchedulerBalanceOutcome: Equatable, Sendable {
  case migrated(thread: UInt64, from: Int, to: Int, transition: SchedulerSwitch)
  case rejected(SchedulerBalanceRejection)
}

public enum SchedulerWakeOutcome: Equatable, Sendable {
  case woke(cpu: Int, transition: SchedulerSwitch)
  case migrated(from: Int, to: Int, transition: SchedulerSwitch)
  case rejected(SchedulerWakeRejection)
}

public enum SchedulerDeadlineRejection: Equatable, Sendable {
  case invalidRequest
  case invalidCPU
  case unknownThread
  case admissionRejected
  case ledgerRejected
  case queueRejected
  case removalRejected
}

public enum SchedulerDeadlineMutationOutcome: Equatable, Sendable {
  case admitted(cpu: Int)
  case reclassified(cpu: Int)
  case removed(cpu: Int, transition: SchedulerSwitch)
  case rejected(SchedulerDeadlineRejection)
}

/// Why one resident thread did not leave the processor being evacuated.
public enum SchedulerEvacuationFailure: Equatable, Sendable {
  /// Running, receiving, serving or lending its scheduling context: the
  /// thread cannot be captured as run-queue state. A running thread is
  /// quiesced by its own processor before the evacuation is retried; the
  /// donation states end with the synchronous operation that holds them.
  case notMigratable
  /// The placement facts the composition answered were not a valid job.
  case invalidPlacement
  /// No online CPU may take the thread under section 12.6.
  case noEligibleCPU
  /// Capturing the exact run-queue state failed.
  case snapshotFailed
  /// The architecture declined ownership of the machine frame on the
  /// destination, or the queue transfer failed and was rolled back.
  case migrationFailed(from: Int, to: Int)
}

public enum SchedulerEvacuationRejection: Equatable, Sendable {
  case invalidConfiguration
  /// The processor is still in placement. Evacuation is exact only against
  /// a processor already taken offline, so that no wake lands behind the
  /// threads leaving it.
  case cpuOnline(cpu: Int)
}

/// What one evacuation pass did. `remaining` counts the residents that did
/// not move, whatever the reason; `firstFailure` names the first of them.
/// `scanIncomplete` means the caller's storage could not name every
/// resident in this pass: the pass migrated what it scanned, and calling
/// again continues at the queue's rotating resident cursor while every
/// migrated thread is gone from the queue.
public struct SchedulerEvacuationReport: Equatable, Sendable {
  public var migrated = 0
  public var remaining = 0
  public var scanIncomplete = false
  /// Thread identity of the first resident that did not move; zero when
  /// every scanned resident migrated.
  public var firstFailureThread: UInt64 = 0
  public var firstFailure: SchedulerEvacuationFailure?

  public init() {}

  @_semantics("tarwin.context.any")
  mutating func noteFailure(_ thread: UInt64, _ failure: SchedulerEvacuationFailure) {
    if firstFailure == nil {
      firstFailureThread = thread
      firstFailure = failure
    }
  }
}

public enum SchedulerEvacuationOutcome: Equatable, Sendable {
  case report(SchedulerEvacuationReport)
  case rejected(SchedulerEvacuationRejection)
}

/// Owner-recorded resident-CPU evidence for work-interval frequency demand.
/// The thread owner maintains the answer at admission and every migration;
/// a composition implements this fixed-size projection so a frequency pass
/// reads that evidence instead of scanning a frequency domain. Lookup is a
/// bounded synchronous read serialized by the same scheduler composition
/// lock as the active work-interval visit using it. It must not allocate,
/// sleep, mutate scheduler state or re-enter the work-interval object owner.
public protocol SchedulerWorkIntervalResidency {
  /// The CPU the owner currently records for `thread`, or nil when the
  /// thread is unknown or not resident.
  @_semantics("tarwin.context.any")
  func residentCPU(of thread: UInt64) -> Int?
}

/// SMP wake-time load balancing composition. The coordinator owns neither
/// the per-CPU hearts nor their machine frames. Its exact contract is the
/// section 12.8 wake routing order: read the sleeping or suspended thread's
/// state on the queue it is resident on, choose a CPU under section 12.6
/// from the placement board every queue publishes its load on, migrate exact
/// run-queue state when the choice differs, move the deadline ledger
/// reservation with it, and only then wake the thread on the selected CPU.
///
/// A wake's cost is governed by distinct placement classes, not by how many
/// logical CPUs share those classes (TS-109). The caller names the CPU the
/// thread is resident on, which the thread's owner records at every
/// migration, so no queue is searched for it. CPUs with the same placement
/// properties form one placement class; every class is evaluated once, the
/// board finds the first unloaded online CPU of a class (lowest cluster,
/// then lowest CPU) in a bounded number of word reads, and when a class has
/// none a bounded sample of its CPUs is compared by published load. Only the
/// resident queue and the candidates actually examined are touched.
///
/// The caller holds the scheduler composition lock across the whole
/// operation, which serializes the queues it touches, and uses one monotonic
/// timestamp. `jobUsedPpb` excludes the reservation
/// being migrated, matching the run-queue migration preflight contract.
/// `migrateMachineFrame` is called before queue state is disturbed when a
/// sleeping thread changes CPU; false must mean the frame ownership was left
/// unchanged. Suspended threads have no machine frame to migrate.
@safe
public struct SchedulerSMPCoordinator<Machine: SchedulerMachine & ~Copyable>: ~Copyable, @unchecked Sendable {
  /// Section 32's machine-wide logical CPU ceiling. Cluster identifiers are
  /// normalized compactly as `0..<c` for the machine's `c` non-empty clusters
  /// (never more than its logical CPUs or the same ceiling). Fixed chain heads
  /// then make every per-cluster frequency operation proportional to that
  /// cluster's own membership rather than to unrelated CPUs elsewhere in the
  /// machine.
  @_semantics("tarwin.context.any")
  public static var maximumCPUs: Int { 4_096 }

  let cpus: UnsafeBufferPointer<SchedulerCPUReference<Machine>>
  private var clusterHeads = InlineArray<4096, UInt16>(repeating: .max)
  private var nextInCluster = InlineArray<4096, UInt16>(repeating: .max)
  public private(set) var hasEfficiencyCores: Bool
  /// The published load of every CPU, indexed by board slot.
  public let board: SchedulerPlacementBoard
  // Board slots are CPUs ordered by placement class, then by cluster and CPU
  // index, so one class is one contiguous slot range and one cluster's members
  // of it are one contiguous segment. Class `c` holds slots
  // `classStart[c]..<classStart[c + 1]`.
  private var slotCPU = InlineArray<4096, UInt16>(repeating: 0)
  private var cpuSlot = InlineArray<4096, UInt16>(repeating: 0)
  private var classStart = InlineArray<4097, UInt16>(repeating: 0)
  private var classCount = 0
  // A segment is the slot range of one cluster's CPUs of one placement
  // class. Cluster `k` holds segments
  // `clusterSegmentStart[k]..<clusterSegmentStart[k + 1]`, in slot order, so
  // an operation scoped to a cluster reads that cluster's kinds of CPU and
  // nothing about the rest of the machine.
  private var segmentStart = InlineArray<4096, UInt16>(repeating: 0)
  private var segmentEnd = InlineArray<4096, UInt16>(repeating: 0)
  private var clusterSegmentStart = InlineArray<4097, UInt16>(repeating: 0)
  // The inverse segment lookup lets donor discovery skip a whole contiguous
  // segment of the wrong cluster after its first waiting slot, rather than
  // paying for every CPU in that segment.
  private var slotSegment = InlineArray<4096, UInt16>(repeating: 0)

  /// Unloaded candidates of one class a wake examines before it falls back
  /// to comparing loaded CPUs.
  @_semantics("tarwin.context.any")
  static var unloadedProbeLimit: Int { 16 }

  /// Loaded CPUs of one class a wake compares when the class has no usable
  /// unloaded CPU. A class no larger than this is compared in full.
  @_semantics("tarwin.context.any")
  static var loadedSampleLimit: Int { 8 }

  /// Donor CPUs an idle pull compares in its cluster, and again in the rest
  /// of the system. Fewer waiting CPUs than this are compared in full.
  @_semantics("tarwin.context.any")
  static var pullSampleLimit: Int { 8 }

  /// Ready threads of one scheduling class an idle pull or a periodic
  /// balance examines on one donor: the ones its dispatcher would run first.
  /// When none of them can move, the donor's later threads of that class
  /// wait for a later pull or period, by which time the class's order has
  /// moved on.
  @_semantics("tarwin.context.any")
  static var migrationVisitLimit: Int { 8 }

  // Invariant: Stores the caller's buffer without reading it; `layOut` reads
  // it, under the contract stated there.
  @_semantics("tarwin.context.any")
  private init(
    unlaidOut cpus: UnsafeBufferPointer<SchedulerCPUReference<Machine>>,
    board: SchedulerPlacementBoard
  ) {
    unsafe self.cpus = unsafe cpus
    hasEfficiencyCores = false
    self.board = board
  }

  /// Compose a coordinator on the caller's stack. The value is tens of KiB,
  /// more than a kernel stack (section 8.3), so this is for hosted callers
  /// and boot code on a stack sized for it; a kernel composes in place with
  /// `compose(at:cpus:board:)`. The contract on `cpus` and `board` is the
  /// same.
  // Invariant: Passes the caller's buffer to `layOut`, which states its use.
  @_semantics("tarwin.context.any")
  public init?(
    cpus: UnsafeBufferPointer<SchedulerCPUReference<Machine>>, board: SchedulerPlacementBoard
  ) {
    unsafe self.init(unlaidOut: cpus, board: board)
    guard layOut() else { return nil }
  }

  /// Compose a coordinator in `storage`, which is uninitialized memory for
  /// one coordinator, without the value ever being on the stack. Returns
  /// false, leaving `storage` uninitialized, exactly when `init?` would
  /// return nil.
  // Invariant: The caller passes uninitialized storage for one coordinator
  // and the buffer contract of `layOut`. The storage is initialized before
  // `layOut` runs on it and deinitialized again when it refuses.
  @_semantics("tarwin.context.any")
  public static func compose(
    at storage: UnsafeMutablePointer<Self>,
    cpus: UnsafeBufferPointer<SchedulerCPUReference<Machine>>, board: SchedulerPlacementBoard
  ) -> Bool {
    unsafe storage.initialize(to: Self(unlaidOut: cpus, board: board))
    if unsafe storage.pointee.layOut() { return true }
    unsafe storage.deinitialize(count: 1)
    return false
  }

  // Invariant: The caller passes a buffer valid for its count and keeps it,
  // and every heart it names, alive and serialized for the coordinator's
  // lifetime. Elements are read through the buffer's own indices, and `j` is
  // bounded by its count.
  //
  // Every heart is attached to `board` and keeps publishing on it after the
  // coordinator ends, so the caller keeps the board's cells pinned until each
  // heart is detached or gone.
  @_semantics("tarwin.context.any")
  private mutating func layOut() -> Bool {
    let cpus = unsafe self.cpus
    guard !cpus.isEmpty, cpus.count <= Self.maximumCPUs, board.cpuCount == cpus.count
    else { return false }
    var efficiency = false
    var distinctClusters = 0
    for i in cpus.indices {
      guard unsafe cpus[i].capacity != 0, unsafe cpus[i].cluster < UInt32(cpus.count)
      else { return false }
      efficiency = unsafe efficiency || cpus[i].efficiency
      // A heart supplied for two CPUs would dispatch one machine context on
      // both. `cpuSlot` and `slotCPU` still hold their zero initialization
      // here, so together they are one 8192-entry open-addressed index of
      // the hearts seen so far: the duplicate check stays proportional to
      // the machine's CPUs instead of comparing every pair, which at the
      // section 32 ceiling would cost millions of comparisons in one boot
      // pass (TS-109).
      let address = UInt(bitPattern: unsafe cpus[i].heart)
      var probe = Int(mixedKernelThreadID(UInt64(address)) % 8_192)
      while true {
        let stored = heartIndexValue(at: probe)
        if stored == 0 {
          setHeartIndexValue(UInt16(i) + 1, at: probe)
          break
        }
        guard unsafe cpus[Int(stored) - 1].heart != cpus[i].heart else { return false }
        probe = probe + 1 == 8_192 ? 0 : probe + 1
      }
      let cluster = unsafe Int(cpus[i].cluster)
      if clusterHeads[cluster] == .max { distinctClusters += 1 }
      nextInCluster[i] = clusterHeads[cluster]
      clusterHeads[cluster] = UInt16(i)
    }
    for i in cpus.indices where unsafe cpus[i].cluster >= UInt32(distinctClusters) { return false }
    hasEfficiencyCores = efficiency

    // Placement classes. `cpuSlot` first holds each CPU's class, numbered in
    // order of first appearance; `slotCPU` holds one representative CPU per
    // class and `classStart` each class's size, until the slots are laid
    // out. `segmentStart` and `segmentEnd` still hold their zero
    // initialization, so together they are one 8192-entry open-addressed
    // index of the classes found so far, keyed by the mixed placement
    // properties and always confirmed by exact comparison: numbering the
    // classes stays proportional to the machine's CPUs however many
    // distinct classes it carries, where scanning the representatives of a
    // machine whose every CPU is its own class would be quadratic.
    var classes = 0
    for i in cpus.indices {
      let reference = unsafe cpus[i]
      let key = reference.features ^ (UInt64(reference.capacity) << 32)
        ^ UInt64(reference.energy) ^ (reference.efficiency ? 1 << 30 : 0)
        ^ (reference.isolatedSiblings ? 1 << 31 : 0)
        ^ (UInt64(reference.energyPlacementClass) &* 0x9E37_79B9_7F4A_7C15)
      var probe = Int(mixedKernelThreadID(key) % 8_192)
      var found = classes
      while true {
        let stored = classIndexValue(at: probe)
        if stored == 0 {
          setClassIndexValue(UInt16(classes) + 1, at: probe)
          slotCPU[classes] = UInt16(i)
          classes += 1
          break
        }
        let c = Int(stored) - 1
        if unsafe Self.samePlacementClass(cpus[Int(slotCPU[c])], reference) {
          found = c
          break
        }
        probe = probe + 1 == 8_192 ? 0 : probe + 1
      }
      cpuSlot[i] = UInt16(found)
      classStart[found + 1] += 1
    }
    for c in 0..<classes { classStart[c + 1] += classStart[c] }
    classCount = classes
    // Hand out each class's slots cluster by cluster and, within a cluster,
    // in CPU order, so the CPUs of one cluster in one class are one slot
    // range. A cluster's chain runs from its highest CPU down, so walking the
    // clusters from the last one visits the CPUs in exactly the reverse of
    // that order, and each class is filled from its end. `classStart[c + 1]`
    // is the lowest slot of class `c` taken so far, which leaves it at the
    // start of class `c`; the shift after restores it.
    for cluster in stride(from: distinctClusters - 1, through: 0, by: -1) {
      var member = clusterHeads[cluster]
      while member != .max {
        let c = Int(cpuSlot[Int(member)])
        classStart[c + 1] -= 1
        cpuSlot[Int(member)] = classStart[c + 1]
        member = nextInCluster[Int(member)]
      }
    }
    for c in 0..<classes { classStart[c] = classStart[c + 1] }
    classStart[classes] = UInt16(cpus.count)
    for i in cpus.indices { slotCPU[Int(cpuSlot[i])] = UInt16(i) }
    // Segments, by the same count, fill-from-the-end and shift as the slots:
    // a slot opens a segment when its cluster or its placement class differs
    // from the slot before it.
    var segments = 0
    for slot in 0..<cpus.count {
      let cpu = unsafe cpus[Int(slotCPU[slot])]
      if slot != 0 {
        let before = unsafe cpus[Int(slotCPU[slot - 1])]
        if before.cluster == cpu.cluster, Self.samePlacementClass(before, cpu) { continue }
      }
      clusterSegmentStart[Int(cpu.cluster) + 1] += 1
      segments += 1
    }
    for k in 0..<distinctClusters { clusterSegmentStart[k + 1] += clusterSegmentStart[k] }
    var end = cpus.count
    for slot in stride(from: cpus.count - 1, through: 0, by: -1) {
      let cpu = unsafe cpus[Int(slotCPU[slot])]
      if slot != 0 {
        let before = unsafe cpus[Int(slotCPU[slot - 1])]
        if before.cluster == cpu.cluster, Self.samePlacementClass(before, cpu) { continue }
      }
      let k = Int(cpu.cluster)
      clusterSegmentStart[k + 1] -= 1
      let segment = Int(clusterSegmentStart[k + 1])
      segmentStart[segment] = UInt16(slot)
      segmentEnd[segment] = UInt16(end)
      for position in slot..<end { slotSegment[position] = UInt16(segment) }
      end = slot
    }
    for k in 0..<distinctClusters { clusterSegmentStart[k] = clusterSegmentStart[k + 1] }
    for k in distinctClusters...Self.maximumCPUs { clusterSegmentStart[k] = UInt16(segments) }
    for i in cpus.indices {
      unsafe cpus[i].heart.pointee.attachPlacementBoard(board, slot: Int(cpuSlot[i]))
    }
    return true
  }

  /// The scratch index the validation pass builds over `cpuSlot` and
  /// `slotCPU` before either array takes its layout meaning: probes below
  /// 4096 address `cpuSlot`, the rest `slotCPU`. A zero entry is empty; a
  /// stored value is a CPU index plus one.
  @_semantics("tarwin.context.any")
  private func heartIndexValue(at probe: Int) -> UInt16 {
    probe < 4_096 ? cpuSlot[probe] : slotCPU[probe - 4_096]
  }

  // Invariant: `probe` is below 8192, as produced by the probing loop of
  // `layOut`.
  @_semantics("tarwin.context.any")
  private mutating func setHeartIndexValue(_ value: UInt16, at probe: Int) {
    if probe < 4_096 { cpuSlot[probe] = value } else { slotCPU[probe - 4_096] = value }
  }

  /// The scratch index the placement-class pass builds over `segmentStart`
  /// and `segmentEnd` before either array takes its layout meaning: probes
  /// below 4096 address `segmentStart`, the rest `segmentEnd`. A zero entry
  /// is empty; a stored value is a class index plus one.
  @_semantics("tarwin.context.any")
  private func classIndexValue(at probe: Int) -> UInt16 {
    probe < 4_096 ? segmentStart[probe] : segmentEnd[probe - 4_096]
  }

  // Invariant: `probe` is below 8192, as produced by the probing loop of
  // `layOut`.
  @_semantics("tarwin.context.any")
  private mutating func setClassIndexValue(_ value: UInt16, at probe: Int) {
    if probe < 4_096 { segmentStart[probe] = value } else { segmentEnd[probe - 4_096] = value }
  }

  /// Whether two CPUs are interchangeable for section 12.6 placement: every
  /// property placement ranks or filters on is equal.
  @_semantics("tarwin.context.any")
  private static func samePlacementClass(
    _ a: SchedulerCPUReference<Machine>, _ b: SchedulerCPUReference<Machine>
  ) -> Bool {
    a.features == b.features && a.capacity == b.capacity && a.energy == b.energy
      && a.efficiency == b.efficiency && a.isolatedSiblings == b.isolatedSiblings
      && a.energyPlacementClass == b.energyPlacementClass
  }

  /// Record a CPU going offline or coming back, so wake placement stops or
  /// resumes offering it. The hotplug path calls this at each transition;
  /// the `online` flag of the environments passed to each operation stays
  /// the authority for whether a CPU may be chosen.
  // Invariant: `cpu` is checked against `cpus.indices`.
  @_semantics("tarwin.context.any")
  public borrowing func setOnline(cpu: Int, _ online: Bool) {
    guard unsafe cpus.indices.contains(cpu) else { return }
    board.setOnline(slot: Int(cpuSlot[cpu]), online)
  }

  /// The runnable load `cpu` last published.
  // Invariant: `cpu` is checked against `cpus.indices`.
  @_semantics("tarwin.context.any")
  public borrowing func publishedLoad(cpu: Int) -> UInt32 {
    guard unsafe cpus.indices.contains(cpu) else { return 0 }
    return board.load(slot: Int(cpuSlot[cpu]))
  }

  @_semantics("tarwin.context.any")
  func firstCPU(inCluster cluster: UInt32) -> Int? {
    guard cluster < UInt32(Self.maximumCPUs) else { return nil }
    let first = clusterHeads[Int(cluster)]
    return first == .max ? nil : Int(first)
  }

  @_semantics("tarwin.context.any")
  func cpuAfterInCluster(_ index: Int) -> Int? {
    let next = nextInCluster[index]
    return next == .max ? nil : Int(next)
  }

  // Invariant: Reads only the count of `cpus`.
  @_semantics("tarwin.context.any")
  public var count: Int { unsafe cpus.count }

  @_semantics("tarwin.context.any")
  private func deadlineRejection(_ reason: SchedulerDeadlineRejection) -> SchedulerDeadlineMutationOutcome {
    .rejected(reason)
  }

  /// The CPU a thread's owner names as holding it, when its queue agrees.
  /// The owner records the CPU at creation and at each migration, so no
  /// queue is searched for a thread; one that is not where it is said to be
  /// is unknown.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime. `resident`
  // is checked against `cpus.indices` before its heart is read.
  @_semantics("tarwin.context.any")
  private func verifiedResident(_ thread: UInt64, _ resident: Int) -> Int? {
    guard unsafe cpus.indices.contains(resident),
      unsafe cpus[resident].heart.pointee.residence(of: thread) != .absent
    else { return nil }
    return resident
  }

  /// Apply one work interval's current boost decision to every member on its
  /// resident CPU. Validation of membership and residency is complete before
  /// the first queue mutation; the caller holds the composition and interval
  /// locks, so the second pass cannot observe different residency. Applying
  /// an inactive or completed interval clears the boost it previously raised.
  /// Only queue state changes here: each resident processor must dispatch its
  /// own heart after notification, since machine register state is never
  /// switched through another processor's heart.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime. `cpu` is an
  // index `verifiedResident` accepted in the same pass.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func applyWorkIntervalBoosts(
    _ interval: borrowing WorkInterval, now: UInt64, resident: (UInt64) -> Int?
  ) -> Bool {
    var valid = true
    interval.forEachMember { thread in
      guard valid else { return }
      guard let named = resident(thread), verifiedResident(thread, named) != nil else {
        valid = false
        return
      }
    }
    guard valid else { return false }
    var applied = true
    interval.forEachMember { thread in
      guard applied, let named = resident(thread),
        let cpu = verifiedResident(thread, named)
      else {
        applied = false
        return
      }
      let needed = interval.boostNeeded(thread, now: now)
      if unsafe !cpus[cpu].heart.pointee.stateWorkIntervalBoost(thread, enabled: needed, now: now) {
        applied = false
      }
    }
    return applied
  }

  /// Shared implementation of work-interval frequency observation. The
  /// interval's estimate is group work, so every live member has the same
  /// time-critical demand; finding one demanding member resident in the
  /// selected cluster is sufficient and a maximum across members would only
  /// repeat that value. Unknown members are not errors because this is a
  /// frequency observation rather than a queue mutation.
  // Invariant: as `applyWorkIntervalBoosts`; `residentInCluster` is invoked
  // only while the caller's serialization keeps residency stable.
  @_semantics("tarwin.context.any")
  private borrowing func workIntervalFrequencyDemand(
    cluster: UInt32, interval: borrowing WorkInterval, now: UInt64,
    residentInCluster: (UInt64) -> Bool
  ) -> UInt32? {
    guard firstCPU(inCluster: cluster) != nil else { return nil }

    var representative = UInt64(0)
    var demand = UInt32(0)
    var found = false
    interval.forEachMember { member in
      if representative == 0 {
        representative = member
        demand = interval.frequencyDemandPpb(member, now: now)
      }
      // The representative result is every live member's result: activity,
      // accumulated work, estimate and deadline are group state. Recomputing
      // it for each member would only multiply fixed arithmetic by the width
      // of the group without changing the answer.
      if demand != 0, !found, residentInCluster(member) { found = true }
    }
    guard representative != 0, demand != 0 else { return 0 }
    return found ? demand : 0
  }

  /// Normalized frequency demand one active work interval places on a cluster
  /// at `now`. Members absent from this cluster contribute nothing: they
  /// cannot consume this cluster's frequency. Only the selected cluster's
  /// CPUs are asked, each through its identity index, so a per-cluster
  /// frequency update is independent of the size of every other cluster and
  /// of the number of threads resident on any CPU. An unknown cluster fails
  /// closed. This scan form remains for a composition that does not expose
  /// the thread owner's resident-CPU record; kernel compositions use the
  /// owner-record overload below instead, because the product of membership
  /// and cluster width is not a scalable frequency-pass cost.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime. The cluster
  // lists link only indices of `cpus`.
  @_semantics("tarwin.context.any")
  public borrowing func workIntervalFrequencyDemand(
    cluster: UInt32, interval: borrowing WorkInterval, now: UInt64
  ) -> UInt32? {
    workIntervalFrequencyDemand(
      cluster: cluster, interval: interval, now: now,
      residentInCluster: { member in
        var found = false
        var cpuIndex = firstCPU(inCluster: cluster)
        while let i = cpuIndex, !found {
          if unsafe cpus[i].heart.pointee.residence(of: member) != .absent { found = true }
          cpuIndex = cpuAfterInCluster(i)
        }
        return found
      })
  }

  /// Normalized frequency demand one active work interval places on a cluster,
  /// using the thread owner's authoritative resident-CPU record. The owner
  /// already updates that record at creation and every migration, exactly as
  /// wake placement requires, so frequency observation must not rediscover
  /// residency by asking every CPU in the frequency domain about every member.
  /// A member whose record is absent, outside the machine, outside the selected
  /// cluster, or disagreed with by the named run queue contributes nothing;
  /// under the scheduler lock a correct owner record cannot be stale for a
  /// resident thread.
  // Invariant: as the scan form above. `resident` is non-escaping and names
  // the CPU the thread owner serialized under the same composition lock.
  @_semantics("tarwin.context.any")
  public borrowing func workIntervalFrequencyDemand(
    cluster: UInt32, interval: borrowing WorkInterval, now: UInt64,
    resident: (UInt64) -> Int?
  ) -> UInt32? {
    workIntervalFrequencyDemand(
      cluster: cluster, interval: interval, now: now,
      residentInCluster: { member in
        guard let cpu = resident(member), unsafe cpus.indices.contains(cpu),
          unsafe cpus[cpu].cluster == cluster
        else { return false }
        return unsafe cpus[cpu].heart.pointee.residence(of: member) != .absent
      })
  }

  // Invariant: as the owner-record scan primitive above; `resident` is a
  // synchronous owner-record projection under the same composition lock.
  @_semantics("tarwin.context.any")
  private borrowing func workIntervalFrequencyDemand<Resident: SchedulerWorkIntervalResidency>(
    cluster: UInt32, interval: borrowing WorkInterval, now: UInt64, resident: Resident
  ) -> UInt32? {
    workIntervalFrequencyDemand(
      cluster: cluster, interval: interval, now: now,
      residentInCluster: { member in
        guard let cpu = resident.residentCPU(of: member), unsafe cpus.indices.contains(cpu),
          unsafe cpus[cpu].cluster == cluster
        else { return false }
        return unsafe cpus[cpu].heart.pointee.residence(of: member) != .absent
      })
  }

  /// Maximum frequency demand every active work interval places on one
  /// cluster at `now`. `forEachActive` is the object owner's serialized
  /// active-list visit, normally the work-interval object space's serialized
  /// `forEachActive`; the coordinator does not know that object space and
  /// must never scan inactive objects. The maximum is exact rather than a
  /// sum: concurrent
  /// presentation intervals require the cluster to meet the most demanding
  /// deadline, while their parallel work is already represented in measured
  /// utilization. An interval with no resident demanding member in this
  /// cluster contributes zero, exactly as the single-interval primitive
  /// defines. An unknown cluster fails closed without invoking the object
  /// owner's visit.
  ///
  /// The cost is proportional to the intervals actually active, their
  /// membership and the selected cluster's CPUs. Demand is time-dependent:
  /// estimated remaining work and the remaining window both change between
  /// frequency passes, so an exact answer cannot be cached as a boot or
  /// membership summary. It is never proportional to the number of inactive
  /// interval objects or threads outside those intervals.
  // Invariant: `forEachActive` is non-escaping and is invoked only after the
  // cluster is validated. The object owner serializes its active list under
  // the same scheduler composition lock as the coordinator, so each borrowed
  // interval passed to the single-interval primitive is a stable object for
  // the duration of its visit.
  @_semantics("tarwin.context.any")
  public borrowing func maximumWorkIntervalFrequencyDemand(
    cluster: UInt32, at now: UInt64,
    forEachActive: (_ body: (borrowing WorkInterval) -> Void) -> Void
  ) -> UInt32? {
    guard firstCPU(inCluster: cluster) != nil else { return nil }
    var maximum = UInt32(0)
    forEachActive { interval in
      if let demand = workIntervalFrequencyDemand(
        cluster: cluster, interval: interval, now: now)
      { maximum = max(maximum, demand) }
    }
    return maximum
  }

  /// Maximum frequency demand every active work interval places on one
  /// cluster, using the thread owner's resident-CPU record. This is the
  /// scalable kernel-composition form: a frequency pass pays for the active
  /// intervals and their membership, never additionally for the width of the
  /// frequency domain. Demand remains time-dependent and exact, so it cannot
  /// be cached as a membership or boot summary; what changes here is only
  /// how residency evidence is read.
  /// Residency is a value projection rather than another non-escaping
  /// visitation closure: the active-list serializer and the resident lookup
  /// then compose without copying a closure context or depending on closure
  /// recursion rules.
  // Invariant: as the scan form above; `resident` names the owner-recorded
  // CPU under the same scheduler composition lock and satisfies the
  // `SchedulerWorkIntervalResidency` synchronization contract.
  @_semantics("tarwin.context.any")
  public borrowing func maximumWorkIntervalFrequencyDemand<Resident: SchedulerWorkIntervalResidency>(
    cluster: UInt32, at now: UInt64,
    resident: Resident,
    forEachActive: (_ body: (borrowing WorkInterval) -> Void) -> Void
  ) -> UInt32? {
    guard firstCPU(inCluster: cluster) != nil else { return nil }
    var maximum = UInt32(0)
    forEachActive { interval in
      if let demand = workIntervalFrequencyDemand(
        cluster: cluster, interval: interval, now: now, resident: resident)
      { maximum = max(maximum, demand) }
    }
    return maximum
  }

  /// Maximum platform frequency boost among the scheduling contexts currently
  /// running on CPUs in one cluster. The maximum, rather than a sum, is the
  /// urgency floor: concurrent running threads already appear in measured
  /// cluster utilization, while summing equal QoS boosts would provision the
  /// same latency-sensitive class more aggressively merely because it had
  /// more parallelism. Sleeping or ready residents contribute nothing until
  /// they actually run. An unknown class or unknown cluster fails closed.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime. The cluster
  // lists link only indices of `cpus`.
  @_semantics("tarwin.context.any")
  public borrowing func runningFrequencyBoost(
    cluster: UInt32, now: UInt64, policy: FrequencyBoostPolicy
  ) -> UInt32? {
    guard var cpuIndex = firstCPU(inCluster: cluster) else { return nil }
    var result = UInt32(0)
    while true {
      if let qos = unsafe cpus[cpuIndex].heart.pointee.runningEffectiveClass(now: now) {
        guard let boost = policy.boost(for: qos) else { return nil }
        result = max(result, boost)
      }
      guard let next = cpuAfterInCluster(cpuIndex) else { break }
      cpuIndex = next
    }
    return result
  }

  /// Measure aggregate utilization of every CPU in one cluster from their
  /// cumulative scheduler execution counters. `samples` is caller-owned
  /// storage indexed exactly like `cpus`; a nil entry starts at that queue's
  /// zero-execution initialization sample. Each CPU's windows are weighted by
  /// its machine-reference capacity: the aggregate is the exact fraction of
  /// the cluster's capacity the windows consumed, so a little CPU fully busy
  /// raises the frequency less than a big CPU fully busy on a heterogeneous
  /// frequency domain, idle capacity widening the denominator in proportion
  /// to what it could have done. Equal capacities cancel exactly, leaving the
  /// homogeneous measure unchanged. The sums are accumulated and divided in
  /// 192-bit arithmetic: thousands of CPUs, full-resolution nanosecond
  /// windows and full-range capacities cannot overflow or be clamped into a
  /// false frequency decision. Every input is validated before the first
  /// caller sample is replaced; failure leaves the complete window intact
  /// for a later retry.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime. `samples.count
  // == cpus.count` is checked, and the cluster lists link only indices of
  // `cpus`.
  @_semantics("tarwin.context.any")
  public borrowing func measureClusterUtilizationPpb(
    cluster: UInt32, now: UInt64,
    samples: UnsafeMutableBufferPointer<SchedulerCPUUtilizationSample?>
  ) -> UInt32? {
    guard unsafe samples.count == cpus.count, var cpuIndex = firstCPU(inCluster: cluster)
    else { return nil }
    var numerator = Wide192()
    var denominator = Wide192()
    while true {
      guard let current = unsafe cpus[cpuIndex].heart.pointee.utilizationSample(now: now)
      else { return nil }
      let earlier = unsafe samples[cpuIndex] ?? cpus[cpuIndex].heart.pointee.initialUtilizationSample()
      let capacity = unsafe cpus[cpuIndex].capacity
      guard let window = current.windowSince(earlier), window.busyNS <= window.elapsedNS,
        numerator.addProduct(value: window.busyNS, factor: capacity),
        denominator.addProduct(value: window.elapsedNS, factor: capacity)
      else { return nil }
      guard let next = cpuAfterInCluster(cpuIndex) else { break }
      cpuIndex = next
    }
    guard let ppb = weightedUtilizationPpbWide192(
      numerator: numerator, denominator: denominator),
      let first = firstCPU(inCluster: cluster)
    else { return nil }
    cpuIndex = first
    while true {
      // Validation used this same monotonic instant and no queue mutation can
      // interpose under the composition lock; a repeated sample is the same
      // value and avoids a second parallel validation array.
      guard let current = unsafe cpus[cpuIndex].heart.pointee.utilizationSample(now: now)
      else { return nil }
      unsafe samples[cpuIndex] = current
      guard let next = cpuAfterInCluster(cpuIndex) else { break }
      cpuIndex = next
    }
    return ppb
  }

  /// Compose scheduler-measured cluster utilization directly into the
  /// frequency governor. This is the intrinsic section 12.7 path: no
  /// architecture-specific profiler or resident-thread scan supplies busy
  /// time. The caller applies the returned operating point to frequency
  /// hardware. Measurement failure leaves caller snapshots unchanged, while
  /// the governor itself commits utilization and selection transactionally.
  // Invariant: Passes the caller's sample and point buffers on unchanged;
  // `measureClusterUtilizationPpb` checks the sample count and
  // `selectFrequency` reads points through their own indices.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func updateClusterFrequencyGovernor(
    cluster: UInt32, now: UInt64,
    utilizationSamples: UnsafeMutableBufferPointer<SchedulerCPUUtilizationSample?>,
    workIntervalPpb: UInt32, points: UnsafeBufferPointer<FrequencyPoint>,
    thermalCeilingHz: UInt64, boostPolicy: FrequencyBoostPolicy,
    governor: inout ClusterFrequencyGovernor
  ) -> Int? {
    guard let boost = runningFrequencyBoost(cluster: cluster, now: now, policy: boostPolicy),
      let utilization = unsafe measureClusterUtilizationPpb(
        cluster: cluster, now: now, samples: utilizationSamples)
    else { return nil }
    return unsafe governor.updateMeasured(
      utilizationSamplePpb: utilization, qosBoostPpb: boost,
      workIntervalPpb: workIntervalPpb, points: points,
      thermalCeilingHz: thermalCeilingHz)
  }

  /// Compose the cluster frequency governor's utilization input with the
  /// boost of the contexts running at `now`. The caller owns busy/elapsed
  /// accounting-window measurement and applies the returned operating point
  /// to the cluster's frequency hardware. Failure in either input leaves the
  /// governor's accepted selection unchanged.
  // Invariant: Passes the caller's `points` buffer on unchanged;
  // `selectFrequency` reads it only through its own indices.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func updateClusterFrequencyGovernor(
    cluster: UInt32, now: UInt64, busyNS: UInt64, elapsedNS: UInt64,
    workIntervalPpb: UInt32, points: UnsafeBufferPointer<FrequencyPoint>,
    thermalCeilingHz: UInt64, boostPolicy: FrequencyBoostPolicy,
    governor: inout ClusterFrequencyGovernor
  ) -> Int? {
    guard let boost = runningFrequencyBoost(cluster: cluster, now: now, policy: boostPolicy)
    else { return nil }
    return unsafe governor.update(
      busyNS: busyNS, elapsedNS: elapsedNS, qosBoostPpb: boost,
      workIntervalPpb: workIntervalPpb, points: points, thermalCeilingHz: thermalCeilingHz)
  }

  /// Compose one active work interval directly into the frequency governor.
  /// With several concurrent intervals, the caller takes the maximum of this
  /// demand across them before update; this overload is the single-interval
  /// fast path and otherwise exactly the primitive composition above.
  // Invariant: Passes the caller's buffers on unchanged to the overload
  // above, which states their use.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func updateClusterFrequencyGovernor(
    cluster: UInt32, now: UInt64, busyNS: UInt64, elapsedNS: UInt64,
    workInterval: borrowing WorkInterval, points: UnsafeBufferPointer<FrequencyPoint>,
    thermalCeilingHz: UInt64, boostPolicy: FrequencyBoostPolicy,
    governor: inout ClusterFrequencyGovernor
  ) -> Int? {
    guard let demand = workIntervalFrequencyDemand(
      cluster: cluster, interval: workInterval, now: now)
    else { return nil }
    return unsafe updateClusterFrequencyGovernor(
      cluster: cluster, now: now, busyNS: busyNS, elapsedNS: elapsedNS,
      workIntervalPpb: demand, points: points, thermalCeilingHz: thermalCeilingHz,
      boostPolicy: boostPolicy, governor: &governor)
  }

  /// The owner-resident form of the single-interval frequency composition.
  /// It is exact for an interval object owner that already serializes the
  /// scheduler's resident-owner projection: demand costs the interval's
  /// membership once, never membership multiplied by the frequency domain's
  /// width, and otherwise selects exactly as the scan form above.
  // Invariant: Passes the caller's buffers on unchanged to the primitive
  // composition above. `resident` is the owner's serialized non-escaping
  // projection of the same scheduler state this coordinator is serialized
  // under, answering nil for a thread outside the machine.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func updateClusterFrequencyGovernor(
    cluster: UInt32, now: UInt64, busyNS: UInt64, elapsedNS: UInt64,
    workInterval: borrowing WorkInterval, resident: (UInt64) -> Int?,
    points: UnsafeBufferPointer<FrequencyPoint>, thermalCeilingHz: UInt64,
    boostPolicy: FrequencyBoostPolicy,
    governor: inout ClusterFrequencyGovernor
  ) -> Int? {
    guard let demand = workIntervalFrequencyDemand(
      cluster: cluster, interval: workInterval, now: now, resident: resident)
    else { return nil }
    return unsafe updateClusterFrequencyGovernor(
      cluster: cluster, now: now, busyNS: busyNS, elapsedNS: elapsedNS,
      workIntervalPpb: demand, points: points, thermalCeilingHz: thermalCeilingHz,
      boostPolicy: boostPolicy, governor: &governor)
  }

  /// Admit a suspended deadline thread onto one explicit CPU while keeping
  /// the cluster ledger and per-CPU queue exactly paired. The job inputs are
  /// the job-side total excluding this new reservation and its tightest
  /// inherited cap. Cluster charging precedes queue creation; queue failure
  /// releases exactly that charge. Job-object charging remains the caller's
  /// cross-package transaction under the same composition lock.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime. `cpu` is
  // checked against `cpus.indices` before use.
  @_semantics("tarwin.context.any")
  public borrowing func createDeadline(
    thread: UInt64, cpu: Int, budget: UInt64, period: UInt64, deadline: UInt64,
    priority: Int = 0, slice: UInt64 = 3_000_000,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    ledger: inout DeadlineClusterLedger
  ) -> SchedulerDeadlineMutationOutcome {
    guard thread != 0, unsafe cpus.indices.contains(cpu) else {
      return deadlineRejection(thread == 0 ? .invalidRequest : .invalidCPU)
    }
    let request = reservationPpb(budget, period, deadline)
    guard request != 0 else { return deadlineRejection(.invalidRequest) }
    guard unsafe ledger.admit(
      request, into: cpus[cpu].cluster,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
    else { return deadlineRejection(.admissionRejected) }
    guard unsafe cpus[cpu].heart.pointee.createDeadline(
      id: thread, budget: budget, period: period, deadline: deadline,
      priority: priority, slice: slice,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: ledger.capacityPpb(of: cpus[cpu].cluster) ?? 0)
    else {
      _ = unsafe ledger.release(request, from: cpus[cpu].cluster)
      return deadlineRejection(.queueRejected)
    }
    return .admitted(cpu: cpu)
  }

  /// Replace a deadline reservation with matching cluster-ledger accounting.
  /// Both queue admission and ledger replacement are preflighted before any
  /// mutation. The job inputs exclude the reservation being replaced. Only
  /// queue state changes here: the owning processor dispatches its own heart
  /// after notification or local settlement, because machine register state is
  /// never switched through another processor's heart.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime. `cpu` is the
  // index `verifiedResident` accepted.
  @_semantics("tarwin.context.any")
  public borrowing func reclassifyDeadline(
    thread: UInt64, resident: Int, budget: UInt64, period: UInt64, deadline: UInt64, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    ledger: inout DeadlineClusterLedger
  ) -> SchedulerDeadlineMutationOutcome {
    guard thread != 0 else { return deadlineRejection(.invalidRequest) }
    let request = reservationPpb(budget, period, deadline)
    guard request != 0 else { return deadlineRejection(.invalidRequest) }
    guard let cpu = verifiedResident(thread, resident) else {
      return deadlineRejection(.unknownThread)
    }
    guard let old = unsafe cpus[cpu].heart.pointee.realtimeReservationPpb(of: thread) else {
      return deadlineRejection(.unknownThread)
    }
    guard unsafe cpus[cpu].heart.pointee.canReclassifyDeadline(
      thread, budget: budget, period: period, deadline: deadline, now: now,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: ledger.capacityPpb(of: cpus[cpu].cluster) ?? 0),
      unsafe ledger.canReplace(
        old, with: request, in: cpus[cpu].cluster,
        jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
    else { return deadlineRejection(.admissionRejected) }
    guard unsafe ledger.replace(
      old, with: request, in: cpus[cpu].cluster,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
    else { return deadlineRejection(.ledgerRejected) }
    guard unsafe cpus[cpu].heart.pointee.reclassifyDeadline(
      thread, budget: budget, period: period, deadline: deadline, now: now,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: ledger.capacityPpb(of: cpus[cpu].cluster) ?? 0)
    else {
      _ = unsafe ledger.replace(
        request, with: old, in: cpus[cpu].cluster,
        jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
      return deadlineRejection(.queueRejected)
    }
    return .reclassified(cpu: cpu)
  }

  /// Change a live thread's non-realtime base class, revoking any deadline
  /// reservation first. The queue repays the reservation before the cluster
  /// ledger releases it, matching teardown order. Job-object release remains
  /// the caller's cross-package transaction under the same composition lock.
  /// Only queue state changes here; the owning processor performs any machine
  /// dispatch itself after notification or local settlement.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime. `cpu` is the
  // index `verifiedResident` accepted.
  @_semantics("tarwin.context.any")
  public borrowing func reclassify(
    thread: UInt64, resident: Int, qos: UInt8, now: UInt64,
    ledger: inout DeadlineClusterLedger
  ) -> SchedulerDeadlineMutationOutcome {
    guard thread != 0, (SchedClass.background...SchedClass.interactive).contains(qos) else {
      return deadlineRejection(.invalidRequest)
    }
    guard let cpu = verifiedResident(thread, resident) else {
      return deadlineRejection(.unknownThread)
    }
    guard let reservation = unsafe cpus[cpu].heart.pointee.realtimeReservationPpb(of: thread) else {
      return deadlineRejection(.unknownThread)
    }
    guard unsafe reservation == 0 || ledger.canRelease(reservation, from: cpus[cpu].cluster) else {
      return deadlineRejection(.ledgerRejected)
    }
    guard unsafe cpus[cpu].heart.pointee.canReclassify(thread, qos: qos, now: now),
      unsafe cpus[cpu].heart.pointee.reclassify(thread, qos: qos, now: now)
    else { return deadlineRejection(.queueRejected) }
    if reservation != 0 {
      _ = unsafe ledger.release(reservation, from: cpus[cpu].cluster)
    }
    return .reclassified(cpu: cpu)
  }

  /// Change a live thread's relative priority and requested slice on the CPU
  /// where it is resident. EEVDF service already consumed is accounted under
  /// the old weight before the new one takes effect; the exact fractional
  /// carry is part of the queue's migration state, so the mutation survives
  /// later movement without drift. Only queue state changes here; the owning
  /// processor performs any machine dispatch itself.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime. `cpu` is the
  // index `verifiedResident` accepted.
  @_semantics("tarwin.context.any")
  public borrowing func setPriorityAndSlice(
    thread: UInt64, resident: Int, priority: Int, slice: UInt64, now: UInt64
  ) -> SchedulerDeadlineMutationOutcome {
    guard thread != 0 else { return deadlineRejection(.invalidRequest) }
    guard let cpu = verifiedResident(thread, resident) else {
      return deadlineRejection(.unknownThread)
    }
    guard unsafe cpus[cpu].heart.pointee.canSetPriorityAndSlice(
      thread, priority: priority, slice: slice, now: now),
      unsafe cpus[cpu].heart.pointee.setPriorityAndSlice(
        thread, priority: priority, slice: slice, now: now)
    else { return deadlineRejection(.queueRejected) }
    return .reclassified(cpu: cpu)
  }

  /// Remove a thread and release its exact cluster reservation. Ledger
  /// release is preflighted before queue removal, so an inconsistent ledger
  /// cannot orphan the queue state; under the composition lock the release
  /// after successful removal cannot fail.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime. `cpu` is the
  // index `verifiedResident` accepted.
  @_semantics("tarwin.context.any")
  public borrowing func removeThread(
    _ thread: UInt64, resident: Int, now: UInt64, ledger: inout DeadlineClusterLedger
  ) -> SchedulerDeadlineMutationOutcome {
    guard thread != 0 else { return deadlineRejection(.invalidRequest) }
    guard let cpu = verifiedResident(thread, resident) else {
      return deadlineRejection(.unknownThread)
    }
    guard let reservation = unsafe cpus[cpu].heart.pointee.realtimeReservationPpb(of: thread) else {
      return deadlineRejection(.unknownThread)
    }
    guard unsafe reservation == 0 || ledger.canRelease(reservation, from: cpus[cpu].cluster) else {
      return deadlineRejection(.ledgerRejected)
    }
    guard let transition = unsafe cpus[cpu].heart.pointee.remove(thread, now: now) else {
      return deadlineRejection(.removalRejected)
    }
    if reservation != 0 {
      _ = unsafe ledger.release(reservation, from: cpus[cpu].cluster)
    }
    return .removed(cpu: cpu, transition: transition)
  }

  @_semantics("tarwin.context.any")
  private func rejection(_ reason: SchedulerWakeRejection) -> SchedulerWakeOutcome {
    .rejected(reason)
  }

  /// Core-placement demand floor from one work interval's completion history.
  /// The interval's remaining-work estimate is work the member itself may have
  /// to execute, so it is a floor over the caller's independent thread demand
  /// rather than an additive second charge. A nonmember is invalid evidence:
  /// placement cannot silently fall back to an interval-unaware choice after
  /// the caller asked for this interval composition.
  @_semantics("tarwin.context.any")
  public borrowing func workIntervalPlacementDemand(
    thread: UInt64, baseDemand: UInt32, interval: borrowing WorkInterval, now: UInt64
  ) -> UInt32? {
    guard interval.containsMember(thread) else { return nil }
    return max(baseDemand, interval.demand(thread, now: now))
  }

  /// Wake one interval member using the interval-aware demand floor. With
  /// several concurrent intervals, the owner takes the maximum of their
  /// placement demands into `baseDemand` first; this single-interval overload
  /// then applies the same maximum without summing shared work twice. Every
  /// admission, migration and hard-placement rule is exactly the primitive
  /// wake operation's.
  // Invariant: Passes the caller's buffers on unchanged to the overload
  // below, which checks their counts.
  @_semantics("tarwin.context.any")
  public borrowing func wake(
    thread: UInt64, resident: Int, now: UInt64, job: UInt64, requiredFeatures: UInt64,
    baseDemand: UInt32, workInterval: borrowing WorkInterval,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    environments: UnsafeBufferPointer<SchedulerCPUEnvironment>,
    ledger: inout DeadlineClusterLedger, owedAt: UInt64 = .max,
    energyEvaluation: ((Int, UInt32) -> SchedulerWakeEnergyEvaluation?)? = nil,
    migrateMachineFrame: (UInt64, Int, Int) -> Bool
  ) -> SchedulerWakeOutcome {
    guard let demand = workIntervalPlacementDemand(
      thread: thread, baseDemand: baseDemand, interval: workInterval, now: now)
    else { return rejection(.invalidRequest) }
    return unsafe wake(
      thread: thread, resident: resident, now: now, job: job,
      requiredFeatures: requiredFeatures,
      demand: demand, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb,
      entitled: entitled, environments: environments,
      ledger: &ledger, owedAt: owedAt, energyEvaluation: energyEvaluation,
      migrateMachineFrame: migrateMachineFrame)
  }

  /// What one wake asks of a candidate CPU; fixed for the whole selection.
  private struct WakeQuery {
    let thread: UInt64
    let source: Int
    let now: UInt64
    let job: UInt64
    let requiredFeatures: UInt64
    let demand: UInt32
    let qos: UInt8
    let jobUsedPpb: UInt64
    let jobLimitPpb: UInt64
    let entitled: Bool
    let migration: BootstrapCPU.Migration
    let relaxSiblingRule: Bool
    /// Exact energy evaluation of one CPU for this wake's demand, or nil
    /// when the machine has no normalized performance-state evidence there.
    let energyEvaluation: ((Int, UInt32) -> SchedulerWakeEnergyEvaluation?)?
  }

  /// The part of section 12.6's ranking that is the same for every CPU of a
  /// placement class: whether the class meets demand, its capacity when it
  /// does not, whether a Utility thread prefers it, and its energy. Load and
  /// CPU index break ties inside a tier of equal keys.
  private struct WakeTier {
    let meets: Bool
    let capacity: UInt32
    let preferred: Bool
    let energy: UInt32

    /// The order `selectWakeCPU` gives two CPUs that differ in a static
    /// property.
    @_semantics("tarwin.context.any")
    func before(_ other: WakeTier) -> Bool {
      if meets != other.meets { return meets }
      if capacity != other.capacity { return capacity > other.capacity }
      if preferred != other.preferred { return preferred }
      return energy < other.energy
    }

    @_semantics("tarwin.context.any")
    func same(_ other: WakeTier) -> Bool { !before(other) && !other.before(self) }
  }

  /// The tier of placement class `c` for one wake, or nil when no CPU of the
  /// class can ever take the thread: missing features, or a Background thread
  /// on a performance core of a machine that has efficiency cores.
  // Invariant: `c` is below `classCount`, so `classStart[c]` is a board slot
  // and `slotCPU` maps it to an index of `cpus`.
  @_semantics("tarwin.context.any")
  private func wakeTier(ofClass c: Int, _ query: WakeQuery) -> WakeTier? {
    wakeTier(ofSlot: Int(classStart[c]), query)
  }

  /// The tier of the placement class board slot `slot` belongs to.
  // Invariant: `slot` is a board slot, so `slotCPU` maps it to an index of
  // `cpus`.
  @_semantics("tarwin.context.any")
  private func wakeTier(ofSlot slot: Int, _ query: WakeQuery) -> WakeTier? {
    let cpu = unsafe cpus[Int(slotCPU[slot])]
    guard cpu.features & query.requiredFeatures == query.requiredFeatures else { return nil }
    if hasEfficiencyCores, !cpu.efficiency, query.qos == SchedClass.background { return nil }
    if let evaluation = query.energyEvaluation?(Int(slotCPU[slot]), query.demand) {
      // A malformed evaluation is not evidence for a cheaper machine state;
      // fail the class closed rather than silently falling back to static
      // energy after the composition claimed exact performance tables.
      guard evaluation.isValid(forDemand: query.demand) else { return nil }
      return WakeTier(
        meets: evaluation.meetsDemand,
        capacity: evaluation.meetsDemand ? 0 : evaluation.machineCapacityPpb,
        preferred: query.qos == SchedClass.utility && cpu.efficiency,
        energy: evaluation.energyCost)
    }
    let meets = cpu.capacity >= query.demand
    return WakeTier(
      meets: meets, capacity: meets ? 0 : cpu.capacity,
      preferred: query.qos == SchedClass.utility && cpu.efficiency, energy: cpu.energy)
  }

  /// Whether `cpu` may take the woken thread now, by exactly the rules
  /// `selectWakeCPU` applies to an offer: section 12.6's hard filters on the
  /// CPU's published state and environment, and for a CPU other than the
  /// resident one the queue's own migration admission and the deadline
  /// ledger's room for the reservation.
  // Invariant: `cpu` is an index of `cpus`, which the initializer validated
  // and whose hearts the caller keeps alive and serialized under the
  // composition lock; `environments.count == cpus.count` was checked by
  // `wake` before any candidate is examined.
  @_semantics("tarwin.context.any")
  private func wakeCandidateAllowed(
    _ cpu: Int, _ query: WakeQuery,
    environments: UnsafeBufferPointer<SchedulerCPUEnvironment>,
    ledger: borrowing DeadlineClusterLedger
  ) -> Bool {
    let environment = unsafe environments[cpu]
    let slot = Int(cpuSlot[cpu])
    guard environment.online else {
      // The environment is the authority; stop offering this CPU until the
      // hotplug path reports it back.
      board.setOnline(slot: slot, false)
      return false
    }
    let reference = unsafe cpus[cpu]
    var siblingJob = environment.runningSiblingJob
    if query.relaxSiblingRule, reference.isolatedSiblings,
      unsafe reference.heart.pointee.enforcesCoreIsolation
    {
      siblingJob = 0
    }
    let offer = CpuOffer(
      online: true, features: reference.features, capacity: reference.capacity,
      energy: reference.energy, load: board.load(slot: slot),
      efficiency: reference.efficiency, idle: !board.isRunning(slot: slot),
      thermalHeadroom: environment.thermalHeadroom, runningSiblingJob: siblingJob,
      isolatedSiblings: reference.isolatedSiblings)
    guard
      cpuEligible(
        offer, query.requiredFeatures, query.job, query.qos, 0, hasEfficiencyCores)
    else { return false }
    guard cpu != query.source else { return true }
    guard unsafe reference.heart.pointee.canImportMigration(
      query.migration, now: query.now, jobUsedPpb: query.jobUsedPpb,
      jobLimitPpb: query.jobLimitPpb, entitled: query.entitled,
      clusterCapacityPpb: ledger.capacityPpb(of: reference.cluster) ?? 0)
    else { return false }
    let reservation = query.migration.realtimeReservationPpb
    return unsafe reservation == 0
      || ledger.canMove(reservation, from: cpus[query.source].cluster, to: reference.cluster)
  }

  /// One usable member of a placement class, together with the evidence the
  /// global wake ranking compares. Unloaded members use exact zero load; a
  /// loaded member carries the board publication it was compared by.
  private struct WakeCandidateChoice {
    let cpu: Int
    let tier: WakeTier
    let unloaded: Bool
    let load: UInt32

    /// The order `selectWakeCPU` gives two already admitted candidates. A
    /// better placement-class tier dominates every dynamic fact; inside one
    /// tier an unloaded CPU beats every loaded one, unloaded CPUs tie by CPU
    /// index, and loaded ones are least-loaded first with the lower CPU on a
    /// tie.
    @_semantics("tarwin.context.any")
    func before(_ other: Self) -> Bool {
      if tier.before(other.tier) { return true }
      if other.tier.before(tier) { return false }
      if unloaded != other.unloaded { return unloaded }
      if unloaded { return cpu < other.cpu }
      if load != other.load { return load < other.load }
      return cpu < other.cpu
    }
  }

  /// The best usable member of one contiguous board-slot range for one wake
  /// or cluster-balance migration, applying the bounded unloaded probes and
  /// loaded sample of tier-aware selection. When `includeResident` is true
  /// the resident CPU is also one extra candidate of its own range even when
  /// the moving sample misses it, exactly as a wake never overlooks the queue
  /// the thread already rests on. Periodic balancing passes false because the
  /// donor itself is never a destination. The range's energy or static
  /// evidence is evaluated once by the caller and passed as `tier`; dynamic
  /// member evidence remains the board and queue admission state.
  // Invariant: `start..<end` lies inside the board's slots, so `slotCPU`
  // yields indices of `cpus`.
  @_semantics("tarwin.context.any")
  private func wakeRangeCandidate(
    from start: Int, below end: Int, tier: WakeTier, includeResident: Bool,
    _ query: WakeQuery,
    environments: UnsafeBufferPointer<SchedulerCPUEnvironment>,
    ledger: borrowing DeadlineClusterLedger
  ) -> WakeCandidateChoice? {
    let size = end - start
    guard size > 0 else { return nil }

    var from = start
    var probes = 0
    while probes < Self.unloadedProbeLimit,
      let slot = board.firstUnloadedOnline(from: from, below: end)
    {
      let cpu = Int(slotCPU[slot])
      if (includeResident || cpu != query.source),
        unsafe wakeCandidateAllowed(cpu, query, environments: environments, ledger: ledger)
      {
        return WakeCandidateChoice(cpu: cpu, tier: tier, unloaded: true, load: 0)
      }
      probes += 1
      from = slot + 1
    }

    let samples = min(size, Self.loadedSampleLimit)
    // A range larger than the sample is entered at a point that moves with
    // the thread and the instant, so successive selections spread over it
    // instead of comparing the same few CPUs.
    let offset = size <= Self.loadedSampleLimit
      ? 0
      : Int(
        (query.thread &* 0x9E37_79B9_7F4A_7C15 &+ query.now &* 0xC2B2_AE3D_27D4_EB4F) >> 33
      ) % size
    let sourceSlot = Int(cpuSlot[query.source])
    let includeSource = includeResident && sourceSlot >= start && sourceSlot < end
    var chosen: Int?
    var chosenLoad = UInt32.max
    for k in 0..<(samples + (includeSource ? 1 : 0)) {
      let slot = k < samples ? start + (offset + k) % size : sourceSlot
      let cpu = Int(slotCPU[slot])
      guard includeResident || cpu != query.source else { continue }
      let load = board.load(slot: slot)
      guard load < chosenLoad || (load == chosenLoad && cpu < chosen ?? .max),
        unsafe wakeCandidateAllowed(cpu, query, environments: environments, ledger: ledger)
      else { continue }
      chosen = cpu
      chosenLoad = load
    }
    guard let chosen else { return nil }
    return WakeCandidateChoice(cpu: chosen, tier: tier, unloaded: false, load: chosenLoad)
  }

  /// The best usable member of one placement class for one wake. The class's
  /// tier is evaluated once by the caller; this is the bounded member probe
  /// of `wakeRangeCandidate` with the resident CPU included.
  // Invariant: `c` is below `classCount`, so its board-slot range is valid.
  @_semantics("tarwin.context.any")
  private func wakeClassCandidate(
    ofClass c: Int, tier: WakeTier, _ query: WakeQuery,
    environments: UnsafeBufferPointer<SchedulerCPUEnvironment>,
    ledger: borrowing DeadlineClusterLedger
  ) -> WakeCandidateChoice? {
    unsafe wakeRangeCandidate(
      from: Int(classStart[c]), below: Int(classStart[c + 1]), tier: tier,
      includeResident: true, query, environments: environments, ledger: ledger)
  }

  /// Choose the wake CPU in `selectWakeCPU`'s order without visiting every
  /// CPU. Every placement class contributes at most one bounded-probe
  /// candidate, evaluated exactly once: its first usable unloaded member
  /// when the probe reaches one, otherwise the least-loaded of the resident
  /// CPU and the class's bounded rotating sample. The candidates are then
  /// ranked directly by class tier, unloaded state, load and CPU index. This
  /// preserves the tier-by-tier result without re-scanning and re-evaluating
  /// every class once per losing tier, whose quadratic worst case an
  /// all-distinct machine at the section 32 ceiling cannot afford. A class
  /// with no usable CPU simply contributes nothing.
  ///
  /// Up to which of several equally ranked unloaded CPUs wins (`selectWakeCPU`
  /// takes the lowest CPU), the result is `selectWakeCPU`'s whenever each class of the
  /// winning tier either has an unloaded CPU that passes within
  /// `unloadedProbeLimit` candidates or is no larger than
  /// `loadedSampleLimit`. Beyond that it is a legal CPU of the best tier
  /// that is at least as lightly loaded as the sample; idle pull and
  /// periodic balance (section 12.8) even out what the sample missed.
  // Invariant: Every class index is below `classCount` and every slot inside
  // the class's range, so `slotCPU` yields indices of `cpus`; `query.source`
  // is the resident CPU `wake` validated.
  @_semantics("tarwin.context.any")
  private func selectWakeDestination(
    _ query: WakeQuery,
    environments: UnsafeBufferPointer<SchedulerCPUEnvironment>,
    ledger: borrowing DeadlineClusterLedger
  ) -> Int? {
    guard query.job != 0, (SchedClass.background...SchedClass.deadline).contains(query.qos)
    else { return nil }
    var best: WakeCandidateChoice?
    for c in 0..<classCount {
      guard let tier = wakeTier(ofClass: c, query) else { continue }
      // A worse tier can never displace an admitted candidate of a better
      // one, so its members need no dynamic probe at all.
      if let old = best, old.tier.before(tier) { continue }
      guard let candidate = unsafe wakeClassCandidate(
        ofClass: c, tier: tier, query, environments: environments, ledger: ledger)
      else { continue }
      guard let old = best else {
        best = candidate
        continue
      }
      if candidate.before(old) { best = candidate }
    }
    return best?.cpu
  }

  /// Wake one sleeping or suspended thread on the CPU selected by section
  /// 12.6. `resident` is the CPU whose queue holds the thread, as its owner
  /// recorded at creation and at each migration; a thread that is not there
  /// is unknown. Ready, running, receiving and serving threads are not
  /// wakeable; their queue state remains untouched. CPUs that cannot import
  /// the exact migration or cannot hold its deadline reservation are excluded
  /// before ranking, so admission failure does not leave the thread without
  /// the next-best legal CPU.
  /// `owedAt` is the instant the wake-up was owed when that is before `now`
  /// (a timer's deadline); the section 12.11 measures count from it.
  /// `energyEvaluation` supplies exact normalized performance-state evidence
  /// for one CPU representative and demand. It is called only for placement
  /// classes the selection examines; nil keeps the boot capacity/energy
  /// summary as that CPU's evidence.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime.
  // `environments.count == cpus.count` and `resident` being one of
  // `cpus.indices` are checked first; the destination is an index
  // `selectWakeDestination` returned.
  @_semantics("tarwin.context.any")
  public borrowing func wake(
    thread: UInt64, resident: Int, now: UInt64, job: UInt64, requiredFeatures: UInt64,
    demand: UInt32, jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    environments: UnsafeBufferPointer<SchedulerCPUEnvironment>,
    ledger: inout DeadlineClusterLedger, owedAt: UInt64 = .max,
    energyEvaluation: ((Int, UInt32) -> SchedulerWakeEnergyEvaluation?)? = nil,
    migrateMachineFrame: (UInt64, Int, Int) -> Bool
  ) -> SchedulerWakeOutcome {
    guard thread != 0, job != 0 else { return rejection(.invalidRequest) }
    guard unsafe environments.count == cpus.count else {
      return rejection(.invalidConfiguration)
    }
    guard unsafe cpus.indices.contains(resident) else { return rejection(.unknownThread) }
    let source = resident
    let sourceResidence = unsafe cpus[source].heart.pointee.residence(of: thread)
    guard sourceResidence != .absent else { return rejection(.unknownThread) }
    guard sourceResidence == .sleeping || sourceResidence == .suspended else {
      return rejection(.notRunnable(cpu: source))
    }
    // The run queue applies section 25.8's sibling rule at dispatch from the
    // job recorded here; the record travels with the thread's queue state.
    guard unsafe cpus[source].heart.pointee.assignJob(thread, job: job) else {
      return rejection(.snapshotFailed(cpu: source))
    }
    guard let migration = unsafe cpus[source].heart.pointee.migrationSnapshot(thread, now: now) else {
      return rejection(.snapshotFailed(cpu: source))
    }
    if unsafe environments[source].online { board.setOnline(slot: Int(cpuSlot[source]), true) }

    let reservation = migration.realtimeReservationPpb
    var chosen = unsafe selectWakeDestination(
      WakeQuery(
        thread: thread, source: source, now: now, job: job,
        requiredFeatures: requiredFeatures, demand: demand,
        qos: migration.effectiveSchedulingClass, jobUsedPpb: jobUsedPpb,
        jobLimitPpb: jobLimitPpb, entitled: entitled, migration: migration,
        relaxSiblingRule: false, energyEvaluation: energyEvaluation),
      environments: environments, ledger: ledger)
    if chosen == nil {
      // Every core that could take the thread executes another job. Where
      // the run queue itself enforces the sibling rule the thread may still
      // be queued there: it is held off the CPU and claims the core's turn
      // under section 12.2's precedence, instead of never becoming runnable.
      chosen = unsafe selectWakeDestination(
        WakeQuery(
          thread: thread, source: source, now: now, job: job,
          requiredFeatures: requiredFeatures, demand: demand,
          qos: migration.effectiveSchedulingClass, jobUsedPpb: jobUsedPpb,
          jobLimitPpb: jobLimitPpb, entitled: entitled, migration: migration,
          relaxSiblingRule: true, energyEvaluation: energyEvaluation),
        environments: environments, ledger: ledger)
    }
    guard let destination = chosen else { return rejection(.noEligibleCPU) }

    if destination == source {
      guard let transition = unsafe cpus[source].heart.pointee.wake(thread, now: now, owedAt: owedAt) else {
        return rejection(.wakeRejected(cpu: source))
      }
      return .woke(cpu: source, transition: transition)
    }

    let movesMachineFrame = sourceResidence == .sleeping
    if movesMachineFrame && !migrateMachineFrame(thread, source, destination) {
      return rejection(.machineFrameMigrationFailed(from: source, to: destination))
    }

    guard unsafe cpus[source].heart.pointee.exportMigration(migration, now: now) else {
      if movesMachineFrame { _ = migrateMachineFrame(thread, destination, source) }
      return rejection(.queueMigrationFailed(from: source, to: destination))
    }
    guard unsafe cpus[destination].heart.pointee.importMigration(
      migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb,
      entitled: entitled,
      clusterCapacityPpb: ledger.capacityPpb(of: cpus[destination].cluster) ?? 0,
      arrivingFrom: cpus[source].heart.pointee.cpuIdentity) != nil
    else {
      _ = unsafe cpus[source].heart.pointee.importMigration(
        migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb,
        entitled: entitled, clusterCapacityPpb: ledger.capacityPpb(of: cpus[source].cluster) ?? 0)
      if movesMachineFrame { _ = migrateMachineFrame(thread, destination, source) }
      return rejection(.queueMigrationFailed(from: source, to: destination))
    }
    if reservation != 0 {
      // The composition lock makes this exact move impossible to fail after
      // the preflight above; mirror pull migration and keep the ledger move
      // after the destination queue owns the reservation.
      _ = unsafe ledger.move(reservation, from: cpus[source].cluster, to: cpus[destination].cluster)
    }

    guard let transition = unsafe cpus[destination].heart.pointee.wake(thread, now: now, owedAt: owedAt) else {
      return rejection(.wakeRejected(cpu: destination))
    }
    return .migrated(from: source, to: destination, transition: transition)
  }

  @_semantics("tarwin.context.any")
  private func balanceRejection(_ reason: SchedulerBalanceRejection) -> SchedulerBalanceOutcome {
    .rejected(reason)
  }

  /// Commit one preflighted ready migration. Machine-frame ownership moves
  /// before queue state; export or import failure rolls ownership back in the
  /// opposite order when the frame move happened. Ledger movement remains
  /// after the destination owns the reservation, as preflight makes it exact.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime. Callers pass
  // `source` and `destination` as CPU indices they took from `cpus.indices`,
  // the cluster lists or a plan over per-CPU buffers.
  @_semantics("tarwin.context.any")
  private borrowing func migrateReadyThread(
    _ thread: UInt64, migration: BootstrapCPU.Migration,
    from source: Int, to destination: Int, now: UInt64,
    placement: SchedulerThreadPlacement,
    ledger: inout DeadlineClusterLedger,
    migrateMachineFrame: (UInt64, Int, Int) -> Bool
  ) -> SchedulerBalanceOutcome {
    let reservation = migration.realtimeReservationPpb
    let destinationCapacity = unsafe ledger.capacityPpb(of: cpus[destination].cluster) ?? 0
    let sourceCapacity = unsafe ledger.capacityPpb(of: cpus[source].cluster) ?? 0
    guard migrateMachineFrame(thread, source, destination) else {
      return balanceRejection(.machineFrameMigrationFailed(from: source, to: destination))
    }
    guard unsafe cpus[source].heart.pointee.exportMigration(migration, now: now) else {
      _ = migrateMachineFrame(thread, destination, source)
      return balanceRejection(.queueMigrationFailed(from: source, to: destination))
    }
    guard let transition = unsafe cpus[destination].heart.pointee.importMigration(
      migration, now: now, jobUsedPpb: placement.jobUsedPpb,
      jobLimitPpb: placement.jobLimitPpb, entitled: placement.entitled,
      clusterCapacityPpb: destinationCapacity,
      arrivingFrom: cpus[source].heart.pointee.cpuIdentity)
    else {
      _ = unsafe cpus[source].heart.pointee.importMigration(
        migration, now: now, jobUsedPpb: placement.jobUsedPpb,
        jobLimitPpb: placement.jobLimitPpb, entitled: placement.entitled,
        clusterCapacityPpb: sourceCapacity)
      _ = migrateMachineFrame(thread, destination, source)
      return balanceRejection(.queueMigrationFailed(from: source, to: destination))
    }
    if reservation != 0 {
      _ = unsafe ledger.move(reservation, from: cpus[source].cluster, to: cpus[destination].cluster)
    }
    return .migrated(thread: thread, from: source, to: destination, transition: transition)
  }

  /// The CPUs an idle pull may take work from, busiest first.
  private struct PullDonors {
    var cpu = InlineArray<8, UInt16>(repeating: 0)
    var load = InlineArray<8, UInt32>(repeating: 0)
    var count = 0

    @_semantics("tarwin.context.any")
    init() {}

    /// Remove and return the busiest donor, the lower CPU on a tie.
    @_semantics("tarwin.context.any")
    mutating func takeBusiest() -> Int? {
      guard count != 0 else { return nil }
      var best = 0
      for i in 1..<count
      where load[i] > load[best] || (load[i] == load[best] && cpu[i] < cpu[best]) {
        best = i
      }
      let result = Int(cpu[best])
      count -= 1
      cpu[best] = cpu[count]
      load[best] = load[count]
      return result
    }
  }

  /// Collect up to `pullSampleLimit` online CPUs with waiting work whose
  /// cluster is, or is not, `cluster`. The scan enters the board's slot order
  /// at `offset` and wraps, so a machine with more waiting CPUs than the
  /// sample is not always relieved from its low end. The board's waiting
  /// summary skips every empty stretch directly: idle classes, segments and
  /// CPUs cost no scan steps. A waiting segment of the other cluster
  /// partition is skipped as one contiguous range after its first slot; only
  /// CPUs of the requested partition count against the four probes allowed
  /// per sample member. Donor discovery therefore scales with waiting
  /// segments it must skip and the bounded candidate sample, never with idle
  /// CPUs or empty placement divisions.
  // Invariant: `offset` is below the board's CPU count, so wrapping it into
  // the slot range needs no division; every slot the board returns is below
  // its CPU count, so `slotCPU` and `slotSegment` are in bounds and `slotCPU`
  // yields indices of `cpus`; `environments.count == cpus.count` was checked
  // by the caller.
  @_semantics("tarwin.context.any")
  private func collectPullDonors(
    _ donors: inout PullDonors, cluster: UInt32, inCluster: Bool, offset: Int,
    idleCPU: Int, environments: UnsafeBufferPointer<SchedulerCPUEnvironment>
  ) {
    let count = board.cpuCount
    var probes = 0
    var pass = 0
    while pass < 2 {
      var from = pass == 0 ? offset : 0
      let limit = pass == 0 ? count : offset
      while donors.count < Self.pullSampleLimit, probes < 4 * Self.pullSampleLimit,
        let slot = board.firstWaitingOnline(from: from, below: limit)
      {
        from = slot + 1
        let cpu = Int(slotCPU[slot])
        guard (unsafe cpus[cpu].cluster == cluster) == inCluster else {
          let endOfSegment = Int(segmentEnd[Int(slotSegment[slot])])
          from = min(endOfSegment, limit)
          continue
        }
        probes += 1
        guard cpu != idleCPU else { continue }
        guard unsafe environments[cpu].online else {
          // The environment is the authority; stop offering this CPU until
          // the hotplug path reports it back.
          board.setOnline(slot: slot, false)
          continue
        }
        donors.cpu[donors.count] = UInt16(cpu)
        donors.load[donors.count] = board.load(slot: slot)
        donors.count += 1
      }
      pass += 1
    }
  }

  /// Pull one dispatcher-selected ready thread into an idle CPU. Donor order
  /// is section 12.8's: the busiest CPU of the idle CPU's cluster that has a
  /// runnable thread waiting, then the busiest such CPU of the rest of the
  /// system. Donors come from the placement board's waiting index: empty
  /// CPUs, classes and segments cost no scan steps, and a run of waiting
  /// work in the other cluster partition is skipped one contiguous segment
  /// at a time rather than one CPU at a time. When more than
  /// `pullSampleLimit` CPUs of the cluster, or of the rest of the system,
  /// have waiting work, the busiest of a sample that size is taken (TS-110).
  /// The destination's hard placement,
  /// run-queue import capacity and deadline-ledger capacity are all
  /// preflighted before machine-frame ownership or queue state changes.
  /// `migrateMachineFrame` is called before export; false must mean frame
  /// ownership was left unchanged. The caller holds the scheduler composition
  /// lock.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime. `idleCPU` is
  // checked against `cpus.indices` and `environments.count == cpus.count`
  // first; every donor is an index `collectPullDonors` took from `slotCPU`.
  @_semantics("tarwin.context.any")
  public borrowing func pullIntoIdleCPU(
    _ idleCPU: Int, now: UInt64,
    environments: UnsafeBufferPointer<SchedulerCPUEnvironment>,
    ledger: inout DeadlineClusterLedger,
    placement: (UInt64, BootstrapCPU.Migration) -> SchedulerThreadPlacement,
    migrateMachineFrame: (UInt64, Int, Int) -> Bool
  ) -> SchedulerBalanceOutcome {
    guard unsafe cpus.indices.contains(idleCPU), unsafe environments.count == cpus.count
    else { return balanceRejection(.invalidConfiguration) }
    guard unsafe environments[idleCPU].online else {
      return balanceRejection(.destinationRejected(cpu: idleCPU))
    }
    guard unsafe cpus[idleCPU].heart.pointee.running == 0 else {
      return balanceRejection(.destinationNotIdle(cpu: idleCPU))
    }
    board.setOnline(slot: Int(cpuSlot[idleCPU]), true)

    let environment = unsafe environments[idleCPU]
    let destinationOffer = unsafe CpuOffer(
      online: environment.online,
      features: cpus[idleCPU].features,
      capacity: cpus[idleCPU].capacity,
      energy: cpus[idleCPU].energy,
      load: cpus[idleCPU].heart.pointee.runnableLoad,
      efficiency: cpus[idleCPU].efficiency,
      idle: cpus[idleCPU].heart.pointee.running == 0,
      thermalHeadroom: environment.thermalHeadroom,
      runningSiblingJob: environment.runningSiblingJob,
      isolatedSiblings: cpus[idleCPU].isolatedSiblings)
    let cluster = unsafe cpus[idleCPU].cluster
    let mix = (UInt64(idleCPU) &* 0x9E37_79B9_7F4A_7C15 &+ now &* 0xC2B2_AE3D_27D4_EB4F) >> 33

    // A placement-ineligible best thread must not strand runnable work behind
    // it. Walk the donor's candidates in dispatch order. Demand is a
    // preference here, not a hard placement rule: the first demand-fitting
    // candidate wins, while the first otherwise legal candidate remains the
    // fallback when no candidate fits this idle CPU. When the donor has no
    // candidate this idle CPU can legally import, the next busiest donor is
    // tried, the cluster's before the rest of the system's.
    var firstDonor: Int?
    var deferredRejection: SchedulerBalanceRejection?
    var stage = 0
    while stage < 2 {
      var donors = PullDonors()
      // The waiting bitmap itself finds the members of the cluster partition;
      // no empty placement class or segment between two waiting CPUs is
      // visited. Entering the whole board at a moving point preserves the
      // bounded sample's rotation without paying for the machine's empty
      // space.
      unsafe collectPullDonors(
        &donors, cluster: cluster, inCluster: stage == 0,
        offset: Int(mix % UInt64(cpus.count)), idleCPU: idleCPU,
        environments: environments)
      while let source = donors.takeBusiest() {
        if firstDonor == nil { firstDonor = source }
        var chosen: (thread: UInt64, migration: BootstrapCPU.Migration, placement: SchedulerThreadPlacement)?
        var fallback: (thread: UInt64, migration: BootstrapCPU.Migration, placement: SchedulerThreadPlacement)?
        let iterationValid = unsafe cpus[source].heart.pointee.forEachReadyMigrationCandidate(
          now: now, perClassLimit: Self.migrationVisitLimit
        ) {
          thread, migration in
          guard migration.isReady else { return true }
          let threadPlacement = placement(thread, migration)
          guard threadPlacement.job != 0 else {
            if deferredRejection == nil { deferredRejection = .invalidPlacement }
            return true
          }
          guard cpuEligible(
            destinationOffer, threadPlacement.requiredFeatures, threadPlacement.job,
            migration.effectiveSchedulingClass, 0, hasEfficiencyCores)
          else {
            if deferredRejection == nil { deferredRejection = .destinationRejected(cpu: idleCPU) }
            return true
          }
          let reservation = migration.realtimeReservationPpb
          guard unsafe cpus[idleCPU].heart.pointee.canImportMigration(
            migration, now: now, jobUsedPpb: threadPlacement.jobUsedPpb,
            jobLimitPpb: threadPlacement.jobLimitPpb, entitled: threadPlacement.entitled,
            clusterCapacityPpb: ledger.capacityPpb(of: cpus[idleCPU].cluster) ?? 0),
            unsafe reservation == 0
              || ledger.canMove(reservation, from: cpus[source].cluster, to: cpus[idleCPU].cluster)
          else {
            if deferredRejection == nil { deferredRejection = .destinationRejected(cpu: idleCPU) }
            return true
          }
          let candidate = (thread, migration, threadPlacement)
          if fallback == nil { fallback = candidate }
          guard unsafe threadPlacement.demand <= cpus[idleCPU].capacity else { return true }
          chosen = candidate
          return false
        }
        guard iterationValid else { return balanceRejection(.snapshotFailed(cpu: source)) }
        if let selected = chosen ?? fallback {
          return migrateReadyThread(
            selected.thread, migration: selected.migration, from: source, to: idleCPU, now: now,
            placement: selected.placement, ledger: &ledger,
            migrateMachineFrame: migrateMachineFrame)
        }
      }
      stage += 1
    }
    if let deferredRejection { return balanceRejection(deferredRejection) }
    if let firstDonor { return balanceRejection(.noMigratableThread(cpu: firstDonor)) }
    return balanceRejection(.noBalancingCandidate)
  }

  /// Choose where periodic balancing moves one thread inside its cluster:
  /// the CPU section 12.6 ranks first among the cluster's CPUs other than
  /// the donor that may take the thread, provided the move narrows the
  /// difference between the two: an unloaded CPU, or a loaded one at least
  /// two lighter than the donor. As in wake selection, every segment
  /// contributes at most one bounded-probe candidate after exactly one tier
  /// evaluation, and those candidates are ranked directly. This preserves
  /// tier-by-tier placement without re-scanning every segment once per
  /// losing tier. A candidate of the best tier that is not usefully lighter
  /// still ends the search, because a worse-ranked CPU cannot be a useful
  /// destination either.
  // Invariant: `firstSegment..<endSegment` are the segments of one cluster,
  // whose slot ranges lie inside the board, so `slotCPU` yields indices of
  // `cpus`; `query.source` is a donor `collectPullDonors` took from
  // `slotCPU`; `environments.count == cpus.count` was checked by
  // `balanceCluster`.
  @_semantics("tarwin.context.any")
  private func selectBalanceDestination(
    _ query: WakeQuery, firstSegment: Int, endSegment: Int, sourceLoad: UInt32,
    environments: UnsafeBufferPointer<SchedulerCPUEnvironment>,
    ledger: borrowing DeadlineClusterLedger
  ) -> Int? {
    guard query.job != 0, (SchedClass.background...SchedClass.deadline).contains(query.qos)
    else { return nil }
    var best: WakeCandidateChoice?
    for segment in firstSegment..<endSegment {
      let start = Int(segmentStart[segment])
      guard let tier = wakeTier(ofSlot: start, query) else { continue }
      // As for a wake, dynamic evidence of a worse tier cannot displace an
      // admitted candidate of a better one.
      if let old = best, old.tier.before(tier) { continue }
      guard let candidate = unsafe wakeRangeCandidate(
        from: start, below: Int(segmentEnd[segment]), tier: tier,
        includeResident: false, query, environments: environments, ledger: ledger)
      else { continue }
      guard let old = best else {
        best = candidate
        continue
      }
      if candidate.before(old) { best = candidate }
    }
    guard let chosen = best else { return nil }
    if chosen.unloaded { return sourceLoad != 0 ? chosen.cpu : nil }
    // A loaded destination is useful only when the move leaves the donor no
    // lighter than it: otherwise the two only exchange their loads, and the
    // next round moves the thread back.
    return chosen.load < sourceLoad && sourceLoad - chosen.load >= 2 ? chosen.cpu : nil
  }

  /// Move one dispatcher-selected ready thread from the busiest CPU of a
  /// cluster that has a runnable thread waiting to the best lower-load CPU of
  /// that same cluster. The caller owns the balance period. One invocation
  /// moves at most one exact migration snapshot; running threads remain on
  /// their CPU because their live machine frame cannot be represented as
  /// run-queue state, so a CPU whose only runnable thread is executing is not
  /// a donor.
  ///
  /// Donor and destination both come from the placement board, so the cost
  /// is governed by distinct placement segments rather than by how many CPUs
  /// share them (TS-112): when more than `pullSampleLimit` CPUs of the
  /// cluster have waiting work the busiest of a sample that size is the
  /// donor, and the destination is chosen as a wake chooses its CPU,
  /// restricted to the cluster with every segment evaluated once. When no
  /// thread of the busiest donor has a useful destination the next busiest
  /// is tried.
  /// `migrateMachineFrame` moves the quiesced ready frame before export;
  /// false must mean ownership was left unchanged.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime.
  // `environments.count == cpus.count` is checked first; every donor is an
  // index `collectPullDonors` took from `slotCPU`, and every destination one
  // `selectBalanceDestination` returned.
  @_semantics("tarwin.context.any")
  public borrowing func balanceCluster(
    _ cluster: UInt32, now: UInt64,
    environments: UnsafeBufferPointer<SchedulerCPUEnvironment>,
    ledger: inout DeadlineClusterLedger,
    placement: (UInt64, BootstrapCPU.Migration) -> SchedulerThreadPlacement,
    energyEvaluation: ((Int, UInt32) -> SchedulerWakeEnergyEvaluation?)? = nil,
    migrateMachineFrame: (UInt64, Int, Int) -> Bool
  ) -> SchedulerBalanceOutcome {
    guard cluster != .max, unsafe environments.count == cpus.count
    else { return balanceRejection(.invalidConfiguration) }
    guard cluster < UInt32(Self.maximumCPUs) else {
      return balanceRejection(.noBalancingCandidate)
    }
    let firstSegment = Int(clusterSegmentStart[Int(cluster)])
    let endSegment = Int(clusterSegmentStart[Int(cluster) + 1])
    let segments = endSegment - firstSegment
    guard segments > 0 else { return balanceRejection(.noBalancingCandidate) }

    // The board is entered at a point that moves with the cluster and the
    // instant, so a cluster with more waiting CPUs than the sample is not
    // always relieved from its low end. Empty segments cost no scan steps:
    // the waiting bitmap names the next donor candidate directly.
    let mix = (UInt64(cluster) &* 0x9E37_79B9_7F4A_7C15 &+ now &* 0xC2B2_AE3D_27D4_EB4F) >> 33
    var donors = PullDonors()
    unsafe collectPullDonors(
      &donors, cluster: cluster, inCluster: true,
      offset: Int(mix % UInt64(cpus.count)), idleCPU: -1,
      environments: environments)

    // Dispatcher order chooses among ready migrations, but placement can make
    // the best thread immovable while a lower-priority thread is movable. Try
    // the exact ready sequence until one has a useful destination.
    var firstDonor: Int?
    var sawCandidate = false
    var deferredRejection: SchedulerBalanceRejection?
    while let source = donors.takeBusiest() {
      if firstDonor == nil { firstDonor = source }
      let sourceLoad = board.load(slot: Int(cpuSlot[source]))
      var chosen: (
        thread: UInt64, migration: BootstrapCPU.Migration, placement: SchedulerThreadPlacement,
        destination: Int
      )?
      let iterationValid = unsafe cpus[source].heart.pointee.forEachReadyMigrationCandidate(
        now: now, perClassLimit: Self.migrationVisitLimit
      ) {
        thread, migration in
        sawCandidate = true
        let threadPlacement = placement(thread, migration)
        guard threadPlacement.job != 0 else {
          if deferredRejection == nil { deferredRejection = .invalidPlacement }
          return true
        }
        guard let destination = unsafe selectBalanceDestination(
          WakeQuery(
            thread: thread, source: source, now: now, job: threadPlacement.job,
            requiredFeatures: threadPlacement.requiredFeatures, demand: threadPlacement.demand,
            qos: migration.effectiveSchedulingClass, jobUsedPpb: threadPlacement.jobUsedPpb,
            jobLimitPpb: threadPlacement.jobLimitPpb, entitled: threadPlacement.entitled,
            migration: migration, relaxSiblingRule: false, energyEvaluation: energyEvaluation),
          firstSegment: firstSegment, endSegment: endSegment, sourceLoad: sourceLoad,
          environments: environments, ledger: ledger)
        else {
          if deferredRejection == nil { deferredRejection = .noUsefulMigration }
          return true
        }
        chosen = (thread, migration, threadPlacement, destination)
        return false
      }
      guard iterationValid else { return balanceRejection(.snapshotFailed(cpu: source)) }
      if let chosen {
        return migrateReadyThread(
          chosen.thread, migration: chosen.migration, from: source, to: chosen.destination,
          now: now, placement: chosen.placement, ledger: &ledger,
          migrateMachineFrame: migrateMachineFrame)
      }
    }
    if sawCandidate { return balanceRejection(deferredRejection ?? .noUsefulMigration) }
    if let firstDonor { return balanceRejection(.noMigratableThread(cpu: firstDonor)) }
    return balanceRejection(.noBalancingCandidate)
  }

  /// Move every migratable resident thread off a processor already taken
  /// out of placement, each to the CPU section 12.6 chooses for it among
  /// the survivors (section 12.8). The scan names the residents into the
  /// caller's fixed storage first, because migration compacts the queue it
  /// leaves; each thread is then captured, preflighted and transferred by
  /// exactly the migration contract of a wake, except that its state is
  /// preserved rather than woken: a sleeping thread sleeps on with the
  /// deadline it had, a suspended thread stays suspended, a ready thread
  /// becomes runnable on the destination. The scan costs one pass over the
  /// resident prefix of the one queue; each migration costs what a wake
  /// migration costs, however large the machine is.
  ///
  /// Running, receiving and serving threads and threads whose scheduling
  /// context is on loan cannot be captured and stay: the report counts them
  /// and names the first. So does a thread no online CPU may take. The
  /// caller re-enters the operation after quiescing the running thread or
  /// when the donation ends; because every migrated thread is gone from the
  /// queue, a repeated pass continues exactly where the last one stopped.
  /// `didMigrate` is called under the composition lock with each thread
  /// that moved, its source and its destination, so the composition can
  /// update its own residence records and tell the processors involved.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime.
  // `environments.count == cpus.count` and `cpu` being one of `cpus.indices`
  // are checked first; every destination is an index `selectWakeDestination`
  // returned. `storage` is writable for its whole count.
  @_semantics("tarwin.context.any")
  public borrowing func evacuateOfflineCPU(
    _ cpu: Int, now: UInt64,
    environments: UnsafeBufferPointer<SchedulerCPUEnvironment>,
    ledger: inout DeadlineClusterLedger,
    threads storage: UnsafeMutableBufferPointer<UInt64>,
    placement: (UInt64, BootstrapCPU.Migration) -> SchedulerThreadPlacement,
    energyEvaluation: ((Int, UInt32) -> SchedulerWakeEnergyEvaluation?)? = nil,
    migrateMachineFrame: (UInt64, Int, Int) -> Bool,
    didMigrate: (UInt64, Int, Int) -> Void
  ) -> SchedulerEvacuationOutcome {
    guard unsafe cpus.indices.contains(cpu), unsafe environments.count == cpus.count
    else { return .rejected(.invalidConfiguration) }
    guard unsafe !environments[cpu].online else { return .rejected(.cpuOnline(cpu: cpu)) }
    board.setOnline(slot: Int(cpuSlot[cpu]), false)

    var report = SchedulerEvacuationReport()
    let scan = unsafe cpus[cpu].heart.pointee.copyOccupiedSlotIDs(into: storage)
    report.scanIncomplete = scan.incomplete

    let sourceCapacity = unsafe ledger.capacityPpb(of: cpus[cpu].cluster) ?? 0
    for position in 0..<scan.copied {
      let thread = unsafe storage[position]
      let residence = unsafe cpus[cpu].heart.pointee.residence(of: thread)
      guard residence != .absent else { continue }
      // A thread the queue cannot capture as run-queue state — running,
      // receiving, serving or lending its scheduling context to a
      // synchronous-IPC server — does not move; the report names it.
      guard let capture = unsafe cpus[cpu].heart.pointee.migrationSnapshot(thread, now: now)
      else {
        report.noteFailure(thread, .notMigratable)
        continue
      }
      let threadPlacement = placement(thread, capture)
      guard threadPlacement.job != 0 else {
        report.noteFailure(thread, .invalidPlacement)
        continue
      }
      // The run queue applies section 25.8's sibling rule at dispatch from
      // the job recorded here; the record travels with the thread's queue
      // state, so it is made exact before the authoritative capture.
      guard unsafe cpus[cpu].heart.pointee.assignJob(thread, job: threadPlacement.job),
        let recaptured = unsafe cpus[cpu].heart.pointee.migrationSnapshot(thread, now: now)
      else {
        report.noteFailure(thread, .snapshotFailed)
        continue
      }
      var chosen = unsafe selectWakeDestination(
        WakeQuery(
          thread: thread, source: cpu, now: now, job: threadPlacement.job,
          requiredFeatures: threadPlacement.requiredFeatures,
          demand: threadPlacement.demand,
          qos: recaptured.effectiveSchedulingClass, jobUsedPpb: threadPlacement.jobUsedPpb,
          jobLimitPpb: threadPlacement.jobLimitPpb, entitled: threadPlacement.entitled,
          migration: recaptured, relaxSiblingRule: false, energyEvaluation: energyEvaluation),
        environments: environments, ledger: ledger)
      if chosen == nil {
        chosen = unsafe selectWakeDestination(
          WakeQuery(
            thread: thread, source: cpu, now: now, job: threadPlacement.job,
            requiredFeatures: threadPlacement.requiredFeatures,
            demand: threadPlacement.demand,
            qos: recaptured.effectiveSchedulingClass, jobUsedPpb: threadPlacement.jobUsedPpb,
            jobLimitPpb: threadPlacement.jobLimitPpb, entitled: threadPlacement.entitled,
            migration: recaptured, relaxSiblingRule: true, energyEvaluation: energyEvaluation),
          environments: environments, ledger: ledger)
      }
      guard let destination = chosen else {
        report.noteFailure(thread, .noEligibleCPU)
        continue
      }
      // An offline CPU is never a destination candidate, so the choice is
      // never the source; suspended threads have no machine frame to move.
      let movesMachineFrame = residence == .sleeping || residence == .ready
      if movesMachineFrame && !migrateMachineFrame(thread, cpu, destination) {
        report.noteFailure(thread, .migrationFailed(from: cpu, to: destination))
        continue
      }
      let reservation = recaptured.realtimeReservationPpb
      let destinationCapacity = unsafe ledger.capacityPpb(of: cpus[destination].cluster) ?? 0
      guard unsafe cpus[cpu].heart.pointee.exportMigration(recaptured, now: now) else {
        if movesMachineFrame { _ = migrateMachineFrame(thread, destination, cpu) }
        report.noteFailure(thread, .migrationFailed(from: cpu, to: destination))
        continue
      }
      guard unsafe cpus[destination].heart.pointee.importMigration(
        recaptured, now: now, jobUsedPpb: threadPlacement.jobUsedPpb,
        jobLimitPpb: threadPlacement.jobLimitPpb, entitled: threadPlacement.entitled,
        clusterCapacityPpb: destinationCapacity,
        arrivingFrom: cpus[cpu].heart.pointee.cpuIdentity) != nil
      else {
        _ = unsafe cpus[cpu].heart.pointee.importMigration(
          recaptured, now: now, jobUsedPpb: threadPlacement.jobUsedPpb,
          jobLimitPpb: threadPlacement.jobLimitPpb, entitled: threadPlacement.entitled,
          clusterCapacityPpb: sourceCapacity)
        if movesMachineFrame { _ = migrateMachineFrame(thread, destination, cpu) }
        report.noteFailure(thread, .migrationFailed(from: cpu, to: destination))
        continue
      }
      if reservation != 0 {
        _ = unsafe ledger.move(
          reservation, from: cpus[cpu].cluster, to: cpus[destination].cluster)
      }
      report.migrated += 1
      didMigrate(thread, cpu, destination)
    }
    // `remaining` is exact queue state, not merely the failures this narrow
    // scan happened to touch: hotplug can power down exactly when it reaches
    // zero even when caller storage never named every resident in one pass.
    report.remaining = unsafe cpus[cpu].heart.pointee.occupiedSlotCount
    return .report(report)
  }

}
