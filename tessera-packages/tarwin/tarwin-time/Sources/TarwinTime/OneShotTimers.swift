public enum TimerDomain {
  case monotonic, boot, utc, threadCpu, processCpu

  /// CPU-clock timers are evaluated by scheduler accounting, never by the
  /// architectural wake comparator. Each queue in one of these domains must
  /// be bound by its owner to exactly one thread or process clock identity.
  @_semantics("tarwin.context.any")
  public var consumesCPUTime: Bool {
    self == .threadCpu || self == .processCpu
  }

  @_semantics("tarwin.context.any")
  func value(in time: SystemTime) -> UInt64? {
    switch self {
    case .monotonic: time.monotonic
    case .boot: time.boot
    case .utc: time.utc
    case .threadCpu: time.threadCpu
    case .processCpu: time.processCpu
    }
  }
}

/// Whether this queue permits entering system sleep after the power
/// composer has drained every due timer. Boot and UTC wake sources are
/// admissible because their deadlines can be carried by the independent wake
/// alarm; a Monotonic wake source is not, because its clock stops for exactly
/// the sleep interval and no alarm can make it fire as section 17.2 requires.
public enum TimerSleepAdmission: Equatable, Sendable {
  case admissible
  case refuseMonotonicWakeSource
}

public enum TimerTolerance: Equatable {
  case strict, interactive, standard, background

  @_semantics("tarwin.context.any")
  public func limit(interval: UInt64) -> UInt64 {
    switch self {
    case .strict: 0
    case .interactive: 1_000_000
    case .standard: 5_000_000
    case .background: backgroundSlack(interval)
    }
  }
}

/// Kernel-private cancellation key, never a process handle. Use a fresh
/// nonzero queue identity on every initialization, including after teardown.
public struct TimerKey: Equatable, Sendable {
  fileprivate let owner, generation: UInt64
  fileprivate let index: Int
}

/// The complete pending arming of one timer, exported for migration to
/// another queue of exactly the same clock and binding. `deadline` and
/// `windowEnd` are nanoseconds on that clock; `windowEnd - deadline` is the
/// already-applied coalescing width. A zero period is a one-shot timer. The
/// source key is evidence for the owner's key remapping; it is never valid
/// in the destination queue.
public struct TimerMigration: Equatable, Sendable {
  public let key: TimerKey
  public let cookie, deadline, windowEnd, period: UInt64
  public let wakeSource: Bool

  @_semantics("tarwin.context.any")
  init(validKey key: TimerKey, cookie: UInt64, deadline: UInt64, windowEnd: UInt64,
    period: UInt64, wakeSource: Bool
  ) {
    self.key = key
    self.cookie = cookie
    self.deadline = deadline
    self.windowEnd = windowEnd
    self.period = period
    self.wakeSource = wakeSource
  }

  /// Validate a migration record copied through fixed storage. Queues are
  /// the ordinary producers of these records; validation here makes a torn
  /// or hand-built record unusable rather than a malformed timer.
  @_semantics("tarwin.context.any")
  public init?(
    key: TimerKey, cookie: UInt64, deadline: UInt64, windowEnd: UInt64,
    period: UInt64, wakeSource: Bool
  ) {
    guard cookie != 0, windowEnd >= deadline else { return nil }
    self.init(
      validKey: key, cookie: cookie, deadline: deadline, windowEnd: windowEnd,
      period: period, wakeSource: wakeSource)
  }
}

/// Backing for three indexed binary heaps over the same armed one-shot and
/// multi-shot timers: earliest deadline for delivery, earliest end of slack
/// for programming, and earliest end of slack among the timers individually
/// marked as wake sources for suspend admission.
public struct TimerSlot {
  fileprivate var deadline: UInt64 = 0, latest: UInt64 = 0, generation: UInt64 = 0, cookie: UInt64 = 0
  fileprivate var period: UInt64 = 0
  fileprivate var byStart = 0, byEnd = 0, byWakeEnd = 0
  fileprivate var startPosition = 0, endPosition = 0, wakeEndPosition = -1, next = -1
  fileprivate var wakeSource = false
  @_semantics("tarwin.context.any")
  public init() {}
}

/// One drained timer completion at the kernel-object boundary. For a periodic
/// timer, `expirations` is the number of periods since the previous drained
/// packet for that arming; `firedAt` is the instant on the timer's own clock
/// at which this packet was delivered.
/// `more` is true exactly while the same multi-shot timer remains armed for
/// further packets. Port composition maps these fields onto LibTessera's
/// completion kind Timer, result0, result1 and flags.MORE.
public struct TimerExpiration: Equatable, Sendable {
  public let cookie: UInt64
  public let expirations: UInt64
  public let firedAt: UInt64
  public let more: Bool

  @_semantics("tarwin.context.any")
  public init(cookie: UInt64, expirations: UInt64, firedAt: UInt64, more: Bool) {
    self.cookie = cookie
    self.expirations = expirations
    self.firedAt = firedAt
    self.more = more
  }
}

/// The clock identity measured by one timer queue. Monotonic, Boot and UTC
/// are system-wide clocks and take `.system`. ThreadCpu and ProcessCpu are
/// per-object clocks: the nonzero KOID is part of the queue's meaning, not a
/// caller-supplied deadline attribute, because reusing the same queue for a
/// different thread or process would compare deadlines against the wrong
/// clock. The binding is fixed for the lifetime of the caller-owned storage.
public enum TimerClockBinding: Equatable, Sendable {
  case system
  case thread(UInt64)
  case process(UInt64)

  @_semantics("tarwin.context.any")
  func matches(_ domain: TimerDomain) -> Bool {
    switch (domain, self) {
    case (.monotonic, .system), (.boot, .system), (.utc, .system): true
    case (.threadCpu, .thread(let id)), (.processCpu, .process(let id)): id != 0
    default: false
    }
  }
}

/// One clock domain per queue, holding one-shot and multi-shot timers. The
/// OneShotTimers name is retained as the established public type name from the
/// original one-shot-only interface; periodic arming does not change storage,
/// cancellation-key or wake-source ownership. `wakesSystem` is the queue's
/// wake-source capability: when it is true, each timer carries its own explicit mark;
/// when it is false no timer in the queue is a wake source. Keep the initialized
/// backing pinned and exclusive, with timer creation, cancellation, clock
/// updates, IRQ dispatch and hardware rearming serialized by the owning
/// kernel context. The process object owner enforces its aggregate quota
/// across queues.
@safe
public struct OneShotTimers: ~Copyable {
  let domain: TimerDomain
  public let clockBinding: TimerClockBinding
  let wakesSystem: Bool
  private let owner: UInt64
  private let slots: UnsafeMutableBufferPointer<TimerSlot>
  private var nextGeneration: UInt64 = 1
  private var free = 0
  private var wakeCount = 0
  public private(set) var count = 0

  /// The nonzero queue identity fixed at construction. Deep per-CPU
  /// compositions use it as positive ownership evidence when a registration
  /// or migration claims to name this exact queue rather than merely a queue
  /// with the same clock meaning.
  @_semantics("tarwin.context.any")
  public var queueIdentity: UInt64 { owner }

  /// The clock whose nanoseconds every deadline in this queue names. Deep
  /// per-CPU compositions need this as positive evidence when an external
  /// owner migrates a queue: matching two queues to each other is not enough
  /// if both were registered for the wrong architectural projection domain.
  @_semantics("tarwin.context.any")
  public var timerDomain: TimerDomain { domain }

  /// Fixed slot capacity of this queue's pinned backing. CPU-offline and
  /// other bulk ownership compositions need this exact bound to prove that a
  /// destination can receive a complete source queue before any destructive
  /// export begins.
  @_semantics("tarwin.context.any")
  public var capacity: Int { unsafe slots.count }

  /// Whether this queue can own timers individually marked as system wake
  /// sources. Capability is construction-time evidence; exposing it lets a
  /// bulk migration preflight preserve the same refusal that per-timer
  /// migration would apply, without exporting a timer first.
  @_semantics("tarwin.context.any")
  public var acceptsWakeSources: Bool { wakesSystem }

  /// Number of live timers currently marked as system wake sources. This is
  /// heap-root accounting maintained by arm, cancel, wake-mark mutation and
  /// migration, never a scan of timer storage.
  @_semantics("tarwin.context.any")
  public var wakeSourceCount: Int { wakeCount }

  /// Number of further insertions this queue's generation space can carry
  /// before generation zero permanently closes it. Bulk migration compares
  /// the source occupancy with this exact space rather than treating slot
  /// capacity as sufficient evidence by itself.
  @_semantics("tarwin.context.any")
  public var insertionGenerationsRemaining: UInt64 {
    nextGeneration == 0 ? 0 : UInt64.max - nextGeneration + 1
  }

  /// Whether this queue can accept every timer of `source` without one
  /// destructive export failing for queue-state reasons. The answer is exact
  /// only while the caller holds the serialization joining both queues. It
  /// requires the same clock domain and binding, enough free slots, enough
  /// unused generations, and wake capability for every wake-marked timer;
  /// comparing only slot capacity would let a generation-exhausted or
  /// wake-incapable destination fail after ownership movement had begun.
  @_semantics("tarwin.context.any")
  public func canAcceptAllTimersForCPUOffline(
    from source: borrowing OneShotTimers
  ) -> Bool {
    domain == source.domain && clockBinding == source.clockBinding
      && source.count <= capacity - count
      && UInt64(source.count) <= insertionGenerationsRemaining
      && (source.wakeSourceCount == 0 || acceptsWakeSources)
  }

  /// Most armed timers one queue's storage can hold. The process object
  /// owner enforces section 32's aggregate per-process quota across queues;
  /// this is the fixed width of one queue, shared by every composition that
  /// sizes storage for it.
  @_semantics("tarwin.context.any")
  public static var maximumSlots: Int { 65_536 }

  /// Construct the queue permanently bound to its clock. CPU-time domains
  /// require the nonzero identity whose consumed CPU time they measure;
  /// system-clock domains require `.system`. Invalid combinations fail
  /// construction rather than producing a queue that can be armed against
  /// the wrong clock.
  // Invariant: Stores the caller's storage after checking it is non-empty and
  // builds the free list through the buffer's own indices. The caller of this
  // `@unsafe` initializer vouches that the storage is pinned and exclusively
  // held for the queue's lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    storage: UnsafeMutableBufferPointer<TimerSlot>, identity: UInt64, domain: TimerDomain,
    wakesSystem: Bool, clockBinding: TimerClockBinding = .system
  ) {
    guard identity != 0, !storage.isEmpty, storage.count <= Self.maximumSlots,
      clockBinding.matches(domain)
    else { return nil }
    unsafe slots = unsafe storage
    owner = identity
    self.domain = domain
    self.clockBinding = clockBinding
    self.wakesSystem = wakesSystem
    for i in storage.indices {
      unsafe slots[i] = TimerSlot()
      unsafe slots[i].next = i + 1 == storage.count ? -1 : i + 1
    }
  }

  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. Callers pass heap positions below `count`, or `count`
  // itself while inserting or removing; `count` stays below `slots.count`
  // then because a free slot exists or one was just released.
  @_semantics("tarwin.context.any")
  private func at(_ pos: Int, _ end: Bool) -> Int {
    unsafe end ? slots[pos].byEnd : slots[pos].byStart
  }

  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. `index` is a slot index from the free list or a heap
  // array and `pos` a heap position at most `count`, both below
  // `slots.count`.
  @_semantics("tarwin.context.any")
  private func place(_ index: Int, _ pos: Int, _ end: Bool) {
    if end { unsafe slots[pos].byEnd = index; unsafe slots[index].endPosition = pos }
    else { unsafe slots[pos].byStart = index; unsafe slots[index].startPosition = pos }
  }

  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. Both arguments are slot indices read from the heap
  // arrays or just taken from the free list.
  @_semantics("tarwin.context.any")
  private func before(_ lhs: Int, _ rhs: Int, _ end: Bool) -> Bool {
    let a = unsafe end ? slots[lhs].latest : slots[lhs].deadline
    let b = unsafe end ? slots[rhs].latest : slots[rhs].deadline
    return a == b ? lhs < rhs : a < b
  }

  @_semantics("tarwin.context.any")
  private func repair(_ index: Int, from: Int, size: Int, end: Bool) {
    var pos = from
    while pos > 0 {
      let parent = (pos - 1) / 2, other = at(parent, end)
      guard before(index, other, end) else { break }
      place(other, pos, end)
      pos = parent
    }
    while pos * 2 + 1 < size {
      var child = pos * 2 + 1
      if child + 1 < size && before(at(child + 1, end), at(child, end), end) { child += 1 }
      let other = at(child, end)
      guard before(other, index, end) else { break }
      place(other, pos, end)
      pos = child
    }
    place(index, pos, end)
  }

  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. Callers pass wake-heap positions at most `wakeCount`,
  // which never exceeds `count`.
  @_semantics("tarwin.context.any")
  private func wakeAt(_ pos: Int) -> Int {
    unsafe slots[pos].byWakeEnd
  }

  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. `index` is a live slot index and `pos` a wake-heap
  // position at most `wakeCount`, both below `slots.count`.
  @_semantics("tarwin.context.any")
  private func placeWake(_ index: Int, _ pos: Int) {
    unsafe slots[pos].byWakeEnd = index
    unsafe slots[index].wakeEndPosition = pos
  }

  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. Both arguments are live slot indices read from the wake
  // heap or being inserted into it.
  @_semantics("tarwin.context.any")
  private func wakeBefore(_ lhs: Int, _ rhs: Int) -> Bool {
    let a = unsafe slots[lhs].latest, b = unsafe slots[rhs].latest
    return a == b ? lhs < rhs : a < b
  }

  @_semantics("tarwin.context.any")
  private func repairWake(_ index: Int, from: Int, size: Int) {
    var pos = from
    while pos > 0 {
      let parent = (pos - 1) / 2, other = wakeAt(parent)
      guard wakeBefore(index, other) else { break }
      placeWake(other, pos)
      pos = parent
    }
    while pos * 2 + 1 < size {
      var child = pos * 2 + 1
      if child + 1 < size && wakeBefore(wakeAt(child + 1), wakeAt(child)) { child += 1 }
      let other = wakeAt(child)
      guard wakeBefore(other, index) else { break }
      placeWake(other, pos)
      pos = child
    }
    placeWake(index, pos)
  }

  @_semantics("tarwin.context.any")
  private mutating func insertWake(_ index: Int) {
    repairWake(index, from: wakeCount, size: wakeCount + 1)
    wakeCount += 1
  }

  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. `index` is a live slot index: callers obtained it from
  // `owns` or from the deadline heap.
  @_semantics("tarwin.context.any")
  private mutating func removeWake(_ index: Int) {
    guard unsafe slots[index].wakeEndPosition >= 0 else { return }
    wakeCount -= 1
    let position = unsafe slots[index].wakeEndPosition
    if position < wakeCount {
      repairWake(wakeAt(wakeCount), from: position, size: wakeCount)
    }
    unsafe slots[index].wakeEndPosition = -1
  }

  /// Supply the kernel object's cookie, not an address from the caller.
  /// Explicit slack tightens the class cap. Unclassified hard deadlines use
  /// zero slack. A wall-clock timer cannot be armed before UTC is available.
  /// `wakeSource` marks this individual timer for system wake-up. Because
  /// section 17.2 wakes only marked timers, a newly armed timer is unmarked
  /// unless the caller explicitly passes true; a queue initialized without
  /// wake-source capability never arms a wake source.
  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. `free >= 0` is checked, and the free list links only
  // indices of `slots`: the initializer built it and `remove` alone extends
  // it.
  @_semantics("tarwin.context.any")
  public mutating func arm(
    deadline: UInt64, at now: SystemTime, tolerance: TimerTolerance, slack: UInt64? = nil,
    cookie: UInt64, wakeSource: Bool? = nil
  ) -> TimerKey? {
    guard cookie != 0, free >= 0, nextGeneration != 0, let current = domain.value(in: now),
      wakeSource != true || wakesSystem
    else { return nil }
    let i = free
    free = unsafe slots[i].next
    unsafe slots[i].deadline = deadline
    unsafe slots[i].latest = Self.windowEnd(deadline, now: current, tolerance: tolerance, slack: slack)
    unsafe slots[i].cookie = cookie
    unsafe slots[i].generation = nextGeneration
    unsafe slots[i].period = 0
    unsafe slots[i].wakeSource = wakesSystem && (wakeSource ?? false)
    let key = TimerKey(owner: owner, generation: nextGeneration, index: i)
    nextGeneration &+= 1 // zero permanently closes this queue to new timers
    repair(i, from: count, size: count + 1, end: false)
    repair(i, from: count, size: count + 1, end: true)
    count += 1
    if unsafe slots[i].wakeSource { insertWake(i) }
    return key
  }

  /// Arm a multi-shot timer whose deadlines keep the exact phase
  /// `first + n * period`. Period is also the interval used for the class
  /// slack cap, so a long lead time before the first shot cannot loosen the
  /// steady-state coalescing contract. The cancellation key and queue storage
  /// rules are exactly those of arm.
  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. `free >= 0` is checked, and the free list links only
  // indices of `slots`: the initializer built it and `remove` alone extends
  // it.
  @_semantics("tarwin.context.any")
  public mutating func armPeriodic(
    first: UInt64, period: UInt64, at now: SystemTime, tolerance: TimerTolerance,
    slack: UInt64? = nil, cookie: UInt64, wakeSource: Bool? = nil
  ) -> TimerKey? {
    guard period != 0, cookie != 0, free >= 0, nextGeneration != 0,
      let current = domain.value(in: now), wakeSource != true || wakesSystem
    else { return nil }
    let i = free
    free = unsafe slots[i].next
    unsafe slots[i].deadline = first
    unsafe slots[i].latest = Self.windowEnd(
      first, now: current, tolerance: tolerance, slack: slack, interval: period)
    unsafe slots[i].cookie = cookie
    unsafe slots[i].generation = nextGeneration
    unsafe slots[i].period = period
    unsafe slots[i].wakeSource = wakesSystem && (wakeSource ?? false)
    let key = TimerKey(owner: owner, generation: nextGeneration, index: i)
    nextGeneration &+= 1 // zero permanently closes this queue to new timers
    repair(i, from: count, size: count + 1, end: false)
    repair(i, from: count, size: count + 1, end: true)
    count += 1
    if unsafe slots[i].wakeSource { insertWake(i) }
    return key
  }

  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. `i` is a live slot index: callers obtained it from
  // `owns` or from the head of the deadline heap.
  @_semantics("tarwin.context.any")
  private mutating func remove(_ i: Int) {
    if unsafe slots[i].wakeSource {
      removeWake(i)
      unsafe slots[i].wakeSource = false
    }
    count -= 1
    let first = unsafe slots[i].startPosition, last = unsafe slots[i].endPosition
    if first < count { repair(at(count, false), from: first, size: count, end: false) }
    if last < count { repair(at(count, true), from: last, size: count, end: true) }
    unsafe slots[i].generation = 0
    unsafe slots[i].cookie = 0
    unsafe slots[i].period = 0
    unsafe slots[i].next = free
    free = i
  }

  /// Change an armed deadline without consuming another slot or invalidating
  /// its cancellation key. Failure leaves the old deadline intact. The
  /// timer's wake-source mark is preserved unless `wakeSource` explicitly
  /// changes it; a queue without wake capability still cannot carry one.
  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. `owns(key)` checked the key's index against
  // `slots.indices` and its generation against the live slot before any use.
  @_semantics("tarwin.context.any")
  public mutating func rearm(
    _ key: TimerKey, deadline: UInt64, at now: SystemTime, tolerance: TimerTolerance,
    slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> Bool {
    guard owns(key), let current = domain.value(in: now),
      wakeSource != true || wakesSystem
    else { return false }
    let i = key.index
    let wasWakeSource = unsafe slots[i].wakeSource
    let isWakeSource = wakesSystem && (wakeSource ?? wasWakeSource)
    unsafe slots[i].deadline = deadline
    unsafe slots[i].latest = Self.windowEnd(deadline, now: current, tolerance: tolerance, slack: slack)
    unsafe slots[i].period = 0
    unsafe slots[i].wakeSource = isWakeSource
    unsafe repair(i, from: slots[i].startPosition, size: count, end: false)
    unsafe repair(i, from: slots[i].endPosition, size: count, end: true)
    if wasWakeSource, isWakeSource {
      unsafe repairWake(i, from: slots[i].wakeEndPosition, size: wakeCount)
    } else if wasWakeSource {
      removeWake(i)
    } else if isWakeSource {
      insertWake(i)
    }
    return true
  }

  /// Replace any pending arming with a multi-shot phase. The cancellation key
  /// and wake-source mark survive exactly as they do across rearm; switching
  /// between one-shot and periodic modes replaces the pending arming without
  /// changing timer object identity.
  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. `owns(key)` checked the key's index against
  // `slots.indices` and its generation against the live slot before any use.
  @_semantics("tarwin.context.any")
  public mutating func rearmPeriodic(
    _ key: TimerKey, first: UInt64, period: UInt64, at now: SystemTime,
    tolerance: TimerTolerance, slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> Bool {
    guard period != 0, owns(key), let current = domain.value(in: now),
      wakeSource != true || wakesSystem
    else { return false }
    let i = key.index
    let wasWakeSource = unsafe slots[i].wakeSource
    let isWakeSource = wakesSystem && (wakeSource ?? wasWakeSource)
    unsafe slots[i].deadline = first
    unsafe slots[i].latest = Self.windowEnd(
      first, now: current, tolerance: tolerance, slack: slack, interval: period)
    unsafe slots[i].period = period
    unsafe slots[i].wakeSource = isWakeSource
    unsafe repair(i, from: slots[i].startPosition, size: count, end: false)
    unsafe repair(i, from: slots[i].endPosition, size: count, end: true)
    if wasWakeSource, isWakeSource {
      unsafe repairWake(i, from: slots[i].wakeEndPosition, size: wakeCount)
    } else if wasWakeSource {
      removeWake(i)
    } else if isWakeSource {
      insertWake(i)
    }
    return true
  }

  @_semantics("tarwin.context.any")
  private static func windowEnd(
    _ deadline: UInt64, now: UInt64, tolerance: TimerTolerance, slack: UInt64?,
    interval: UInt64? = nil
  ) -> UInt64 {
    let measured = interval ?? (deadline > now ? deadline - now : 0)
    let cap = tolerance.limit(interval: measured)
    return deadline + min(min(slack ?? cap, cap), UInt64.max - deadline)
  }

  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. The key's index is checked against `slots.indices`
  // before the slot's generation is read.
  @_semantics("tarwin.context.any")
  private func owns(_ key: TimerKey) -> Bool {
    unsafe key.owner == owner && slots.indices.contains(key.index) && slots[key.index].generation == key.generation
  }

  /// System-sleep admission for this queue. The result is exact after the
  /// power composer drains all due timers: every remaining wake-source timer
  /// is future. An undrained due Monotonic wake source conservatively refuses
  /// as well, because entering sleep before delivery would skip the firing
  /// obligation entirely. This is a heap-count read, never a scan of timer
  /// storage; the composer ORs it across every queue before choosing sleep.
  @_semantics("tarwin.context.any")
  public var systemSleepAdmission: TimerSleepAdmission {
    domain == .monotonic && wakesSystem && wakeCount != 0
      ? .refuseMonotonicWakeSource
      : .admissible
  }

  /// Whether this live timer is individually marked as a system wake source.
  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. `owns(key)` checks the key's index against
  // `slots.indices` before the slot is read.
  @_semantics("tarwin.context.any")
  public func isWakeSource(_ key: TimerKey) -> Bool {
    unsafe owns(key) && slots[key.index].wakeSource
  }

  /// Change only the timer's wake-source mark. Wake capability remains
  /// queue-scoped, while the mark itself is per timer exactly as section
  /// 17.2.2 requires. The wake-heap update is logarithmic and the deadline
  /// key remains valid.
  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. `owns(key)` checked the key's index against
  // `slots.indices` and its generation against the live slot before any use.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setWakeSource(_ key: TimerKey, _ marked: Bool) -> Bool {
    guard owns(key), !marked || wakesSystem else { return false }
    let i = key.index
    let isWakeSource = wakesSystem && marked
    guard unsafe slots[i].wakeSource != isWakeSource else { return true }
    unsafe slots[i].wakeSource = isWakeSource
    if isWakeSource { insertWake(i) } else { removeWake(i) }
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func cancel(_ key: TimerKey) -> Bool {
    guard owns(key) else { return false }
    remove(key.index)
    return true
  }

  // Invariant: as `takeExpiration`; `i` is a live slot index whose fields
  // have not yet been cleared.
  @_semantics("tarwin.context.any")
  private func migration(of i: Int) -> TimerMigration {
    unsafe TimerMigration(
      validKey: TimerKey(owner: owner, generation: slots[i].generation, index: i),
      cookie: slots[i].cookie, deadline: slots[i].deadline, windowEnd: slots[i].latest,
      period: slots[i].period, wakeSource: slots[i].wakeSource)
  }

  /// The earliest-deadline timer's complete pending arming, without removing
  /// it. Migration uses this as a preflight record: under the serialization
  /// that both queues require, the following destructive export observes
  /// exactly this slot.
  // Invariant: as `takeExpiration`; heap position zero is live whenever
  // `count` is nonzero.
  @_semantics("tarwin.context.any")
  public func peekEarliestForMigration() -> TimerMigration? {
    guard count > 0 else { return nil }
    return migration(of: at(0, false))
  }

  /// Remove and return the earliest-deadline timer's complete pending
  /// arming. The caller must already have proved that the destination can
  /// accept the record (`canAcceptMigration`) and must arm it before
  /// dropping the serialization joining both queues. Due timers are exported
  /// exactly like future timers: migration is ownership movement, never
  /// delivery, so an overdue deadline remains overdue in the destination.
  // Invariant: as `takeExpiration`; heap position zero is live whenever
  // `count` is nonzero.
  @_semantics("tarwin.context.any")
  public mutating func takeEarliestForMigration() -> TimerMigration? {
    guard count > 0 else { return nil }
    let i = at(0, false)
    let record = migration(of: i)
    remove(i)
    return record
  }

  /// Whether this queue can accept `migration` from `source` right now.
  /// Migration never reinterprets a clock: both queues must have the same
  /// clock domain and the same CPU-clock binding. The destination must have
  /// a free slot and generation, and a wake-marked timer may move only into
  /// a wake-capable queue. When the caller holds the serialization joining
  /// both queues, a true answer means the immediately following export and
  /// `armMigrated` cannot fail for queue-state reasons.
  // Invariant: reads only the two queues' immutable bindings and their
  // serialized generation/free/wake-capability state.
  @_semantics("tarwin.context.any")
  public func canAcceptMigration(
    _ migration: TimerMigration, from source: borrowing OneShotTimers
  ) -> Bool {
    domain == source.domain && clockBinding == source.clockBinding
      && free >= 0 && nextGeneration != 0
      && (!migration.wakeSource || wakesSystem)
  }

  /// Insert an exported timer with its exact existing deadline, window end,
  /// period, cookie and wake mark. No slack is recomputed: migration must
  /// neither tighten nor loosen a window the timer already had, and periodic
  /// catch-up must continue from exactly the same phase. The returned key is
  /// new because queue ownership and slot generations are local; the timer
  /// object owner replaces its stored key atomically under its own rules.
  // Invariant: as `arm`. The exact fields are copied only after
  // `canAcceptMigration` proves the two queues' clock meanings agree.
  @_semantics("tarwin.context.any")
  public mutating func armMigrated(
    _ migration: TimerMigration, from source: borrowing OneShotTimers
  ) -> TimerKey? {
    guard canAcceptMigration(migration, from: source) else { return nil }
    let i = free
    free = unsafe slots[i].next
    unsafe slots[i].deadline = migration.deadline
    unsafe slots[i].latest = migration.windowEnd
    unsafe slots[i].cookie = migration.cookie
    unsafe slots[i].generation = nextGeneration
    unsafe slots[i].period = migration.period
    unsafe slots[i].wakeSource = migration.wakeSource
    let key = TimerKey(owner: owner, generation: nextGeneration, index: i)
    nextGeneration &+= 1 // zero permanently closes this queue to new timers
    repair(i, from: count, size: count + 1, end: false)
    repair(i, from: count, size: count + 1, end: true)
    count += 1
    if unsafe slots[i].wakeSource { insertWake(i) }
    return key
  }

  /// Visit the kernel-object cookie of every occupied slot exactly once.
  /// The first `count` entries of the deadline heap are exactly the active
  /// timers in heap order, so this audit touches no empty backing capacity.
  /// It carries no firing-order meaning beyond that heap permutation.
  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. Positions below `count` hold live slot indices.
  @_semantics("tarwin.context.any")
  public func forEachActiveCookie(_ body: (UInt64) -> Void) {
    for position in 0..<count {
      unsafe body(slots[at(position, false)].cookie)
    }
  }

  /// Advance a live periodic slot past every phase expiry at or before
  /// `current`, keeping the exact phase rather than reanchoring at delivery.
  /// The caller has already established `current >= deadline`, so the division
  /// cannot wrap. If the next phase is not representable in the clock's UInt64
  /// nanosecond range this is the final packet and the slot is removed by the
  /// caller; no timer may become a zero-time infinite interrupt source.
  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. `i` is the live slot at the head of the deadline heap,
  // which `takeExpiration` just read.
  @_semantics("tarwin.context.any")
  private mutating func requeuePeriodic(_ i: Int, current: UInt64) -> (expirations: UInt64, more: Bool) {
    let deadline = unsafe slots[i].deadline
    let period = unsafe slots[i].period
    var expirations = (current - deadline) / period
    let countable = expirations != UInt64.max
    if countable { expirations += 1 }

    var more = false
    if countable {
      let advance = expirations.multipliedReportingOverflow(by: period)
      if !advance.overflow {
        let next = deadline.addingReportingOverflow(advance.partialValue)
        if !next.overflow, next.partialValue > current {
          let slackWidth = unsafe slots[i].latest - deadline
          let nextDeadline = next.partialValue
          unsafe slots[i].deadline = nextDeadline
          unsafe slots[i].latest = nextDeadline + min(slackWidth, UInt64.max - nextDeadline)
          unsafe repair(i, from: slots[i].startPosition, size: count, end: false)
          unsafe repair(i, from: slots[i].endPosition, size: count, end: true)
          if unsafe slots[i].wakeSource {
            unsafe repairWake(i, from: slots[i].wakeEndPosition, size: wakeCount)
          }
          more = true
        }
      }
    }
    return (expirations, more)
  }

  /// Drain one due timer after resume or from an awake CPU only. Recheck the
  /// clock rather than delivering on an old comparator or an early/spurious
  /// wakeup. A one-shot timer is removed. A periodic timer instead advances
  /// by the whole number of expired periods in constant time, so a long sleep
  /// or an overloaded consumer cannot make interrupt cost proportional to
  /// missed periods.
  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. `count > 0` is checked, so heap position zero holds a
  // live slot index.
  @_semantics("tarwin.context.any")
  public mutating func takeExpiration(at now: SystemTime) -> TimerExpiration? {
    guard count > 0, let current = domain.value(in: now) else { return nil }
    let i = at(0, false)
    guard unsafe current >= slots[i].deadline else { return nil }
    let cookie = unsafe slots[i].cookie
    if unsafe slots[i].period == 0 {
      remove(i)
      return TimerExpiration(cookie: cookie, expirations: 1, firedAt: current, more: false)
    }
    let periodic = requeuePeriodic(i, current: current)
    if !periodic.more { remove(i) }
    return TimerExpiration(
      cookie: cookie, expirations: periodic.expirations, firedAt: current,
      more: periodic.more)
  }

  /// Compatibility view for one-shot-only composition: the cookie of the
  /// next drained expiry. New timer-object composition uses takeExpiration so
  /// periodic expiration counts and the multi-shot flag cannot be dropped.
  @_semantics("tarwin.context.any")
  public mutating func takeDue(at now: SystemTime) -> UInt64? {
    takeExpiration(at: now)?.cookie
  }

  /// Drain due timers in deadline order into caller storage, bounded exactly
  /// by that storage. Interrupt delivery uses a fixed per-CPU batch so one
  /// overloaded timer queue cannot make the IRQ path unbounded.
  // Invariant: Writes only below `output.count`. The caller of this `@unsafe`
  // function vouches that `output` is writable for its whole count.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeDueBatch(
    at now: SystemTime, into output: UnsafeMutableBufferPointer<UInt64>
  ) -> Int {
    var written = 0
    while written < output.count, let cookie = takeDue(at: now) {
      unsafe output[written] = cookie
      written += 1
    }
    return written
  }

  /// Drain complete expiry records in deadline order into caller storage.
  /// This is the bounded form timer-object port composition uses when it can
  /// post more than a bare cookie.
  // Invariant: Writes only below `output.count`. The caller of this `@unsafe`
  // function vouches that `output` is writable for its whole count.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatch(
    at now: SystemTime, into output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int {
    var written = 0
    while written < output.count, let expiry = takeExpiration(at: now) {
      unsafe output[written] = expiry
      written += 1
    }
    return written
  }

  /// Greedy interval coalescing: by the earliest closing window all timers
  /// whose windows intersect it can be delivered together, never earlier
  /// than their own deadlines. Any earlier unrelated IRQ may drain them too.
  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. A nonzero `count` means heap position zero holds a live
  // slot index.
  @_semantics("tarwin.context.any")
  var nextLimit: UInt64? { unsafe count == 0 ? nil : slots[at(0, true)].latest }
  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. A nonzero `wakeCount` means wake-heap position zero
  // holds a live slot index.
  @_semantics("tarwin.context.any")
  var nextWakeSourceLimit: UInt64? { unsafe wakeCount == 0 ? nil : slots[wakeAt(0)].latest }
  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. A nonzero `count` means heap position zero holds a live
  // slot index.
  @_semantics("tarwin.context.any")
  func hasDue(at current: UInt64) -> Bool { unsafe count > 0 && current >= slots[at(0, false)].deadline }

  /// The earliest closing coalesced window on a CPU-time clock, in that
  /// clock's nanoseconds. Scheduler accounting uses this as the next mandatory
  /// checkpoint for the one thread or process identity bound to the queue:
  /// running continuously, it may account at most `checkpoint - current` more
  /// CPU nanoseconds before draining. Preemption only makes the real-time
  /// checkpoint later, never wrong, because delivery is still tested against
  /// the consumed CPU clock. A nil result means no CPU timer or no sample.
  @_semantics("tarwin.context.any")
  public func nextCPUAccountingCheckpoint(at now: SystemTime) -> UInt64? {
    guard domain.consumesCPUTime, let current = domain.value(in: now), let limit = nextLimit
    else { return nil }
    return max(current, limit)
  }
}
