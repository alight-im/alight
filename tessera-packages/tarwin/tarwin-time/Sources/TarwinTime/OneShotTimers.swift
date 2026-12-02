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

  /// Construct the queue permanently bound to its clock. CPU-time domains
  /// require the nonzero identity whose consumed CPU time they measure;
  /// system-clock domains require `.system`. Invalid combinations fail
  /// construction rather than producing a queue that can be armed against
  /// the wrong clock.
  @unsafe public init?(
    storage: UnsafeMutableBufferPointer<TimerSlot>, identity: UInt64, domain: TimerDomain,
    wakesSystem: Bool, clockBinding: TimerClockBinding = .system
  ) {
    guard identity != 0, !storage.isEmpty, storage.count <= 65_536,
      clockBinding.matches(domain)
    else { return nil }
    slots = storage
    owner = identity
    self.domain = domain
    self.clockBinding = clockBinding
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
    slots[i].period = 0
    slots[i].wakeSource = wakesSystem && (wakeSource ?? false)
    let key = TimerKey(owner: owner, generation: nextGeneration, index: i)
    nextGeneration &+= 1 // zero permanently closes this queue to new timers
    repair(i, from: count, size: count + 1, end: false)
    repair(i, from: count, size: count + 1, end: true)
    count += 1
    if slots[i].wakeSource { insertWake(i) }
    return key
  }

  /// Arm a multi-shot timer whose deadlines keep the exact phase
  /// `first + n * period`. Period is also the interval used for the class
  /// slack cap, so a long lead time before the first shot cannot loosen the
  /// steady-state coalescing contract. The cancellation key and queue storage
  /// rules are exactly those of arm.
  public mutating func armPeriodic(
    first: UInt64, period: UInt64, at now: SystemTime, tolerance: TimerTolerance,
    slack: UInt64? = nil, cookie: UInt64, wakeSource: Bool? = nil
  ) -> TimerKey? {
    guard period != 0, cookie != 0, free >= 0, nextGeneration != 0,
      let current = domain.value(in: now), wakeSource != true || wakesSystem
    else { return nil }
    let i = free
    free = slots[i].next
    slots[i].deadline = first
    slots[i].latest = Self.windowEnd(
      first, now: current, tolerance: tolerance, slack: slack, interval: period)
    slots[i].cookie = cookie
    slots[i].generation = nextGeneration
    slots[i].period = period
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
    slots[i].period = 0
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
    slots[i].period = 0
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

  /// Replace any pending arming with a multi-shot phase. The cancellation key
  /// and wake-source mark survive exactly as they do across rearm; switching
  /// between one-shot and periodic modes replaces the pending arming without
  /// changing timer object identity.
  public mutating func rearmPeriodic(
    _ key: TimerKey, first: UInt64, period: UInt64, at now: SystemTime,
    tolerance: TimerTolerance, slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> Bool {
    guard period != 0, owns(key), let current = domain.value(in: now),
      wakeSource != true || wakesSystem
    else { return false }
    let i = key.index
    let wasWakeSource = slots[i].wakeSource
    let isWakeSource = wakesSystem && (wakeSource ?? wasWakeSource)
    slots[i].deadline = first
    slots[i].latest = Self.windowEnd(
      first, now: current, tolerance: tolerance, slack: slack, interval: period)
    slots[i].period = period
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
    _ deadline: UInt64, now: UInt64, tolerance: TimerTolerance, slack: UInt64?,
    interval: UInt64? = nil
  ) -> UInt64 {
    let measured = interval ?? (deadline > now ? deadline - now : 0)
    let cap = tolerance.limit(interval: measured)
    return deadline + min(min(slack ?? cap, cap), UInt64.max - deadline)
  }

  private func owns(_ key: TimerKey) -> Bool {
    key.owner == owner && slots.indices.contains(key.index) && slots[key.index].generation == key.generation
  }

  /// System-sleep admission for this queue. The result is exact after the
  /// power composer drains all due timers: every remaining wake-source timer
  /// is future. An undrained due Monotonic wake source conservatively refuses
  /// as well, because entering sleep before delivery would skip the firing
  /// obligation entirely. This is a heap-count read, never a scan of timer
  /// storage; the composer ORs it across every queue before choosing sleep.
  public var systemSleepAdmission: TimerSleepAdmission {
    domain == .monotonic && wakesSystem && wakeCount != 0
      ? .refuseMonotonicWakeSource
      : .admissible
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

  /// Advance a live periodic slot past every phase expiry at or before
  /// `current`, keeping the exact phase rather than reanchoring at delivery.
  /// The caller has already established `current >= deadline`, so the division
  /// cannot wrap. If the next phase is not representable in the clock's UInt64
  /// nanosecond range this is the final packet and the slot is removed by the
  /// caller; no timer may become a zero-time infinite interrupt source.
  private mutating func requeuePeriodic(_ i: Int, current: UInt64) -> (expirations: UInt64, more: Bool) {
    let deadline = slots[i].deadline
    let period = slots[i].period
    var expirations = (current - deadline) / period
    let countable = expirations != UInt64.max
    if countable { expirations += 1 }

    var more = false
    if countable {
      let advance = expirations.multipliedReportingOverflow(by: period)
      if !advance.overflow {
        let next = deadline.addingReportingOverflow(advance.partialValue)
        if !next.overflow, next.partialValue > current {
          let slackWidth = slots[i].latest - deadline
          let nextDeadline = next.partialValue
          slots[i].deadline = nextDeadline
          slots[i].latest = nextDeadline + min(slackWidth, UInt64.max - nextDeadline)
          repair(i, from: slots[i].startPosition, size: count, end: false)
          repair(i, from: slots[i].endPosition, size: count, end: true)
          if slots[i].wakeSource {
            repairWake(i, from: slots[i].wakeEndPosition, size: wakeCount)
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
  public mutating func takeExpiration(at now: SystemTime) -> TimerExpiration? {
    guard count > 0, let current = domain.value(in: now) else { return nil }
    let i = at(0, false)
    guard current >= slots[i].deadline else { return nil }
    let cookie = slots[i].cookie
    if slots[i].period == 0 {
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
  public mutating func takeDue(at now: SystemTime) -> UInt64? {
    takeExpiration(at: now)?.cookie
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

  /// Drain complete expiry records in deadline order into caller storage.
  /// This is the bounded form timer-object port composition uses when it can
  /// post more than a bare cookie.
  @unsafe public mutating func takeExpirationBatch(
    at now: SystemTime, into output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int {
    var written = 0
    while written < output.count, let expiry = takeExpiration(at: now) {
      output[written] = expiry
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
