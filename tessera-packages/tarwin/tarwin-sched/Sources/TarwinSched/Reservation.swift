// Round up to parts per billion; never round a reservation down. Long
// division avoids overflowing even for nanosecond periods near UInt64.max.
public func reservationPpb(_ budget: UInt64, _ period: UInt64, _ deadline: UInt64) -> UInt64 {
  if budget == 0 || budget > deadline || deadline > period { return 0 }
  return fractionPpb(numerator: budget, denominator: period, roundingUp: true)
}

/// Largest integer parts-per-billion utilization at or below 90% of a
/// cluster's integer capacity. The exact rational boundary can itself be
/// fractional (for example 90% of 19 ppb is 17.1 ppb), so integer admission
/// accounting uses its floor. Full-width multiplication keeps the conversion
/// exact for every representable firmware capacity rather than only for the
/// section-32 CPU count.
public func deadlineAdmissionLimitPpb(_ clusterCapacityPpb: UInt64) -> UInt64 {
  let product = clusterCapacityPpb.multipliedFullWidth(by: 9)
  return divideFullWidthBySmall(
    high: product.high, low: product.low, divisor: 10).quotient
}

// clusterCapacityPpb is the normalized available CPU capacity, i.e. 1e9
// per full core. The caller holds the cluster and job accounting locks.
public func canAdmit(
  _ request: UInt64, _ clusterUsed: UInt64, _ clusterCapacityPpb: UInt64,
  jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool
) -> Bool {
  if !entitled || request == 0 || request > 1_000_000_000 { return false }
  let limit = deadlineAdmissionLimitPpb(clusterCapacityPpb)
  if clusterUsed > limit || jobUsedPpb > jobLimitPpb { return false }
  return request <= limit - clusterUsed && request <= jobLimitPpb - jobUsedPpb
}

public struct PeriodBudget {
  public internal(set) var release: UInt64
  public internal(set) var remaining: UInt64
  public let period: UInt64
  public let capacity: UInt64

  // Move the release anchor by complete periods, never by dispatch time.
  public mutating func replenish(_ now: UInt64) {
    if period == 0 || now < release { return }
    let elapsed = now - release
    if elapsed >= period {
      release = now - elapsed % period
      remaining = capacity
    }
  }

  // Accounting is against the scheduling context, including a donated one.
  // Split an interval at the next release before charging it here.
  public mutating func charge(_ runtime: UInt64) {
    if runtime >= remaining { remaining = 0 } else { remaining -= runtime }
  }

  public init(release: UInt64, remaining: UInt64, period: UInt64, capacity: UInt64) {
    self.release = release
    self.remaining = remaining
    self.period = period
    self.capacity = capacity
  }
}

public struct DeadlineClusterSlot {
  fileprivate var cluster: UInt32 = .max
  fileprivate var capacityPpb: UInt64 = 0
  fileprivate var usedPpb: UInt64 = 0

  public init() {}
}

/// Cluster-wide deadline admission accounting required by section 12.3: the
/// total utilization of admitted deadline threads on a CPU cluster stays at
/// or below 90% of the cluster's normalized capacity. One slot per cluster;
/// cluster identity .max is the empty sentinel, so no real cluster may use
/// it. Every failure leaves the ledger unchanged.
public struct DeadlineClusterLedger: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<DeadlineClusterSlot>
  private var count = 0

  @unsafe public init(storage: UnsafeMutableBufferPointer<DeadlineClusterSlot>) {
    slots = storage
    for i in slots.indices { slots[i] = DeadlineClusterSlot() }
  }

  /// Live cluster records are a sorted prefix. Lookup is logarithmic in the
  /// cluster count; insertion is the only shifting operation and happens only
  /// while the platform enumerates clusters, never in admission, release or
  /// migration.
  private func insertionIndex(of cluster: UInt32) -> (index: Int, found: Bool) {
    var low = 0
    var high = count
    while low < high {
      let middle = low + (high - low) / 2
      if slots[middle].cluster == cluster { return (middle, true) }
      if slots[middle].cluster < cluster { low = middle + 1 } else { high = middle }
    }
    return (low, false)
  }

  private func index(of cluster: UInt32) -> Int? {
    guard cluster != .max else { return nil }
    let location = insertionIndex(of: cluster)
    return location.found ? location.index : nil
  }

  public func capacityPpb(of cluster: UInt32) -> UInt64? {
    guard let i = index(of: cluster) else { return nil }
    return slots[i].capacityPpb
  }

  public func usedPpb(of cluster: UInt32) -> UInt64? {
    guard let i = index(of: cluster) else { return nil }
    return slots[i].usedPpb
  }

  /// Cluster capacity is normalized available capacity, 1e9 per full core,
  /// and is fixed while the ledger lives. Zero capacity admits nothing, so
  /// it is rejected rather than carried as a dead slot.
  public mutating func addCluster(_ cluster: UInt32, capacityPpb: UInt64) -> Bool {
    guard cluster != .max, capacityPpb != 0, count < slots.count else { return false }
    let location = insertionIndex(of: cluster)
    guard !location.found else { return false }
    var index = count
    while index > location.index {
      slots[index] = slots[index - 1]
      index -= 1
    }
    slots[location.index].cluster = cluster
    slots[location.index].capacityPpb = capacityPpb
    slots[location.index].usedPpb = 0
    count += 1
    return true
  }

  /// Admit one thread's reservation. `request` is reservationPpb(budget,
  /// period, deadline); the job inputs are the job's current total and its
  /// tightest inherited cap. Success charges the cluster exactly once.
  @discardableResult
  public mutating func admit(
    _ request: UInt64, into cluster: UInt32,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool
  ) -> Bool {
    guard let i = index(of: cluster) else { return false }
    guard canAdmit(
      request, slots[i].usedPpb, slots[i].capacityPpb,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
    else { return false }
    slots[i].usedPpb += request
    return true
  }

  /// Whether release would succeed, without changing anything. Teardown
  /// composition preflights this so queue state and ledger state cannot be
  /// half-separated under the scheduler composition lock.
  public func canRelease(_ request: UInt64, from cluster: UInt32) -> Bool {
    guard request != 0, let i = index(of: cluster) else { return false }
    return slots[i].usedPpb >= request
  }

  /// Exact release of a previously admitted reservation. Releasing more than
  /// the cluster holds fails closed without a partial decrement.
  @discardableResult
  public mutating func release(_ request: UInt64, from cluster: UInt32) -> Bool {
    guard canRelease(request, from: cluster), let i = index(of: cluster) else { return false }
    slots[i].usedPpb -= request
    return true
  }

  /// Whether replacement would succeed after subtracting the old reservation.
  /// `jobUsedPpb` excludes the reservation being replaced, matching run-queue
  /// reclassification.
  public func canReplace(
    _ old: UInt64, with request: UInt64, in cluster: UInt32,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool
  ) -> Bool {
    guard let i = index(of: cluster), slots[i].usedPpb >= old else { return false }
    let netUsed = slots[i].usedPpb - old
    return canAdmit(
      request, netUsed, slots[i].capacityPpb,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
  }

  /// Replace one admitted reservation atomically in cluster accounting. The
  /// job inputs exclude the old reservation; migration inside one cluster is
  /// not a replacement and uses move instead.
  @discardableResult
  public mutating func replace(
    _ old: UInt64, with request: UInt64, in cluster: UInt32,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool
  ) -> Bool {
    guard canReplace(
      old, with: request, in: cluster,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled),
      let i = index(of: cluster)
    else { return false }
    slots[i].usedPpb = slots[i].usedPpb - old + request
    return true
  }

  /// Whether move would succeed, without changing anything. Migration
  /// composition preflights this before disturbing the source run queue;
  /// under the composition lock the later move then cannot fail.
  public func canMove(_ request: UInt64, from source: UInt32, to destination: UInt32) -> Bool {
    guard request != 0, let s = index(of: source), slots[s].usedPpb >= request
    else { return false }
    if source == destination { return true }
    guard let d = index(of: destination) else { return false }
    let limit = deadlineAdmissionLimitPpb(slots[d].capacityPpb)
    return slots[d].usedPpb <= limit && request <= limit - slots[d].usedPpb
  }

  /// Move one admitted reservation between clusters for run-queue migration.
  /// The job cap is not rechecked: the job's total reservation does not
  /// change when a thread migrates, and rechecking would double-count the
  /// moving reservation itself. The destination cluster capacity check runs
  /// before the source debit; failure changes nothing. Moving within one
  /// cluster is admission-neutral and only validates the reservation.
  @discardableResult
  public mutating func move(_ request: UInt64, from source: UInt32, to destination: UInt32) -> Bool {
    guard canMove(request, from: source, to: destination) else { return false }
    if source == destination { return true }
    guard let s = index(of: source), let d = index(of: destination) else { return false }
    slots[s].usedPpb -= request
    slots[d].usedPpb += request
    return true
  }
}
