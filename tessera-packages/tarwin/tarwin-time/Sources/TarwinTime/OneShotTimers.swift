public enum TimerDomain {
  case monotonic, boot, utc, threadCpu, processCpu

  /// CPU-clock timers are evaluated by scheduler accounting, never by the
  /// architectural wake comparator. Each queue in one of these domains must
  /// be bound by its owner to exactly one thread or process clock identity.
  public var consumesCPUTime: Bool {
    self == .threadCpu || self == .processCpu
  }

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

public enum TimerTolerance: Equatable {
  case strict, interactive, standard, background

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
public struct TimerKey {
  fileprivate let owner, generation: UInt64
  fileprivate let index: Int
}

/// Backing for three indexed binary heaps over the same one-shot timers:
/// earliest deadline for delivery, earliest end of slack for programming,
/// and earliest end of slack among the timers individually marked as wake
/// sources for suspend admission.
public struct TimerSlot {
  fileprivate var deadline: UInt64 = 0, latest: UInt64 = 0, generation: UInt64 = 0, cookie: UInt64 = 0
  fileprivate var byStart = 0, byEnd = 0, byWakeEnd = 0
  fileprivate var startPosition = 0, endPosition = 0, wakeEndPosition = -1, next = -1
  fileprivate var wakeSource = false
  public init() {}
}

/// One clock domain per queue. `wakesSystem` is the queue's wake-source
/// capability: when it is true, each timer carries its own explicit mark;
/// when it is false no timer in the queue is a wake source. Keep the initialized
/// backing pinned and exclusive, with timer creation, cancellation, clock
/// updates, IRQ dispatch and hardware rearming serialized by the owning
/// kernel context. The process object owner enforces its aggregate quota
/// across queues.
public struct OneShotTimers: ~Copyable {
  let domain: TimerDomain
  let wakesSystem: Bool
  private let owner: UInt64
  private let slots: UnsafeMutableBufferPointer<TimerSlot>
  private var nextGeneration: UInt64 = 1
  private var free = 0
  private var wakeCount = 0
  public private(set) var count = 0

  @unsafe public init?(
    storage: UnsafeMutableBufferPointer<TimerSlot>, identity: UInt64, domain: TimerDomain,
    wakesSystem: Bool
  ) {
    guard identity != 0, !storage.isEmpty, storage.count <= 65_536 else { return nil }
    slots = storage
    owner = identity
    self.domain = domain
    self.wakesSystem = wakesSystem
    for i in storage.indices {
      slots[i] = TimerSlot()
      slots[i].next = i + 1 == storage.count ? -1 : i + 1
    }
  }

  private func at(_ pos: Int, _ end: Bool) -> Int {
    end ? slots[pos].byEnd : slots[pos].byStart
  }

  private func place(_ index: Int, _ pos: Int, _ end: Bool) {
    if end { slots[pos].byEnd = index; slots[index].endPosition = pos }
    else { slots[pos].byStart = index; slots[index].startPosition = pos }
  }

  private func before(_ lhs: Int, _ rhs: Int, _ end: Bool) -> Bool {
    let a = end ? slots[lhs].latest : slots[lhs].deadline
    let b = end ? slots[rhs].latest : slots[rhs].deadline
    return a == b ? lhs < rhs : a < b
  }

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

  private func wakeAt(_ pos: Int) -> Int {
    slots[pos].byWakeEnd
  }

  private func placeWake(_ index: Int, _ pos: Int) {
    slots[pos].byWakeEnd = index
    slots[index].wakeEndPosition = pos
  }

  private func wakeBefore(_ lhs: Int, _ rhs: Int) -> Bool {
    let a = slots[lhs].latest, b = slots[rhs].latest
    return a == b ? lhs < rhs : a < b
  }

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

  private mutating func insertWake(_ index: Int) {
    repairWake(index, from: wakeCount, size: wakeCount + 1)
    wakeCount += 1
  }

  private mutating func removeWake(_ index: Int) {
    guard slots[index].wakeEndPosition >= 0 else { return }
    wakeCount -= 1
    let position = slots[index].wakeEndPosition
    if position < wakeCount {
      repairWake(wakeAt(wakeCount), from: position, size: wakeCount)
    }
    slots[index].wakeEndPosition = -1
  }

  /// Supply the kernel object's cookie, not an address from the caller.
  /// Explicit slack tightens the class cap. Unclassified hard deadlines use
  /// zero slack. A wall-clock timer cannot be armed before UTC is available.
  /// `wakeSource` marks this individual timer for system wake-up. Because
  /// section 17.2 wakes only marked timers, a newly armed timer is unmarked
  /// unless the caller explicitly passes true; a queue initialized without
  /// wake-source capability never arms a wake source.
  public mutating func arm(
    deadline: UInt64, at now: SystemTime, tolerance: TimerTolerance, slack: UInt64? = nil,
    cookie: UInt64, wakeSource: Bool? = nil
  ) -> TimerKey? {
    guard cookie != 0, free >= 0, nextGeneration != 0, let current = domain.value(in: now),
      wakeSource != true || wakesSystem
    else { return nil }
    let i = free
    free = slots[i].next
    slots[i].deadline = deadline
    slots[i].latest = Self.windowEnd(deadline, now: current, tolerance: tolerance, slack: slack)
    slots[i].cookie = cookie
    slots[i].generation = nextGeneration
    slots[i].wakeSource = wakesSystem && (wakeSource ?? false)
    let key = TimerKey(owner: owner, generation: nextGeneration, index: i)
    nextGeneration &+= 1 // zero permanently closes this queue to new timers
    repair(i, from: count, size: count + 1, end: false)
    repair(i, from: count, size: count + 1, end: true)
    count += 1
    if slots[i].wakeSource { insertWake(i) }
    return key
  }

  private mutating func remove(_ i: Int) {
    if slots[i].wakeSource {
      removeWake(i)
      slots[i].wakeSource = false
    }
    count -= 1
    let first = slots[i].startPosition, last = slots[i].endPosition
    if first < count { repair(at(count, false), from: first, size: count, end: false) }
    if last < count { repair(at(count, true), from: last, size: count, end: true) }
    slots[i].generation = 0
    slots[i].cookie = 0
    slots[i].next = free
    free = i
  }

  /// Change an armed deadline without consuming another slot or invalidating
  /// its cancellation key. Failure leaves the old deadline intact. The
  /// timer's wake-source mark is preserved unless `wakeSource` explicitly
  /// changes it; a queue without wake capability still cannot carry one.
  public mutating func rearm(
    _ key: TimerKey, deadline: UInt64, at now: SystemTime, tolerance: TimerTolerance,
    slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> Bool {
    guard owns(key), let current = domain.value(in: now),
      wakeSource != true || wakesSystem
    else { return false }
    let i = key.index
    let wasWakeSource = slots[i].wakeSource
    let isWakeSource = wakesSystem && (wakeSource ?? wasWakeSource)
    slots[i].deadline = deadline
    slots[i].latest = Self.windowEnd(deadline, now: current, tolerance: tolerance, slack: slack)
    slots[i].wakeSource = isWakeSource
    repair(i, from: slots[i].startPosition, size: count, end: false)
    repair(i, from: slots[i].endPosition, size: count, end: true)
    if wasWakeSource, isWakeSource {
      repairWake(i, from: slots[i].wakeEndPosition, size: wakeCount)
    } else if wasWakeSource {
      removeWake(i)
    } else if isWakeSource {
      insertWake(i)
    }
    return true
  }

  private static func windowEnd(
    _ deadline: UInt64, now: UInt64, tolerance: TimerTolerance, slack: UInt64?
  ) -> UInt64 {
    let cap = tolerance.limit(interval: deadline > now ? deadline - now : 0)
    return deadline + min(min(slack ?? cap, cap), UInt64.max - deadline)
  }

  private func owns(_ key: TimerKey) -> Bool {
    key.owner == owner && slots.indices.contains(key.index) && slots[key.index].generation == key.generation
  }

  /// Whether this live timer is individually marked as a system wake source.
  public func isWakeSource(_ key: TimerKey) -> Bool {
    owns(key) && slots[key.index].wakeSource
  }

  /// Change only the timer's wake-source mark. Wake capability remains
  /// queue-scoped, while the mark itself is per timer exactly as section
  /// 17.2.2 requires. The wake-heap update is logarithmic and the deadline
  /// key remains valid.
  @discardableResult
  public mutating func setWakeSource(_ key: TimerKey, _ marked: Bool) -> Bool {
    guard owns(key), !marked || wakesSystem else { return false }
    let i = key.index
    let isWakeSource = wakesSystem && marked
    guard slots[i].wakeSource != isWakeSource else { return true }
    slots[i].wakeSource = isWakeSource
    if isWakeSource { insertWake(i) } else { removeWake(i) }
    return true
  }

  public mutating func cancel(_ key: TimerKey) -> Bool {
    guard owns(key) else { return false }
    remove(key.index)
    return true
  }

  /// Visit the kernel-object cookie of every occupied slot exactly once.
  /// The first `count` entries of the deadline heap are exactly the active
  /// timers in heap order, so this audit touches no empty backing capacity.
  /// It carries no firing-order meaning beyond that heap permutation.
  public func forEachActiveCookie(_ body: (UInt64) -> Void) {
    for position in 0..<count {
      body(slots[at(position, false)].cookie)
    }
  }

  /// Drain after resume or from an awake CPU only. Recheck the clock rather
  /// than delivering on an old comparator or an early/spurious wakeup.
  public mutating func takeDue(at now: SystemTime) -> UInt64? {
    guard count > 0, let current = domain.value(in: now) else { return nil }
    let i = at(0, false)
    guard current >= slots[i].deadline else { return nil }
    let cookie = slots[i].cookie
    remove(i)
    return cookie
  }

  /// Drain due timers in deadline order into caller storage, bounded exactly
  /// by that storage. Interrupt delivery uses a fixed per-CPU batch so one
  /// overloaded timer queue cannot make the IRQ path unbounded.
  @unsafe public mutating func takeDueBatch(
    at now: SystemTime, into output: UnsafeMutableBufferPointer<UInt64>
  ) -> Int {
    var written = 0
    while written < output.count, let cookie = takeDue(at: now) {
      output[written] = cookie
      written += 1
    }
    return written
  }

  /// Greedy interval coalescing: by the earliest closing window all timers
  /// whose windows intersect it can be delivered together, never earlier
  /// than their own deadlines. Any earlier unrelated IRQ may drain them too.
  var nextLimit: UInt64? { count == 0 ? nil : slots[at(0, true)].latest }
  var nextWakeSourceLimit: UInt64? { wakeCount == 0 ? nil : slots[wakeAt(0)].latest }
  func hasDue(at current: UInt64) -> Bool { count > 0 && current >= slots[at(0, false)].deadline }

  /// The earliest closing coalesced window on a CPU-time clock, in that
  /// clock's nanoseconds. Scheduler accounting uses this as the next mandatory
  /// checkpoint for the one thread or process identity bound to the queue:
  /// running continuously, it may account at most `checkpoint - current` more
  /// CPU nanoseconds before draining. Preemption only makes the real-time
  /// checkpoint later, never wrong, because delivery is still tested against
  /// the consumed CPU clock. A nil result means no CPU timer or no sample.
  public func nextCPUAccountingCheckpoint(at now: SystemTime) -> UInt64? {
    guard domain.consumesCPUTime, let current = domain.value(in: now), let limit = nextLimit
    else { return nil }
    return max(current, limit)
  }
}
