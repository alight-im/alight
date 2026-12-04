import TarwinSched

/// The static placement identity of one CPU for energy placement classes.
/// Two CPUs are interchangeable for energy-aware selection exactly when every
/// property an evaluation reads is equal: the hard feature and isolation
/// rules, the efficiency-core rules of section 12.6, the static capacity and
/// energy evidence, the frequency cluster whose thermal ceiling applies, and
/// the normalized state table the exact evaluation would read. A class's
/// members share one evaluation, so a wake evaluates one representative per
/// class rather than every CPU in the machine.
public struct EnergyPlacementClassKey: Equatable, Sendable {
  public let features: UInt64
  public let capacity: UInt32
  public let energy: UInt32
  public let efficiency: Bool
  public let isolatedSiblings: Bool
  public let cluster: UInt32
  public let stateOffset: UInt32
  public let stateCount: UInt32

  @_semantics("tarwin.context.any")
  public init(
    features: UInt64, capacity: UInt32, energy: UInt32, efficiency: Bool,
    isolatedSiblings: Bool, cluster: UInt32, stateOffset: UInt32, stateCount: UInt32
  ) {
    self.features = features
    self.capacity = capacity
    self.energy = energy
    self.efficiency = efficiency
    self.isolatedSiblings = isolatedSiblings
    self.cluster = cluster
    self.stateOffset = stateOffset
    self.stateCount = stateCount
  }
}

public enum EnergyPlacementClassBuild: Equatable, Sendable {
  case built(classCount: Int)
  case malformedStorage
  case tooManyCPUs
}

// Invariant: `range` is only compared with `stateCount`; no storage is read.
@_semantics("tarwin.context.any")
private func validPlacementStateRange(
  _ rangeOffset: UInt32, _ rangeCount: UInt32, stateCount: Int
) -> Bool {
  rangeOffset <= UInt32(stateCount) && rangeCount <= UInt32(stateCount)
    && UInt64(rangeOffset) + UInt64(rangeCount) <= UInt64(stateCount)
}

/// Whether two keys describe the same placement evaluation when their state
/// tables are compared by content. Everything the evaluation reads except the
/// table itself must be equal. Empty tables carry no content, so their offsets
/// are not meaningful; non-empty tables are exact record-by-record equality.
/// The storage offset is deliberately absent: two copies of one firmware table
/// are one placement class even when the flattened input keeps them at two
/// positions.
// Invariant: Both non-empty ranges are checked against `states` before any
// element is read; indexes come from those checked ranges.
@_semantics("tarwin.context.any")
private func samePlacementClassContent(
  _ a: EnergyPlacementClassKey, _ b: EnergyPlacementClassKey,
  states: UnsafeBufferPointer<CPUPerformanceState>
) -> Bool {
  guard a.features == b.features, a.capacity == b.capacity, a.energy == b.energy,
    a.efficiency == b.efficiency, a.isolatedSiblings == b.isolatedSiblings,
    a.cluster == b.cluster, a.stateCount == b.stateCount
  else { return false }
  if a.stateCount == 0 { return true }
  guard validPlacementStateRange(a.stateOffset, a.stateCount, stateCount: states.count),
    validPlacementStateRange(b.stateOffset, b.stateCount, stateCount: states.count)
  else { return false }
  for index in 0..<Int(a.stateCount) {
    if unsafe states[Int(a.stateOffset) + index] != states[Int(b.stateOffset) + index] {
      return false
    }
  }
  return true
}

/// Group a machine's CPUs into energy placement classes at boot. `keys` is
/// in CPU order; `classOfCPU` receives each CPU's compact class identifier;
/// `members` receives the CPU indexes grouped by class; `memberOffsets` and
/// `memberCounts` receive one (offset, count) pair per class delimiting its
/// members in `members`; `representativeOfClass` receives the first member
/// of each class. Classes are numbered in first-appearance order and member
/// lists preserve CPU order, so tie-breaking inside a class is stable.
///
/// Classification costs one representative comparison per (CPU, class) pair:
/// boot-time work bounded by the CPU count times the class count, which on
/// real hardware is a handful of classes however large the machine.
// Invariant: Every output buffer is written only at indexes first checked
// against its count. `members` positions come from the per-class cursors,
// each bounded by the class's counted size before the write pass.
@_semantics("tarwin.context.any")
public func buildEnergyPlacementClasses(
  keys: UnsafeBufferPointer<EnergyPlacementClassKey>,
  classOfCPU: UnsafeMutableBufferPointer<UInt16>,
  members: UnsafeMutableBufferPointer<UInt16>,
  memberOffsets: UnsafeMutableBufferPointer<UInt32>,
  memberCounts: UnsafeMutableBufferPointer<UInt32>,
  representativeOfClass: UnsafeMutableBufferPointer<UInt16>
) -> EnergyPlacementClassBuild {
  let cpuCount = keys.count
  guard cpuCount <= 4_096 else { return .tooManyCPUs }
  guard cpuCount != 0, classOfCPU.count >= cpuCount,
    members.count >= cpuCount, memberOffsets.count >= cpuCount,
    memberCounts.count >= cpuCount, representativeOfClass.count >= cpuCount
  else { return .malformedStorage }

  // One pass: assign compact class identifiers in first-appearance order.
  // representativeOfClass is scratch here, recording the first CPU of each
  // class as it appears so each comparison is one key equality.
  var classCount = 0
  for cpu in keys.indices {
    let key = unsafe keys[cpu]
    var found: Int?
    var classIndex = 0
    while classIndex < classCount {
      let representative = unsafe Int(representativeOfClass[classIndex])
      if representative >= 0, representative < cpuCount,
        unsafe keys[representative] == key
      {
        found = classIndex
        break
      }
      classIndex += 1
    }
    if let found {
      unsafe classOfCPU[cpu] = UInt16(found)
    } else {
      unsafe classOfCPU[cpu] = UInt16(classCount)
      unsafe representativeOfClass[classCount] = UInt16(cpu)
      classCount += 1
    }
  }

  // Count members per class and lay their ranges out in first-appearance
  // order.
  for c in 0..<classCount {
    unsafe memberCounts[c] = 0
    unsafe memberOffsets[c] = 0
  }
  for cpu in keys.indices {
    let c = unsafe Int(classOfCPU[cpu])
    unsafe memberCounts[c] += 1
  }
  var offset = UInt32(0)
  for c in 0..<classCount {
    unsafe memberOffsets[c] = offset
    offset += unsafe memberCounts[c]
  }
  // Fill members in CPU order per class. memberCounts is reused as each
  // class's write cursor and ends holding the class sizes again.
  for c in 0..<classCount { unsafe memberCounts[c] = 0 }
  for cpu in keys.indices {
    let c = unsafe Int(classOfCPU[cpu])
    let position = unsafe Int(memberOffsets[c]) + Int(memberCounts[c])
    guard position < members.count else { return .malformedStorage }
    unsafe members[position] = UInt16(cpu)
    unsafe memberCounts[c] += 1
  }
  return .built(classCount: classCount)
}

/// Group CPUs into placement classes while treating copied firmware tables as
/// one table. The outputs and their ordering are exactly those of
/// `buildEnergyPlacementClasses`; only the class equality rule changes. Use
/// this form for the tables produced by a coordination build: identical CPUs
/// often receive identical `_PSS`/operating-point records at different
/// flattened offsets, and placement must not turn that storage accident into
/// one class per CPU.
///
/// Classification remains representative-based: a CPU is compared with one
/// representative per existing class, never with every preceding CPU, so a
/// machine with a handful of distinct processor types pays a handful of exact
/// table comparisons per CPU at boot. Equality itself is exact
/// record-by-record equality; no hash or size-only shortcut decides it.
// Invariant: Every output buffer is written only at indexes first checked
// against its count. State-table reads are confined to
// `samePlacementClassContent` after its two range checks. `members` positions
// come from the per-class cursors, each bounded by the class's counted size
// before the write pass.
@_semantics("tarwin.context.any")
public func buildEnergyPlacementClassesComparingStates(
  keys: UnsafeBufferPointer<EnergyPlacementClassKey>,
  states: UnsafeBufferPointer<CPUPerformanceState>,
  classOfCPU: UnsafeMutableBufferPointer<UInt16>,
  members: UnsafeMutableBufferPointer<UInt16>,
  memberOffsets: UnsafeMutableBufferPointer<UInt32>,
  memberCounts: UnsafeMutableBufferPointer<UInt32>,
  representativeOfClass: UnsafeMutableBufferPointer<UInt16>
) -> EnergyPlacementClassBuild {
  let cpuCount = keys.count
  guard cpuCount <= 4_096 else { return .tooManyCPUs }
  guard cpuCount != 0, classOfCPU.count >= cpuCount,
    members.count >= cpuCount, memberOffsets.count >= cpuCount,
    memberCounts.count >= cpuCount, representativeOfClass.count >= cpuCount
  else { return .malformedStorage }

  var classCount = 0
  for cpu in keys.indices {
    let key = unsafe keys[cpu]
    guard validPlacementStateRange(key.stateOffset, key.stateCount, stateCount: states.count)
    else { return .malformedStorage }
    var found: Int?
    var classIndex = 0
    while classIndex < classCount {
      let representative = unsafe Int(representativeOfClass[classIndex])
      if representative >= 0, representative < cpuCount,
        unsafe samePlacementClassContent(keys[representative], key, states: states)
      {
        found = classIndex
        break
      }
      classIndex += 1
    }
    if let found {
      unsafe classOfCPU[cpu] = UInt16(found)
    } else {
      unsafe classOfCPU[cpu] = UInt16(classCount)
      unsafe representativeOfClass[classCount] = UInt16(cpu)
      classCount += 1
    }
  }

  for c in 0..<classCount {
    unsafe memberCounts[c] = 0
    unsafe memberOffsets[c] = 0
  }
  for cpu in keys.indices {
    let c = unsafe Int(classOfCPU[cpu])
    unsafe memberCounts[c] += 1
  }
  var offset = UInt32(0)
  for c in 0..<classCount {
    unsafe memberOffsets[c] = offset
    offset += unsafe memberCounts[c]
  }
  for c in 0..<classCount { unsafe memberCounts[c] = 0 }
  for cpu in keys.indices {
    let c = unsafe Int(classOfCPU[cpu])
    let position = unsafe Int(memberOffsets[c]) + Int(memberCounts[c])
    guard position < members.count else { return .malformedStorage }
    unsafe members[position] = UInt16(cpu)
    unsafe memberCounts[c] += 1
  }
  return .built(classCount: classCount)
}

/// The class-level result of energy-aware selection: which class a wake
/// should draw from and the operating evaluation every member of the class
/// shares. Dynamic per-CPU state (online, load, idle, sibling job) is not
/// part of the class evaluation; the member pick applies it afterwards.
public enum EnergyClassSelection: Equatable, Sendable {
  case selected(class: Int, choice: EnergyOperatingChoice)
  case noEligibleClass
  case invalidConfiguration
}

/// Choose the best energy placement class for one wake. Only the
/// representatives are evaluated: because every member of a class shares the
/// class's static evaluation, the cost of the energy ranking is proportional
/// to the number of distinct classes in the machine, not to its CPUs. Only
/// static filters are class decisions: an ISA feature miss or the Background
/// efficiency-core confinement rules out every member of a class. Dynamic
/// properties that vary inside a class (online, idle, sibling occupation)
/// are deliberately not filtered here: a class remains a candidate even when
/// its representative happens to be busy or offline, because another member
/// may be free. `selectEnergyClassMember` applies the full dynamic rule.
// Invariant: Class indexes come from `representatives.indices`; each state
// range is validated by `evaluateEnergyPlacementCPU` before use.
@_semantics("tarwin.context.any")
public func selectEnergyPlacementClass(
  representatives: UnsafeBufferPointer<EnergyPlacementCPU>,
  states: UnsafeBufferPointer<CPUPerformanceState>,
  requiredFeatures: UInt64, qos: UInt8, demandPpb: UInt32,
  haveEfficiencyCores: Bool
) -> EnergyClassSelection {
  guard demandPpb <= 1_000_000_000,
    (SchedClass.background...SchedClass.deadline).contains(qos)
  else { return .invalidConfiguration }
  var best: Int?
  var bestRank: EnergyPlacementRank?
  for index in representatives.indices {
    let candidate = unsafe representatives[index]
    guard (candidate.offer.features & requiredFeatures) == requiredFeatures else { continue }
    if haveEfficiencyCores, !candidate.offer.efficiency, qos == SchedClass.background {
      continue
    }
    guard let choice = unsafe evaluateEnergyPlacementCPU(
      candidate, states: states, demandPpb: demandPpb)
    else { continue }
    let rank = EnergyPlacementRank(
      choice: choice,
      preferred: qos == SchedClass.utility && candidate.offer.efficiency,
      staticEnergy: candidate.offer.energy, load: 0)
    if best != nil, let old = bestRank {
      if rank.before(old) { best = index; bestRank = rank }
    } else {
      best = index
      bestRank = rank
    }
  }
  if let best, let choice = bestRank?.choice {
    return .selected(class: best, choice: choice)
  }
  return .noEligibleClass
}

/// Pick the least-loaded eligible member of one placement class for one
/// wake. This is the dynamic half of energy-aware placement: the class
/// supplied the static ranking, and this scan applies every per-CPU rule of
/// section 12.6 — online, ISA features re-checked against the member's own
/// publication, isolation siblings, the Background confinement and the
/// Utility idle-plus-thermal-headroom rule — exactly as `cpuEligible`
/// defines them. Its cost is proportional to the class's size, never to the
/// machine's other CPUs, and the composition bounds it further by consulting
/// the placement board's publication before scanning. The result is the CPU
/// index in the machine, not the position in `memberCPUs`.
// Invariant: Member CPU indexes come from `memberCPUs`, which the boot-time
// classification wrote from valid CPU indexes; each is still checked against
// `offers` before the offer is read.
@_semantics("tarwin.context.any")
public func selectEnergyClassMember(
  memberCPUs: UnsafeBufferPointer<UInt16>,
  offers: UnsafeBufferPointer<CpuOffer>,
  requiredFeatures: UInt64, job: UInt64, qos: UInt8, demandPpb: UInt32,
  haveEfficiencyCores: Bool
) -> Int? {
  guard job != 0, demandPpb <= 1_000_000_000,
    (SchedClass.background...SchedClass.deadline).contains(qos)
  else { return nil }
  var best: Int?
  for index in memberCPUs.indices {
    let cpu = unsafe Int(memberCPUs[index])
    guard cpu >= 0, cpu < offers.count else { continue }
    let offer = unsafe offers[cpu]
    // Demand is a class-level property: the exact operating-state evaluation
    // already decided whether this class meets it, and every member shares
    // that evaluation. Passing it again here would reject the whole class in
    // the over-demand fallback even though section 12.6 requires the greatest
    // available capacity rather than no CPU at all.
    guard cpuEligible(offer, requiredFeatures, job, qos, 0, haveEfficiencyCores)
    else { continue }
    if let oldIndex = best {
      let old = unsafe offers[oldIndex]
      if offer.load < old.load || (offer.load == old.load && cpu < oldIndex) {
        best = cpu
      }
    } else {
      best = cpu
    }
  }
  return best
}
