/// Where one thread resides in a CPU's run queue. This is observational
/// scheduler state for the SMP composition; it carries no mutable access.
public enum SchedulerThreadResidence: Equatable, Sendable {
  case absent, suspended, ready, running, sleeping, receiving, serving
}

/// One cumulative execution snapshot for frequency-utilization accounting.
/// The counter is the exact scheduler-attributed thread execution on this
/// CPU since the queue's initialization sample. It excludes idle time and is
/// cumulative across thread creation, migration and removal; subtracting two
/// snapshots from the same queue therefore needs no scan of resident or
/// historical threads. It is scheduling-work utilization, not a substitute
/// for ThreadCpu or ProcessCpu accounting and not a claim about interrupt or
/// machine-switch overhead outside the portable scheduler boundary.
public struct SchedulerCPUUtilizationSample: Equatable, Sendable {
  public let at: UInt64
  public let executionNS: UInt64

  @_semantics("tarwin.context.any")
  public init(at: UInt64, executionNS: UInt64) {
    self.at = at
    self.executionNS = executionNS
  }

  /// Exact busy/elapsed window between an earlier sample from this same CPU
  /// and this sample. Reordered timestamps, a nonmonotonic counter or samples
  /// from different queues are invalid evidence rather than a utilization
  /// estimate.
  @_semantics("tarwin.context.any")
  public func windowSince(
    _ earlier: SchedulerCPUUtilizationSample
  ) -> (busyNS: UInt64, elapsedNS: UInt64)? {
    guard at >= earlier.at, executionNS >= earlier.executionNS else { return nil }
    return (executionNS - earlier.executionNS, at - earlier.at)
  }
}

/// A member of this type makes the structure that holds it address-only: the
/// compiler initializes and borrows such a structure where it lives. Without
/// it, an initializer of a queue-sized structure builds the value on its own
/// stack and copies it out, and a shared borrow copies the whole inline slot
/// tier to read one field; both put 16 to 60 KiB on a kernel stack of 24 KiB
/// (TS-107). It occupies no storage.
@_rawLayout(size: 0, alignment: 1)
@usableFromInline struct InPlaceStorage: ~Copyable {
  @_semantics("tarwin.context.any")
  init() {}
}

/// Single-CPU queue for early kernel threads before the SMP scheduler is
/// online. The boot CPU owns all mutations with interrupts masked. Returns
/// a thread ID for the architecture switch; zero selects the idle context.
@safe
public struct BootstrapCPU: ~Copyable {
  private let inPlace = InPlaceStorage()
  fileprivate enum State { case free, suspended, ready, running, sleeping, receiving, serving }
  fileprivate struct Slot {
    var id: UInt64 = 0
    // Exact-match identity-index chain. UInt32.max is the empty link; a
    // queue never has that many slot numbers.
    var idNext: UInt32 = .max
    // Position of this slot in the resident prefix of the slot permutation,
    // and in the dense deadline-resident index (UInt32.max when the base
    // class is not Deadline). Both are assigned after the slot is installed
    // and consumed before it is reset.
    var residentPosition: UInt32 = .max
    var deadlinePosition: UInt32 = .max
    // Scratch chain for entries temporarily lifted out of their class tree
    // during one migration enumeration; `visitEpoch` below is the stamp of
    // the last enumeration that lifted this slot.
    var skipNext: UInt32 = .max
    // Effective class under which this resident is currently counted.
    var countedClass: UInt8 = .max
    var visitEpoch: UInt64 = 0
    var state: State = .free
    var qos: UInt8 = 0
    var inheritedQos: UInt8 = 0
    var workIntervalQos: UInt8 = 0
    var weight: UInt64 = 17
    var slice: UInt64 = 3_000_000
    var served: UInt64 = 0
    var totalService: UInt64 = 0
    var readyAt: UInt64 = 0
    var virtualStart: UInt64 = 0
    var virtualDeadline: UInt64 = 0
    var receiveEpoch: UInt64 = 0
    var executor: UInt32 = .max
    // Reverse synchronous-service link owned by the receiver slot while it
    // is serving: the caller scheduling slot currently executing its machine
    // thread. This makes operations addressed to the machine thread exact
    // rather than a scan of every resident slot.
    var servingSource: UInt32 = .max
    var relativeDeadline: UInt64 = 0
    var period: UInt64 = 0
    var budgetCapacity: UInt64 = 0
    var release: UInt64 = 0
    var remainingBudget: UInt64 = 0
    var periodService: UInt64 = 0
    var reservation: UInt64 = 0
    var deadlineArmed = false
    var userReturnStopped = false
    var extendedVectors = LazyExtendedVectorState()
    // EEVDF lag frozen when the thread becomes non-runnable. At most one of
    // the two magnitudes is nonzero. The absolute virtual start cannot carry
    // this while the class clock advances for threads that remain runnable.
    var frozenVirtualBehind: UInt64 = 0
    var frozenVirtualAhead: UInt64 = 0
    var hasFrozenVirtualPosition = false
    // Numerator of the not-yet-integer part of the thread's scaled virtual
    // service, in units of 1 / lcm(1...32) of one virtual unit. The fixed
    // denominator is exact for every legal weight, so a live priority change
    // cannot discard or reinterpret fractional service. It survives request
    // boundaries so preemption does not discard fractional virtual service.
    var virtualServiceFraction: UInt64 = 0
    // Membership in the per-class runnable indexes. A thread is queued in
    // exactly one class while its state is ready or running; heapClass is
    // the effective class at insertion. A queued thread stopped at the
    // user-return boundary is parked: it is counted for its class but held
    // out of the ordered indexes, so dispatch never steps over it. Every
    // other queued thread is a node of its class's ordered tree and, in a
    // class with a starvation bound, an entry of that class's ready-age heap
    // at heapPosition.
    var heapClass: UInt8 = .max
    var heapPosition: UInt32 = .max
    var parked = false
    var treeHeight: UInt8 = 0
    var treeLeft: UInt32 = .max
    var treeRight: UInt32 = .max
    var treeParent: UInt32 = .max
    // Least virtual start in this node's subtree.
    var treeMinStart: UInt64 = .max
    // Job this thread belongs to, for the sibling rule of section 25.8.
    var job: UInt64 = 0
    // Instant of the wake-up this thread has not yet run after, or UInt64.max
    // when it has run since it last woke (section 12.11). It travels with a
    // migration, so a woken thread pulled to another CPU is still measured
    // from its wake-up.
    var wokenAt: UInt64 = .max
  }
  /// Slot storage in two tiers sharing one index space: the first 64 slots
  /// live inline so an early or small queue needs no caller memory, and
  /// every later index lives in the caller-pinned extension. Accessors address
  /// the slot in place; nothing copies a slot to read or write one field.
  @safe
  fileprivate struct SlotTable: ~Copyable {
    private let inPlace = InPlaceStorage()
    var inline = InlineArray<64, Slot>(repeating: Slot())
    var extended: UnsafeMutablePointer<SchedulerQueueSlot>? = nil
    // Both accessors address the slot where it lives, through an exclusive
    // access to the table. A shared borrow of the inline tier, or a
    // coroutine that yields from either tier, is compiled as a copy of the
    // whole inline tier before one field is read. The exclusive access to
    // `inline` names the queue's own storage, which stays put and exclusively
    // held for as long as the caller's access to the table lasts.
    // Invariant: An index below 64 addresses the inline tier, whose 64 slots
    // are laid out contiguously from the address of `inline`. A higher index
    // is below the queue's `capacity`, so `extended` is non-nil and `i - 64`
    // is inside the caller-pinned extension. The pointer names storage that
    // stays put for the caller's exclusive access to the table.
    @inline(__always)
    @_semantics("tarwin.context.any")
    private mutating func address(_ i: Int) -> UnsafeMutablePointer<Slot> {
      if i < 64 {
        return withUnsafeMutablePointer(to: &inline) {
          unsafe UnsafeMutableRawPointer($0).assumingMemoryBound(to: Slot.self) + i
        }
      }
      return unsafe withUnsafeMutablePointer(to: &extended.unsafelyUnwrapped[i - 64].slot) { unsafe $0 }
    }
    // Invariant: An index of 64 or more is below the queue's `capacity`, so
    // `extended` is non-nil and `i - 64` is inside the caller-pinned
    // extension.
    @_semantics("tarwin.context.any")
    func residentID(_ i: Int) -> UInt64 {
      unsafe i < 64 ? inline[i].id : extended.unsafelyUnwrapped[i - 64].slot.id
    }
    // Invariant: `address` returns a pointer to slot `i` that is valid for
    // the duration of this exclusive access to the table.
    @_semantics("tarwin.context.any")
    subscript(i: Int) -> Slot {
      mutating unsafeAddress { unsafe UnsafePointer(address(i)) }
      unsafeMutableAddress { unsafe address(i) }
    }
  }
  private var slots = SlotTable()
  /// Total slot capacity: the inline tier plus the caller-pinned extension.
  public let capacity: Int
  /// Slot permutation. The first `residentCount` entries are exactly the
  /// occupied slots and the rest are exactly the free ones, so allocation,
  /// release and resident enumeration never inspect an unrelated slot. A
  /// slot is resident from create or migration import until remove/export,
  /// independent of run state.
  private var inlinePermutation = InlineArray<64, UInt32>(repeating: 0)
  private var residentCount = 0
  /// Rotation of the resident prefix for bounded hotplug scans. This is a
  /// cursor into the permutation, not scheduling state: it lets repeated
  /// evacuation passes reach residents behind ones that cannot move without
  /// changing allocation, identity lookup or runnable ordering.
  private var evacuationScanOffset = 0
  // Exact-match thread identity index over the occupied slots. The kernel
  // owns thread IDs, so avalanche mixing makes sequential IDs occupy
  // independent buckets while every lookup remains exact. Chains live in the
  // slots themselves and need no allocation or tombstones. Two buckets per
  // slot of capacity, rounded down to a power of two.
  private var inlineBuckets = InlineArray<128, UInt32>(repeating: .max)
  private let bucketMask: UInt64
  // Dense index of resident slots whose base class is Deadline, bounded by
  // `deadlineResidentLimit`. Most SMP CPUs have none; the index makes
  // periodic-deadline catch-up cost proportional to realtime residents, and
  // the bound keeps that cost fixed however many threads the queue holds.
  // Effective-class demotions remain visible through budget state.
  private var inlineDeadlineIndex = InlineArray<64, UInt32>(repeating: 0)
  private var deadlineCount = 0
  /// Most Deadline-class threads one CPU queue hosts at a time.
  @_semantics("tarwin.context.any")
  public static var deadlineResidentLimit: Int { 64 }
  private var visitEpoch: UInt64 = 0
  // Residents by effective class, runnable or not, so the idle governor
  // reads the resident class mix without visiting residents.
  private var residentClassCounts = InlineArray<7, UInt32>(repeating: 0)
  private var clocks = InlineArray<7, UInt64>(repeating: 0)
  private var weights = InlineArray<7, UInt64>(repeating: 0)
  // Runnable ordering, one balanced tree per scheduling class threaded
  // through the slots. Ordinary classes order by virtual deadline and carry
  // each subtree's least virtual start, which answers the EEVDF questions in
  // logarithmic time without tracking eligibility as membership: the
  // earliest-deadline eligible thread, the earliest-starting thread when none
  // is eligible, and the first instant at which a not-yet-eligible peer
  // would win. The Deadline class orders by absolute deadline.
  private var classRoots = InlineArray<7, UInt32>(repeating: .max)
  private var classCounts = InlineArray<7, UInt32>(repeating: 0)
  // Runnable threads vetoed at the user-return boundary, by queued class.
  private var parkedCounts = InlineArray<7, UInt32>(repeating: 0)
  // Per-class binary heaps over slot indices ordered by ready time, kept for
  // the classes with a section-12.2 starvation bound. The root is the
  // longest-waiting dispatchable thread of its class, so both the starvation
  // grant and the timer that enforces the bound read one entry.
  private var ageHeaps = InlineArray<448, UInt32>(repeating: 0)
  private var ageCounts = InlineArray<7, UInt32>(repeating: 0)
  // Fixed-slot fractional class-clock state. The denominator is the last
  // nonzero aggregate weight; conversion at a weight change is floored,
  // keeping the integer clock monotone without allocation or widening state.
  private var clockRemainders = InlineArray<7, UInt64>(repeating: 0)
  private var clockRemainderWeights = InlineArray<7, UInt64>(repeating: 0)
  private var active: Int? = nil
  private var starvationQuantum = false
  // Section 25.8: the isolated core this queue is a hardware thread of.
  private var isolatedCore: UnsafeMutablePointer<SchedulerIsolatedCore>? = nil
  private var coreLane = 0
  // The running thread holds a turn granted by a yielding sibling.
  private var coreProtected = false
  // Section 12.8: where this queue publishes its load for wake placement.
  private var placementBoard: SchedulerPlacementBoard? = nil
  private var placementSlot = 0
  private var placementPublished: UInt64 = 0
  private var executedThreadNS: UInt64 = 0
  private let initializedAt: UInt64
  private var last: UInt64
  /// Stable CPU identity supplied at creation.
  public let identity: UInt64
  private var receiveEpoch: UInt64 = 0
  public private(set) var deadlineUsedPpb: UInt64 = 0
  private var thermalPolicy: ThermalThrottlePolicy?
  private var thermalWindowStart: UInt64 = 0
  private var thermalService = InlineArray<7, UInt64>(repeating: 0)

  /// Least common multiple of every legal EEVDF weight (1...32). Fractional
  /// virtual service uses it as a fixed denominator, which keeps priority
  /// changes exact: 17 service units divided by any weight in the range has
  /// an exact numerator in this scale.
  private static var virtualServiceFractionScale: UInt64 { 144_403_552_893_600 }

  /// Supply the stable, unique nonzero CPU identity for direct service calls.
  @_semantics("tarwin.context.any")
  public init(now: UInt64, identity: UInt64 = 0) {
    self.identity = identity
    initializedAt = now
    last = now
    thermalWindowStart = now
    capacity = 64
    bucketMask = 127
    for i in 0..<64 { inlinePermutation[i] = UInt32(i) }
  }

  /// Whether a queue can address `count` extension slots beside its inline
  /// tier: slot numbers are 32-bit and the all-ones value is the empty link.
  @_semantics("tarwin.context.any")
  public static func canExtend(by count: Int) -> Bool { count < Int(UInt32.max) - 64 }

  /// A queue whose resident capacity is the 64 inline slots plus one slot per
  /// element of `storage`. The platform sizes it for the threads this CPU
  /// may host (section 32 allows 65,536 per process); the storage stays
  /// pinned and exclusively owned by this queue for its whole lifetime.
  /// Every operation costs the same as on the inline queue: identity lookup
  /// is one hash probe, slot allocation and release are constant, and run
  /// ordering is logarithmic in the runnable threads of one class.
  ///
  /// The initializer cannot fail, so the queue is built directly in the
  /// storage its owner gives it; a failable one would build a second,
  /// queue-sized value on the caller's kernel stack first (TS-107). The
  /// caller checks `canExtend(by:)` and refuses storage it rejects.
  // Invariant: The caller of this `@unsafe` initializer vouches that the
  // storage is pinned and exclusively this queue's for its lifetime. Each
  // element is initialized through the buffer's own base and count before the
  // base is kept.
  @_semantics("tarwin.context.any")
  @unsafe public init(
    now: UInt64, identity: UInt64 = 0,
    extending storage: UnsafeMutableBufferPointer<SchedulerQueueSlot>
  ) {
    precondition(BootstrapCPU.canExtend(by: storage.count))
    self.identity = identity
    initializedAt = now
    last = now
    thermalWindowStart = now
    capacity = 64 + storage.count
    var buckets = 128
    while buckets * 2 <= 128 + 2 * storage.count { buckets *= 2 }
    bucketMask = UInt64(buckets - 1)
    for i in 0..<64 { inlinePermutation[i] = UInt32(i) }
    if let base = storage.baseAddress, storage.count != 0 {
      for k in 0..<storage.count {
        unsafe (base + k).initialize(to: SchedulerQueueSlot())
        unsafe base[k].permutation = UInt32(64 + k)
      }
      unsafe slots.extended = unsafe base
    }
  }

  // Invariant: `slots.extended` is nil or the base of the caller-pinned
  // extension the `@unsafe` initializer took, which holds `capacity - 64`
  // initialized elements. A position of 64 or more is below `capacity`.
  @_semantics("tarwin.context.any")
  private mutating func permutation(_ position: Int) -> Int {
    unsafe position < 64
      ? Int(inlinePermutation[position])
      : Int(slots.extended.unsafelyUnwrapped[position - 64].permutation)
  }

  // Invariant: `slots.extended` is nil or the base of the caller-pinned
  // extension the `@unsafe` initializer took, which holds `capacity - 64`
  // initialized elements. A position of 64 or more is below `capacity`.
  @_semantics("tarwin.context.any")
  private mutating func setPermutation(_ position: Int, _ index: Int) {
    if position < 64 { inlinePermutation[position] = UInt32(index) }
    else { unsafe slots.extended.unsafelyUnwrapped[position - 64].permutation = UInt32(index) }
  }

  @_semantics("tarwin.context.any")
  private mutating func deadlineIndex(_ position: Int) -> Int {
    Int(inlineDeadlineIndex[position])
  }

  @_semantics("tarwin.context.any")
  private mutating func setDeadlineIndex(_ position: Int, _ index: Int) {
    inlineDeadlineIndex[position] = UInt32(index)
  }

  // Invariant: `slots.extended` is nil or the base of the caller-pinned
  // extension the `@unsafe` initializer took, which holds `capacity - 64`
  // initialized elements. A bucket number is masked by `bucketMask`, and the
  // initializer sized the table to at most 128 buckets plus two per extension
  // element.
  @_semantics("tarwin.context.any")
  private mutating func bucketHead(_ bucket: Int) -> UInt32 {
    unsafe bucket < 128
      ? inlineBuckets[bucket]
      : slots.extended.unsafelyUnwrapped[(bucket - 128) / 2].buckets[(bucket - 128) % 2]
  }

  // Invariant: `slots.extended` is nil or the base of the caller-pinned
  // extension the `@unsafe` initializer took, which holds `capacity - 64`
  // initialized elements. A bucket number is masked by `bucketMask`, and the
  // initializer sized the table to at most 128 buckets plus two per extension
  // element.
  @_semantics("tarwin.context.any")
  private mutating func setBucketHead(_ bucket: Int, _ head: UInt32) {
    if bucket < 128 { inlineBuckets[bucket] = head }
    else { unsafe slots.extended.unsafelyUnwrapped[(bucket - 128) / 2].buckets[(bucket - 128) % 2] = head }
  }

  /// Make an installed slot resident. `i` is the slot `firstFreeSlot`
  /// returned, which is the first entry of the permutation's free suffix.
  @_semantics("tarwin.context.any")
  private mutating func occupy(_ i: Int) {
    slots[i].residentPosition = UInt32(residentCount)
    slots[i].countedClass = .max
    residentCount += 1
    recountResident(i)
  }

  /// Keep the per-class resident counts in step after anything that can
  /// change a resident's effective class.
  @_semantics("tarwin.context.any")
  private mutating func recountResident(_ i: Int) {
    let now = effectiveClass(i)
    let counted = slots[i].countedClass
    guard counted != now else { return }
    if counted != .max { residentClassCounts[Int(counted)] -= 1 }
    residentClassCounts[Int(now)] += 1
    slots[i].countedClass = now
  }

  /// Return a resident slot to the free suffix before it is reset.
  @_semantics("tarwin.context.any")
  private mutating func vacate(_ i: Int) {
    if slots[i].countedClass != .max {
      residentClassCounts[Int(slots[i].countedClass)] -= 1
      slots[i].countedClass = .max
    }
    let position = Int(slots[i].residentPosition)
    let lastPosition = residentCount - 1
    let last = permutation(lastPosition)
    setPermutation(position, last)
    slots[last].residentPosition = UInt32(position)
    setPermutation(lastPosition, i)
    residentCount = lastPosition
  }
  // Mutating reads let Embedded Swift borrow individual inline slots in place.
  @_semantics("tarwin.context.any")
  public var running: UInt64 {
    mutating get {
      guard let i = active else { return 0 }
      let executor = slots[i].executor
      return slots[executor == .max ? i : Int(executor)].id
    }
  }
  @_semantics("tarwin.context.any")
  public var charging: UInt64 {
    mutating get {
      if let i = active { return slots[i].id }
      return 0
    }
  }

  /// Exact storage stride of one thread slot for memory-ownership audit.
  /// The type stays private; only its size crosses the module boundary.
  @_semantics("tarwin.context.any")
  public static var slotStorageBytes: Int { MemoryLayout<Slot>.stride }

  /// Visit the thread id of every occupied slot exactly once for ownership
  /// audit. A slot is occupied from create until remove, regardless of
  /// whether the thread is ready, sleeping, suspended or migrating.
  /// This is the one non-mutating reader, kept so an auditor holding only a
  /// shared borrow of the queue can use it; nothing on a scheduling path
  /// calls it.
  // Invariant: `slots.extended` is nil or the base of the caller-pinned
  // extension the `@unsafe` initializer took, which holds `capacity - 64`
  // initialized elements. Positions are below `residentCount`, which never
  // exceeds `capacity`.
  @_semantics("tarwin.context.any")
  public func forEachOccupiedSlot(_ body: (UInt64) -> Void) {
    for position in 0..<residentCount {
      let i = unsafe position < 64
        ? Int(inlinePermutation[position])
        : Int(slots.extended.unsafelyUnwrapped[position - 64].permutation)
      body(slots.residentID(i))
    }
  }

  /// Number of resident thread slots. This is O(1) exact queue state for
  /// bounded evacuation reports, not a scan of the permutation.
  @_semantics("tarwin.context.any")
  public var occupiedSlotCount: Int { residentCount }

  /// Copy occupied thread ids for one bounded hotplug evacuation pass,
  /// starting at the resident-scan cursor and rotating it past exactly the
  /// copied window. `incomplete` means residents remain outside this pass's
  /// window. Unlike `forEachOccupiedSlot`, which is an audit of the whole
  /// queue, this scan stops at the output bound: fixed hotplug storage never
  /// pays for residents it has not yet reached, and repeated passes reach
  /// residents behind ones that cannot move instead of scanning the same
  /// prefix forever. Removal may compact the permutation underneath the
  /// cursor, but the finite offline set is still retested cyclically; once
  /// only immovable residents remain every pass reports those same residents
  /// instead of starving unscanned ones forever.
  // Invariant: as `forEachOccupiedSlot`; writes only below `output.count`.
  @_semantics("tarwin.context.any")
  public mutating func copyOccupiedSlotIDs(
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> (copied: Int, incomplete: Bool) {
    guard residentCount != 0 else {
      evacuationScanOffset = 0
      return (0, false)
    }
    let start = evacuationScanOffset % residentCount
    let limit = min(output.count, residentCount)
    for position in 0..<limit {
      let residentPosition = (start + position) % residentCount
      let i = unsafe residentPosition < 64
        ? Int(inlinePermutation[residentPosition])
        : Int(slots.extended.unsafelyUnwrapped[residentPosition - 64].permutation)
      unsafe output[position] = slots.residentID(i)
    }
    evacuationScanOffset = (start + limit) % residentCount
    return (limit, limit != residentCount)
  }

  /// Instantaneous runnable load used only as a model-relative balancing
  /// tiebreak. Sleeping, suspended, receiving and donated-server slots are
  /// not independently runnable and therefore contribute nothing.
  @_semantics("tarwin.context.any")
  public var runnableLoad: UInt32 {
    var load: UInt32 = 0
    for qos in 1...Int(SchedClass.deadline) { load += classCounts[qos] }
    return load
  }

  /// Locate a thread without accounting or otherwise mutating queue state.
  @_semantics("tarwin.context.any")
  public mutating func residence(of id: UInt64) -> SchedulerThreadResidence {
    guard let i = find(id) else { return .absent }
    switch slots[i].state {
    case .free: return .absent
    case .suspended: return .suspended
    case .ready: return .ready
    case .running: return .running
    case .sleeping: return .sleeping
    case .receiving: return .receiving
    case .serving: return .serving
    }
  }

  /// Visit each effective class that has at least one resident thread, once
  /// per class. This is an observational snapshot under the caller's queue lock: sleeping and
  /// suspended threads count because a later wake can still target this CPU,
  /// and donated or interval-boosted precedence is the class that matters.
  @_semantics("tarwin.context.any")
  public mutating func forEachResidentClass(_ body: (UInt8) -> Void) {
    for qos in 0...Int(SchedClass.deadline) where residentClassCounts[qos] != 0 {
      body(UInt8(qos))
    }
  }

  /// Visit the effective class of every resident thread, once per resident.
  /// The cost is proportional to the resident set; a caller that needs only
  /// the class mix uses `forEachResidentClass`.
  @_semantics("tarwin.context.any")
  public mutating func forEachResidentEffectiveClass(_ body: (UInt8) -> Void) {
    for position in 0..<residentCount { body(effectiveClass(permutation(position))) }
  }

  /// Whether this resident thread is stopped at the user-return boundary by
  /// job freezing. The bit is independent of wait state: wake, migration and
  /// QoS propagation preserve it, and only the job thaw path may clear it.
  @_semantics("tarwin.context.any")
  public mutating func isStoppedAtUserReturn(_ id: UInt64) -> Bool? {
    guard let i = find(id), slots[i].state != .free else { return nil }
    return slots[i].userReturnStopped
  }

  /// Current realtime reservation of one resident thread, zero for a thread
  /// outside the deadline class. SMP admission composition reads this before
  /// replacement or teardown; it does not mutate accounting.
  @_semantics("tarwin.context.any")
  public mutating func realtimeReservationPpb(of id: UInt64) -> UInt64? {
    guard let i = find(id), slots[i].state != .free else { return nil }
    return slots[i].reservation
  }

  /// Mark the scheduler-visible result of the job-freeze user-return gate.
  /// The caller sets this only when the architecture is at that boundary;
  /// freezing a job while a thread runs inside the kernel does not itself
  /// truncate kernel execution. Selection treats the bit as a hard veto.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setStoppedAtUserReturn(
    _ id: UInt64, stopped: Bool, now: UInt64
  ) -> Bool {
    guard account(now), let i = find(id), slots[i].state != .free else { return false }
    guard slots[i].userReturnStopped != stopped else { return true }
    if queuedInRunHeap(i) {
      // Parking follows the stop bit: leave under the old bit, rejoin under
      // the new one.
      let qos = Int(slots[i].heapClass)
      removeRunHeap(i)
      slots[i].userReturnStopped = stopped
      insertRunHeap(i, qos: qos)
    } else {
      slots[i].userReturnStopped = stopped
    }
    return true
  }

  @inline(__always)
  @_semantics("tarwin.context.any")
  private func idBucket(_ id: UInt64) -> Int {
    Int(mixedKernelThreadID(id) & bucketMask)
  }

  @_semantics("tarwin.context.any")
  private mutating func linkID(_ i: Int) {
    let bucket = idBucket(slots[i].id)
    slots[i].idNext = bucketHead(bucket)
    setBucketHead(bucket, UInt32(i))
  }

  @_semantics("tarwin.context.any")
  private mutating func unlinkID(_ i: Int) {
    let bucket = idBucket(slots[i].id)
    var previous = UInt32.max
    var current = bucketHead(bucket)
    while current != .max {
      if current == UInt32(i) {
        let next = slots[Int(current)].idNext
        if previous == .max {
          setBucketHead(bucket, next)
        } else {
          slots[Int(previous)].idNext = next
        }
        slots[i].idNext = .max
        return
      }
      previous = current
      current = slots[Int(current)].idNext
    }
    slots[i].idNext = .max
  }

  @_semantics("tarwin.context.any")
  private mutating func find(_ id: UInt64) -> Int? {
    guard id != 0 else { return nil }
    var current = bucketHead(idBucket(id))
    while current != .max {
      let i = Int(current)
      if slots[i].id == id { return i }
      current = slots[i].idNext
    }
    return nil
  }

  /// A free slot, or nil at the queue's capacity. Free slots are exactly
  /// the suffix of the slot permutation, so allocation never scans.
  @_semantics("tarwin.context.any")
  private mutating func firstFreeSlot() -> Int? {
    residentCount == capacity ? nil : permutation(residentCount)
  }

  @_semantics("tarwin.context.any")
  private mutating func markDeadlineSlot(_ i: Int) {
    guard slots[i].deadlinePosition == .max else { return }
    slots[i].deadlinePosition = UInt32(deadlineCount)
    setDeadlineIndex(deadlineCount, i)
    deadlineCount += 1
  }

  @_semantics("tarwin.context.any")
  private mutating func clearDeadlineSlot(_ i: Int) {
    guard slots[i].deadlinePosition != .max else { return }
    let position = Int(slots[i].deadlinePosition)
    let last = deadlineIndex(deadlineCount - 1)
    setDeadlineIndex(position, last)
    slots[last].deadlinePosition = UInt32(position)
    slots[i].deadlinePosition = .max
    deadlineCount -= 1
  }

  /// Deadline admission is not available before SMP startup.
  @_semantics("tarwin.context.any")
  public mutating func create(id: UInt64, qos: UInt8, priority: Int = 0, slice: UInt64 = 3_000_000)
    -> Bool
  {
    guard id != 0, find(id) == nil, (SchedClass.background...SchedClass.interactive).contains(qos),
      virtualSlice(slice, priority) != 0
    else { return false }
    guard let i = firstFreeSlot() else { return false }
    slots[i] = Slot(
      id: id, state: .suspended, qos: qos, weight: UInt64(priority + 17), slice: slice)
    linkID(i)
    occupy(i)
    return true
  }

  /// Admit one real-time thread on this bootstrap CPU/cluster. The job
  /// reservation totals are maintained by the job object across CPUs; this
  /// early scheduler owns the one-CPU cluster total itself.
  @_semantics("tarwin.context.any")
  public mutating func createDeadline(
    id: UInt64, budget: UInt64, period: UInt64, deadline: UInt64,
    priority: Int = 0, slice: UInt64 = 3_000_000,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000
  ) -> Bool {
    let request = reservationPpb(budget, period, deadline)
    guard id != 0, find(id) == nil, request != 0, deadlineCount < Self.deadlineResidentLimit,
      canAdmit(
        request, deadlineUsedPpb, clusterCapacityPpb,
        jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled),
      virtualSlice(slice, priority) != 0
    else { return false }
    guard let i = firstFreeSlot() else { return false }
    slots[i] = Slot(
      id: id, state: .suspended, qos: SchedClass.deadline,
      weight: UInt64(priority + 17), slice: slice)
    slots[i].relativeDeadline = deadline
    slots[i].period = period
    slots[i].budgetCapacity = budget
    slots[i].remainingBudget = budget
    slots[i].reservation = request
    deadlineUsedPpb += request
    linkID(i)
    markDeadlineSlot(i)
    occupy(i)
    return true
  }

  @_semantics("tarwin.context.any")
  private static func sum(_ a: UInt64, _ b: UInt64) -> UInt64 {
    let (v, overflow) = a.addingReportingOverflow(b)
    return overflow ? .max : v
  }

  @_semantics("tarwin.context.any")
  private mutating func resetThermalService() {
    for i in thermalService.indices { thermalService[i] = 0 }
  }

  @_semantics("tarwin.context.any")
  private mutating func advanceThermalWindow(now: UInt64) {
    guard let policy = thermalPolicy else { return }
    let boundary = Self.sum(thermalWindowStart, policy.windowNS)
    guard now >= boundary else { return }
    let elapsed = now - thermalWindowStart
    let windows = elapsed / policy.windowNS
    guard windows != 0 else { return }
    thermalWindowStart += windows * policy.windowNS
    resetThermalService()
  }

  @_semantics("tarwin.context.any")
  private mutating func chargeThermal(_ qos: UInt8, elapsed: UInt64) {
    guard thermalPolicy != nil, qos < 7 else { return }
    thermalService[Int(qos)] = Self.sum(thermalService[Int(qos)], elapsed)
  }

  // These helpers borrow the noncopyable queue: passing the nearly 10 KiB
  // BootstrapCPU by value would materialize a full copy in a dispatch-path
  // stack frame. thermalLimit is also always inline because embedded
  // codegen otherwise preserves that copy around the outlined helper call.
  @_semantics("tarwin.context.any")
  private borrowing func thermalCapPpb(for qos: UInt8) -> UInt32? {
    thermalPolicy?.capPpb(for: qos)
  }

  @inline(__always)
  @_semantics("tarwin.context.any")
  private borrowing func thermalLimit(for qos: UInt8) -> UInt64? {
    guard let policy = thermalPolicy, let cap = thermalCapPpb(for: qos) else { return nil }
    return thermalRuntimeLimit(windowNS: policy.windowNS, capPpb: cap)
  }

  @_semantics("tarwin.context.any")
  private mutating func thermalAllows(_ i: Int) -> Bool {
    let qos = effectiveClass(i)
    guard let limit = thermalLimit(for: qos) else { return true }
    return thermalService[Int(qos)] < limit
  }

  /// The thermal class caps this run queue enforces, nil for none.
  @_semantics("tarwin.context.any")
  public var thermalThrottlePolicy: ThermalThrottlePolicy? { thermalPolicy }

  /// Install the CPU-time caps selected by the thermal composer. Installing
  /// a policy with a different window, or one where there was none, starts
  /// a fresh accounting window; the composer owns
  /// the thermal state machine and cadence, while the run queue owns
  /// enforcement. The policy already installed is kept with its window and
  /// the service counted in it, so a composer that states the caps on every
  /// pass, more often than the window, does not hand each capped class a
  /// fresh allowance per pass (TS-124).
  @_semantics("tarwin.context.any")
  public mutating func setThermalThrottlePolicy(
    _ policy: ThermalThrottlePolicy?, now: UInt64
  ) -> Bool {
    if let policy, !policy.isValid { return false }
    guard account(now) else { return false }
    if policy == thermalPolicy { return true }
    // Caps over the same window as the ones they replace are held against
    // the service already counted in it: a cluster that goes from Serious
    // to Critical tightens the allowance and does not renew it.
    let sameWindow = policy != nil && policy?.windowNS == thermalPolicy?.windowNS
    thermalPolicy = policy
    if !sameWindow {
      thermalWindowStart = now
      resetThermalService()
    }
    return true
  }

  // Compute floor(17 * runtime / weight) without overflowing at long uptimes.
  @_semantics("tarwin.context.any")
  private static func scaled(_ runtime: UInt64, _ weight: UInt64) -> UInt64 {
    let (whole, overflow) = (runtime / weight).multipliedReportingOverflow(by: 17)
    return overflow ? .max : sum(whole, runtime % weight * 17 / weight)
  }

  // Invert the carried class-clock fraction for a positive virtual-time
  // distance: the first real-time delta whose scaled value reaches it,
  // saturated rather than overflowing. With remainder r and aggregate weight
  // w, one real delta dt advances floor((17 * dt + r) / w) virtual units.
  @_semantics("tarwin.context.any")
  private static func realTime(
    forVirtualDelta delta: UInt64, weight: UInt64, remainder: UInt64
  ) -> UInt64 {
    guard delta != 0, weight != 0 else { return 0 }
    let product = delta.multipliedFullWidth(by: weight)
    var high = product.high
    var low = product.low
    if low < remainder {
      low = low &- remainder
      high &-= 1
    } else {
      low -= remainder
    }
    // Subtracting the carried numerator can borrow exactly across the
    // 17×2^64 boundary, so the overflow test belongs after that borrow.
    guard high < 17 else { return .max }
    let division = divideFullWidthBySmall(high: high, low: low, divisor: 17)
    if division.remainder == 0 { return division.quotient }
    return division.quotient == .max ? .max : division.quotient + 1
  }

  /// Convert the carried fractional value when the aggregate denominator
  /// changes. Conversion happens at the weight-change instant, so it is valid
  /// to perform lazily before the next advance or prediction: no time can be
  /// attributed to either denominator in zero elapsed time.
  @_semantics("tarwin.context.any")
  private mutating func normalizeClassClockRemainder(_ q: Int, weight: UInt64) {
    guard weight != 0, clockRemainderWeights[q] != weight else { return }
    let old = clockRemainderWeights[q]
    clockRemainders[q] = old == 0 ? 0 : clockRemainders[q] * weight / old
    clockRemainderWeights[q] = weight
  }

  /// Advance one class clock by real execution time while carrying the
  /// fractional numerator across scheduler events. Without this carry every
  /// preemption or timer probe would round the class clock down again and
  /// make EEVDF eligibility depend on event splitting rather than service.
  @_semantics("tarwin.context.any")
  private static func scaledCarrying(
    _ elapsed: UInt64, weight: UInt64, remainder: UInt64
  ) -> (advance: UInt64, remainder: UInt64) {
    guard weight != 0 else { return (0, remainder) }
    let whole = elapsed / weight
    let partial = elapsed % weight
    let wholeScaled = whole.multipliedReportingOverflow(by: 17)
    var advance = wholeScaled.overflow ? .max : wholeScaled.partialValue
    let numerator = remainder + partial * 17
    advance = sum(advance, numerator / weight)
    return (advance, numerator % weight)
  }

  @_semantics("tarwin.context.any")
  private mutating func advanceClassClock(_ q: Int, elapsed: UInt64, weight: UInt64) {
    guard weight != 0 else { return }
    normalizeClassClockRemainder(q, weight: weight)
    guard elapsed != 0 else { return }
    let scaled = Self.scaledCarrying(elapsed, weight: weight, remainder: clockRemainders[q])
    clockRemainders[q] = scaled.remainder
    clocks[q] = Self.sum(clocks[q], scaled.advance)
  }

  @_semantics("tarwin.context.any")
  private mutating func advanceClassClock(_ q: Int, elapsed: UInt64) {
    advanceClassClock(q, elapsed: elapsed, weight: weights[q])
  }

  /// Exact integer part of this thread's scaled service for the segment just
  /// closed, carrying the fractional numerator across request boundaries.
  /// `(17 * served) mod weight` is evaluated modulo the small weight before
  /// multiplication, while the fixed lcm denominator carries the fractional
  /// part losslessly across later weight changes.
  @_semantics("tarwin.context.any")
  private mutating func closeScaledService(_ i: Int) -> UInt64 {
    let weight = slots[i].weight
    var service = Self.scaled(slots[i].served, weight)
    let remainderUnits = (slots[i].served % weight) * 17 % weight
    let addedFraction = remainderUnits * (Self.virtualServiceFractionScale / weight)
    var fraction = slots[i].virtualServiceFraction + addedFraction
    if fraction >= Self.virtualServiceFractionScale {
      fraction -= Self.virtualServiceFractionScale
      service = Self.sum(service, 1)
    }
    slots[i].virtualServiceFraction = fraction
    return service
  }

  @_semantics("tarwin.context.any")
  private mutating func effectiveClass(_ i: Int) -> UInt8 {
    if slots[i].qos == SchedClass.deadline {
      return slots[i].remainingBudget == 0 ? SchedClass.interactive : SchedClass.deadline
    }
    return max(max(slots[i].qos, slots[i].inheritedQos), slots[i].workIntervalQos)
  }


  @_semantics("tarwin.context.any")
  private mutating func thermalClassOpen(_ qos: Int) -> Bool {
    guard let limit = thermalLimit(for: UInt8(qos)) else { return true }
    return thermalService[qos] < limit
  }

  @_semantics("tarwin.context.any")
  private mutating func queuedInRunHeap(_ i: Int) -> Bool {
    slots[i].heapClass != .max
  }

  /// Whether the slot is a node of its class's ordered tree: queued and not
  /// parked at the user-return boundary.
  @_semantics("tarwin.context.any")
  private mutating func inRunTree(_ i: Int) -> Bool {
    slots[i].heapClass != .max && !slots[i].parked
  }

  /// Dispatchable runnable threads of a class: queued and not parked.
  @_semantics("tarwin.context.any")
  private func totalRunHeapCount(_ qos: Int) -> Int {
    Int(classCounts[qos])
  }

  /// Every runnable thread of a class, parked ones included.
  @_semantics("tarwin.context.any")
  private func queuedCount(_ qos: Int) -> Int {
    Int(classCounts[qos]) + Int(parkedCounts[qos])
  }

  // MARK: Ordered class trees

  @inline(__always)
  @_semantics("tarwin.context.any")
  private mutating func treeBefore(_ lhs: Int, _ rhs: Int, qos: Int) -> Bool {
    if qos == Int(SchedClass.deadline) {
      let leftDeadline = Self.sum(slots[lhs].release, slots[lhs].relativeDeadline)
      let rightDeadline = Self.sum(slots[rhs].release, slots[rhs].relativeDeadline)
      return leftDeadline == rightDeadline ? slots[lhs].id < slots[rhs].id
        : leftDeadline < rightDeadline
    }
    if slots[lhs].virtualDeadline != slots[rhs].virtualDeadline {
      return slots[lhs].virtualDeadline < slots[rhs].virtualDeadline
    }
    return slots[lhs].id < slots[rhs].id
  }

  @inline(__always)
  @_semantics("tarwin.context.any")
  private mutating func treeHeight(_ link: UInt32) -> Int {
    link == .max ? 0 : Int(slots[Int(link)].treeHeight)
  }

  @inline(__always)
  @_semantics("tarwin.context.any")
  private mutating func treeMinStart(_ link: UInt32) -> UInt64 {
    link == .max ? .max : slots[Int(link)].treeMinStart
  }

  @inline(__always)
  @_semantics("tarwin.context.any")
  private mutating func refreshTreeNode(_ n: Int) {
    let left = slots[n].treeLeft
    let right = slots[n].treeRight
    slots[n].treeHeight = UInt8(1 + max(treeHeight(left), treeHeight(right)))
    slots[n].treeMinStart = min(
      slots[n].virtualStart, min(treeMinStart(left), treeMinStart(right)))
  }

  /// Point `parent`'s link to `old` at `new` instead (the class root when
  /// `parent` is empty).
  @_semantics("tarwin.context.any")
  private mutating func replaceTreeChild(
    of parent: UInt32, _ old: Int, with new: UInt32, qos: Int
  ) {
    if parent == .max {
      classRoots[qos] = new
    } else if slots[Int(parent)].treeLeft == UInt32(old) {
      slots[Int(parent)].treeLeft = new
    } else {
      slots[Int(parent)].treeRight = new
    }
    if new != .max { slots[Int(new)].treeParent = parent }
  }

  @_semantics("tarwin.context.any")
  private mutating func rotateTreeLeft(_ x: Int, qos: Int) -> Int {
    let y = Int(slots[x].treeRight)
    let inner = slots[y].treeLeft
    replaceTreeChild(of: slots[x].treeParent, x, with: UInt32(y), qos: qos)
    slots[x].treeRight = inner
    if inner != .max { slots[Int(inner)].treeParent = UInt32(x) }
    slots[y].treeLeft = UInt32(x)
    slots[x].treeParent = UInt32(y)
    refreshTreeNode(x)
    refreshTreeNode(y)
    return y
  }

  @_semantics("tarwin.context.any")
  private mutating func rotateTreeRight(_ x: Int, qos: Int) -> Int {
    let y = Int(slots[x].treeLeft)
    let inner = slots[y].treeRight
    replaceTreeChild(of: slots[x].treeParent, x, with: UInt32(y), qos: qos)
    slots[x].treeLeft = inner
    if inner != .max { slots[Int(inner)].treeParent = UInt32(x) }
    slots[y].treeRight = UInt32(x)
    slots[x].treeParent = UInt32(y)
    refreshTreeNode(x)
    refreshTreeNode(y)
    return y
  }

  /// Restore height balance and subtree summaries upward from `start`. An
  /// ancestor sees a subtree only through its height and least start, so the
  /// walk ends at the first position whose two summaries came out unchanged.
  /// A node whose stored summaries do not describe its position before the
  /// change (a fresh leaf, a successor moved into a removed node's place)
  /// carries that position's previous summaries when the walk starts.
  @_semantics("tarwin.context.any")
  private mutating func rebalanceTree(from start: UInt32, qos: Int) {
    var link = start
    while link != .max {
      var n = Int(link)
      let heightBefore = slots[n].treeHeight
      let minStartBefore = slots[n].treeMinStart
      refreshTreeNode(n)
      let left = slots[n].treeLeft
      let right = slots[n].treeRight
      let balance = treeHeight(left) - treeHeight(right)
      if balance > 1 {
        let l = Int(left)
        if treeHeight(slots[l].treeLeft) < treeHeight(slots[l].treeRight) {
          _ = rotateTreeLeft(l, qos: qos)
        }
        n = rotateTreeRight(n, qos: qos)
      } else if balance < -1 {
        let r = Int(right)
        if treeHeight(slots[r].treeRight) < treeHeight(slots[r].treeLeft) {
          _ = rotateTreeRight(r, qos: qos)
        }
        n = rotateTreeLeft(n, qos: qos)
      }
      if slots[n].treeHeight == heightBefore, slots[n].treeMinStart == minStartBefore { return }
      link = slots[n].treeParent
    }
  }

  @_semantics("tarwin.context.any")
  private mutating func insertTree(_ i: Int, qos: Int) {
    slots[i].treeLeft = .max
    slots[i].treeRight = .max
    slots[i].treeHeight = 0
    slots[i].treeMinStart = .max
    var parent = UInt32.max
    var link = classRoots[qos]
    var goesLeft = false
    while link != .max {
      parent = link
      goesLeft = treeBefore(i, Int(link), qos: qos)
      link = goesLeft ? slots[Int(link)].treeLeft : slots[Int(link)].treeRight
    }
    slots[i].treeParent = parent
    if parent == .max {
      classRoots[qos] = UInt32(i)
    } else if goesLeft {
      slots[Int(parent)].treeLeft = UInt32(i)
    } else {
      slots[Int(parent)].treeRight = UInt32(i)
    }
    rebalanceTree(from: UInt32(i), qos: qos)
  }

  /// Unlink a node by its links alone. The node's own key is never read, so
  /// a caller may change the key first and reinsert afterwards.
  @_semantics("tarwin.context.any")
  private mutating func removeTree(_ i: Int, qos: Int) {
    let parent = slots[i].treeParent
    let left = slots[i].treeLeft
    let right = slots[i].treeRight
    if left == .max {
      replaceTreeChild(of: parent, i, with: right, qos: qos)
      rebalanceTree(from: parent, qos: qos)
    } else if right == .max {
      replaceTreeChild(of: parent, i, with: left, qos: qos)
      rebalanceTree(from: parent, qos: qos)
    } else {
      var successor = Int(right)
      while slots[successor].treeLeft != .max { successor = Int(slots[successor].treeLeft) }
      var repair = UInt32(successor)
      if successor != Int(right) {
        let successorParent = slots[successor].treeParent
        replaceTreeChild(
          of: successorParent, successor, with: slots[successor].treeRight, qos: qos)
        slots[successor].treeRight = right
        slots[Int(right)].treeParent = UInt32(successor)
        repair = successorParent
      }
      slots[successor].treeLeft = left
      slots[Int(left)].treeParent = UInt32(successor)
      replaceTreeChild(of: parent, i, with: UInt32(successor), qos: qos)
      // The successor now stands where the removed node stood. Repair the
      // path below it first, then the path from it, which compares against
      // the removed node's summaries for that position.
      if repair != UInt32(successor) {
        slots[successor].treeHeight = 0
        slots[successor].treeMinStart = .max
        rebalanceTree(from: repair, qos: qos)
        if slots[successor].treeHeight != 0 {
          // The lower walk already passed through and repaired upward.
          slots[i].treeLeft = .max
          slots[i].treeRight = .max
          slots[i].treeParent = .max
          slots[i].treeHeight = 0
          slots[i].treeMinStart = .max
          return
        }
      }
      slots[successor].treeHeight = slots[i].treeHeight
      slots[successor].treeMinStart = slots[i].treeMinStart
      rebalanceTree(from: UInt32(successor), qos: qos)
    }
    slots[i].treeLeft = .max
    slots[i].treeRight = .max
    slots[i].treeParent = .max
    slots[i].treeHeight = 0
    slots[i].treeMinStart = .max
  }

  /// The thread section 12.2 dispatches next within one class: earliest
  /// absolute deadline in the Deadline class; otherwise the eligible thread
  /// with the earliest virtual deadline, or, when no thread is eligible, the
  /// one with the earliest virtual start.
  @_semantics("tarwin.context.any")
  private mutating func peekBestRunHeapEntry(_ qos: Int) -> Int? {
    var link = classRoots[qos]
    guard link != .max else { return nil }
    if qos == Int(SchedClass.deadline) {
      while slots[Int(link)].treeLeft != .max { link = slots[Int(link)].treeLeft }
      return Int(link)
    }
    let clock = clocks[qos]
    let least = slots[Int(link)].treeMinStart
    // Eligible threads are those whose start is at or before the clock. When
    // none is, every start exceeds the clock and the least start is sought
    // exactly; both searches take the leftmost match, the earliest deadline.
    let eligible = least <= clock
    while true {
      let n = Int(link)
      let left = slots[n].treeLeft
      let leftLeast = treeMinStart(left)
      if left != .max, eligible ? leftLeast <= clock : leftLeast == least {
        link = left
        continue
      }
      let start = slots[n].virtualStart
      if eligible ? start <= clock : start == least { return n }
      link = slots[n].treeRight
    }
  }

  /// Least virtual start among the class's nodes ordered strictly before
  /// `i`, which need not itself be in the tree. UInt64.max when none is.
  @_semantics("tarwin.context.any")
  private mutating func leastStartBefore(_ i: Int, qos: Int) -> UInt64 {
    var least = UInt64.max
    var link = classRoots[qos]
    while link != .max {
      let n = Int(link)
      if n != i, treeBefore(n, i, qos: qos) {
        least = min(least, min(slots[n].virtualStart, treeMinStart(slots[n].treeLeft)))
        link = slots[n].treeRight
      } else {
        link = slots[n].treeLeft
      }
    }
    return least
  }

  /// Least virtual start among the class's nodes ordered strictly after `i`.
  @_semantics("tarwin.context.any")
  private mutating func leastStartAfter(_ i: Int, qos: Int) -> UInt64 {
    var least = UInt64.max
    var link = classRoots[qos]
    while link != .max {
      let n = Int(link)
      if n != i, treeBefore(i, n, qos: qos) {
        least = min(least, min(slots[n].virtualStart, treeMinStart(slots[n].treeRight)))
        link = slots[n].treeLeft
      } else {
        link = slots[n].treeRight
      }
    }
    return least
  }

  // MARK: Ready-age heaps

  // Invariant: `slots.extended` is nil or the base of the caller-pinned
  // extension the `@unsafe` initializer took, which holds `capacity - 64`
  // initialized elements. A heap position is at most the class's ready count,
  // which is below `capacity`.
  @inline(__always)
  @_semantics("tarwin.context.any")
  private mutating func ageEntry(_ qos: Int, _ position: Int) -> Int {
    unsafe position < 64
      ? Int(ageHeaps[qos * 64 + position])
      : Int(slots.extended.unsafelyUnwrapped[position - 64].age[qos])
  }

  // Invariant: `slots.extended` is nil or the base of the caller-pinned
  // extension the `@unsafe` initializer took, which holds `capacity - 64`
  // initialized elements. A heap position is at most the class's ready count,
  // which is below `capacity`.
  @inline(__always)
  @_semantics("tarwin.context.any")
  private mutating func placeAgeEntry(_ index: Int, _ qos: Int, _ position: Int) {
    if position < 64 {
      ageHeaps[qos * 64 + position] = UInt32(index)
    } else {
      unsafe slots.extended.unsafelyUnwrapped[position - 64].age[qos] = UInt32(index)
    }
    slots[index].heapPosition = UInt32(position)
  }

  /// Longest-waiting first. Equal ready times fall back to the class's
  /// virtual-deadline order, then thread identity.
  @inline(__always)
  @_semantics("tarwin.context.any")
  private mutating func ageBefore(_ lhs: Int, _ rhs: Int) -> Bool {
    if slots[lhs].readyAt != slots[rhs].readyAt {
      return slots[lhs].readyAt < slots[rhs].readyAt
    }
    if slots[lhs].virtualDeadline != slots[rhs].virtualDeadline {
      return slots[lhs].virtualDeadline < slots[rhs].virtualDeadline
    }
    return slots[lhs].id < slots[rhs].id
  }

  @_semantics("tarwin.context.any")
  private mutating func repairAgeHeap(_ index: Int, from: Int, qos: Int, count: Int) {
    var position = from
    while position > 0 {
      let parent = (position - 1) / 2
      let other = ageEntry(qos, parent)
      guard ageBefore(index, other) else { break }
      placeAgeEntry(other, qos, position)
      position = parent
    }
    while position * 2 + 1 < count {
      var child = position * 2 + 1
      if child + 1 < count, ageBefore(ageEntry(qos, child + 1), ageEntry(qos, child)) {
        child += 1
      }
      let other = ageEntry(qos, child)
      guard ageBefore(other, index) else { break }
      placeAgeEntry(other, qos, position)
      position = child
    }
    placeAgeEntry(index, qos, position)
  }

  @_semantics("tarwin.context.any")
  private mutating func insertAgeHeap(_ i: Int, qos: Int) {
    let count = Int(ageCounts[qos])
    repairAgeHeap(i, from: count, qos: qos, count: count + 1)
    ageCounts[qos] = UInt32(count + 1)
  }

  /// Remove by position; like `removeTree`, the departing entry's key is
  /// never read.
  @_semantics("tarwin.context.any")
  private mutating func removeAgeHeap(_ i: Int, qos: Int) {
    let position = Int(slots[i].heapPosition)
    let count = Int(ageCounts[qos]) - 1
    if position < count {
      repairAgeHeap(ageEntry(qos, count), from: position, qos: qos, count: count)
    }
    ageCounts[qos] = UInt32(count)
    slots[i].heapPosition = .max
  }

  /// Reposition a queued thread whose ready time changed.
  @_semantics("tarwin.context.any")
  private mutating func updateReadyAge(_ i: Int) {
    guard slots[i].heapPosition != .max else { return }
    let qos = Int(slots[i].heapClass)
    removeAgeHeap(i, qos: qos)
    insertAgeHeap(i, qos: qos)
  }

  // MARK: Runnable membership

  @_semantics("tarwin.context.any")
  private mutating func insertRunHeap(_ i: Int, qos: Int) {
    guard !queuedInRunHeap(i) else { return }
    slots[i].heapClass = UInt8(qos)
    if slots[i].userReturnStopped {
      slots[i].parked = true
      parkedCounts[qos] += 1
      return
    }
    insertTree(i, qos: qos)
    classCounts[qos] += 1
    publishPlacement()
    if starvationBound(UInt8(qos)) != 0 { insertAgeHeap(i, qos: qos) }
  }

  @_semantics("tarwin.context.any")
  private mutating func removeRunHeap(_ i: Int) {
    guard queuedInRunHeap(i) else { return }
    let qos = Int(slots[i].heapClass)
    if slots[i].parked {
      parkedCounts[qos] -= 1
      slots[i].parked = false
    } else {
      removeTree(i, qos: qos)
      classCounts[qos] -= 1
      publishPlacement()
      if slots[i].heapPosition != .max { removeAgeHeap(i, qos: qos) }
    }
    slots[i].heapClass = .max
  }

  /// Requeue a thread whose ordering keys changed while it stayed runnable
  /// in the same class.
  @_semantics("tarwin.context.any")
  private mutating func updateRunHeap(_ i: Int) {
    guard queuedInRunHeap(i) else { return }
    let qos = Int(slots[i].heapClass)
    removeRunHeap(i)
    insertRunHeap(i, qos: qos)
  }

  /// The class's next thread unless thermal policy has closed the class.
  /// Threads stopped at the user-return boundary are parked outside the
  /// ordering, so this is one tree descent whatever the frozen population.
  @_semantics("tarwin.context.any")
  private mutating func bestDispatchableRunHeapEntry(_ qos: Int) -> Int? {
    guard thermalClassOpen(qos) else { return nil }
    return peekBestRunHeapEntry(qos)
  }

  @_semantics("tarwin.context.any")
  private mutating func account(_ now: UInt64) -> Bool {
    guard now >= last else { return false }
    defer { last = now }
    var cursor = last
    advanceThermalWindow(now: now)
    // Ready threads consume no budget, so their missed releases can be caught
    // up immediately. The running thread cannot: accountInterval reconstructs
    // its budget consumption through every period in the unaccounted span.
    var initialDeadlineBits = deadlineCount
    while initialDeadlineBits != 0 {
      initialDeadlineBits -= 1
      let i = deadlineIndex(initialDeadlineBits)
      if slots[i].state == .ready { replenishDeadline(i, at: cursor) }
    }
    while cursor < now {
      var end = now
      // Expired thermal windows do not erase scheduler or CPU-time service.
      // Their service is irrelevant to the current cap; split once at the
      // live window boundary so only execution in that window is charged.
      if thermalPolicy != nil, cursor < thermalWindowStart {
        end = min(end, thermalWindowStart)
      }
      // A waiting exhausted deadline thread changes the interactive weight
      // once when its next period begins, even if the timer arrives late.
      var exhaustedDeadlineBits = deadlineCount
      while exhaustedDeadlineBits != 0 {
        exhaustedDeadlineBits -= 1
        let i = deadlineIndex(exhaustedDeadlineBits)
        if slots[i].state == .ready && slots[i].deadlineArmed
          && slots[i].remainingBudget == 0
        {
          let release = Self.sum(slots[i].release, slots[i].period)
          if release > cursor { end = min(end, release) }
        }
      }
      accountInterval(
        from: cursor, to: end,
        chargeThermal: thermalPolicy == nil || cursor >= thermalWindowStart)
      cursor = end
      var boundaryDeadlineBits = deadlineCount
      while boundaryDeadlineBits != 0 {
        boundaryDeadlineBits -= 1
        let i = deadlineIndex(boundaryDeadlineBits)
        if slots[i].state == .ready { replenishDeadline(i, at: cursor) }
      }
    }
    return true
  }

  @_semantics("tarwin.context.any")
  private mutating func replenishDeadline(_ i: Int, at now: UInt64) {
    guard slots[i].qos == SchedClass.deadline, slots[i].deadlineArmed,
      slots[i].period != 0, now >= slots[i].release
    else { return }
    let elapsed = now - slots[i].release
    guard elapsed >= slots[i].period else { return }
    let old = effectiveClass(i)
    slots[i].release += elapsed / slots[i].period * slots[i].period
    slots[i].remainingBudget = slots[i].budgetCapacity
    slots[i].periodService = 0
    let new = effectiveClass(i)
    recountResident(i)
    if slots[i].state == .ready || slots[i].state == .running {
      if old != new {
        removeRunHeap(i)
        weights[Int(old)] -= slots[i].weight
        weights[Int(new)] += slots[i].weight
        request(i, clocks[Int(new)])
        insertRunHeap(i, qos: Int(new))
      } else {
        // A periodic deadline release advances the absolute EDF key even when
        // replenishment does not change the effective scheduling class.
        updateRunHeap(i)
      }
    }
  }

  @_semantics("tarwin.context.any")
  private mutating func accountInterval(
    from start: UInt64, to end: UInt64, chargeThermal shouldChargeThermal: Bool
  ) {
    guard let i = active, end > start else { return }
    let elapsed = end - start
    executedThreadNS = Self.sum(executedThreadNS, elapsed)
    let old = effectiveClass(i)
    if slots[i].qos != SchedClass.deadline {
      let q = Int(old)
      advanceClassClock(q, elapsed: elapsed)
      slots[i].served = Self.sum(slots[i].served, elapsed)
      slots[i].totalService = Self.sum(slots[i].totalService, elapsed)
      if shouldChargeThermal { chargeThermal(old, elapsed: elapsed) }
      return
    }

    let period = slots[i].period
    let budget = slots[i].budgetCapacity
    precondition(slots[i].deadlineArmed && period != 0 && start >= slots[i].release)
    let untilRelease = period - min(period, start - slots[i].release)
    let first = min(elapsed, untilRelease)
    let remaining = slots[i].remainingBudget
    var deadlineService = min(first, remaining)
    let crossedRelease = elapsed >= untilRelease
    let afterRelease = elapsed - first
    var finalPhase = UInt64(0)
    if crossedRelease {
      let fullPeriods = afterRelease / period
      let tail = afterRelease % period
      deadlineService += fullPeriods * budget + min(tail, budget)
      slots[i].release = start + untilRelease + fullPeriods * period
      slots[i].remainingBudget = budget - min(tail, budget)
      slots[i].periodService = min(tail, budget)
      finalPhase = tail < budget ? tail : tail - budget
    } else {
      slots[i].remainingBudget = remaining - deadlineService
      slots[i].periodService = Self.sum(slots[i].periodService, deadlineService)
      if remaining != 0 && first >= remaining { finalPhase = first - remaining }
    }
    let interactiveService = elapsed - deadlineService
    let deadline = Int(SchedClass.deadline)
    let interactive = Int(SchedClass.interactive)

    // Within every deadline phase of this compressed span the running thread
    // is present in the deadline weight; within every interactive phase it is
    // present in the interactive weight. Each denominator is therefore constant
    // for all service charged to that class, however many periods the span
    // covers. Carrying each fractional numerator makes the result independent
    // of observer probes without iterating one period at a time.
    let deadlineWeight = weights[deadline] + (old == SchedClass.deadline ? 0 : slots[i].weight)
    let interactiveWeight = weights[interactive] + (old == SchedClass.interactive ? 0 : slots[i].weight)
    let deadlineClock = clocks[deadline]
    let interactiveClock = clocks[interactive]
    normalizeClassClockRemainder(deadline, weight: deadlineWeight)
    normalizeClassClockRemainder(interactive, weight: interactiveWeight)
    let deadlineRemainder = clockRemainders[deadline]
    let interactiveRemainder = clockRemainders[interactive]
    advanceClassClock(deadline, elapsed: deadlineService, weight: deadlineWeight)
    advanceClassClock(interactive, elapsed: interactiveService, weight: interactiveWeight)

    let new = effectiveClass(i)
    let keyReposition = old != new || crossedRelease || (remaining != 0 && first >= remaining)
    if keyReposition { removeRunHeap(i) }
    if old != new {
      weights[Int(old)] -= slots[i].weight
      weights[Int(new)] += slots[i].weight
    }
    if crossedRelease || (remaining != 0 && first >= remaining) {
      let service = new == SchedClass.deadline ? deadlineService : interactiveService
      let clock = new == SchedClass.deadline ? deadlineClock : interactiveClock
      let weight = new == SchedClass.deadline ? deadlineWeight : interactiveWeight
      let remainder = new == SchedClass.deadline ? deadlineRemainder : interactiveRemainder
      let beforeFinalPhase = service - finalPhase
      let virtualBeforeFinalPhase = Self.scaledCarrying(
        beforeFinalPhase, weight: weight, remainder: remainder).advance
      request(i, Self.sum(clock, virtualBeforeFinalPhase))
      slots[i].served = finalPhase
    } else {
      slots[i].served = Self.sum(slots[i].served, elapsed)
    }
    if keyReposition { insertRunHeap(i, qos: Int(new)) }
    recountResident(i)
    slots[i].totalService = Self.sum(slots[i].totalService, elapsed)
    if shouldChargeThermal {
      chargeThermal(SchedClass.deadline, elapsed: deadlineService)
      chargeThermal(SchedClass.interactive, elapsed: interactiveService)
    }
  }

  @_semantics("tarwin.context.any")
  private mutating func request(_ i: Int, _ start: UInt64) {
    slots[i].virtualStart = start
    slots[i].virtualDeadline = Self.sum(
      start, virtualSlice(slots[i].slice, Int(slots[i].weight) - 17))
    slots[i].served = 0
  }

  @_semantics("tarwin.context.any")
  public mutating func wake(_ id: UInt64, now: UInt64, owedAt: UInt64 = .max) -> Bool {
    guard let i = executorSlot(id), slots[i].state == .suspended || slots[i].state == .sleeping,
      account(now)
    else { return false }
    makeReady(i, now: now)
    slots[i].wokenAt = min(now, owedAt)
    return true
  }

  /// The wake-up the scheduling context now on this CPU has not yet run
  /// after: the instant it was owed and the class it runs in. Answers once;
  /// nil when the context has run since it last woke, and for idle.
  @_semantics("tarwin.context.any")
  public mutating func takePendingWake() -> (wokenAt: UInt64, qos: UInt8)? {
    guard let i = active, slots[i].wokenAt != .max else { return nil }
    let at = slots[i].wokenAt
    slots[i].wokenAt = .max
    return (at, effectiveClass(i))
  }

  @_semantics("tarwin.context.any")
  private mutating func executorSlot(_ id: UInt64) -> Int? {
    guard let i = find(id) else { return nil }
    if slots[i].state == .serving {
      let source = slots[i].servingSource
      guard source != .max, slots[Int(source)].executor == UInt32(i) else { return nil }
      return Int(source)
    }
    return slots[i].executor == .max ? i : nil
  }

  @_semantics("tarwin.context.any")
  private static func virtualPosition(clock: UInt64, behind: UInt64, ahead: UInt64) -> UInt64 {
    ahead != 0 ? sum(clock, ahead) : clock - min(clock, behind)
  }

  /// Rebase the frozen position onto the current value of its class clock.
  /// The magnitudes themselves are the portable lag truth; they do not grow
  /// or decay while the thread is non-runnable.
  @_semantics("tarwin.context.any")
  private mutating func rebaseFrozenVirtualPosition(_ i: Int, class qos: UInt8) {
    let clock = clocks[Int(qos)]
    let start = Self.virtualPosition(
      clock: clock, behind: slots[i].frozenVirtualBehind,
      ahead: slots[i].frozenVirtualAhead)
    slots[i].virtualStart = start
    slots[i].virtualDeadline = Self.sum(
      start, virtualSlice(slots[i].slice, Int(slots[i].weight) - 17))
  }

  /// Freeze the exact lag at the transition out of the runnable set. Without
  /// this, a class clock advanced by other threads would either manufacture
  /// additional positive lag while the thread sleeps or, if clamped at wake,
  /// erase lag the thread had already earned. EEVDF defines eligibility from
  /// the lag at the instant the thread stops being runnable.
  @_semantics("tarwin.context.any")
  private mutating func freezeVirtualPosition(_ i: Int) {
    let clock = clocks[Int(effectiveClass(i))]
    let start = slots[i].virtualStart
    slots[i].frozenVirtualBehind = start < clock ? clock - start : 0
    slots[i].frozenVirtualAhead = start > clock ? start - clock : 0
    slots[i].hasFrozenVirtualPosition = true
  }

  @_semantics("tarwin.context.any")
  private mutating func makeReady(_ i: Int, now: UInt64) {
    let old = effectiveClass(i)
    if slots[i].qos == SchedClass.deadline {
      if !slots[i].deadlineArmed {
        slots[i].release = now
        slots[i].remainingBudget = slots[i].budgetCapacity
        slots[i].deadlineArmed = true
      }
      replenishDeadline(i, at: now)
    }
    let new = effectiveClass(i)
    moveClass(i, from: old, to: new)
    let q = Int(new)
    let start = slots[i].hasFrozenVirtualPosition
      ? Self.virtualPosition(
        clock: clocks[q], behind: slots[i].frozenVirtualBehind,
        ahead: slots[i].frozenVirtualAhead)
      : clocks[q]
    request(i, start)
    slots[i].frozenVirtualBehind = 0
    slots[i].frozenVirtualAhead = 0
    slots[i].hasFrozenVirtualPosition = false
    slots[i].state = .ready
    slots[i].readyAt = now
    slots[i].wokenAt = .max
    weights[q] += slots[i].weight
    insertRunHeap(i, qos: q)
  }

  /// Close the current EEVDF request at its consumed virtual-service position.
  /// Blocking ends a request even when it was partially consumed; a later wake
  /// starts a fresh request from the frozen lag rather than either continuing
  /// stale slice state or discarding the lag.
  @_semantics("tarwin.context.any")
  private mutating func closeRequest(_ i: Int, now: UInt64) {
    let service = closeScaledService(i)
    request(i, Self.sum(slots[i].virtualStart, service))
    slots[i].readyAt = now
    updateRunHeap(i)
  }

  @_semantics("tarwin.context.any")
  private mutating func deschedule(_ i: Int, now: UInt64, freezing: Bool = false) {
    closeRequest(i, now: now)
    if freezing { freezeVirtualPosition(i) }
    active = nil
    starvationQuantum = false
  }

  @_semantics("tarwin.context.any")
  private mutating func moveClass(_ i: Int, from old: UInt8, to new: UInt8) {
    recountResident(i)
    guard old != new else { return }
    let runnable = slots[i].state == .ready || slots[i].state == .running
    if runnable {
      removeRunHeap(i)
      weights[Int(old)] -= slots[i].weight
      weights[Int(new)] += slots[i].weight
    }
    // Each class has its own clock. Preserve the request's lag relative to
    // its old clock rather than comparing absolute timestamps across classes.
    // For a non-runnable thread the frozen magnitudes are already that lag;
    // the absolute start is only a cache rebased onto the new class clock.
    if slots[i].hasFrozenVirtualPosition {
      rebaseFrozenVirtualPosition(i, class: new)
    } else {
      let start = slots[i].virtualStart
      let oldClock = clocks[Int(old)]
      let newClock = clocks[Int(new)]
      let rebased =
        start >= oldClock ? Self.sum(newClock, start - oldClock)
        : newClock - min(newClock, oldClock - start)
      slots[i].virtualStart = rebased
      slots[i].virtualDeadline = Self.sum(
        rebased, virtualSlice(slots[i].slice, Int(slots[i].weight) - 17))
    }
    if runnable { insertRunHeap(i, qos: Int(new)) }
  }

  /// Install or clear a work-interval miss boost. This state is independent
  /// of synchronous-IPC and wait donation so one cannot erase the other.
  /// A boost targets UserInteractive, the highest non-realtime class; an
  /// active deadline thread already outranks it.
  @_semantics("tarwin.context.any")
  public mutating func propagateWorkIntervalBoost(_ id: UInt64, enabled: Bool, now: UInt64) -> Bool {
    guard account(now), let i = find(id), slots[i].state != .free else { return false }
    let old = effectiveClass(i)
    slots[i].workIntervalQos = enabled ? SchedClass.interactive : 0
    let new = effectiveClass(i)
    moveClass(i, from: old, to: new)
    return true
  }

  /// Install or clear the temporary class computed by WaitPropagation.
  /// Passing nil ends propagation when the wait ends. Deadline threads already
  /// outrank QoS.
  @_semantics("tarwin.context.any")
  public mutating func propagateQoS(_ id: UInt64, to inherited: UInt8?, now: UInt64) -> Bool {
    propagateQoSReportingEffectiveChange(id, to: inherited, now: now).applied
  }

  /// `propagateQoS`, also reporting whether the thread's effective class
  /// changed. An inherited value below the thread's own class is exact wait
  /// state but not a frequency input change.
  @_semantics("tarwin.context.any")
  public mutating func propagateQoSReportingEffectiveChange(
    _ id: UInt64, to inherited: UInt8?, now: UInt64
  ) -> (applied: Bool, effectiveChanged: Bool) {
    guard account(now), let i = find(id), slots[i].state != .free else {
      return (false, false)
    }
    if let inherited,
      !(SchedClass.background...SchedClass.interactive).contains(inherited)
    { return (false, false) }
    let old = effectiveClass(i)
    slots[i].inheritedQos = inherited ?? 0
    let new = effectiveClass(i)
    moveClass(i, from: old, to: new)
    return (true, old != new)
  }

  /// Preflight under the same scheduler lock and timestamp as
  /// `setPriorityAndSlice`.
  @_semantics("tarwin.context.any")
  public mutating func canSetPriorityAndSlice(
    _ id: UInt64, priority: Int, slice: UInt64, now: UInt64
  ) -> Bool {
    now >= last && find(id) != nil && virtualSlice(slice, priority) != 0
  }

  /// Change a live thread's relative priority and requested slice. Service
  /// already consumed is closed under the old weight first; the fixed
  /// fractional scale carries any sub-unit remainder exactly into the new
  /// weight. The closed position becomes the start of a fresh request whose
  /// virtual deadline uses the newly requested slice. This is the only
  /// transition that neither rewrites the past under the new weight nor
  /// lets a parameter change discard fractional service.
  @_semantics("tarwin.context.any")
  public mutating func setPriorityAndSlice(
    _ id: UInt64, priority: Int, slice: UInt64, now: UInt64
  ) -> Bool {
    guard account(now), let i = find(id), slots[i].state != .free,
      virtualSlice(slice, priority) != 0
    else { return false }
    let newWeight = UInt64(priority + 17)
    let oldWeight = slots[i].weight
    guard newWeight != oldWeight || slice != slots[i].slice else { return true }
    let runnable = slots[i].state == .ready || slots[i].state == .running
    let qos = Int(effectiveClass(i))
    if runnable { removeRunHeap(i) }
    if slots[i].served != 0 {
      let service = closeScaledService(i)
      slots[i].virtualStart = Self.sum(slots[i].virtualStart, service)
      slots[i].served = 0
    }
    if runnable {
      weights[qos] -= oldWeight
      weights[qos] += newWeight
    }
    slots[i].weight = newWeight
    slots[i].slice = slice
    if slots[i].hasFrozenVirtualPosition {
      rebaseFrozenVirtualPosition(i, class: effectiveClass(i))
    } else {
      slots[i].virtualDeadline = Self.sum(
        slots[i].virtualStart, virtualSlice(slice, priority))
    }
    if runnable { insertRunHeap(i, qos: qos) }
    return true
  }

  /// Effective scheduling class of the context currently executing on this
  /// CPU, after deadline-budget exhaustion, wait donation and work-interval
  /// boost. During synchronous-IPC donation this is the caller's donated
  /// context, because that context is what section 12.5 schedules and charges.
  /// Accounting is brought current first so an exhausted deadline never
  /// reports a stale realtime class.
  @_semantics("tarwin.context.any")
  public mutating func runningEffectiveClass(now: UInt64) -> UInt8? {
    guard account(now), let i = active else { return nil }
    return effectiveClass(i)
  }

  /// Zero-execution origin of this queue's utilization counter. Cluster
  /// measurement uses it for the first window, making boot-to-now execution
  /// visible without treating a missing caller snapshot as zero elapsed time.
  @_semantics("tarwin.context.any")
  public func initialUtilizationSample() -> SchedulerCPUUtilizationSample {
    SchedulerCPUUtilizationSample(at: initializedAt, executionNS: 0)
  }

  /// Snapshot this CPU's cumulative scheduler-attributed execution at one
  /// serialized accounting boundary. The frequency composer subtracts two
  /// snapshots from the same queue and aggregates the resulting per-CPU
  /// windows into cluster utilization. Unlike per-thread serviceTime, this
  /// total survives migration, teardown and class changes; unlike observable
  /// resident scans it is constant in the queue's occupancy.
  @_semantics("tarwin.context.any")
  public mutating func utilizationSample(now: UInt64) -> SchedulerCPUUtilizationSample? {
    guard account(now) else { return nil }
    return SchedulerCPUUtilizationSample(at: now, executionNS: executedThreadNS)
  }

  /// Cumulative CPU nanoseconds charged to the thread across every request it
  /// has served, including service donated through direct-service loans, for
  /// as long as the slot lives. Removal retires the total with the slot; a
  /// boundary that reports final accounting must read it before removing.
  @_semantics("tarwin.context.any")
  public mutating func serviceTime(_ id: UInt64, now: UInt64) -> UInt64? {
    guard account(now), let i = find(id), slots[i].state != .free else { return nil }
    return slots[i].totalService
  }

  /// Record a lazy extended-vector first-use trap for the architectural
  /// thread live on this CPU. Returns true exactly when this trap must enable
  /// the unit, false when the unit is already in the thread's switch mask,
  /// and nil when the named thread is not the running machine thread. During
  /// synchronous-IPC donation the machine thread is the server even though
  /// the caller's scheduling context is executing, and this correctly records
  /// the state on the server.
  @_semantics("tarwin.context.any")
  public mutating func noteExtendedVectorFirstUse(
    _ unit: ExtendedVectorUnit, thread: UInt64, now: UInt64
  ) -> Bool? {
    guard account(now), thread != 0, running == thread,
      let i = find(thread), slots[i].state != .free
    else { return nil }
    return slots[i].extendedVectors.noteFirstUse(unit)
  }

  /// The lazy extended-unit mask that must travel with this thread's machine
  /// frame and limit what every context switch saves for it. Ordinary
  /// floating-point/vector state remains eager and is not represented here.
  @_semantics("tarwin.context.any")
  public mutating func extendedVectorSaveMask(of id: UInt64) -> UInt8? {
    guard let i = find(id), slots[i].state != .free else { return nil }
    return slots[i].extendedVectors.saveMask
  }

  /// The effective class of one live thread, including deadline budget
  /// state, wait donation and work-interval boost state.
  @_semantics("tarwin.context.any")
  public mutating func effectiveClass(of id: UInt64, now: UInt64) -> UInt8? {
    guard account(now), let i = find(id), slots[i].state != .free else { return nil }
    return effectiveClass(i)
  }

  /// Preflight under the same scheduler lock and timestamp as reclassify.
  @_semantics("tarwin.context.any")
  public mutating func canReclassify(_ id: UInt64, qos: UInt8, now: UInt64) -> Bool {
    now >= last && find(id) != nil && (SchedClass.background...SchedClass.interactive).contains(qos)
  }

  /// Change the base class of a live thread, ending any realtime reservation
  /// it held. The reservation total is repaid before the class moves, so a
  /// revoked realtime thread rejoins its new band with no deadline state.
  @_semantics("tarwin.context.any")
  public mutating func reclassify(_ id: UInt64, qos: UInt8, now: UInt64) -> Bool {
    guard account(now), let i = find(id), slots[i].state != .free,
      (SchedClass.background...SchedClass.interactive).contains(qos)
    else { return false }
    let old = effectiveClass(i)
    if slots[i].qos == SchedClass.deadline {
      deadlineUsedPpb -= min(deadlineUsedPpb, slots[i].reservation)
      slots[i].reservation = 0
      slots[i].relativeDeadline = 0
      slots[i].budgetCapacity = 0
      slots[i].remainingBudget = 0
      clearDeadlineSlot(i)
    }
    slots[i].qos = qos
    let new = effectiveClass(i)
    moveClass(i, from: old, to: new)
    return true
  }

  /// Preflight under the same scheduler lock and timestamp as the commit.
  /// `jobUsedPpb` excludes the reservation being replaced.
  @_semantics("tarwin.context.any")
  public mutating func canReclassifyDeadline(
    _ id: UInt64, budget: UInt64, period: UInt64, deadline: UInt64, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000
  ) -> Bool {
    guard now >= last, let i = find(id) else { return false }
    return deadlineAdmission(
      i, budget: budget, period: period, deadline: deadline, now: now,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: clusterCapacityPpb) != nil
  }

  @_semantics("tarwin.context.any")
  private mutating func deadlineAdmission(
    _ i: Int, budget: UInt64, period: UInt64, deadline: UInt64, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64
  ) -> (request: UInt64, netUsed: UInt64)? {
    let request = reservationPpb(budget, period, deadline)
    guard request != 0,
      slots[i].qos == SchedClass.deadline || deadlineCount < Self.deadlineResidentLimit
    else { return nil }
    if slots[i].deadlineArmed && period != slots[i].period {
      guard slots[i].qos != SchedClass.deadline, now >= slots[i].release,
        now - slots[i].release >= slots[i].period
      else { return nil }
    }
    let prior = slots[i].qos == SchedClass.deadline ? slots[i].reservation : 0
    let netUsed = deadlineUsedPpb - min(deadlineUsedPpb, prior)
    guard canAdmit(
      request, netUsed, clusterCapacityPpb,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
    else { return nil }
    return (request, netUsed)
  }

  /// Replace the reservation without replenishing service consumed in the
  /// current period, including service before a temporary QoS demotion.
  /// A period change requires revocation and expiry of the previous period.
  /// `jobUsedPpb` excludes the reservation being replaced.
  @_semantics("tarwin.context.any")
  public mutating func reclassifyDeadline(
    _ id: UInt64, budget: UInt64, period: UInt64, deadline: UInt64, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000
  ) -> Bool {
    guard account(now), let i = find(id), slots[i].state != .free else { return false }
    guard let (request, netUsed) = deadlineAdmission(
      i, budget: budget, period: period, deadline: deadline, now: now,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: clusterCapacityPpb)
    else { return false }
    if slots[i].deadlineArmed, slots[i].qos == SchedClass.deadline,
      slots[i].state != .ready && slots[i].state != .running
    {
      let old = effectiveClass(i)
      replenishDeadline(i, at: now)
      let new = effectiveClass(i)
      moveClass(i, from: old, to: new)
    } else if slots[i].deadlineArmed, slots[i].qos != SchedClass.deadline,
      now - slots[i].release >= slots[i].period
    {
      slots[i].deadlineArmed = false
      slots[i].periodService = 0
    }
    let old = effectiveClass(i)
    let continuing = slots[i].deadlineArmed
    deadlineUsedPpb = netUsed + request
    slots[i].qos = SchedClass.deadline
    markDeadlineSlot(i)
    slots[i].reservation = request
    slots[i].relativeDeadline = deadline
    slots[i].period = period
    slots[i].budgetCapacity = budget
    if continuing {
      slots[i].remainingBudget = budget - min(budget, slots[i].periodService)
    } else if slots[i].state == .ready || slots[i].state == .running {
      slots[i].release = now
      slots[i].remainingBudget = budget
      slots[i].deadlineArmed = true
    } else {
      slots[i].remainingBudget = 0
      slots[i].deadlineArmed = false
    }
    let new = effectiveClass(i)
    moveClass(i, from: old, to: new)
    if old == new { updateRunHeap(i) }
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func sleepRunning(now: UInt64) -> Bool {
    guard let i = active, account(now) else { return false }
    weights[Int(effectiveClass(i))] -= slots[i].weight
    // Leave the runnable indexes first: closing the request rewrites the
    // keys, and a thread on its way out has no position to keep current.
    removeRunHeap(i)
    deschedule(i, now: now, freezing: true)
    slots[i].state = .sleeping
    return true
  }

  /// Block any runnable thread. Hosted dispatchers can observe a thread block
  /// while another logical thread is the incumbent; native CPUs use this with
  /// their running thread and get exactly sleepRunning's transition.
  @_semantics("tarwin.context.any")
  public mutating func sleep(_ id: UInt64, now: UInt64) -> Bool {
    guard let i = executorSlot(id),
      slots[i].state == .ready || slots[i].state == .running, account(now)
    else { return false }
    weights[Int(effectiveClass(i))] -= slots[i].weight
    removeRunHeap(i)
    if active == i {
      deschedule(i, now: now, freezing: true)
    } else {
      closeRequest(i, now: now)
      freezeVirtualPosition(i)
    }
    slots[i].state = .sleeping
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func remove(_ id: UInt64, now: UInt64) -> Bool {
    guard let i = find(id), slots[i].executor == .max, slots[i].state != .serving, account(now)
    else { return false }
    if slots[i].state == .ready || slots[i].state == .running {
      weights[Int(effectiveClass(i))] -= slots[i].weight
    }
    if active == i {
      active = nil
      starvationQuantum = false
    }
    deadlineUsedPpb -= min(deadlineUsedPpb, slots[i].reservation)
    removeRunHeap(i)
    publishPlacement()
    clearDeadlineSlot(i)
    unlinkID(i)
    vacate(i)
    slots[i] = Slot()
    return true
  }

  @_semantics("tarwin.context.any")
  private mutating func key(_ i: Int) -> DispatchKey {
    let q = effectiveClass(i)
    let deadline = slots[i].qos == SchedClass.deadline
    return DispatchKey(
      qos: deadline ? SchedClass.deadline : q,
      readySince: slots[i].readyAt, virtualStart: slots[i].virtualStart,
      virtualDeadline: slots[i].virtualDeadline, classVirtualTime: clocks[Int(q)],
      absoluteDeadline: deadline ? Self.sum(slots[i].release, slots[i].relativeDeadline) : 0,
      remainingBudget: deadline ? slots[i].remainingBudget : 0,
      threadId: slots[i].id)
  }

  // Match dispatchBefore's same-class ordering without materializing keys on the kernel stack.
  @inline(never)
  @_semantics("tarwin.context.any")
  private mutating func beforeInClass(_ a: Int, _ b: Int, _ qos: UInt8) -> Bool {
    if qos == SchedClass.deadline {
      let ad = Self.sum(slots[a].release, slots[a].relativeDeadline)
      let bd = Self.sum(slots[b].release, slots[b].relativeDeadline)
      return ad == bd ? slots[a].id < slots[b].id : ad < bd
    }
    let clock = clocks[Int(qos)]
    let ae = slots[a].virtualStart <= clock
    let be = slots[b].virtualStart <= clock
    if ae != be { return ae }
    if !ae && slots[a].virtualStart != slots[b].virtualStart {
      return slots[a].virtualStart < slots[b].virtualStart
    }
    if slots[a].virtualDeadline != slots[b].virtualDeadline {
      return slots[a].virtualDeadline < slots[b].virtualDeadline
    }
    return slots[a].id < slots[b].id
  }

  @inline(never)
  @_semantics("tarwin.context.any")
  private mutating func readyEvent(_ j: Int, running i: Int, now: UInt64) -> UInt64 {
    var end = UInt64.max
    if slots[j].qos == SchedClass.deadline && slots[j].deadlineArmed
      && slots[j].remainingBudget == 0
    {
      end = max(now, Self.sum(slots[j].release, slots[j].period))
    }
    let runningClass = effectiveClass(i)
    let readyClass = effectiveClass(j)
    if !starvationQuantum || readyClass == SchedClass.deadline {
      if readyClass > runningClass
        || (readyClass == runningClass && beforeInClass(j, i, runningClass))
      {
        end = now
      }
    }
    // An ineligible EEVDF peer does not wait for the incumbent's whole slice
    // when its earlier virtual deadline only lacks eligibility. The class
    // clock advances with the aggregate runnable weight; program the exact
    // first execution instant at which the peer becomes eligible and would
    // win by deadline. Until then eligibility correctly keeps it behind the
    // incumbent regardless of that deadline.
    if !starvationQuantum, readyClass == runningClass, readyClass != SchedClass.deadline {
      let clock = clocks[Int(runningClass)]
      let start = slots[j].virtualStart
      if start > clock {
        let earlierDeadline = slots[j].virtualDeadline != slots[i].virtualDeadline
          ? slots[j].virtualDeadline < slots[i].virtualDeadline
          : slots[j].id < slots[i].id
        if earlierDeadline {
          let weight = weights[Int(runningClass)]
          normalizeClassClockRemainder(Int(runningClass), weight: weight)
          let wait = Self.realTime(
            forVirtualDelta: start - clock, weight: weight,
            remainder: clockRemainders[Int(runningClass)])
          end = min(end, Self.sum(now, wait))
        }
      }
    }
    let bound = starvationBound(readyClass)
    if !starvationQuantum && runningClass != SchedClass.deadline
      && readyClass < runningClass && bound != 0
    {
      let exactBoundary = Self.sum(slots[j].readyAt, bound)
      let strictBoundary = exactBoundary == .max ? .max : exactBoundary + 1
      end = min(end, max(now, strictBoundary))
    }
    return end
  }

  @_semantics("tarwin.context.any")
  private mutating func dispatchEligible(_ i: Int) -> Bool {
    !slots[i].userReturnStopped && thermalAllows(i)
  }

  /// Find the strongest strictly starved lower-class candidate. Each bounded
  /// class keeps its dispatchable threads ordered by ready time, so the
  /// longest waiter of a class is that heap's root and the answer reads one
  /// entry per class. The oldest strictly violated bound wins; between
  /// classes an equal violation goes to the higher class.
  @_semantics("tarwin.context.any")
  private mutating func starvationCandidate(
    now: UInt64, highest: UInt8, closed: UInt8 = 0
  ) -> Int? {
    guard highest > SchedClass.background else { return nil }
    var best: Int?
    var bestWait: UInt64 = 0
    for heapClass in Int(SchedClass.background)..<Int(highest) {
      let bound = starvationBound(UInt8(heapClass))
      guard bound != 0, ageCounts[heapClass] != 0, closed & (1 << UInt8(heapClass)) == 0,
        thermalClassOpen(heapClass)
      else { continue }
      let i = ageEntry(heapClass, 0)
      let ready = slots[i].readyAt
      guard now >= ready, now - ready > bound else { continue }
      let wait = now - ready - bound
      if best == nil || wait >= bestWait {
        best = i
        bestWait = wait
      }
    }
    return best
  }

  /// Highest class holding a dispatchable thread, Idle when none does.
  @_semantics("tarwin.context.any")
  private mutating func highestDispatchableClass() -> UInt8 {
    for reverseQoS in 1...Int(SchedClass.deadline) {
      let qos = Int(SchedClass.deadline) + 1 - reverseQoS
      if classCounts[qos] != 0, thermalClassOpen(qos) { return UInt8(qos) }
    }
    return SchedClass.idle
  }

  /// First queued thread in dispatchBefore order, where `highest` is the
  /// class against which lower classes measure starvation. Deadline threads
  /// come first; then the strongest starved lower-class thread; then the
  /// best thread of the highest class present. A class whose bit is set in
  /// `closed` is passed over as if it held no thread; a migration visit
  /// closes a class once it has seen its share of it.
  @_semantics("tarwin.context.any")
  private mutating func firstQueuedCandidate(
    now: UInt64, highest: UInt8, closed: UInt8 = 0
  ) -> (index: Int?, starvation: Bool) {
    if closed & (1 << SchedClass.deadline) == 0,
      let realtime = bestDispatchableRunHeapEntry(Int(SchedClass.deadline))
    {
      return (realtime, false)
    }
    if let starved = starvationCandidate(now: now, highest: highest, closed: closed) {
      return (starved, true)
    }
    for reverseQoS in 2...Int(SchedClass.deadline) {
      let qos = Int(SchedClass.deadline) + 1 - reverseQoS
      guard classCounts[qos] != 0, closed & (1 << UInt8(qos)) == 0 else { continue }
      if let candidate = bestDispatchableRunHeapEntry(qos) { return (candidate, false) }
    }
    return (nil, false)
  }

  /// Choose the next runnable slot from the per-class indexes while
  /// preserving dispatchBefore's cross-class starvation rule. A true
  /// starvation result means the returned index received a starvation grant.
  @_semantics("tarwin.context.any")
  private mutating func selectQueuedCandidate(now: UInt64) -> (index: Int?, starvation: Bool) {
    let highest = highestDispatchableClass()
    guard highest != SchedClass.idle else { return (nil, false) }
    return firstQueuedCandidate(now: now, highest: highest)
  }

  /// Call on wake, block, yield or timer expiry; a preemption before the
  /// end of a request preserves the outstanding virtual deadline.
  // Invariant: `isolatedCore` is nil or the core `attachIsolatedCore` stored,
  // which its caller vouched outlives this queue and is serialized with it;
  // `coreLane` was checked below `maximumSiblings` there. Here the pointer is
  // only compared with nil.
  @_semantics("tarwin.context.any")
  public mutating func select(now: UInt64, yield: Bool = false) -> UInt64 {
    guard account(now) else { return running }
    var selectDeadlineBits = deadlineCount
    while selectDeadlineBits != 0 {
      selectDeadlineBits -= 1
      let i = deadlineIndex(selectDeadlineBits)
      if slots[i].state == .ready || slots[i].state == .running {
        replenishDeadline(i, at: now)
      }
    }
    var incumbent: Int? = nil
    var keepsGrant = false
    if let i = active {
      if yield || slots[i].served >= slots[i].slice || !dispatchEligible(i)
        || siblingExecutesOtherJob(than: i)
      {
        deschedule(i, now: now)
      } else {
        incumbent = i
        if starvationQuantum && queuedCount(Int(SchedClass.deadline)) == 0 {
          if unsafe isolatedCore == nil { return running }
          keepsGrant = true
        } else if !starvationQuantum {
          // A deadline may interrupt a starvation grant, but the remaining
          // quantum stays owed and keeps its original waiting age.
          slots[i].readyAt = now
          updateReadyAge(i)
        }
      }
      slots[i].state = .ready
    }
    let selection = keepsGrant
      ? (index: incumbent, starvation: true) : selectQueuedCandidate(now: now)
    let admitted = unsafe isolatedCore == nil
      ? selection.index
      : admitToCore(
        selection.index, continuing: selection.index != nil && selection.index == incumbent,
        now: now)
    active = admitted
    publishPlacement()
    guard let i = admitted else {
      starvationQuantum = false
      return 0
    }
    starvationQuantum = selection.starvation
    let q = Int(effectiveClass(i))
    clocks[q] = max(clocks[q], slots[i].virtualStart)
    slots[i].state = .running
    return running
  }

  // MARK: Core scheduling (section 25.8)

  /// Slot whose machine thread executes when scheduling slot `i` runs.
  @_semantics("tarwin.context.any")
  private mutating func executingSlot(_ i: Int) -> Int {
    let executor = slots[i].executor
    return executor == .max ? i : Int(executor)
  }

  // Invariant: `isolatedCore` is nil or the core `attachIsolatedCore` stored,
  // which its caller vouched outlives this queue and is serialized with it;
  // `coreLane` was checked below `maximumSiblings` there.
  @_semantics("tarwin.context.any")
  private mutating func siblingExecutesOtherJob(than i: Int) -> Bool {
    guard let core = unsafe isolatedCore else { return false }
    return unsafe core.pointee.conflictingJob(for: coreLane, job: slots[executingSlot(i)].job)
  }

  /// Apply the sibling rule to this CPU's choice and publish the outcome.
  /// Returns the slot to run, or nil when the CPU stays idle holding it.
  // Invariant: `isolatedCore` is nil or the core `attachIsolatedCore` stored,
  // which its caller vouched outlives this queue and is serialized with it;
  // `coreLane` was checked below `maximumSiblings` there.
  @_semantics("tarwin.context.any")
  private mutating func admitToCore(_ chosen: Int?, continuing: Bool, now: UInt64) -> Int? {
    guard let core = unsafe isolatedCore else { return chosen }
    let lane = coreLane
    let bit = UInt8(1) << UInt8(lane)
    let before = unsafe core.pointee.lanes[lane]
    let granted = before.granted
    unsafe core.pointee.lanes[lane].granted = false
    unsafe core.pointee.unsettledMask &= ~bit

    var run = chosen
    var job: UInt64 = 0
    if let i = chosen {
      job = slots[executingSlot(i)].job
      if unsafe core.pointee.conflictingJob(for: lane, job: job) {
        run = nil
      } else if !granted,
        let hold = unsafe core.pointee.takingHold(
          against: lane, job: job, chosen: effectiveClass(i), continuing: continuing,
          protected: coreProtected || starvationQuantum, now: now)
      {
        run = nil
        unsafe core.pointee.grantTurn(to: hold.job, from: lane)
      }
    }
    if run == nil {
      coreProtected = false
    } else if granted {
      coreProtected = true
    } else if !continuing {
      coreProtected = false
    }

    var after = SchedulerIsolatedCore.Lane()
    after.attached = true
    if run != nil {
      after.running = true
      after.runningJob = job
    } else if let i = chosen {
      after.holding = true
      after.holdThread = slots[i].id
      after.holdJob = job
      after.holdClass = effectiveClass(i)
      after.holdSince = slots[i].readyAt
    }
    let changed = before.running != after.running || before.runningJob != after.runningJob
      || before.holding != after.holding || before.holdJob != after.holdJob
      || before.holdClass != after.holdClass || before.holdSince != after.holdSince
      || before.holdThread != after.holdThread
    after.granted = false
    unsafe core.pointee.lanes[lane] = after
    if changed { unsafe core.pointee.unsettledMask |= core.pointee.attachedMask & ~bit }
    return run
  }

  /// Publish this queue's load on `board` slot `slot` from now on. Wake
  /// placement then reads the board instead of this queue (section 12.8).
  /// The board's cells outlive the queue or the queue is detached first.
  @_semantics("tarwin.context.any")
  public mutating func attachPlacementBoard(_ board: SchedulerPlacementBoard, slot: Int) {
    placementBoard = board
    placementSlot = slot
    // The slot may hold what an earlier queue published.
    board.claim(slot: slot)
    placementPublished = 0
    publishPlacement()
  }

  /// Stop publishing. The slot keeps the last published state.
  @_semantics("tarwin.context.any")
  public mutating func detachPlacementBoard() { placementBoard = nil }

  /// Publish the runnable load and whether a thread executes, when either
  /// differs from what the board holds. Called wherever one of them changes,
  /// so the board is exact whenever this queue's lock is free.
  @_semantics("tarwin.context.any")
  private mutating func publishPlacement() {
    guard let board = placementBoard else { return }
    placementPublished = board.publish(
      slot: placementSlot, load: runnableLoad, running: active != nil,
      previous: placementPublished)
  }

  /// Whether this queue is a hardware thread of an isolated core.
  // Invariant: `isolatedCore` is only compared with nil, never dereferenced.
  @_semantics("tarwin.context.any")
  public var enforcesCoreIsolation: Bool { unsafe isolatedCore != nil }

  /// Whether this queue could join an isolated core now.
  // Invariant: `isolatedCore` is only compared with nil, never dereferenced.
  @_semantics("tarwin.context.any")
  public var canAttachIsolatedCore: Bool { unsafe isolatedCore == nil && active == nil }

  /// Leave the isolated core again. Only for a queue that has stayed idle
  /// since it attached: it has published nothing a sibling could have read.
  // Invariant: `isolatedCore` is nil or the core `attachIsolatedCore` stored,
  // which its caller vouched outlives this queue and is serialized with it;
  // `coreLane` was checked below `maximumSiblings` there.
  @_semantics("tarwin.context.any")
  mutating func detachIsolatedCore() {
    guard let core = unsafe isolatedCore, active == nil else { return }
    unsafe core.pointee.lanes[coreLane] = SchedulerIsolatedCore.Lane()
    unsafe core.pointee.attachedMask &= ~(1 << UInt8(coreLane))
    unsafe core.pointee.unsettledMask &= ~(1 << UInt8(coreLane))
    unsafe isolatedCore = nil
  }

  /// Join an isolated core as hardware thread `lane`. The queue must be
  /// idle; the core outlives the queue and is serialized with it.
  // Invariant: The caller of this `@unsafe` function vouches that `core`
  // outlives this queue and is serialized with it. `lane` is checked against
  // `maximumSiblings` before the core's lanes are indexed.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func attachIsolatedCore(
    _ core: UnsafeMutablePointer<SchedulerIsolatedCore>, lane: Int
  ) -> Bool {
    guard unsafe isolatedCore == nil, active == nil, lane >= 0,
      lane < SchedulerIsolatedCore.maximumSiblings, unsafe !core.pointee.lanes[lane].attached
    else { return false }
    unsafe core.pointee.lanes[lane] = SchedulerIsolatedCore.Lane()
    unsafe core.pointee.lanes[lane].attached = true
    unsafe core.pointee.attachedMask |= 1 << UInt8(lane)
    unsafe isolatedCore = unsafe core
    coreLane = lane
    return true
  }

  /// Record the job a resident thread belongs to. The job decides which
  /// threads may share a core, so it is fixed while the thread is runnable.
  @_semantics("tarwin.context.any")
  public mutating func assignJob(_ id: UInt64, job: UInt64) -> Bool {
    guard let i = find(id), slots[i].state == .sleeping || slots[i].state == .suspended,
      slots[i].executor == .max
    else { return false }
    slots[i].job = job
    return true
  }

  /// Job recorded for a resident thread.
  @_semantics("tarwin.context.any")
  public mutating func job(of id: UInt64) -> UInt64? {
    guard let i = find(id) else { return nil }
    return slots[i].job
  }

  /// The class a resident thread was given by its owner (section 12.1),
  /// without what a wait, a work interval or an exhausted deadline budget
  /// makes of it. Wait propagation needs it as the floor an inherited class
  /// is compared with (section 12.2 rule 3).
  @_semantics("tarwin.context.any")
  public mutating func ownClass(of id: UInt64) -> UInt8? {
    guard let i = find(id), slots[i].state != .free else { return nil }
    return slots[i].qos
  }

  /// Earliest instant a sibling's hold takes the core from running slot `i`.
  // Invariant: `isolatedCore` is nil or the core `attachIsolatedCore` stored,
  // which its caller vouched outlives this queue and is serialized with it;
  // `coreLane` was checked below `maximumSiblings` there.
  @_semantics("tarwin.context.any")
  private mutating func coreHoldEnd(running i: Int, now: UInt64) -> UInt64? {
    guard let core = unsafe isolatedCore else { return nil }
    let job = slots[executingSlot(i)].job
    let chosen = effectiveClass(i)
    let sliceEnd = Self.sum(now, slots[i].slice - min(slots[i].slice, slots[i].served))
    var end: UInt64? = nil
    for lane in 0..<SchedulerIsolatedCore.maximumSiblings where lane != coreLane {
      guard let hold = unsafe core.pointee.hold(lane: lane), hold.job != job else { continue }
      var at: UInt64
      if hold.schedulingClass == SchedClass.deadline {
        at = chosen == SchedClass.deadline ? sliceEnd : now
      } else if chosen == SchedClass.deadline {
        continue
      } else if coreProtected || starvationQuantum || hold.schedulingClass == chosen {
        at = sliceEnd
      } else if hold.schedulingClass > chosen {
        at = now
      } else {
        let bound = starvationBound(hold.schedulingClass)
        guard bound != 0 else { continue }
        let boundary = Self.sum(hold.readySince, bound)
        at = max(now, boundary == .max ? .max : boundary + 1)
      }
      if at < now { at = now }
      end = min(end ?? .max, at)
    }
    return end
  }

  /// Thermal window renewal is needed only when a runnable resident belongs
  /// to a capped class; the per-class runnable counts answer that directly.
  @inline(never)
  @_semantics("tarwin.context.any")
  private mutating func thermalRenewalEnd() -> UInt64? {
    guard let policy = thermalPolicy else { return nil }
    for qos in 1...Int(SchedClass.deadline) {
      if queuedCount(qos) != 0, thermalCapPpb(for: UInt8(qos)) != nil {
        return Self.sum(thermalWindowStart, policy.windowNS)
      }
    }
    return nil
  }

  /// Earliest event caused by a ready competitor of the running thread `i`,
  /// answered from the class indexes instead of visiting each competitor:
  /// the release of an exhausted deadline resident, an immediate preemption
  /// by a higher class or an earlier peer, the instant a not-yet-eligible
  /// peer with an earlier virtual deadline becomes eligible, and the first
  /// starvation boundary of each lower class. Kept out of line so only its
  /// result lives in the public timer-programming frame.
  @inline(never)
  @_semantics("tarwin.context.any")
  private mutating func competitorEventEnd(
    running i: Int, now: UInt64
  ) -> (end: UInt64, hasCompetitor: Bool) {
    let runningClass = Int(effectiveClass(i))
    let deadlineClass = Int(SchedClass.deadline)
    let runningQueued = inRunTree(i)
    var end = UInt64.max
    var hasCompetitor = false

    for qos in 1...deadlineClass {
      var competitors = Int(classCounts[qos])
      if runningQueued, Int(slots[i].heapClass) == qos { competitors -= 1 }
      guard competitors > 0, thermalClassOpen(qos) else { continue }
      hasCompetitor = true
      if qos > runningClass {
        if !starvationQuantum || qos == deadlineClass { end = now }
      } else if qos < runningClass {
        let bound = starvationBound(UInt8(qos))
        if !starvationQuantum, runningClass != deadlineClass, bound != 0, ageCounts[qos] != 0 {
          let exactBoundary = Self.sum(slots[ageEntry(qos, 0)].readyAt, bound)
          let strictBoundary = exactBoundary == .max ? .max : exactBoundary + 1
          end = min(end, max(now, strictBoundary))
        }
      } else if qos == deadlineClass {
        // Earliest deadline first: any resident ordered before the incumbent.
        if earlierDeadlineResident(than: i) { end = now }
      } else if !starvationQuantum {
        let clock = clocks[qos]
        let start = slots[i].virtualStart
        // Peers with an earlier virtual deadline than the incumbent. One
        // that is already eligible wins now. Otherwise the earliest-starting
        // one wins at the exact execution instant the class clock, which
        // advances with the aggregate runnable weight, reaches its start;
        // until then eligibility keeps it behind the incumbent.
        let earlier = leastStartBefore(i, qos: qos)
        if earlier <= clock {
          end = now
        } else if start > clock,
          earlier <= start || leastStartAfter(i, qos: qos) < start
        {
          // The incumbent is itself ineligible: any eligible peer, or an
          // ineligible one that starts sooner, is ahead of it.
          end = now
        } else if earlier != .max {
          let weight = weights[qos]
          normalizeClassClockRemainder(qos, weight: weight)
          let wait = Self.realTime(
            forVirtualDelta: earlier - clock, weight: weight,
            remainder: clockRemainders[qos])
          end = min(end, Self.sum(now, wait))
        }
      }
    }

    // A ready deadline resident that exhausted its budget competes in the
    // interactive class until its next period releases it.
    var position = deadlineCount
    while position != 0 {
      position -= 1
      let j = deadlineIndex(position)
      guard j != i, slots[j].state == .ready, slots[j].deadlineArmed,
        slots[j].remainingBudget == 0, inRunTree(j),
        thermalClassOpen(Int(slots[j].heapClass))
      else { continue }
      end = min(end, max(now, Self.sum(slots[j].release, slots[j].period)))
    }
    return (end, hasCompetitor)
  }

  /// Whether the Deadline class tree holds a thread ordered before `i`.
  @_semantics("tarwin.context.any")
  private mutating func earlierDeadlineResident(than i: Int) -> Bool {
    let qos = Int(SchedClass.deadline)
    var link = classRoots[qos]
    while link != .max {
      let n = Int(link)
      if n != i, treeBefore(n, i, qos: qos) { return true }
      link = slots[n].treeLeft
    }
    return false
  }

  /// A lone ordinary thread is tickless unless thermal policy caps its
  /// class. Deadline state changes and thermal cap exhaustion or window
  /// renewal still need one-shot events without a competing thread.
  @_semantics("tarwin.context.any")
  public mutating func nextSliceEnd(now: UInt64) -> UInt64? {
    guard account(now) else { return nil }
    var end = UInt64.max
    var needsEvent = false
    if let renewal = thermalRenewalEnd() {
      end = renewal
      needsEvent = true
    }
    guard let i = active else { return needsEvent ? end : nil }
    replenishDeadline(i, at: now)
    if slots[i].qos == SchedClass.deadline {
      if slots[i].remainingBudget != 0 {
        end = min(end, Self.sum(now, slots[i].remainingBudget))
      }
      end = min(end, Self.sum(slots[i].release, slots[i].period))
      needsEvent = true
    }
    let runningClass = effectiveClass(i)
    if let limit = thermalLimit(for: runningClass) {
      let service = thermalService[Int(runningClass)]
      end = min(end, service >= limit ? now : Self.sum(now, limit - service))
      needsEvent = true
    }
    if let coreEnd = coreHoldEnd(running: i, now: now) {
      end = min(end, coreEnd)
      needsEvent = true
    }
    let competition = competitorEventEnd(running: i, now: now)
    end = min(end, competition.end)
    if competition.hasCompetitor {
      end = min(end, Self.sum(now, slots[i].slice - min(slots[i].slice, slots[i].served)))
      return end
    }
    guard needsEvent else { return nil }
    if end == now && now == .max { return nil }
    return end
  }
}


extension BootstrapCPU {
  /// A quiesced thread's complete run-queue state. The value is valid only
  /// for the exact state it snapshots; export revalidates it before removing
  /// the source slot, so a stale or mutated snapshot fails closed.
  public struct Migration {
    public let thread: UInt64
    /// Job the thread belongs to (section 25.8).
    public let job: UInt64
    fileprivate let state: State
    fileprivate let qos: UInt8
    fileprivate let inheritedQos: UInt8
    fileprivate let workIntervalQos: UInt8
    fileprivate let weight: UInt64
    fileprivate let slice: UInt64
    fileprivate let served: UInt64
    fileprivate let virtualServiceFraction: UInt64
    fileprivate let totalService: UInt64
    fileprivate let readyAt: UInt64
    fileprivate let virtualBehind: UInt64
    fileprivate let virtualAhead: UInt64
    fileprivate let virtualLength: UInt64
    fileprivate let relativeDeadline: UInt64
    fileprivate let period: UInt64
    fileprivate let budgetCapacity: UInt64
    fileprivate let release: UInt64
    fileprivate let remainingBudget: UInt64
    fileprivate let periodService: UInt64
    fileprivate let reservation: UInt64
    fileprivate let deadlineArmed: Bool
    fileprivate let userReturnStopped: Bool
    fileprivate let extendedVectorMask: UInt8
    fileprivate let hasFrozenVirtualPosition: Bool
    fileprivate let wokenAt: UInt64

    /// Whether importing this migration makes the thread runnable. Sleeping
    /// and suspended transfers never dispatch by themselves.
    @_semantics("tarwin.context.any")
    public var isReady: Bool { state == .ready }

    /// Base scheduling class used by the composition's placement filter.
    @_semantics("tarwin.context.any")
    public var schedulingClass: UInt8 { qos }

    /// Effective class after donation, work-interval boost and deadline
    /// budget exhaustion. Wake placement follows this class because section
    /// 12.2 makes the donation the thread's current scheduling precedence.
    @_semantics("tarwin.context.any")
    public var effectiveSchedulingClass: UInt8 {
      BootstrapCPU.migrationClass(
        qos: qos, inherited: inheritedQos, workInterval: workIntervalQos,
        remainingBudget: remainingBudget)
    }

    /// Realtime reservation in parts per billion. This is accounting
    /// metadata, not authority: import still performs admission preflight.
    @_semantics("tarwin.context.any")
    public var realtimeReservationPpb: UInt64 { reservation }

    /// Job-freeze stop state. This travels with the queue slot so thawing the
    /// job cannot accidentally release the thread on the wrong CPU or drop
    /// the stop bit during migration.
    @_semantics("tarwin.context.any")
    public var isStoppedAtUserReturn: Bool { userReturnStopped }

    /// Lazy SVE/SME/AMX units ever used by the thread. Section 12.10 makes
    /// this exact mask part of migration: the destination machine-frame owner
    /// saves and restores only these units, never the units the thread has
    /// not used and never a mask dropped by queue migration.
    @_semantics("tarwin.context.any")
    public var extendedVectorSaveMask: UInt8 { extendedVectorMask }
  }

  @_semantics("tarwin.context.any")
  private static func migrationClass(
    qos: UInt8, inherited: UInt8, workInterval: UInt8, remainingBudget: UInt64
  ) -> UInt8 {
    if qos == SchedClass.deadline {
      return remainingBudget == 0 ? SchedClass.interactive : SchedClass.deadline
    }
    return max(max(qos, inherited), workInterval)
  }

  @_semantics("tarwin.context.any")
  private static func migratable(_ state: State) -> Bool {
    state == .suspended || state == .ready || state == .sleeping
  }

  @_semantics("tarwin.context.any")
  private func migrationAdmissionValid(_ migration: Migration) -> Bool {
    guard migration.inheritedQos == 0
      || (SchedClass.background...SchedClass.interactive).contains(migration.inheritedQos),
      migration.workIntervalQos == 0 || migration.workIntervalQos == SchedClass.interactive,
      (1...32).contains(migration.weight), migration.slice != 0,
      (migration.extendedVectorMask & ~UInt8(0b111)) == 0,
      migration.state != .ready || migration.virtualLength != 0,
      migration.virtualServiceFraction < Self.virtualServiceFractionScale,
      migration.virtualBehind == 0 || migration.virtualAhead == 0,
      migration.hasFrozenVirtualPosition == (migration.state == .sleeping)
    else { return false }
    if migration.qos == SchedClass.deadline {
      return migration.reservation == reservationPpb(
        migration.budgetCapacity, migration.period, migration.relativeDeadline)
    }
    return (SchedClass.background...SchedClass.interactive).contains(migration.qos)
      && migration.reservation == 0 && migration.relativeDeadline == 0
      && migration.budgetCapacity == 0 && migration.remainingBudget == 0
  }

  @_semantics("tarwin.context.any")
  private func hasMigrationSlot() -> Bool {
    residentCount < capacity
  }

  /// Catch up ready deadline residents through the dense Deadline index.
  /// Migration observation must see the same release state as dispatch, but
  /// must not pay a scan of empty slots or non-deadline residents for it.
  @_semantics("tarwin.context.any")
  private mutating func replenishReadyDeadlines(at now: UInt64) {
    var bits = deadlineCount
    while bits != 0 {
      bits -= 1
      let i = deadlineIndex(bits)
      if slots[i].state == .ready { replenishDeadline(i, at: now) }
    }
  }

  /// Lift a thread out of the runnable indexes for the rest of one migration
  /// visit, chaining it for `endMigrationVisit`.
  @_semantics("tarwin.context.any")
  private mutating func liftForMigrationVisit(_ i: Int, lifted: inout UInt32, epoch: UInt64) {
    removeRunHeap(i)
    guard slots[i].visitEpoch != epoch else { return }
    slots[i].visitEpoch = epoch
    slots[i].skipNext = lifted
    lifted = UInt32(i)
  }

  /// Start visiting ready threads in dispatch order. The running thread is
  /// not a migration candidate and does not set the class against which the
  /// ready threads measure starvation, so it is lifted first.
  @_semantics("tarwin.context.any")
  private mutating func beginMigrationVisit(
    now: UInt64
  ) -> (highest: UInt8, lifted: UInt32, epoch: UInt64) {
    replenishReadyDeadlines(at: now)
    visitEpoch &+= 1
    var lifted = UInt32.max
    if let running = active, inRunTree(running) {
      liftForMigrationVisit(running, lifted: &lifted, epoch: visitEpoch)
    }
    return (highestDispatchableClass(), lifted, visitEpoch)
  }

  /// Next migratable ready thread in dispatch order. Each call costs one
  /// index query per thread it passes; a thread whose scheduling context is
  /// on loan to a synchronous-IPC server is passed over, not offered.
  @_semantics("tarwin.context.any")
  private mutating func nextMigrationCandidate(
    now: UInt64, highest: UInt8, lifted: inout UInt32, epoch: UInt64
  ) -> Int? {
    while let i = firstQueuedCandidate(now: now, highest: highest).index {
      liftForMigrationVisit(i, lifted: &lifted, epoch: epoch)
      if slots[i].state == .ready, slots[i].executor == .max { return i }
    }
    return nil
  }

  /// Return every lifted thread to the runnable indexes.
  @_semantics("tarwin.context.any")
  private mutating func endMigrationVisit(_ lifted: UInt32) {
    var link = lifted
    while link != .max {
      let i = Int(link)
      link = slots[i].skipNext
      slots[i].skipNext = .max
      if slots[i].state == .ready || slots[i].state == .running {
        insertRunHeap(i, qos: Int(effectiveClass(i)))
      }
    }
  }

  /// Choose the donor's first migratable ready thread in the same order the
  /// dispatcher would consider it. Sleeping and suspended threads are not
  /// work for an idle puller; running threads require machine-level quiescing.
  @_semantics("tarwin.context.any")
  public mutating func readyMigrationCandidate(now: UInt64) -> UInt64? {
    guard account(now) else { return nil }
    var visit = beginMigrationVisit(now: now)
    let candidate = nextMigrationCandidate(
      now: now, highest: visit.highest, lifted: &visit.lifted, epoch: visit.epoch)
    endMigrationVisit(visit.lifted)
    guard let i = candidate else { return nil }
    return slots[i].id
  }

  /// Visit quiesced ready migration candidates in the order the dispatcher
  /// would consider them, stopping when `body` returns false. The closure is
  /// observational: it may preflight a candidate but must not mutate this
  /// queue. Returns false when the timestamp or an internal snapshot
  /// invariant is rejected; otherwise true even when the closure stopped the
  /// visit early.
  ///
  /// At most `perClassLimit` threads of each scheduling class are reached,
  /// the ones the dispatcher would take first; the rest of a class is passed
  /// over whole. The visit costs one logarithmic index query per thread it
  /// reaches, so a caller that bounds `perClassLimit` pays the same for a
  /// queue of ten threads and of ten thousand, whether or not it stops early.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func forEachReadyMigrationCandidate(
    now: UInt64, perClassLimit: Int = .max, _ body: (UInt64, Migration) -> Bool
  ) -> Bool {
    guard account(now) else { return false }
    guard perClassLimit > 0 else { return true }
    var visit = beginMigrationVisit(now: now)
    var complete = true
    var closed: UInt8 = 0
    var reached = InlineArray<8, Int>(repeating: 0)
    while let i = firstQueuedCandidate(now: now, highest: visit.highest, closed: closed).index {
      let qos = Int(slots[i].heapClass) & 7
      liftForMigrationVisit(i, lifted: &visit.lifted, epoch: visit.epoch)
      reached[qos] += 1
      if reached[qos] >= perClassLimit { closed |= 1 << UInt8(qos) }
      // A thread whose scheduling context is on loan to a synchronous-IPC
      // server is passed over, not offered.
      guard slots[i].state == .ready, slots[i].executor == .max else { continue }
      guard let migration = migrationSnapshot(slots[i].id, now: now) else {
        complete = false
        break
      }
      if !body(slots[i].id, migration) { break }
    }
    endMigrationVisit(visit.lifted)
    return complete
  }

  /// Capture a non-running, non-donated thread for migration. Running threads
  /// must first be quiesced by the owning CPU; receiving and serving threads
  /// cannot move because their synchronous-IPC donation is CPU-local.
  @_semantics("tarwin.context.any")
  public mutating func migrationSnapshot(_ id: UInt64, now: UInt64) -> Migration? {
    guard account(now), let i = find(id), slots[i].executor == .max,
      Self.migratable(slots[i].state)
    else { return nil }
    let q = effectiveClass(i)
    let start = slots[i].virtualStart
    let clock = clocks[Int(q)]
    let frozen = slots[i].hasFrozenVirtualPosition
    return Migration(
      thread: slots[i].id,
      job: slots[i].job,
      state: slots[i].state,
      qos: slots[i].qos,
      inheritedQos: slots[i].inheritedQos,
      workIntervalQos: slots[i].workIntervalQos,
      weight: slots[i].weight,
      slice: slots[i].slice,
      served: slots[i].served,
      virtualServiceFraction: slots[i].virtualServiceFraction,
      totalService: slots[i].totalService,
      readyAt: slots[i].readyAt,
      virtualBehind: frozen ? slots[i].frozenVirtualBehind : (start < clock ? clock - start : 0),
      virtualAhead: frozen ? slots[i].frozenVirtualAhead : (start > clock ? start - clock : 0),
      virtualLength: slots[i].virtualDeadline >= start ? slots[i].virtualDeadline - start : 0,
      relativeDeadline: slots[i].relativeDeadline,
      period: slots[i].period,
      budgetCapacity: slots[i].budgetCapacity,
      release: slots[i].release,
      remainingBudget: slots[i].remainingBudget,
      periodService: slots[i].periodService,
      reservation: slots[i].reservation,
      deadlineArmed: slots[i].deadlineArmed,
      userReturnStopped: slots[i].userReturnStopped,
      extendedVectorMask: slots[i].extendedVectors.saveMask,
      hasFrozenVirtualPosition: frozen,
      wokenAt: slots[i].wokenAt)
  }

  @_semantics("tarwin.context.any")
  private mutating func matches(_ migration: Migration, _ i: Int) -> Bool {
    let start = slots[i].virtualStart
    let q = effectiveClass(i)
    let clock = clocks[Int(q)]
    let frozen = slots[i].hasFrozenVirtualPosition
    let behind = frozen ? slots[i].frozenVirtualBehind : (start < clock ? clock - start : 0)
    let ahead = frozen ? slots[i].frozenVirtualAhead : (start > clock ? start - clock : 0)
    return slots[i].id == migration.thread && slots[i].state == migration.state
      && slots[i].qos == migration.qos && slots[i].inheritedQos == migration.inheritedQos
      && slots[i].workIntervalQos == migration.workIntervalQos
      && slots[i].weight == migration.weight && slots[i].slice == migration.slice
      && slots[i].served == migration.served
      && slots[i].virtualServiceFraction == migration.virtualServiceFraction
      && slots[i].totalService == migration.totalService
      && slots[i].readyAt == migration.readyAt
      && behind == migration.virtualBehind
      && ahead == migration.virtualAhead
      && (slots[i].virtualDeadline >= start ? slots[i].virtualDeadline - start : 0)
        == migration.virtualLength
      && slots[i].relativeDeadline == migration.relativeDeadline
      && slots[i].period == migration.period && slots[i].budgetCapacity == migration.budgetCapacity
      && slots[i].release == migration.release && slots[i].remainingBudget == migration.remainingBudget
      && slots[i].periodService == migration.periodService
      && slots[i].reservation == migration.reservation
      && slots[i].deadlineArmed == migration.deadlineArmed
      && slots[i].userReturnStopped == migration.userReturnStopped
      && slots[i].job == migration.job
      && slots[i].wokenAt == migration.wokenAt
      && slots[i].extendedVectors.saveMask == migration.extendedVectorMask
      && frozen == migration.hasFrozenVirtualPosition
  }

  /// Preflight destination capacity and realtime admission. The caller holds
  /// source, destination, cluster and job locks across preflight, export and
  /// import; `jobUsedPpb` excludes the reservation being migrated.
  @_semantics("tarwin.context.any")
  public mutating func canImportMigration(
    _ migration: Migration, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000
  ) -> Bool {
    guard now >= last, Self.migratable(migration.state), migration.thread != 0,
      find(migration.thread) == nil, hasMigrationSlot(), migrationAdmissionValid(migration),
      migration.qos != SchedClass.deadline || deadlineCount < Self.deadlineResidentLimit,
      virtualSlice(migration.slice, Int(migration.weight) - 17) != 0
    else { return false }
    if migration.reservation == 0 { return true }
    return canAdmit(
      migration.reservation, deadlineUsedPpb, clusterCapacityPpb,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
  }

  /// Remove exactly the preflighted source state. Failure leaves the source
  /// queue unchanged; the caller retains the snapshot and can retry or keep
  /// the thread on its original CPU.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func exportMigration(_ migration: Migration, now: UInt64) -> Bool {
    guard account(now), let i = find(migration.thread), slots[i].executor == .max,
      matches(migration, i)
    else { return false }
    if slots[i].state == .ready {
      weights[Int(effectiveClass(i))] -= slots[i].weight
    }
    deadlineUsedPpb -= min(deadlineUsedPpb, slots[i].reservation)
    removeRunHeap(i)
    clearDeadlineSlot(i)
    unlinkID(i)
    vacate(i)
    slots[i] = Slot()
    return true
  }

  /// Install a preflighted migration. EEVDF lag is rebased onto the
  /// destination class clock rather than copying an absolute virtual time
  /// across independently advancing run queues. Deadline releases use the
  /// system-wide monotonic clock and are caught up before insertion.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func importMigration(
    _ migration: Migration, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000
  ) -> Bool {
    guard account(now), canImportMigration(
      migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: clusterCapacityPpb)
    else { return false }
    var slot = Slot(
      id: migration.thread, state: migration.state, qos: migration.qos,
      inheritedQos: migration.inheritedQos, workIntervalQos: migration.workIntervalQos,
      weight: migration.weight,
      slice: migration.slice, served: migration.served,
      totalService: migration.totalService, readyAt: migration.readyAt,
      relativeDeadline: migration.relativeDeadline, period: migration.period,
      budgetCapacity: migration.budgetCapacity, release: migration.release,
      remainingBudget: migration.remainingBudget, periodService: migration.periodService,
      reservation: migration.reservation, deadlineArmed: migration.deadlineArmed,
      userReturnStopped: migration.userReturnStopped,
      extendedVectors: LazyExtendedVectorState(validatedMask: migration.extendedVectorMask),
      frozenVirtualBehind: migration.virtualBehind,
      frozenVirtualAhead: migration.virtualAhead,
      hasFrozenVirtualPosition: migration.hasFrozenVirtualPosition,
      virtualServiceFraction: migration.virtualServiceFraction)
    slot.job = migration.job
    slot.wokenAt = migration.wokenAt

    let oldClass = Self.migrationClass(
      qos: slot.qos, inherited: slot.inheritedQos, workInterval: slot.workIntervalQos,
      remainingBudget: slot.remainingBudget)
    var crossedDeadlineRelease = false
    if slot.qos == SchedClass.deadline, slot.deadlineArmed, slot.period != 0,
      now >= slot.release
    {
      let elapsed = now - slot.release
      if elapsed >= slot.period {
        slot.release += elapsed / slot.period * slot.period
        slot.remainingBudget = slot.budgetCapacity
        slot.periodService = 0
        crossedDeadlineRelease = true
      }
    }
    let q = Self.migrationClass(
      qos: slot.qos, inherited: slot.inheritedQos, workInterval: slot.workIntervalQos,
      remainingBudget: slot.remainingBudget)
    let clock = clocks[Int(q)]
    if crossedDeadlineRelease, oldClass != q, slot.state == .ready {
      slot.virtualStart = clock
      slot.virtualDeadline = Self.sum(
        clock, virtualSlice(slot.slice, Int(slot.weight) - 17))
      slot.served = 0
    } else {
      slot.virtualStart = Self.virtualPosition(
        clock: clock, behind: migration.virtualBehind, ahead: migration.virtualAhead)
      slot.virtualDeadline = Self.sum(
        slot.virtualStart,
        migration.hasFrozenVirtualPosition
          ? virtualSlice(slot.slice, Int(slot.weight) - 17)
          : migration.virtualLength)
    }

    guard let i = firstFreeSlot() else { return false }
    if slot.state == .ready {
      weights[Int(q)] += slot.weight
    }
    deadlineUsedPpb += slot.reservation
    slots[i] = slot
    linkID(i)
    if slot.qos == SchedClass.deadline { markDeadlineSlot(i) }
    if slot.state == .ready { insertRunHeap(i, qos: Int(q)) }
    occupy(i)
    return true
  }
}

extension BootstrapCPU {
  /// Opaque single-receive token. Service and thread KOIDs are kernel-owned.
  public struct Receiver {
    public let service, thread: UInt64
    fileprivate let cpu, epoch: UInt64
    fileprivate let slot: Int
  }

  public struct Donation {
    public let receiver: Receiver
    public let caller: UInt64
    fileprivate let source: Int
  }

  /// How `replyAndWait` ended.
  public enum ReplyWait {
    /// The loan is not outstanding on the running thread or the delivery
    /// failed: nothing changed.
    case failed
    /// The reply is published and the caller runs; the server thread is
    /// runnable and waits for nothing.
    case replied
    /// The reply is published, the caller runs and the server thread is
    /// parked as a receiver of the loan's service.
    case parked(Receiver)
  }

  @_semantics("tarwin.context.any")
  public mutating func waitForService(_ service: UInt64, now: UInt64) -> Receiver? {
    guard identity != 0, service != 0, receiveEpoch != .max, let i = active,
      slots[i].executor == .max,
      sleepRunning(now: now)
    else { return nil }
    receiveEpoch += 1
    slots[i].receiveEpoch = receiveEpoch
    slots[i].state = .receiving
    return Receiver(
      service: service, thread: slots[i].id, cpu: identity,
      epoch: receiveEpoch, slot: i)
  }

  @_semantics("tarwin.context.any")
  private mutating func matches(_ wait: Receiver, _ state: State) -> Bool {
    wait.cpu == identity && slots[wait.slot].id == wait.thread
      && slots[wait.slot].state == state && slots[wait.slot].receiveEpoch == wait.epoch
  }

  @_semantics("tarwin.context.any")
  public mutating func withdraw(_ wait: Receiver, now: UInt64) -> Bool {
    guard matches(wait, .receiving), account(now) else { return false }
    makeReady(wait.slot, now: now)
    slots[wait.slot].wokenAt = now
    return true
  }

  /// The IPC owner holds the service and task locks and masks local interrupts
  /// through the switch. Deliver only to the preflighted, pinned receiver.
  /// On false, delivery must have published nothing. No run queue scan or
  /// reweighting: the caller's existing scheduling slot now executes the server.
  @_semantics("tarwin.context.any")
  public mutating func call(
    _ service: UInt64, waiting: Receiver, now: UInt64,
    deliver: () -> Bool
  ) -> Donation? {
    guard let i = active, slots[i].executor == .max, service == waiting.service,
      matches(waiting, .receiving), account(now), deliver()
    else { return nil }
    slots[i].executor = UInt32(waiting.slot)
    slots[waiting.slot].servingSource = UInt32(i)
    slots[waiting.slot].state = .serving
    return Donation(receiver: waiting, caller: slots[i].id, source: i)
  }

  @_semantics("tarwin.context.any")
  private mutating func outstanding(_ loan: Donation) -> Bool {
    matches(loan.receiver, .serving) && slots[loan.source].id == loan.caller
      && slots[loan.source].executor == UInt32(loan.receiver.slot)
      && slots[loan.receiver.slot].servingSource == UInt32(loan.source)
  }

  @_semantics("tarwin.context.any")
  private mutating func restore(_ loan: Donation, now: UInt64) {
    slots[loan.source].executor = .max
    slots[loan.receiver.slot].servingSource = .max
    if slots[loan.source].state == .sleeping {
      slots[loan.receiver.slot].state = .sleeping
      makeReady(loan.source, now: now)
      slots[loan.source].wokenAt = now
    } else {
      // The server was executing until now: it goes on, it does not wake.
      makeReady(loan.receiver.slot, now: now)
    }
  }

  @_semantics("tarwin.context.any")
  public mutating func reply(_ loan: Donation, now: UInt64, deliver: () -> Bool) -> Bool {
    guard active == loan.source, outstanding(loan), account(now), deliver() else { return false }
    restore(loan, now: now)
    return true
  }

  /// `reply`, with the server thread left parked as a receiver of the
  /// service it was serving instead of runnable: the next call for that
  /// service on this run queue finds it waiting without it having run in
  /// between. `.replied` when no further receive token can be made; the
  /// server thread is then runnable, as after `reply`.
  @_semantics("tarwin.context.any")
  public mutating func replyAndWait(
    _ loan: Donation, now: UInt64, deliver: () -> Bool
  ) -> ReplyWait {
    guard receiveEpoch != .max else {
      return reply(loan, now: now, deliver: deliver) ? .replied : .failed
    }
    guard active == loan.source, outstanding(loan), account(now), deliver() else {
      return .failed
    }
    // The caller's slot is the active one and goes on as the caller. The
    // server thread was executing on it, so its own slot holds no run-queue
    // position to give up: it goes from serving to receiving as it went
    // from receiving to serving in `call`.
    let slot = loan.receiver.slot
    slots[loan.source].executor = .max
    slots[slot].servingSource = .max
    receiveEpoch += 1
    slots[slot].receiveEpoch = receiveEpoch
    slots[slot].state = .receiving
    return .parked(
      Receiver(
        service: loan.receiver.service, thread: slots[slot].id, cpu: identity,
        epoch: receiveEpoch, slot: slot))
  }

  /// Return the loan even if preempted. If active, switch from the worker to
  /// the caller before unmasking interrupts; a late reply cannot deliver data.
  @_semantics("tarwin.context.any")
  public mutating func revoke(_ loan: Donation, now: UInt64) -> Bool {
    guard outstanding(loan), account(now) else { return false }
    restore(loan, now: now)
    return true
  }
}

/// Caller-pinned storage for one additional thread slot of a scheduler run
/// queue, with that slot's share of the queue's indexes: its entry in the
/// slot permutation, one position of every per-class ready-age heap, and two
/// identity-hash buckets. The contents are private to the
/// queue that owns the storage.
public struct SchedulerQueueSlot {
  fileprivate var slot = BootstrapCPU.Slot()
  fileprivate var permutation: UInt32 = 0
  fileprivate var age = InlineArray<7, UInt32>(repeating: 0)
  fileprivate var buckets = InlineArray<2, UInt32>(repeating: .max)
  @_semantics("tarwin.context.any")
  public init() {}
}
