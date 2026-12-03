/// One attributed Power.scheduleWake alarm. `deadline` and `latest` are
/// absolute Boot-time nanoseconds; delivery is never before `deadline` and
/// never after `latest` unless the system was awake too late to deliver it.
public struct WakeAlarm: Equatable {
  public let id: UInt64
  public let process: UInt64
  public let port: UInt64
  public let key: UInt64
  public let deadline: UInt64
  public let latest: UInt64
  /// Zero for the one-shot Power.scheduleWake operation. A nonzero period is
  /// the kernel-internal connected-standby maintenance form: the same
  /// generationed cancellation identity remains live across expirations and
  /// the slot is reinserted at its next period before the due wake is returned.
  public let period: UInt64
  public let tolerance: UInt64

  public init(
    id: UInt64, process: UInt64, port: UInt64, key: UInt64, deadline: UInt64, latest: UInt64,
    period: UInt64 = 0, tolerance: UInt64 = 0
  ) {
    self.id = id
    self.process = process
    self.port = port
    self.key = key
    self.deadline = deadline
    self.latest = latest
    self.period = period
    self.tolerance = tolerance
  }
}

/// Fixed caller-pinned backing for one wake-alarm queue. As with timer
/// backing, the heap nodes live in the slots themselves: heap position `p`
/// stores its alarm slot in `byStart`/`byEnd` of slot `p`, so scheduling,
/// cancellation and delivery never allocate.
public struct WakeAlarmSlot {
  fileprivate var generation: UInt64 = 0
  fileprivate var nextFree: Int = 0
  fileprivate var alarm: WakeAlarm?
  fileprivate var startPosition: Int = -1, endPosition: Int = -1
  fileprivate var byStart: Int = 0, byEnd: Int = 0
  public init() {}
}

/// Serialized registry of Power.scheduleWake alarms. These alarms are
/// deliberately not process-lifetime resources: once authority, the port and
/// its completion capacity have been validated, process teardown must not
/// cancel the wake that can resume or relaunch that process. Port
/// cancellation still cancels the alarm through `cancel` before its due
/// completion is committed.
///
/// Handles carry the slot generation. Two intrusive binary heaps index the
/// same occupied slots by deadline (delivery order) and by the end of the
/// coalescing window (the alarm the platform programs for suspend). Work is
/// logarithmic in the fixed capacity and independent of expired or completed
/// alarm history.
public struct WakeAlarms: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<WakeAlarmSlot>
  private let stride: UInt64
  private var freeHead: Int = -1
  public private(set) var count: Int = 0
  public var limit: Int { slots.count }

  public init?(slots: UnsafeMutableBufferPointer<WakeAlarmSlot>) {
    for i in 0..<slots.count {
      guard slots[i].generation == 0, slots[i].nextFree == 0, slots[i].alarm == nil,
        slots[i].startPosition == -1, slots[i].endPosition == -1,
        slots[i].byStart == 0, slots[i].byEnd == 0
      else { return nil }
    }
    for i in 0..<slots.count {
      slots[i].generation = 1
      slots[i].nextFree = i + 1 < slots.count ? i + 1 : -1
    }
    if slots.count > 0 { freeHead = 0 }
    self.slots = slots
    stride = UInt64(slots.count)
  }

  private func makeID(slot: Int, generation: UInt64) -> UInt64? {
    let (base, overflow) = (generation - 1).multipliedReportingOverflow(by: stride)
    if overflow { return nil }
    let (id, addingOverflow) = base.addingReportingOverflow(UInt64(slot) + 1)
    return addingOverflow || id == 0 ? nil : id
  }

  private func decode(_ id: UInt64) -> (slot: Int, generation: UInt64)? {
    guard id != 0, stride != 0 else { return nil }
    let value = id - 1
    return (Int(value % stride), value / stride + 1)
  }

  /// The registry slot an alarm identifier names in a registry of `limit`
  /// slots, for an owner that keeps its own per-alarm storage beside the
  /// registry. It says nothing about whether the alarm is live.
  public static func slot(of id: UInt64, limit: Int) -> Int? {
    guard id != 0, limit > 0 else { return nil }
    return Int((id - 1) % UInt64(limit))
  }

  /// The identifier the next successful `schedule` returns, zero when the
  /// registry is full. The owner of the completion reservation needs it
  /// before the alarm exists, to tie the reservation to the alarm. Slots
  /// whose generation is spent leave the free list here exactly as they do
  /// in `schedule`.
  public mutating func upcomingID() -> UInt64 {
    while freeHead >= 0 {
      let slot = freeHead
      let generation = slots[slot].generation
      if generation != 0, let id = makeID(slot: slot, generation: generation) { return id }
      slots[slot].generation = 0
      freeHead = slots[slot].nextFree
      slots[slot].nextFree = -1
    }
    return 0
  }

  private func liveSlot(_ id: UInt64) -> Int? {
    guard let decoded = decode(id), slots[decoded.slot].generation == decoded.generation,
      slots[decoded.slot].alarm?.id == id
    else { return nil }
    return decoded.slot
  }

  private func at(_ position: Int, end: Bool) -> Int {
    end ? slots[position].byEnd : slots[position].byStart
  }

  private func place(_ index: Int, at position: Int, end: Bool) {
    if end {
      slots[position].byEnd = index
      slots[index].endPosition = position
    } else {
      slots[position].byStart = index
      slots[index].startPosition = position
    }
  }

  private func before(_ lhs: Int, _ rhs: Int, end: Bool) -> Bool {
    let a = slots[lhs].alarm!, b = slots[rhs].alarm!
    let x = end ? a.latest : a.deadline
    let y = end ? b.latest : b.deadline
    return x == y ? lhs < rhs : x < y
  }

  private func repair(_ index: Int, from start: Int, size: Int, end: Bool) {
    var position = start
    while position > 0 {
      let parent = (position - 1) / 2
      let other = at(parent, end: end)
      guard before(index, other, end: end) else { break }
      place(other, at: position, end: end)
      position = parent
    }
    while position * 2 + 1 < size {
      var child = position * 2 + 1
      if child + 1 < size && before(at(child + 1, end: end), at(child, end: end), end: end) {
        child += 1
      }
      let other = at(child, end: end)
      guard before(other, index, end: end) else { break }
      place(other, at: position, end: end)
      position = child
    }
    place(index, at: position, end: end)
  }

  private mutating func insert(_ index: Int) {
    repair(index, from: count, size: count + 1, end: false)
    repair(index, from: count, size: count + 1, end: true)
    count += 1
  }

  /// Unlink an alarm from both heaps while leaving its record and generation
  /// intact. Cancellation retires the slot afterwards; periodic delivery
  /// instead updates the record and reinserts the same live identity.
  private mutating func unlinkHeaps(_ index: Int) {
    count -= 1
    let start = slots[index].startPosition
    let end = slots[index].endPosition
    if start < count { repair(at(count, end: false), from: start, size: count, end: false) }
    if end < count { repair(at(count, end: true), from: end, size: count, end: true) }
    slots[index].startPosition = -1
    slots[index].endPosition = -1
  }

  private mutating func remove(_ index: Int) {
    unlinkHeaps(index)
    slots[index].alarm = nil
    if slots[index].generation == UInt64.max {
      // Do not recycle a generation that cannot advance. Losing this one
      // fixed slot after 2^64 uses is preferable to ever aliasing a handle.
      slots[index].generation = 0
      slots[index].nextFree = -1
    } else {
      slots[index].generation += 1
      slots[index].nextFree = freeHead
      freeHead = index
    }
  }

  private func windowEnd(deadline: UInt64, tolerance: UInt64) -> UInt64 {
    deadline + min(tolerance, UInt64.max - deadline)
  }

  /// Register one Boot-time wake alarm for the already validated process.
  /// Tolerance is the coalescing slack after the deadline used by Timer.set;
  /// saturation only shortens an unreachable `UInt64.max` window end, never
  /// wraps it into the past. A past deadline is valid and becomes due on the
  /// first drain rather than being dropped.
  public mutating func schedule(
    process: UInt64, port: UInt64, key: UInt64, deadline: UInt64, tolerance: UInt64
  ) -> UInt64 {
    scheduleWithPeriod(
      process: process, port: port, key: key, deadline: deadline, tolerance: tolerance, period: 0)
  }

  /// Register the kernel-internal repeating wake used for connected-standby
  /// maintenance. This is deliberately separate from the one-shot
  /// Power.scheduleWake entry point: the same cancellation identity survives
  /// every period, while expirations that fall behind coalesce to the next
  /// representable period boundary rather than making a resume path unbounded.
  public mutating func schedulePeriodic(
    process: UInt64, port: UInt64, key: UInt64, deadline: UInt64, tolerance: UInt64,
    period: UInt64
  ) -> UInt64 {
    guard period != 0 else { return 0 }
    return scheduleWithPeriod(
      process: process, port: port, key: key, deadline: deadline, tolerance: tolerance,
      period: period)
  }

  private mutating func scheduleWithPeriod(
    process: UInt64, port: UInt64, key: UInt64, deadline: UInt64, tolerance: UInt64,
    period: UInt64
  ) -> UInt64 {
    guard process != 0, port != 0, freeHead >= 0 else { return 0 }
    while freeHead >= 0 {
      let slot = freeHead
      let generation = slots[slot].generation
      guard generation != 0, let id = makeID(slot: slot, generation: generation) else {
        slots[slot].generation = 0
        freeHead = slots[slot].nextFree
        slots[slot].nextFree = -1
        continue
      }
      freeHead = slots[slot].nextFree
      slots[slot].nextFree = -1
      let latest = windowEnd(deadline: deadline, tolerance: tolerance)
      slots[slot].alarm = WakeAlarm(
        id: id, process: process, port: port, key: key, deadline: deadline, latest: latest,
        period: period, tolerance: tolerance)
      insert(slot)
      return id
    }
    return 0
  }

  /// Cancel a live alarm, normally because the completion port cancellation
  /// reached the backend before the alarm became due. Stale or foreign keys
  /// are not authority and simply fail.
  public mutating func cancel(_ id: UInt64) -> Bool {
    guard let slot = liveSlot(id) else { return false }
    remove(slot)
    return true
  }

  public func alarm(id: UInt64) -> WakeAlarm? {
    guard let slot = liveSlot(id) else { return nil }
    return slots[slot].alarm
  }

  /// Remove and return the earliest due alarm, or nil when the first deadline
  /// is still in the future. Repeated calls drain simultaneous alarms in
  /// deadline order without scanning completed history. A periodic alarm is
  /// advanced to its next period and reinserted with the same identity before
  /// the due copy is returned; multiple missed periods coalesce into one wake.
  public mutating func takeDue(now: UInt64) -> WakeAlarm? {
    guard count > 0 else { return nil }
    let index = at(0, end: false)
    guard let alarm = slots[index].alarm, now >= alarm.deadline else { return nil }
    guard alarm.period != 0 else {
      remove(index)
      return alarm
    }
    let elapsed = now - alarm.deadline
    let elapsedPeriods = elapsed / alarm.period
    let (expirations, expirationOverflow) = elapsedPeriods.addingReportingOverflow(1)
    // A quotient of UInt64.max occurs only for a unit-period alarm spanning
    // the entire representable clock; there is no future boundary to rearm.
    guard !expirationOverflow else {
      remove(index)
      return alarm
    }
    let (advanced, overflow) = alarm.period.multipliedReportingOverflow(by: expirations)
    let next = overflow || alarm.deadline > UInt64.max - advanced
      ? UInt64.max
      : alarm.deadline + advanced
    // UInt64.max is the end of representable Boot time. If even saturation
    // cannot produce a future deadline, retire rather than making a bounded
    // drain loop forever on the same instant; this corner cannot occur before
    // the clock itself wraps out of representability.
    guard next > now else {
      remove(index)
      return alarm
    }
    let rearmed = WakeAlarm(
      id: alarm.id, process: alarm.process, port: alarm.port, key: alarm.key,
      deadline: next, latest: windowEnd(deadline: next, tolerance: alarm.tolerance),
      period: alarm.period, tolerance: alarm.tolerance)
    unlinkHeaps(index)
    slots[index].alarm = rearmed
    insert(index)
    return alarm
  }

  /// Drain due alarms into caller-owned fixed storage, bounded exactly by
  /// that storage. Interrupt and resume paths use this form so one overdue
  /// queue cannot make their work unbounded.
  @unsafe public mutating func takeDueBatch(
    at now: UInt64, into output: UnsafeMutableBufferPointer<WakeAlarm>
  ) -> Int {
    var written = 0
    while written < output.count, let alarm = takeDue(now: now) {
      output[written] = alarm
      written += 1
    }
    return written
  }

  /// The earliest deadline. Platform code uses this while running; it must
  /// still recheck the clock before delivery because spurious and early
  /// wake-ups are architectural realities.
  public var nextDeadline: UInt64? {
    guard count > 0 else { return nil }
    return slots[at(0, end: false)].alarm?.deadline
  }

  /// The earliest end of a coalescing window. This is the latest instant at
  /// which the platform may program the low-power wake alarm without missing
  /// every registered Power.scheduleWake wake.
  public var nextWakeLimit: UInt64? {
    guard count > 0 else { return nil }
    return slots[at(0, end: true)].alarm?.latest
  }

  /// Audit every live alarm exactly once by walking the active deadline-heap
  /// positions. The order is unspecified, cost is proportional to live alarms
  /// rather than empty capacity, and this is never on the schedule, cancel or
  /// interrupt hot path.
  public func forEachActive(_ yield: (WakeAlarm) -> Void) {
    for position in 0..<count {
      if let alarm = slots[at(position, end: false)].alarm { yield(alarm) }
    }
  }
}
