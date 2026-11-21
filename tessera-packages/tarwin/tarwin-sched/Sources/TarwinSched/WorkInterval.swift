/// One periodic work group, serialized by its kernel object lock. Members
/// are kernel thread IDs; the caller checks handle rights and job policy
/// before changing membership or declaring an interval. Times are monotonic.
public struct WorkInterval: ~Copyable {
  private let members: UnsafeMutableBufferPointer<UInt64>
  private let owner: UInt64
  public let referenceCapacity: UInt32
  private var generation: UInt64 = 0
  private var start: UInt64 = 0
  private var end: UInt64 = 0
  private var lastEnd: UInt64 = 0
  private var work: UInt64 = 0
  private var fractionalWork: UInt64 = 0
  private var estimate: UInt64?
  private var active = false
  private var count = 0

  /// Storage is initialized and exclusively owned throughout the object's
  /// lifetime. Capacity is in the same units as CpuOffer.capacity.
  public init?(
    owner: UInt64, referenceCapacity: UInt32, members: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard owner != 0, referenceCapacity != 0, !members.isEmpty else { return nil }
    self.owner = owner
    self.referenceCapacity = referenceCapacity
    self.members = members
    for i in members.indices { members[i] = 0 }
  }

  /// Members are sorted by thread ID and occupy the prefix before zeroed free
  /// storage. Join and leave are rare membership mutations and may shift the
  /// prefix; every scheduler-time lookup is binary rather than proportional
  /// to the interval's membership capacity.
  private func slot(_ id: UInt64) -> Int? {
    var low = 0
    var high = count
    while low < high {
      let middle = low + (high - low) / 2
      let value = members[middle]
      if value == id { return middle }
      if value < id { low = middle + 1 } else { high = middle }
    }
    return nil
  }

  private func insertionIndex(_ id: UInt64) -> Int {
    var low = 0
    var high = count
    while low < high {
      let middle = low + (high - low) / 2
      if members[middle] < id { low = middle + 1 } else { high = middle }
    }
    return low
  }

  /// Divide `ticks * capacity + carry` by the reference capacity without a
  /// widening division runtime. Capacity values are 32-bit topology inputs;
  /// the full product can need 96 bits even though the accumulated result is
  /// allowed to saturate at UInt64.max.
  private static func scaleWork(
    _ ticks: UInt64, capacity: UInt32, reference: UInt32, carry: UInt64
  ) -> (quotient: UInt64, remainder: UInt64) {
    let c = UInt64(capacity)
    let ref = UInt64(reference)
    var high = ticks.multipliedFullWidth(by: c).high
    var low = ticks.multipliedFullWidth(by: c).low
    let (sum, carryOverflow) = low.addingReportingOverflow(carry)
    low = sum
    if carryOverflow { high += 1 }
    if high == 0 { return (low / ref, low % ref) }

    // Base-2^32 long division. Every digit after the first is below 2^32
    // because its dividend is rem * 2^32 + limb with rem < reference. A
    // nonzero first digit means the true quotient cannot fit in UInt64; the
    // accumulator already saturates, while the remainder remains exact.
    var rem = high % ref
    let firstDigit = high / ref
    let middleDividend = (rem << 32) | (low >> 32)
    let middleDigit = middleDividend / ref
    rem = middleDividend % ref
    let lowDividend = (rem << 32) | (low & 0xffff_ffff)
    let lowDigit = lowDividend / ref
    rem = lowDividend % ref
    guard firstDigit == 0 else { return (.max, rem) }
    return ((middleDigit << 32) | lowDigit, rem)
  }

  public mutating func join(_ thread: UInt64, by caller: UInt64) -> Bool {
    guard caller == owner, thread != 0, slot(thread) == nil, count < members.count
    else { return false }
    let insertion = insertionIndex(thread)
    var index = count
    while index > insertion {
      members[index] = members[index - 1]
      index -= 1
    }
    members[insertion] = thread
    count += 1
    return true
  }

  /// Also used during thread teardown, after removing it from the CPU.
  public mutating func leave(_ thread: UInt64) -> Bool {
    guard thread != 0, let i = slot(thread) else { return false }
    var index = i
    while index + 1 < count {
      members[index] = members[index + 1]
      index += 1
    }
    members[index] = 0
    count -= 1
    return true
  }

  public mutating func begin(by caller: UInt64, start: UInt64, deadline: UInt64) -> UInt64? {
    guard caller == owner, !active, start >= lastEnd, deadline > start, generation < .max else {
      return nil
    }
    generation += 1
    self.start = start
    end = deadline
    work = 0
    fractionalWork = 0
    active = true
    return generation
  }

  /// Charge each scheduler accounting slice once to its interval at its
  /// CPU's actual capacity. A slice straddling an epoch is split by the
  /// caller. Accumulate in reference-CPU time units (rounded down); a CPU
  /// faster than the reference therefore charges proportionally more.
  public mutating func charge(
    _ thread: UInt64, epoch: UInt64, from: UInt64, to: UInt64,
    capacity: UInt32
  ) -> Bool {
    guard active, epoch == generation, thread != 0, slot(thread) != nil,
      from >= start, to >= from, capacity > 0
    else { return false }
    let ticks = to - from
    let scaled = Self.scaleWork(
      ticks, capacity: capacity, reference: referenceCapacity, carry: fractionalWork)
    fractionalWork = scaled.remainder
    let n = scaled.quotient
    let (sum, overflow) = work.addingReportingOverflow(n)
    work = overflow ? .max : sum
    lastEnd = max(lastEnd, to)
    return true
  }

  public mutating func complete(by caller: UInt64, epoch: UInt64, now: UInt64) -> Bool {
    guard active, caller == owner, epoch == generation, now >= start, now >= lastEnd else {
      return false
    }
    if let old = estimate {
      // EWMA with weight 1/4; bias upwards by at most one time unit.
      if work >= old {
        let delta = work - old
        estimate = old + delta / 4 + (delta % 4 != 0 ? 1 : 0)
      } else {
        estimate = old - (old - work) / 4
      }
    } else {
      estimate = work
    }
    active = false
    lastEnd = now
    return true
  }

  /// Whether this thread is a live member of the group. Scheduler placement
  /// composition uses this exact membership test rather than treating a zero
  /// nonmember demand as an interval-aware choice.
  public func containsMember(_ thread: UInt64) -> Bool {
    thread != 0 && slot(thread) != nil
  }

  /// Visit every live member once in storage order. The scheduler uses this
  /// under the interval object lock to propagate one consistent boost decision
  /// for the group; it is not a mutable snapshot and must not outlive the lock.
  public func forEachMember(_ body: (UInt64) -> Void) {
    for i in 0..<count { body(members[i]) }
  }

  /// Whether this active member cannot finish its estimated remaining work
  /// in the remaining window at the reference capacity. The boost remains
  /// active after the deadline until completion; stopping there would strand
  /// a frame that has already missed in a low class.
  public func boostNeeded(_ thread: UInt64, now: UInt64) -> Bool {
    guard active, thread != 0, slot(thread) != nil, now >= start,
      let estimate, estimate != 0, estimate > work
    else { return false }
    if now >= end { return true }
    return estimate - work >= end - now
  }

  /// Additional demand for this runnable member, not a deadline-class
  /// reservation. It never overrides ISA, SMT, thermal or job limits.
  public func demand(_ thread: UInt64, now: UInt64) -> UInt32 {
    guard active, thread != 0, slot(thread) != nil, now >= start else { return 0 }
    guard now < end else { return referenceCapacity }
    guard let estimate, estimate != 0 else { return 0 }
    guard estimate > work else { return referenceCapacity }
    let left = estimate - work
    let window = end - now
    guard left < window else { return referenceCapacity }
    let fraction = reservationPpb(left, window, window)
    return UInt32((fraction * UInt64(referenceCapacity) + 999_999_999) / 1_000_000_000)
  }

  /// Frequency demand for this member in parts per billion of one reference
  /// CPU, rounded upward. Frequency points and governor inputs use normalized
  /// ppb rather than the platform's reference-capacity units. The product is
  /// bounded by `UInt32.max * 1_000_000_000`, far below `UInt64.max`.
  public func frequencyDemandPpb(_ thread: UInt64, now: UInt64) -> UInt32 {
    let units = demand(thread, now: now)
    guard units != 0 else { return 0 }
    let numerator = UInt64(units) * 1_000_000_000
    let reference = UInt64(referenceCapacity)
    return UInt32(min((numerator + reference - 1) / reference, 1_000_000_000))
  }
}
