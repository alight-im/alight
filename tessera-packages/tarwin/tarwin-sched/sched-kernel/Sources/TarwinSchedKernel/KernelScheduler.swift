import KCore
import TarwinSched
import TarwinTime

/// The nonzero construction identity `KernelScheduler.compose` gives one
/// processor's run queue and Monotonic sleep-timer queue. Zero names no
/// processor, which lets timer keys and direct-wait receiver identity use
/// the same positive ownership namespace.
@_semantics("tarwin.context.any")
public func kernelSchedulerSleepQueueIdentity(on cpu: Int) -> UInt64? {
  guard cpu >= 0, cpu < SchedulerPlacementBoard.maximumCPUs else { return nil }
  return UInt64(cpu) + 1
}

/// One whole processor, in parts per billion of reserved time.
@usableFromInline let processorPpb: UInt64 = 1_000_000_000

/// The scheduler of a running kernel (Tarwin.md sections 12 and 17.2).
///
/// Every processor has its own run queue (`SchedulerHeart`), its own timer
/// queue and its own one-shot timer. `SchedulerSMPCoordinator` decides where
/// a thread wakes, what an idle processor pulls and what periodic balancing
/// moves (section 12.8), over the placement board the run queues publish
/// their load on and the clusters' deadline ledger (section 12.3).
///
/// One lock, the scheduler lock, serializes all of it. It is taken with
/// interrupts masked and held across the register switch: the thread that
/// resumes releases it, so a thread's registers are saved before another
/// processor can restore them. A processor learns that another one changed
/// its run queue from the reschedule interrupt, and until it has taken it,
/// it may still be on a thread its run queue no longer has running. Three
/// rules follow:
///
/// - a thread that enters the scheduler first lets its processor catch up
///   with its run queue (`enter`);
/// - a thread whose registers are still live on a processor is not moved to
///   another one: the move is refused and tried again later;
/// - every change to another processor's run queue is followed by a
///   reschedule interrupt to it, which also reprograms its timer.
///
/// A processor's timer is programmed for the earlier of its run queue's
/// next event and its timer queue's next wake, and is off when neither
/// needs it: there is no periodic tick (sections 12.7 rule 2 and 17.2
/// rule 3).
///
/// The value is a set of pointers into the memory `compose` laid out; copies
/// name the same scheduler.
@safe
public struct KernelScheduler<Platform: KernelSchedulerPlatform>: @unchecked Sendable {
  public typealias Machine = Platform.Machine
  public typealias Heart = SchedulerHeart<Machine>
  public typealias Coordinator = SchedulerSMPCoordinator<Machine>

  /// Processors the scheduler runs.
  public let cpuCount: Int
  let clocks: UnsafePointer<SystemClocks>
  let lockStorage: UnsafeMutablePointer<RawSpinLock>
  let processors: UnsafeMutablePointer<KernelSchedulerProcessor>
  let hearts: UnsafeMutablePointer<Heart>
  let timerQueues: UnsafeMutablePointer<OneShotTimers>
  let environments: UnsafeMutablePointer<SchedulerCPUEnvironment>
  let coordinator: UnsafeMutablePointer<Coordinator>
  let ledger: UnsafeMutablePointer<DeadlineClusterLedger>
  let counterStorage: UnsafeMutablePointer<KernelSchedulerCounters>
  /// The clusters, in the order of their first processors, and how many.
  let clusters: UnsafeMutablePointer<KernelSchedulerCluster>
  public let clusterCount: Int
  /// The composed physical-core scheduling topology (section 25.8).
  let coreTopology: UnsafeMutablePointer<SchedulerCoreTopology<Machine>>
  /// Each processor's last utilization sample, for the frequency passes.
  let utilizationSamples: UnsafeMutablePointer<SchedulerCPUUtilizationSample?>
  /// Who waits on whose work (section 12.2 rule 3).
  let propagation: UnsafeMutablePointer<WaitPropagation>
  public let policy: KernelSchedulerPolicy

  // MARK: Composition

  /// Run-queue slots a processor needs beyond the ones a run queue holds
  /// inline, to host `threads` threads.
  @_semantics("tarwin.context.any")
  static func extensionSlots(threads: Int) -> Int? {
    guard threads > 0 else { return nil }
    let extra = threads > inlineThreads ? threads - inlineThreads : 0
    return BootstrapCPU.canExtend(by: extra) ? extra : nil
  }

  /// Threads a run queue holds without storage of its own.
  @_semantics("tarwin.context.any")
  static var inlineThreads: Int { 64 }

  /// Waits the propagation graph holds at once, and the buckets of each of
  /// its two indexes: a thread is in one wait at a time, so by default as
  /// many as there may be threads.
  @_semantics("tarwin.context.any")
  static func waitGraph(cpus: Int, threadsPerCPU: Int, waitEdges: Int) -> (edges: Int, buckets: Int)? {
    guard waitEdges >= 0, waitEdges <= 1 << 24, cpus > 0, threadsPerCPU > 0 else { return nil }
    let (product, overflow) = cpus.multipliedReportingOverflow(by: threadsPerCPU)
    guard !overflow else { return nil }
    let edges = waitEdges > 0 ? waitEdges : min(product, 1 << 24)
    var buckets = 1
    while buckets < edges { buckets <<= 1 }
    return (edges, buckets)
  }

  /// Bytes `compose` needs for `cpus` processors that each may host
  /// `threadsPerCPU` threads and `timerSlots` sleeping threads, with
  /// `waitEdges` threads waiting on another's work at once (zero: as many as
  /// there may be threads), or nil for a count the scheduler does not take.
  @_semantics("tarwin.context.any")
  public static func storageBytes(
    cpus: Int, threadsPerCPU: Int, timerSlots: Int, waitEdges: Int = 0
  ) -> Int? {
    guard cpus > 0, cpus <= Coordinator.maximumCPUs, timerSlots > 0,
      timerSlots <= OneShotTimers.maximumSlots,
      let cells = SchedulerPlacementBoard.cellCount(cpus: cpus),
      let extra = extensionSlots(threads: threadsPerCPU),
      let graph = waitGraph(cpus: cpus, threadsPerCPU: threadsPerCPU, waitEdges: waitEdges)
    else { return nil }
    var bytes = 0
    @_semantics("tarwin.context.any")
    func add(_ stride: Int, _ alignment: Int, _ count: Int) {
      bytes = (bytes + alignment - 1) & ~(alignment - 1)
      bytes += stride * count
    }
    add(MemoryLayout<RawSpinLock>.stride, MemoryLayout<RawSpinLock>.alignment, 1)
    add(MemoryLayout<KernelSchedulerCounters>.stride, MemoryLayout<KernelSchedulerCounters>.alignment, 1)
    add(MemoryLayout<KernelSchedulerProcessor>.stride, MemoryLayout<KernelSchedulerProcessor>.alignment, cpus)
    add(MemoryLayout<Heart>.stride, MemoryLayout<Heart>.alignment, cpus)
    add(MemoryLayout<OneShotTimers>.stride, MemoryLayout<OneShotTimers>.alignment, cpus)
    add(MemoryLayout<SchedulerCPUEnvironment>.stride, MemoryLayout<SchedulerCPUEnvironment>.alignment, cpus)
    add(
      MemoryLayout<SchedulerCPUReference<Machine>>.stride,
      MemoryLayout<SchedulerCPUReference<Machine>>.alignment, cpus)
    add(MemoryLayout<SchedulerPlacementCell>.stride, MemoryLayout<SchedulerPlacementCell>.alignment, cells)
    add(MemoryLayout<TimerSlot>.stride, MemoryLayout<TimerSlot>.alignment, cpus * timerSlots)
    add(MemoryLayout<SchedulerQueueSlot>.stride, MemoryLayout<SchedulerQueueSlot>.alignment, cpus * extra)
    add(MemoryLayout<SchedulerCoreSlot>.stride, MemoryLayout<SchedulerCoreSlot>.alignment, cpus)
    add(MemoryLayout<SchedulerCPULane>.stride, MemoryLayout<SchedulerCPULane>.alignment, cpus)
    add(MemoryLayout<SchedulerCPUCoreDescription>.stride, MemoryLayout<SchedulerCPUCoreDescription>.alignment, cpus)
    add(
      unsafe MemoryLayout<UnsafeMutablePointer<Heart>>.stride,
      unsafe MemoryLayout<UnsafeMutablePointer<Heart>>.alignment, 2 * cpus)
    add(
      MemoryLayout<SchedulerCoreTopology<Machine>>.stride,
      MemoryLayout<SchedulerCoreTopology<Machine>>.alignment, 1)
    add(MemoryLayout<Coordinator>.stride, MemoryLayout<Coordinator>.alignment, 1)
    add(MemoryLayout<DeadlineClusterSlot>.stride, MemoryLayout<DeadlineClusterSlot>.alignment, cpus)
    add(MemoryLayout<DeadlineClusterLedger>.stride, MemoryLayout<DeadlineClusterLedger>.alignment, 1)
    add(MemoryLayout<KernelSchedulerCluster>.stride, MemoryLayout<KernelSchedulerCluster>.alignment, cpus)
    add(
      MemoryLayout<SchedulerCPUUtilizationSample?>.stride,
      MemoryLayout<SchedulerCPUUtilizationSample?>.alignment, cpus)
    add(MemoryLayout<WaitPropagationSlot>.stride, MemoryLayout<WaitPropagationSlot>.alignment, graph.edges)
    add(MemoryLayout<Int>.stride, MemoryLayout<Int>.alignment, 2 * graph.buckets)
    add(MemoryLayout<WaitPropagation>.stride, MemoryLayout<WaitPropagation>.alignment, 1)
    // The memory given need not be aligned for the first reservation.
    return bytes + 64
  }

  /// Lay the scheduler out in `memory`: a run queue and a timer queue for
  /// each processor of `cpus`, the placement board, the coordinator and the
  /// ledger, with every cluster's capacity that of its processors. A
  /// processor hosts up to `threadsPerCPU` threads, and `timerSlots` of them
  /// may sleep to a deadline on it at once. Nil when
  /// the memory is too small, a count is out of range or the topology is one
  /// the coordinator refuses. Nothing is running yet: the boot processor
  /// goes on to start the others and then calls `idle`, as each of them
  /// does.
  // Invariant: The caller gives memory it owns, valid for its count, that
  // nothing else uses and that is never freed, and a clock that outlives the
  // scheduler and is written only while every processor is stopped. Each
  // reservation is aligned for its type and checked against the end of the
  // memory before it is initialized, and no two overlap.
  @_semantics("tarwin.context.any")
  public static func compose(
    in memory: UnsafeMutableRawBufferPointer, cpus: UnsafeBufferPointer<KernelSchedulerCPU>,
    clocks: UnsafePointer<SystemClocks>, threadsPerCPU: Int, timerSlots: Int, waitEdges: Int = 0,
    now: UInt64, policy: KernelSchedulerPolicy = KernelSchedulerPolicy(),
    machine: (Int) -> Machine
  ) -> KernelScheduler? {
    let count = cpus.count
    guard policy.clusterPeriodNS > 0, policy.timerBatch > 0,
      let needed = storageBytes(
        cpus: count, threadsPerCPU: threadsPerCPU, timerSlots: timerSlots, waitEdges: waitEdges),
      memory.count >= needed, let base = memory.baseAddress,
      let cellCount = SchedulerPlacementBoard.cellCount(cpus: count),
      let extra = extensionSlots(threads: threadsPerCPU),
      let graph = waitGraph(cpus: count, threadsPerCPU: threadsPerCPU, waitEdges: waitEdges)
    else { return nil }
    var used = UInt(bitPattern: base)
    @_semantics("tarwin.context.any")
    func reserve<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutablePointer<T> {
      let alignment = UInt(MemoryLayout<T>.alignment)
      let start = (used + alignment - 1) & ~(alignment - 1)
      used = start + UInt(MemoryLayout<T>.stride * count)
      return unsafe UnsafeMutablePointer<T>(bitPattern: start)!
    }
    let lock = unsafe reserve(RawSpinLock.self, 1)
    unsafe lock.initialize(to: RawSpinLock())
    let counters = unsafe reserve(KernelSchedulerCounters.self, 1)
    unsafe counters.initialize(to: KernelSchedulerCounters())
    let processors = unsafe reserve(KernelSchedulerProcessor.self, count)
    let hearts = unsafe reserve(Heart.self, count)
    let queues = unsafe reserve(OneShotTimers.self, count)
    let environments = unsafe reserve(SchedulerCPUEnvironment.self, count)
    let references = unsafe reserve(SchedulerCPUReference<Machine>.self, count)
    let cells = unsafe reserve(SchedulerPlacementCell.self, cellCount)
    let slots = unsafe reserve(TimerSlot.self, count * timerSlots)
    let queueSlots = unsafe reserve(SchedulerQueueSlot.self, count * extra)
    guard
      let board = unsafe SchedulerPlacementBoard(
        storage: UnsafeMutableBufferPointer(start: cells, count: cellCount), cpus: count)
    else { return nil }
    for cpu in 0..<count {
      unsafe (processors + cpu).initialize(to: KernelSchedulerProcessor())
      guard let processorIdentity = kernelSchedulerSleepQueueIdentity(on: cpu) else { return nil }
      // Built in place: a run queue is too large for a kernel stack. Its
      // identity is the index plus one: zero names no processor, and a run
      // queue without an identity parks no receiver (section 16.4).
      unsafe (hearts + cpu).initialize(
        to: Heart(
          now: now, identity: processorIdentity, machine: machine(cpu),
          extending: UnsafeMutableBufferPointer(start: queueSlots + cpu * extra, count: extra)))
      unsafe (hearts + cpu).pointee.attachPlacementBoard(board, slot: cpu)
      guard
        let queue = unsafe OneShotTimers(
          storage: UnsafeMutableBufferPointer(start: slots + cpu * timerSlots, count: timerSlots),
          identity: processorIdentity, domain: .monotonic, wakesSystem: false)
      else { return nil }
      unsafe (queues + cpu).initialize(to: queue)
      unsafe (environments + cpu).initialize(
        to: SchedulerCPUEnvironment(online: true, thermalHeadroom: false, runningSiblingJob: 0))
    }
    let coreSlots = unsafe reserve(SchedulerCoreSlot.self, count)
    let coreLanes = unsafe reserve(SchedulerCPULane.self, count)
    let coreDescriptions = unsafe reserve(SchedulerCPUCoreDescription.self, count)
    let coreHeartPointers = unsafe reserve(UnsafeMutablePointer<Heart>.self, 2 * count)
    let topologyStorage = unsafe reserve(SchedulerCoreTopology<Machine>.self, 1)
    let heartInputs = unsafe UnsafeMutableBufferPointer(start: coreHeartPointers, count: count)
    let coreSiblings = unsafe UnsafeMutableBufferPointer(start: coreHeartPointers + count, count: count)
    for cpu in 0..<count {
      unsafe heartInputs[cpu] = hearts + cpu
      unsafe coreSiblings[cpu] = hearts + cpu
      unsafe coreDescriptions[cpu] = SchedulerCPUCoreDescription(
        core: cpus[cpu].core, vulnerableToSiblingLeak: cpus[cpu].vulnerableToSiblingLeak)
    }
    let coreBuild = unsafe SchedulerCoreTopology<Machine>.build(
      hearts: UnsafeBufferPointer(heartInputs),
      descriptions: UnsafeBufferPointer(
        start: UnsafePointer(coreDescriptions), count: count),
      coreSchedulingRequired: policy.coreSchedulingRequired,
      cores: UnsafeMutableBufferPointer(start: coreSlots, count: count),
      lanes: UnsafeMutableBufferPointer(start: coreLanes, count: count),
      siblings: coreSiblings)
    switch consume coreBuild {
    case .built(let topology):
      unsafe topologyStorage.initialize(to: topology)
    case .refused:
      return nil
    }
    for cpu in 0..<count {
      let described = unsafe cpus[cpu]
      unsafe (references + cpu).initialize(
        to: SchedulerCPUReference(
          heart: hearts + cpu, cluster: described.cluster, features: described.features,
          capacity: described.capacity, energy: described.energy,
          efficiency: described.efficiency,
          isolatedSiblings: topologyStorage.pointee.isolatesSiblings(cpu: cpu),
          energyPlacementClass: described.energyPlacementClass))
    }
    let coordinator = unsafe reserve(Coordinator.self, 1)
    // In place: the coordinator is larger than a kernel stack.
    guard
      unsafe Coordinator.compose(
        at: coordinator, cpus: UnsafeBufferPointer(start: references, count: count), board: board)
    else { return nil }
    let ledgerSlots = unsafe reserve(DeadlineClusterSlot.self, count)
    let ledger = unsafe reserve(DeadlineClusterLedger.self, 1)
    unsafe ledger.initialize(
      to: DeadlineClusterLedger(
        storage: UnsafeMutableBufferPointer(start: ledgerSlots, count: count)))
    let clusters = unsafe reserve(KernelSchedulerCluster.self, count)
    let samples = unsafe reserve(SchedulerCPUUtilizationSample?.self, count)
    let edges = unsafe reserve(WaitPropagationSlot.self, graph.edges)
    let waiterIndex = unsafe reserve(Int.self, graph.buckets)
    let ownerIndex = unsafe reserve(Int.self, graph.buckets)
    let propagation = unsafe reserve(WaitPropagation.self, 1)
    guard used <= UInt(bitPattern: base) + UInt(memory.count) else { return nil }
    // A cluster's capacity is its processors' (section 12.3). The
    // coordinator has already required compact cluster identifiers, so a
    // cluster's record is at its identifier: no composition pass scans the
    // machine for membership. `carrier` is the list's last processor only
    // while the list is being built; it is -1 again before the scheduler
    // exists. `passes` is the member count only until the first processor
    // initializes the record.
    for index in 0..<count {
      unsafe (clusters + index).initialize(
        to: KernelSchedulerCluster(id: .max, firstCPU: -1, now: now))
    }
    for cpu in 0..<count {
      let cluster = unsafe Int(cpus[cpu].cluster)
      unsafe (clusters + cluster).pointee.passes &+= 1
    }
    var clusterCount = 0
    for cpu in 0..<count {
      unsafe (samples + cpu).initialize(to: nil)
      let id = unsafe cpus[cpu].cluster
      let cluster = Int(id)
      let record = unsafe clusters + cluster
      if unsafe record.pointee.firstCPU < 0 {
        let members = unsafe record.pointee.passes
        guard unsafe ledger.pointee.addCluster(id, capacityPpb: members * processorPpb)
        else { return nil }
        unsafe record.pointee = KernelSchedulerCluster(id: id, firstCPU: cpu, now: now)
        clusterCount += 1
      } else {
        let last = unsafe record.pointee.carrier
        unsafe (processors + last).pointee.nextInCluster = cpu
      }
      unsafe record.pointee.carrier = cpu
      unsafe (processors + cpu).pointee.cluster = cluster
    }
    for cluster in 0..<clusterCount {
      unsafe (clusters + cluster).pointee.carrier = -1
    }
    unsafe propagation.initialize(
      to: WaitPropagation(
        storage: UnsafeMutableBufferPointer(start: edges, count: graph.edges),
        waiterIndex: UnsafeMutableBufferPointer(start: waiterIndex, count: graph.buckets),
        ownerIndex: UnsafeMutableBufferPointer(start: ownerIndex, count: graph.buckets)))
    return unsafe KernelScheduler(
      cpuCount: count, clocks: clocks, lockStorage: lock, processors: processors, hearts: hearts,
      timerQueues: queues, environments: environments, coordinator: coordinator, ledger: ledger,
      counterStorage: counters, clusters: clusters, clusterCount: clusterCount,
      coreTopology: topologyStorage, utilizationSamples: samples, propagation: propagation,
      policy: policy)
  }

  // MARK: What the scheduler holds

  // Invariant: For every accessor below, `compose` initialized the storage
  // for `cpuCount` processors and nothing frees it; a `cpu` passed is one
  // the platform or a run queue named, below `cpuCount`. A processor's
  // record is written by that processor alone; everything else is used
  // under the scheduler lock.
  @_semantics("tarwin.context.any")
  func processor(_ cpu: Int) -> UnsafeMutablePointer<KernelSchedulerProcessor> {
    unsafe processors + cpu
  }
  // Invariant: The storage is what `compose` laid out and the processor
  // index is below `cpuCount`, as stated above the accessors.
  @_semantics("tarwin.context.any")
  func heart(_ cpu: Int) -> UnsafeMutablePointer<Heart> { unsafe hearts + cpu }
  // Invariant: The storage is what `compose` laid out and the processor
  // index is below `cpuCount`, as stated above the accessors.
  @_semantics("tarwin.context.any")
  func timers(_ cpu: Int) -> UnsafeMutablePointer<OneShotTimers> { unsafe timerQueues + cpu }
  // Invariant: The storage is what `compose` laid out and the processor
  // index is below `cpuCount`, as stated above the accessors.
  @_semantics("tarwin.context.any")
  var environmentBuffer: UnsafeBufferPointer<SchedulerCPUEnvironment> {
    unsafe UnsafeBufferPointer(start: environments, count: cpuCount)
  }

  /// The index of the processor a scheduler event or measure names: a run
  /// queue's identity is its processor's index plus one, since zero names
  /// no processor in a receiver token. Nil for zero.
  @_semantics("tarwin.context.any")
  public static func processorIndex(ofEventCPU identity: UInt64) -> Int? {
    guard identity != 0, identity - 1 <= UInt64(Int.max) else { return nil }
    return Int(identity - 1)
  }

  /// A processor's counts. Exact for the caller's own processor with
  /// interrupts masked, a moment old otherwise.
  // Invariant: as the accessors above; `cpu` is checked.
  @_semantics("tarwin.context.any")
  public func processorCounts(_ cpu: Int) -> KernelSchedulerProcessor? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return unsafe processor(cpu).pointee
  }

  /// The composition's counts.
  // Invariant: as the accessors above.
  @_semantics("tarwin.context.any")
  public var counters: KernelSchedulerCounters { unsafe counterStorage.pointee }

  /// Run `body` on a processor's run queue. The caller holds the scheduler
  /// lock (between `enter` and `leave`) and follows any change it makes to
  /// another processor's run queue with `notify`.
  // Invariant: as the accessors above; `cpu` is checked.
  @_semantics("tarwin.context.any")
  public func withRunQueue<R>(_ cpu: Int, _ body: (inout Heart) -> R) -> R? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return unsafe body(&heart(cpu).pointee)
  }

  /// Run `body` on the coordinator and the ledger, for the placement and
  /// frequency operations this type does not wrap. The caller holds the
  /// scheduler lock.
  // Invariant: as the accessors above.
  @_semantics("tarwin.context.any")
  public func withCoordinator<R>(
    _ body: (borrowing Coordinator, inout DeadlineClusterLedger) -> R
  ) -> R {
    unsafe body(coordinator.pointee, &ledger.pointee)
  }

  // MARK: Time

  // Invariant: `clocks` is the clock `compose` was given.
  @_semantics("tarwin.context.any")
  func time(at counter: UInt64) -> SystemTime {
    guard let time = unsafe clocks.pointee.read(counter: counter) else {
      Platform.fault(.clockUnreadable)
    }
    return time
  }

  /// The Monotonic clock, in nanoseconds.
  @_semantics("tarwin.context.any")
  public func monotonic() -> UInt64 { time(at: Platform.counterTicks()).monotonic }

  // MARK: The scheduler lock

  /// Drain every exact accepted-frequency boundary this processor's
  /// hardware reports. The platform owns the hardware writes; the scheduler
  /// owns the forwarding into this processor's machine so process-energy
  /// accounting closes intervals on the CPU that executed them. A zero
  /// frequency is invalid machine composition.
  // Invariant: as the accessors above; `cpu` is the caller's processor and
  // the scheduler lock is held.
  @_semantics("tarwin.context.any")
  func applyFrequencyBoundaries(on cpu: Int) {
    Platform.applyPendingFrequency(on: cpu) { hz in
      guard hz != 0 else { Platform.fault(.machineCompositionInvalid) }
      unsafe heart(cpu).pointee.frequencyWriteAccepted(cpu: cpu, hz: hz)
    }
  }

  /// Drain the calling processor's exact accepted-frequency boundaries while
  /// the scheduler lock is already held. Frequency programming performed by
  /// a power or thermal composition inside this serialization is outside the
  /// scheduler's own frequency pass, so the composition uses this boundary
  /// before releasing the lock: no thread can resume with its CPU-time or
  /// energy interval still charged at the frequency the accepted write
  /// replaced. `cpu` must be the calling processor, exactly as the per-CPU
  /// hardware contract requires.
  // Invariant: as `applyFrequencyBoundaries`; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  public func drainFrequencyBoundariesLocked(on cpu: Int) {
    guard cpu >= 0, cpu < cpuCount else { return }
    applyFrequencyBoundaries(on: cpu)
  }

  /// Mask interrupts and take the scheduler lock. The result is the
  /// interrupt state to restore.
  // Invariant: as the accessors above; the processor is the caller's, with
  // interrupts masked.
  @_semantics("tarwin.context.any")
  func lock() -> UInt64 {
    let mask = Platform.maskInterrupts()
    // Sample the counter before identifying the processor and converting the
    // sample. Converting later still gives the window's real opening time;
    // sampling only after that work would leave the first part of the masked
    // interval outside the section 12.9 measurement.
    let enteredCounter = Platform.counterTicks()
    let cpu = Platform.currentCPU()
    let now = time(at: enteredCounter).monotonic
    guard unsafe processor(cpu).pointee.budget.enter(.spinlock, at: now) else {
      Platform.fault(.preemptionWindow)
    }
    // A nested lock does not open a new preemption-off interval: report the
    // outermost window the monitor kept, not only the last nested hold.
    unsafe processor(cpu).pointee.disabledSince =
      unsafe processor(cpu).pointee.budget.openedAt ?? now
    unsafe lockStorage.pointee.lock(pause: Platform.spinHint)
    // Frequency hardware is per-CPU even when one request coordinates a
    // cluster. The first serialized instant after this processor acquires
    // the scheduler lock is the start of its pass: apply what its own
    // hardware owes and close its energy interval at the exact accepted
    // control point. Putting the boundary here also covers idle re-entry,
    // timer interrupts and reschedule catch-up, which reacquire this same
    // lock rather than going only through `enter`.
    applyFrequencyBoundaries(on: cpu)
    return mask
  }

  /// Release the scheduler lock on the processor the caller is on now, which
  /// after a switch is not always the one it took the lock on. Interrupts
  /// stay masked.
  // Invariant: as the accessors above; the processor is the caller's, with
  // interrupts masked.
  @_semantics("tarwin.context.any")
  func unlock() {
    let cpu = Platform.currentCPU()
    let now = monotonic()
    let exit = unsafe processor(cpu).pointee.budget.exit(.spinlock, at: now)
    switch exit {
    case .stillDisabled:
      // A direct operation keeps interrupts masked while it uses run queues
      // without the scheduler lock. Its per-CPU bracket keeps the window
      // open across that release; only the outermost exit is measured.
      break
    case .closed(let status):
      guard status != .nonMonotonicClock else { Platform.fault(.preemptionWindow) }
      let since = unsafe processor(cpu).pointee.disabledSince
      let held = now &- since
      if unsafe held > processor(cpu).pointee.longestDisabled {
        unsafe processor(cpu).pointee.longestDisabled = held
      }
      unsafe processor(cpu).pointee.disabledWindows &+= 1
      if status == .exceeded { unsafe processor(cpu).pointee.disabledWindowsOverBudget &+= 1 }
      unsafe lockStorage.pointee.unlock()
      Platform.preemptionWindowClosed(
        PreemptionWindow(kind: .spinlock, enteredAt: since, exitedAt: now, status: status), on: cpu)
      return
    case .invalid:
      Platform.fault(.preemptionWindow)
    }
    unsafe lockStorage.pointee.unlock()
  }

  /// Take the scheduler lock as a thread about to ask something of the
  /// scheduler. Another processor may have changed this one's run queue and
  /// the reschedule interrupt not have arrived yet; the processor catches
  /// up first, so the caller continues only as the thread its run queue has
  /// running. The result goes to `leave`.
  // Invariant: as the accessors above.
  @_semantics("tarwin.context.any")
  public func enter() -> UInt64 {
    let mask = lock()
    while true {
      let cpu = Platform.currentCPU()
      if unsafe processor(cpu).pointee.onProcessor == heart(cpu).pointee.running { return mask }
      settle(cpu)
    }
  }

  @_semantics("tarwin.context.any")
  public func leave(_ mask: UInt64) {
    unlock()
    Platform.restoreInterrupts(mask)
  }

  // MARK: Process-energy boundaries

  /// Settle the executing CPU's process-energy run at its machine's present
  /// time. False when the platform is executing for no composed processor.
  /// The caller already holds the scheduler lock; this changes no scheduling
  /// state and never scans another CPU.
  // Invariant: as the accessors above; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settleEnergyLocked() -> Bool {
    let cpu = Platform.currentCPU()
    guard cpu >= 0, cpu < cpuCount else { return false }
    unsafe heart(cpu).pointee.settleEnergy()
    return true
  }

  /// Unlocked form of `settleEnergyLocked` for a timer or power composition
  /// that does not already serialize with the scheduler.
  // Invariant: as the accessors above.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settleEnergy() -> Bool {
    let mask = lock()
    let settled = settleEnergyLocked()
    unlock()
    Platform.restoreInterrupts(mask)
    return settled
  }

  /// Tell the executing CPU's scheduler machine that it crossed the frequency
  /// boundary process-energy accounting uses. False when the platform is
  /// executing for no composed processor. The caller already holds the
  /// scheduler lock; frequency compositions use this form when their accepted
  /// hardware write is made inside a scheduler or frequency serialization.
  // Invariant: as the accessors above; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func frequencyChangedLocked() -> Bool {
    let cpu = Platform.currentCPU()
    guard cpu >= 0, cpu < cpuCount else { return false }
    unsafe heart(cpu).pointee.frequencyChanged()
    return true
  }

  /// Unlocked form of `frequencyChangedLocked`. The hook is deliberately
  /// current-CPU only: a run book slot is owned by the processor it records,
  /// so another processor must never write it here.
  // Invariant: as the accessors above.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func frequencyChanged() -> Bool {
    let mask = lock()
    let changed = frequencyChangedLocked()
    unlock()
    Platform.restoreInterrupts(mask)
    return changed
  }

  // MARK: Completing a scheduler operation

  /// Settle the physical core of a processor whose run queue changed,
  /// publish the resulting sibling-job environment and tell every sibling
  /// whose chosen thread changed. Everything is bounded by the hardware
  /// threads of one core (at most eight), never by the machine's size.
  // Invariant: as the accessors above; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  func settleCore(_ cpu: Int, now: UInt64, from here: Int) {
    guard unsafe coreTopology.pointee.isolatesSiblings(cpu: cpu) else { return }
    var before = InlineArray<8, UInt64>(repeating: 0)
    let lanes = unsafe coreTopology.pointee.hardwareThreads(ofCoreContaining: cpu)
    for lane in 0..<lanes {
      guard let sibling = unsafe coreTopology.pointee.siblingCPU(of: cpu, lane: lane),
        sibling >= 0, sibling < cpuCount
      else { continue }
      before[lane] = unsafe heart(sibling).pointee.running
    }
    _ = unsafe coreTopology.pointee.settle(cpu: cpu, now: now)
    for lane in 0..<lanes {
      guard let sibling = unsafe coreTopology.pointee.siblingCPU(of: cpu, lane: lane),
        sibling >= 0, sibling < cpuCount
      else { continue }
      let old = unsafe environments[sibling]
      unsafe environments[sibling] = SchedulerCPUEnvironment(
        online: old.online, thermalHeadroom: old.thermalHeadroom,
        runningSiblingJob: coreTopology.pointee.runningSiblingJob(cpu: sibling))
      if sibling != here, unsafe heart(sibling).pointee.running != before[lane] {
        notify(sibling, from: here)
      }
    }
  }

  /// Complete a scheduler operation on this processor: program its timer
  /// for the earlier of its run queue's next event and its timers' next
  /// wake, or leave it off when neither needs it, and put the thread its
  /// run queue chose on it. The caller holds the scheduler lock, and
  /// continues, still holding it but perhaps on another processor, when the
  /// scheduler chooses it again. True when the processor ran something else
  /// meanwhile.
  // Invariant: as the accessors above; `cpu` is the caller's processor.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settle(_ cpu: Int, startedAt: UInt64? = nil) -> Bool {
    settleWake(cpu, startedAt: startedAt, publicationOnly: false)
  }

  // Invariant: as `settle`; `publicationOnly` is true only inside a split
  // comparator interrupt whose owner will make the final hardware program.
  @_semantics("tarwin.context.any")
  @discardableResult
  private func settleWake(
    _ cpu: Int, startedAt: UInt64? = nil, publicationOnly: Bool
  ) -> Bool {
    let counter = Platform.counterTicks()
    let now = time(at: counter)
    settleCore(cpu, now: now.monotonic, from: cpu)
    let from = unsafe processor(cpu).pointee.onProcessor
    let to = unsafe heart(cpu).pointee.running
    // The run queue's next event, and the cluster's pass when this is the
    // processor that carries it.
    var event = unsafe heart(cpu).pointee.nextSliceEnd(now: now.monotonic)
    if let pass = clusterPassDeadline(cpu, busy: to != 0, switched: from != to, now: now.monotonic) {
      event = event.map { min($0, pass) } ?? pass
    }
    let schedulerWake = unsafe KernelSchedulerWakeSources(
      schedulerSliceEnd: event,
      timerWake: timers(cpu).pointee.nextWake(
        clock: clocks.pointee, counter: counter, preparingSleep: false),
      at: now)
    let wakeResult = publicationOnly
      ? Platform.publishWake(on: cpu, schedulerWake: schedulerWake, at: now)
      : Platform.programWake(on: cpu, schedulerWake: schedulerWake, at: now)
    switch wakeResult {
    case .programmed(let deadline):
      unsafe processor(cpu).pointee.programmedDeadline = deadline
    case .refused:
      Platform.fault(.timerRefused)
    case .unavailable:
      Platform.fault(.timerUnrepresentable)
    }
    if let startedAt {
      let spent = Platform.counterTicks() &- startedAt
      if unsafe spent > counterStorage.pointee.longestThreadWorkTicks {
        unsafe counterStorage.pointee.longestThreadWorkTicks = spent
      }
    }
    if from == to { return false }
    unsafe processor(cpu).pointee.onProcessor = to
    Platform.switchThread(from: from, to: to, on: cpu)
    return true
  }

  /// Tell `cpu` that its run queue changed. The caller holds the scheduler
  /// lock on processor `here`.
  // Invariant: as the accessors above.
  @_semantics("tarwin.context.any")
  public func notify(_ cpu: Int, from here: Int) {
    guard cpu != here else { return }
    Platform.publishThreadWork(to: cpu)
    guard Platform.sendReschedule(to: cpu) else { Platform.fault(.rescheduleRefused) }
    unsafe counterStorage.pointee.reschedulesSent &+= 1
  }

  /// Whether `thread`, resident on `from`, may change run queue: not while
  /// its registers are still on that processor.
  // Invariant: as the accessors above; the coordinator passes processors of
  // its own table.
  @_semantics("tarwin.context.any")
  func frameMayMove(_ thread: UInt64, _ from: Int, _ to: Int) -> Bool {
    if unsafe processor(from).pointee.onProcessor == thread {
      unsafe counterStorage.pointee.liveFrameRefusals &+= 1
      return false
    }
    return true
  }

  // Invariant: the platform's record is the thread's own and stays in place
  // while the run queues hold the thread; it is written under the scheduler
  // lock, which the caller holds.
  @_semantics("tarwin.context.any")
  func setResident(_ thread: UInt64, _ cpu: Int) {
    guard let record = unsafe Platform.record(of: thread) else {
      Platform.fault(.threadRecordMissing)
    }
    unsafe record.pointee.resident = cpu
  }

  /// Publish the scheduler-effects of one wake placement outcome. A thread
  /// that migrated has its owner-visible resident processor updated exactly
  /// here, after the run queues accepted the move, and every processor whose
  /// queue changed is told. Rejection publishes nothing.
  // Invariant: as the accessors above and `setResident`; the caller holds
  // the scheduler lock and `record` is the platform's stable record of the
  // thread named by the outcome.
  @_semantics("tarwin.context.any")
  func finishWakeLocked(
    _ outcome: SchedulerWakeOutcome, now: UInt64,
    record: UnsafeMutablePointer<KernelSchedulerThread>, from here: Int
  ) -> Bool {
    switch outcome {
    case .woke(let cpu, _):
      notify(cpu, from: here)
      return true
    case .migrated(let source, let to, _):
      unsafe record.pointee.resident = to
      noteMigrationFrequencyEvidence(from: source, to: to, now: now, from: here)
      notify(to, from: here)
      return true
    case .rejected:
      return false
    }
  }

  /// Wake a sleeping or suspended thread wherever section 12.8 puts it, and
  /// tell that processor. The caller holds the scheduler lock on processor
  /// `here`. A thread that sleeps to a deadline keeps its timer: the thread
  /// takes it back when it runs. `owedAt` is the instant the wake was owed
  /// when that is before `now`, as a timer deadline is; the section 12.11
  /// measurement counts from it. False when the thread does not exist or is
  /// not waiting.
  // Invariant: as the accessors above and `setResident`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func wakeLocked(
    _ thread: UInt64, now: UInt64, owedAt: UInt64 = .max, from here: Int
  ) -> Bool {
    guard let record = unsafe Platform.record(of: thread) else { return false }
    let resident = unsafe record.pointee.resident
    let facts = Platform.placement(of: thread)
    let outcome = unsafe coordinator.pointee.wake(
      thread: thread, resident: resident, now: now, job: facts.job,
      requiredFeatures: facts.requiredFeatures, demand: facts.demand,
      jobUsedPpb: facts.jobUsedPpb, jobLimitPpb: facts.jobLimitPpb, entitled: facts.entitled,
      environments: environmentBuffer, ledger: &ledger.pointee, owedAt: owedAt,
      energyEvaluation: { cpu, demand in wakeEnergyEvaluation(cpu: cpu, demandPpb: demand) },
      migrateMachineFrame: { thread, from, to in frameMayMove(thread, from, to) })
    return unsafe finishWakeLocked(outcome, now: now, record: record, from: here)
  }

  // MARK: Interrupts

  /// The timer interrupt, on the per-CPU exception stack. Threads may not
  /// be switched there: the architecture's entry silences the timer, calls
  /// this and asks for `interruptThreadWork`.
  // Invariant: as the accessors above; the processor is the caller's.
  @_semantics("tarwin.context.any")
  public func timerInterrupt() {
    unsafe processor(Platform.currentCPU()).pointee.timerInterrupts &+= 1
  }

  /// The reschedule interrupt, on the per-CPU exception stack; the
  /// architecture's entry asks for `interruptThreadWork`.
  // Invariant: as the accessors above; the processor is the caller's.
  @_semantics("tarwin.context.any")
  public func rescheduleInterrupt() {
    unsafe processor(Platform.currentCPU()).pointee.rescheduleInterrupts &+= 1
  }

  /// Runs on the interrupted thread's kernel stack with interrupts masked:
  /// wake the threads whose timers are due, fire the timer objects, run the
  /// cluster's pass when it is due, let the scheduler choose, switch. At
  /// most `policy.timerBatch` sleepers are woken: the rest stay due, the
  /// timer is programmed for the present, and the processor takes it again
  /// as soon as this window has closed (section 12.9).
  // Invariant: as the accessors above and `setResident`; the processor is
  // the caller's.
  @_semantics("tarwin.context.any")
  public func interruptThreadWork() {
    interruptThreadWork(publishesWakeOnly: false)
  }

  /// The scheduler-owned part of a split deep-comparator interrupt. This is
  /// the same bounded thread work as `interruptThreadWork`, except completion
  /// publishes the scheduler deadline source without writing the comparator:
  /// the interrupt owner calls the lane's finish operation after every
  /// implicated owner drains, and that finish makes the one architectural
  /// program from the final center. Call it only when the pre-drain center
  /// root was the scheduler source and the pass is inside the same CPU's
  /// serialized split interrupt.
  // Invariant: as `interruptThreadWork`; the caller owns the surrounding
  // comparator begin/finish pairing.
  @_semantics("tarwin.context.any")
  public func splitComparatorInterruptThreadWork() {
    interruptThreadWork(publishesWakeOnly: true)
  }

  // Invariant: as the accessors above and `setResident`; the processor is
  // the caller's.
  @_semantics("tarwin.context.any")
  private func interruptThreadWork(publishesWakeOnly: Bool) {
    let counter = Platform.counterTicks()
    _ = lock()
    let cpu = Platform.currentCPU()
    var now = time(at: Platform.counterTicks())
    var woken = 0
    // Expiration draining is queue mutation too. The platform hook validates
    // the exact owner, drains one bounded packet in deadline order and, in a
    // deep composition, republishes that post-mutation projection before the
    // scheduler can temporarily release its lock for direct-wait delivery.
    while woken < policy.timerBatch {
      var expirationStorage = TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)
      let drained = unsafe withUnsafeMutablePointer(to: &expirationStorage) { expirationPointer in
        let output = UnsafeMutableBufferPointer(start: expirationPointer, count: 1)
        return Platform.drainSleepTimerExpirationsAndPublish(
          on: cpu, queue: &timers(cpu).pointee,
          clock: clocks.pointee, counter: Platform.counterTicks(), output: output)
      }
      guard let drained, drained == 1 else { break }
      let due = expirationStorage
      woken += 1
      // The timer is gone from the queue: the thread has none to take back.
      guard let record = unsafe Platform.record(of: due.cookie) else { continue }
      let owedAt = unsafe record.pointee.sleepDeadline
      unsafe record.pointee.sleepTimer = nil
      unsafe record.pointee.sleepDeadline = .max
      guard unsafe record.pointee.directWait else {
        wakeLocked(due.cookie, now: now.monotonic, owedAt: owedAt, from: cpu)
        continue
      }
      // The deadline of a direct operation: the owner of the wait ends it,
      // under its own locks, so without the scheduler's (section 16.4).
      unsafe record.pointee.directWait = false
      // Interrupts stay masked across that temporary release, so it is one
      // continuous per-CPU window with the timer work around it.
      guard unsafe processor(cpu).pointee.budget.enter(.perCPU, at: now.monotonic) else {
        Platform.fault(.preemptionWindow)
      }
      unlock()
      // What it makes runnable is selected below, as at the end of `direct`.
      unsafe processor(cpu).pointee.inDirect = true
      var queue = KernelDirectCPU(scheduler: self, cpu: cpu)
      Platform.directWaitExpired(due.cookie, on: &queue)
      _ = lock()
      guard case .stillDisabled = unsafe processor(cpu).pointee.budget.exit(
        .perCPU, at: time(at: Platform.counterTicks()).monotonic)
      else { Platform.fault(.preemptionWindow) }
      unsafe processor(cpu).pointee.inDirect = false
      // The run queues were used at later instants meanwhile.
      now = time(at: Platform.counterTicks())
    }
    Platform.fireTimerObjects(on: cpu, at: now)
    runClusterPassIfDue(cpu, now: now.monotonic)
    _ = unsafe heart(cpu).pointee.dispatch(now: now.monotonic)
    settleWake(cpu, startedAt: counter, publicationOnly: publishesWakeOnly)
    unlock()
  }

  /// What a processor does when it has no thread: pull one that waits on
  /// another processor, and otherwise sleep until an interrupt, in the idle
  /// state the governor chooses from how long the processor's timer leaves
  /// it and the latency its threads tolerate (section 12.7 rule 2). Every
  /// processor ends its start here, with interrupts masked and no lock
  /// held; this context is the one the processor continues whenever it has
  /// nothing to run.
  // Invariant: as the accessors above and `setResident`; the processor is
  // the caller's.
  @_semantics("tarwin.context.any")
  public func idle() -> Never {
    _ = lock()
    while true {
      let cpu = Platform.currentCPU()
      // Architecture wake evidence that has to precede the no-work decision
      // is observed before either migration pulling or the run-queue scan can
      // make that decision. The hook is bounded machine state by contract.
      Platform.prepareIdleWait(on: cpu)
      var again = false
      if unsafe heart(cpu).pointee.running == 0, unsafe environments[cpu].online {
        let now = monotonic()
        let outcome = unsafe coordinator.pointee.pullIntoIdleCPU(
          cpu, now: now, environments: environmentBuffer, ledger: &ledger.pointee,
          placement: { thread, _ in Platform.placement(of: thread) },
          migrateMachineFrame: { thread, from, to in frameMayMove(thread, from, to) })
        switch outcome {
        case .migrated(let thread, let source, let to, _):
          setResident(thread, to)
          noteMigrationFrequencyEvidence(from: source, to: to, now: now, from: cpu)
          unsafe processor(cpu).pointee.pulls &+= 1
        case .rejected(.machineFrameMigrationFailed):
          // The thread is still on the processor that was told to give it up.
          again = true
        case .rejected:
          break
        }
      }
      // Having run threads and become idle again, look for work again.
      if settle(cpu) { continue }
      let plan = unsafe idleGovernorPlan(
        heart: &heart(cpu).pointee, now: monotonic(),
        nextWakeAt: processor(cpu).pointee.programmedDeadline,
        states: Platform.idleStates(on: cpu), latencyPolicy: Platform.idleLatencyPolicy)
      if !again {
        unsafe processor(cpu).pointee.idleWaits &+= 1
        if plan.state != nil { unsafe processor(cpu).pointee.governedIdleWaits &+= 1 }
      }
      unlock()
      if !again { Platform.waitForInterrupt(plan: plan) }
      Platform.enableInterrupts()
      Platform.spinHint()
      _ = lock()
    }
  }

  /// The first thing a new thread does. A thread starts holding the
  /// scheduler lock its first switch was made under, with interrupts
  /// masked.
  @_semantics("tarwin.context.any")
  public func threadStarted() {
    unlock()
    Platform.enableInterrupts()
  }
}
