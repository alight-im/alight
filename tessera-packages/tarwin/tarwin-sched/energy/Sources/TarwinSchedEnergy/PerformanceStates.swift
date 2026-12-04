import TarwinSched

/// Half-open range of one CPU's states inside flattened caller-pinned state
/// storage. Ranges are the boot-time representation of the variable-length
/// ACPI `_PSS` or device-tree operating-point table of each CPU.
public struct PerformanceStateRange: Equatable, Sendable {
  public let offset: UInt32
  public let count: UInt32

  @_semantics("tarwin.context.any")
  public init(offset: UInt32, count: UInt32) {
    self.offset = offset
    self.count = count
  }
}

/// Boot input for one logical CPU. CPU order is the kernel's CPU order. The
/// cluster is the frequency domain whose members must run at one coordinated
/// frequency; it is normalized compactly exactly as tarwin-sched requires.
public struct PerformanceCPUInput: Equatable, Sendable {
  public let cluster: UInt32
  public let states: PerformanceStateRange

  @_semantics("tarwin.context.any")
  public init(cluster: UInt32, states: PerformanceStateRange) {
    self.cluster = cluster
    self.states = states
  }
}

/// One firmware performance state normalized for placement and frequency
/// coordination. `performance` remains in the per-CPU unit of its firmware
/// table and is meaningful only by ratio inside that table. The two capacity
/// values are exact floors: domain capacity is a fraction of this CPU's
/// maximum performance, while machine capacity is invariant work as a fraction
/// of the fastest CPU in the machine. Energy cost is microwatts sustained per
/// machine-reference CPU of throughput, rounded upward.
public struct CPUPerformanceState: Equatable, Sendable {
  public let performance: UInt32
  public let frequencyHz: UInt64
  public let domainCapacityPpb: UInt32
  public let machineCapacityPpb: UInt32
  public let energyMicrowattsPerReferenceCPU: UInt32
  public let powerMicrowatts: UInt32

  @_semantics("tarwin.context.any")
  public init(
    performance: UInt32, frequencyHz: UInt64, domainCapacityPpb: UInt32,
    machineCapacityPpb: UInt32, energyMicrowattsPerReferenceCPU: UInt32,
    powerMicrowatts: UInt32
  ) {
    self.performance = performance
    self.frequencyHz = frequencyHz
    self.domainCapacityPpb = domainCapacityPpb
    self.machineCapacityPpb = machineCapacityPpb
    self.energyMicrowattsPerReferenceCPU = energyMicrowattsPerReferenceCPU
    self.powerMicrowatts = powerMicrowatts
  }
}

/// The coordinated frequency table of one cluster. `pointOffset` and
/// `pointCount` delimit the cluster's ascending-frequency `FrequencyPoint`s
/// in flattened output storage. `maximumMachineCapacityPpb` is the sum of the
/// member CPUs' machine-reference capacities at the strongest coordinated
/// state; it is metadata for exact utilization weighting, while each output
/// point's capacity is normalized to this cluster maximum.
public struct ClusterFrequencyDomain: Equatable, Sendable {
  public var cluster: UInt32 = 0
  public var cpuCount: UInt16 = 0
  public var pointOffset: UInt32 = 0
  public var pointCount: UInt32 = 0
  public var maximumFrequencyHz: UInt64 = 0
  public var maximumMachineCapacityPpb: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}
}

public enum PerformanceCoordinationFailure: Equatable, Sendable {
  case malformedStorage
  case tooManyCPUs
  case invalidCapacityModel
  case invalidStateRange(cpu: Int)
  case invalidStateModel(cpu: Int)
  case noncompactCluster(cpu: Int, cluster: UInt32)
  case emptyCluster(cluster: UInt32)
  case noCommonFrequency(cluster: UInt32)
  case unrepresentableClusterModel(cluster: UInt32)
  case outputStorageTooSmall
}

public enum PerformanceCoordinationBuild: Equatable, Sendable {
  case built(clusterCount: Int, normalizedStateCount: Int, frequencyPointCount: Int)
  case refused(PerformanceCoordinationFailure)
}

private struct Wide128: Equatable {
  var high: UInt64
  var low: UInt64
}

@_semantics("tarwin.context.any")
private func compareWide128(_ a: Wide128, _ b: Wide128) -> Int {
  if a.high != b.high { return a.high < b.high ? -1 : 1 }
  if a.low != b.low { return a.low < b.low ? -1 : 1 }
  return 0
}

/// Multiply a positive 64-bit value by a 32-bit factor. The exact product is
/// at most 96 bits and is returned in the low halves of two UInt64 limbs; the
/// base-2^32 recurrence never invokes a widening compiler-runtime helper.
@_semantics("tarwin.context.any")
private func multiply64By32To128(_ value: UInt64, _ factor: UInt32) -> Wide128 {
  let factor64 = UInt64(factor)
  var carry = UInt64(0)
  var lowLimbs = UInt64(0)
  var shift = UInt64(0)
  var remaining = value
  for _ in 0..<2 {
    let limb = remaining & 0xffff_ffff
    remaining >>= 32
    let product = limb * factor64 + carry
    lowLimbs |= (product & 0xffff_ffff) << shift
    shift += 32
    carry = product >> 32
  }
  return Wide128(high: carry, low: lowLimbs)
}

/// Exact floor of `numerator * 1e9 / denominator` for a fraction known to be
/// at most one. Thirty multiply-and-compare steps replace a 128-bit division,
/// which freestanding kernel images do not have.
@_semantics("tarwin.context.any")
private func ratioPpbFloor(numerator: UInt64, denominator: UInt64) -> UInt32? {
  guard numerator != 0, denominator != 0, numerator <= denominator else { return nil }
  let scaled = multiply64By32To128(numerator, 1_000_000_000)
  var quotient = UInt64(0)
  var bit = UInt64(1) << 29
  while bit != 0 {
    let candidate = quotient | bit
    let product = multiply64By32To128(denominator, UInt32(candidate))
    if compareWide128(product, scaled) <= 0 { quotient = candidate }
    bit >>= 1
  }
  return UInt32(quotient)
}

/// Exact ceiling of `numerator * scale / denominator` when representable in
/// UInt32. All inputs are firmware measurements; rejecting an unrepresentable
/// cost is safer than saturating it into an energy-optimal-looking value.
@_semantics("tarwin.context.any")
private func scaledRatioCeilingUInt32(
  numerator: UInt64, denominator: UInt64, scale: UInt32
) -> UInt32? {
  guard numerator != 0, denominator != 0, scale != 0 else { return nil }
  let scaled = multiply64By32To128(numerator, scale)
  var quotient = UInt64(0)
  var bit = UInt64(1) << 31
  while bit != 0 {
    let candidate = quotient | bit
    let product = multiply64By32To128(denominator, UInt32(candidate))
    if compareWide128(product, scaled) <= 0 { quotient = candidate }
    bit >>= 1
  }
  let exactProduct = multiply64By32To128(denominator, UInt32(quotient))
  if compareWide128(exactProduct, scaled) == 0 { return UInt32(quotient) }
  guard quotient < UInt64(UInt32.max) else { return nil }
  return UInt32(quotient + 1)
}

@_semantics("tarwin.context.any")
private func validRange(_ range: PerformanceStateRange, count: Int) -> Bool {
  guard range.offset <= UInt32(count), range.count <= UInt32(count) else { return false }
  return UInt64(range.offset) + UInt64(range.count) <= UInt64(count)
}

/// Convert one firmware state exactly as tarwin-sched's firmware-model
/// conversion does, while retaining the machine-reference capacity needed for
/// cluster coordination. Products of two 32-bit inputs fit UInt64; a quotient
/// of zero is unrepresentable because placement would treat the state as free
/// or as no capacity.
@_semantics("tarwin.context.any")
private func normalizedPerformanceState(
  _ state: CPUFirmwarePowerState, cpuCapacityPpb: UInt32, maximumPerformance: UInt32
) -> CPUPerformanceState? {
  guard cpuCapacityPpb != 0, maximumPerformance != 0,
    state.performance <= maximumPerformance
  else { return nil }
  let performance = UInt64(state.performance)
  let maximum = UInt64(maximumPerformance)
  let domainCapacity = performance * 1_000_000_000 / maximum
  let machineCapacity = UInt64(cpuCapacityPpb) * performance / maximum
  guard domainCapacity != 0, domainCapacity <= 1_000_000_000,
    machineCapacity != 0, machineCapacity <= 1_000_000_000
  else { return nil }
  let numerator = UInt64(state.powerMicrowatts) * 1_000_000_000
  let energy = numerator / machineCapacity + (numerator % machineCapacity == 0 ? 0 : 1)
  guard energy <= UInt64(UInt32.max) else { return nil }
  return CPUPerformanceState(
    performance: state.performance, frequencyHz: state.frequencyHz,
    domainCapacityPpb: UInt32(domainCapacity), machineCapacityPpb: UInt32(machineCapacity),
    energyMicrowattsPerReferenceCPU: UInt32(energy), powerMicrowatts: state.powerMicrowatts)
}

private enum PerformanceSortKey {
  case frequency
  case performance
}

// Invariant: `offset` and `end` are valid positions in `states`; the closure
// below reads and writes only indexes in that range.
@_semantics("tarwin.context.any")
private func sortPerformanceStates(
  _ states: UnsafeMutableBufferPointer<CPUPerformanceState>,
  offset: Int, count: Int, key: PerformanceSortKey
) {
  @_semantics("tarwin.context.any")
  func value(_ state: CPUPerformanceState) -> UInt64 {
    switch key {
    case .frequency: state.frequencyHz
    case .performance: UInt64(state.performance)
    }
  }
  // Invariant: `root` and `child` are below `end`; both are heap positions
  // derived from indexes bounded by that count and are checked before use.
  @_semantics("tarwin.context.any")
  func siftDown(rootStart: Int, end: Int) {
    var root = rootStart
    while true {
      var child = root * 2 + 1
      if child >= end { return }
      var swap = root
      if unsafe value(states[offset + swap]) < value(states[offset + child]) { swap = child }
      child += 1
      if child < end, unsafe value(states[offset + swap]) < value(states[offset + child]) {
        swap = child
      }
      if swap == root { return }
      unsafe states.swapAt(offset + root, offset + swap)
      root = swap
    }
  }
  guard count > 1 else { return }
  var start = count / 2
  while start != 0 {
    start -= 1
    siftDown(rootStart: start, end: count)
  }
  var end = count
  while end > 1 {
    end -= 1
    unsafe states.swapAt(offset, offset + end)
    siftDown(rootStart: 0, end: end)
  }
}

/// Binary-search one ascending-frequency normalized state table. The tables
/// are sorted once at boot so frequency coordination does not scan a CPU's
/// table once for every state of another CPU.
// Invariant: `range` was checked against `states` by the caller, so midpoint
// arithmetic stays inside the range and every read uses the buffer's storage.
@_semantics("tarwin.context.any")
private func performanceStateIndex(
  in states: UnsafeBufferPointer<CPUPerformanceState>, range: PerformanceStateRange,
  frequencyHz: UInt64
) -> Int? {
  var low = Int(range.offset)
  var high = Int(range.offset + range.count)
  while low < high {
    let middle = low + (high - low) / 2
    let frequency = unsafe states[middle].frequencyHz
    if frequency == frequencyHz { return middle }
    if frequency < frequencyHz { low = middle + 1 } else { high = middle }
  }
  return nil
}

/// Build the scheduler's machine-wide capacity and energy model and coordinate
/// each frequency cluster's performance states (Tarwin section 12.6 rule 1 and
/// section 12.7 rule 1).
///
/// The input state tables are flattened in CPU order through each
/// `PerformanceCPUInput.states` range. `normalizedStates` receives the same
/// ranges, sorted ascending by frequency. This conversion is boot-time work:
/// malformed or contradictory firmware fails the whole model rather than
/// letting placement use a partial energy table. Capacity normalization is
/// delegated unchanged to tarwin-sched; energy costs are exact integer
/// ratios, rounded upward where they cannot be represented exactly.
///
/// A frequency domain may contain CPUs whose firmware tables differ. The
/// coordinated table is the exact intersection of their frequencies because
/// the hardware contract applies one frequency to the cluster. At a common
/// frequency the cluster energy cost is the capacity-weighted exact ratio of
/// the member powers, and the point capacity is the aggregate machine work at
/// that state as a fraction of the strongest aggregate coordinated state. If
/// no frequency is common the cluster cannot be controlled truthfully and the
/// model is refused.
///
/// `clusterHeads` and `nextCPU` are caller-pinned chain storage. They are
/// scratch while the build runs; after a successful build they are also the
/// machine's compact cluster membership chains (`clusterHeads[c]` the first
/// CPU of cluster `c`, `nextCPU` the next member or `UInt16.max`) for as long
/// as the caller keeps them pinned. Capacity-weighted frequency passes use
/// those chains so their cost is proportional to the cluster they serve.
/// `clusterPoints` need only be as long as the flattened input states: the
/// first CPU of every cluster contributes the upper bound of that cluster's
/// intersection and first CPUs are disjoint.
// Invariant: Every flattened range is checked against its buffer before it is
// used. CPU indexes used through `nextCPU` and `clusterHeads` come from the
// input CPU count or validated compact cluster identifiers. Output writes are
// bounded by the range checks performed before conversion.
@_semantics("tarwin.context.any")
public func buildPerformanceStateCoordination(
  cpus: UnsafeBufferPointer<PerformanceCPUInput>,
  capacities: UnsafeBufferPointer<CPUFirmwareCapacity>,
  firmwareStates: UnsafeBufferPointer<CPUFirmwarePowerState>,
  normalizedStates: UnsafeMutableBufferPointer<CPUPerformanceState>,
  clusterPoints: UnsafeMutableBufferPointer<FrequencyPoint>,
  capacityModels: UnsafeMutableBufferPointer<CPUCapacityModel>,
  staticEnergyModels: UnsafeMutableBufferPointer<CPUStaticEnergyModel>,
  clusterDomains: UnsafeMutableBufferPointer<ClusterFrequencyDomain>,
  clusterHeads: UnsafeMutableBufferPointer<UInt16>,
  nextCPU: UnsafeMutableBufferPointer<UInt16>
) -> PerformanceCoordinationBuild {
  let cpuCount = cpus.count
  guard cpuCount != 0, cpuCount <= 4_096, capacities.count == cpuCount,
    capacityModels.count >= cpuCount, staticEnergyModels.count >= cpuCount,
    nextCPU.count >= cpuCount, normalizedStates.count >= firmwareStates.count,
    clusterPoints.count >= firmwareStates.count
  else { return .refused(.malformedStorage) }
  if cpuCount > 4_096 { return .refused(.tooManyCPUs) }

  var clusterCount = 0
  var highestCluster = 0
  var seen = InlineArray<64, UInt64>(repeating: 0)
  for i in cpus.indices {
    let input = unsafe cpus[i]
    guard input.cluster < UInt32(cpuCount) else {
      return .refused(.noncompactCluster(cpu: i, cluster: input.cluster))
    }
    guard validRange(input.states, count: firmwareStates.count), input.states.count != 0 else {
      return .refused(.invalidStateRange(cpu: i))
    }
    let word = Int(input.cluster) / 64
    let bit = UInt64(1) << UInt64(Int(input.cluster) % 64)
    if seen[word] & bit == 0 {
      seen[word] |= bit
      clusterCount += 1
      highestCluster = max(highestCluster, Int(input.cluster))
    }
  }
  guard clusterCount == highestCluster + 1, clusterDomains.count >= clusterCount,
    clusterHeads.count >= clusterCount
  else { return .refused(.outputStorageTooSmall) }

  // Validate every state table before publishing any output. The normalized
  // records are computed twice: once here as a proof and once after capacity
  // normalization has succeeded, when their exact values are stored.
  for i in cpus.indices {
    let input = unsafe cpus[i]
    let start = Int(input.states.offset)
    let end = start + Int(input.states.count)
    var maximumPerformance = UInt32(0)
    for index in start..<end {
      maximumPerformance = unsafe max(maximumPerformance, firmwareStates[index].performance)
    }
    guard maximumPerformance != 0 else { return .refused(.invalidStateModel(cpu: i)) }
    // Capacity ppb is not known until the machine-wide pass, so validate the
    // independent firmware shape here and the normalized arithmetic after it.
    for index in start..<end {
      let state = unsafe firmwareStates[index]
      guard state.frequencyHz != 0, state.powerMicrowatts != 0,
        state.performance <= maximumPerformance
      else { return .refused(.invalidStateModel(cpu: i)) }
    }
  }

  guard unsafe buildCPUCapacityModels(capacities, into: capacityModels) else {
    return .refused(.invalidCapacityModel)
  }

  // Normalize and sort every CPU table. Sorting first by performance exposes
  // duplicate performance values; sorting by frequency then exposes duplicate
  // frequencies and leaves the final table in coordination order.
  for i in cpus.indices {
    let input = unsafe cpus[i]
    let start = Int(input.states.offset)
    let count = Int(input.states.count)
    let end = start + count
    var maximumPerformance = UInt32(0)
    for index in start..<end {
      maximumPerformance = unsafe max(maximumPerformance, firmwareStates[index].performance)
    }
    for index in start..<end {
      let source = unsafe firmwareStates[index]
      guard let converted = normalizedPerformanceState(
        source, cpuCapacityPpb: unsafe capacityModels[i].capacityPpb,
        maximumPerformance: maximumPerformance)
      else { return .refused(.invalidStateModel(cpu: i)) }
      unsafe normalizedStates[index] = converted
    }
    unsafe sortPerformanceStates(
      normalizedStates, offset: start, count: count, key: .performance)
    for index in (start + 1)..<end
    where unsafe normalizedStates[index - 1].performance == normalizedStates[index].performance {
      return .refused(.invalidStateModel(cpu: i))
    }
    unsafe sortPerformanceStates(
      normalizedStates, offset: start, count: count, key: .frequency)
    for index in (start + 1)..<end
    where unsafe normalizedStates[index - 1].frequencyHz == normalizedStates[index].frequencyHz {
      return .refused(.invalidStateModel(cpu: i))
    }

    var bestIndex: Int?
    for index in start..<end {
      guard unsafe normalizedStates[index].machineCapacityPpb != 0 else {
        return .refused(.invalidStateModel(cpu: i))
      }
      if let best = bestIndex {
        let state = unsafe normalizedStates[index]
        let old = unsafe normalizedStates[best]
        if state.energyMicrowattsPerReferenceCPU < old.energyMicrowattsPerReferenceCPU
          || (state.energyMicrowattsPerReferenceCPU == old.energyMicrowattsPerReferenceCPU
            && state.machineCapacityPpb > old.machineCapacityPpb)
          || (state.energyMicrowattsPerReferenceCPU == old.energyMicrowattsPerReferenceCPU
            && state.machineCapacityPpb == old.machineCapacityPpb
            && state.frequencyHz < old.frequencyHz)
        { bestIndex = index }
      } else {
        bestIndex = index
      }
    }
    guard let best = bestIndex else { return .refused(.invalidStateModel(cpu: i)) }
    let bestState = unsafe normalizedStates[best]
    unsafe staticEnergyModels[i] = CPUStaticEnergyModel(
      capacityPpb: unsafe capacityModels[i].capacityPpb,
      efficientCapacityPpb: bestState.machineCapacityPpb,
      energyMicrowattsPerReferenceCPU: bestState.energyMicrowattsPerReferenceCPU)
  }

  for cluster in 0..<clusterCount { unsafe clusterHeads[cluster] = UInt16.max }
  for i in stride(from: cpuCount - 1, through: 0, by: -1) {
    let cluster = unsafe Int(cpus[i].cluster)
    unsafe nextCPU[i] = clusterHeads[cluster]
    unsafe clusterHeads[cluster] = UInt16(i)
  }

  var pointCount = 0
  for cluster in 0..<clusterCount {
    let first = unsafe Int(clusterHeads[cluster])
    guard first >= 0, first < cpuCount, unsafe clusterHeads[cluster] != UInt16.max else {
      return .refused(.emptyCluster(cluster: UInt32(cluster)))
    }
    let firstRange = unsafe cpus[first].states
    let firstStart = Int(firstRange.offset)
    let firstEnd = firstStart + Int(firstRange.count)

    var commonCount = 0
    var maximumMachineCapacity = UInt64(0)
    var maximumFrequency = UInt64(0)
    var memberCount = 0
    var member = first
    while member != Int(UInt16.max) {
      memberCount += 1
      member = unsafe nextCPU[member] == UInt16.max ? Int(UInt16.max) : Int(nextCPU[member])
    }
    guard memberCount != 0 else { return .refused(.emptyCluster(cluster: UInt32(cluster))) }

    // First pass: exact frequency intersection and strongest aggregate
    // capacity. No output is written until this maximum is known.
    for firstIndex in firstStart..<firstEnd {
      let frequency = unsafe normalizedStates[firstIndex].frequencyHz
      var totalMachineCapacity = UInt64(unsafe normalizedStates[firstIndex].machineCapacityPpb)
      var common = true
      var other = unsafe nextCPU[first]
      while other != UInt16.max {
        let cpu = Int(other)
        let range = unsafe cpus[cpu].states
        guard let index = unsafe performanceStateIndex(
          in: UnsafeBufferPointer(normalizedStates), range: range, frequencyHz: frequency)
        else {
          common = false
          break
        }
        let (sum, overflow) = totalMachineCapacity.addingReportingOverflow(
          UInt64(unsafe normalizedStates[index].machineCapacityPpb))
        guard !overflow else {
          return .refused(.unrepresentableClusterModel(cluster: UInt32(cluster)))
        }
        totalMachineCapacity = sum
        other = unsafe nextCPU[cpu]
      }
      if common {
        commonCount += 1
        maximumMachineCapacity = max(maximumMachineCapacity, totalMachineCapacity)
        maximumFrequency = max(maximumFrequency, frequency)
      }
    }
    guard commonCount != 0, maximumMachineCapacity != 0, maximumFrequency != 0 else {
      return .refused(.noCommonFrequency(cluster: UInt32(cluster)))
    }
    guard pointCount <= clusterPoints.count,
      commonCount <= clusterPoints.count - pointCount
    else { return .refused(.outputStorageTooSmall) }

    let pointOffset = pointCount
    // Second pass: write the ascending-frequency coordinated points. Capacity
    // is normalized to the strongest common state; energy is the exact
    // capacity-weighted power cost, rounded upward.
    for firstIndex in firstStart..<firstEnd {
      let firstState = unsafe normalizedStates[firstIndex]
      var totalPower = UInt64(firstState.powerMicrowatts)
      var totalMachineCapacity = UInt64(firstState.machineCapacityPpb)
      var common = true
      var other = unsafe nextCPU[first]
      while other != UInt16.max {
        let cpu = Int(other)
        let range = unsafe cpus[cpu].states
        guard let index = unsafe performanceStateIndex(
          in: UnsafeBufferPointer(normalizedStates), range: range,
          frequencyHz: firstState.frequencyHz)
        else {
          common = false
          break
        }
        let state = unsafe normalizedStates[index]
        let (powerSum, powerOverflow) = totalPower.addingReportingOverflow(
          UInt64(state.powerMicrowatts))
        let (capacitySum, capacityOverflow) = totalMachineCapacity.addingReportingOverflow(
          UInt64(state.machineCapacityPpb))
        guard !powerOverflow, !capacityOverflow else {
          return .refused(.unrepresentableClusterModel(cluster: UInt32(cluster)))
        }
        totalPower = powerSum
        totalMachineCapacity = capacitySum
        other = unsafe nextCPU[cpu]
      }
      guard common else { continue }
      guard let capacity = ratioPpbFloor(
        numerator: totalMachineCapacity, denominator: maximumMachineCapacity),
        capacity != 0,
        let energy = scaledRatioCeilingUInt32(
          numerator: totalPower, denominator: totalMachineCapacity, scale: 1_000_000_000)
      else { return .refused(.unrepresentableClusterModel(cluster: UInt32(cluster))) }
      unsafe clusterPoints[pointCount] = FrequencyPoint(
        hz: firstState.frequencyHz, capacity: capacity, energy: energy)
      pointCount += 1
    }

    unsafe clusterDomains[cluster] = ClusterFrequencyDomain()
    unsafe clusterDomains[cluster].cluster = UInt32(cluster)
    unsafe clusterDomains[cluster].cpuCount = UInt16(memberCount)
    unsafe clusterDomains[cluster].pointOffset = UInt32(pointOffset)
    unsafe clusterDomains[cluster].pointCount = UInt32(pointCount - pointOffset)
    unsafe clusterDomains[cluster].maximumFrequencyHz = maximumFrequency
    unsafe clusterDomains[cluster].maximumMachineCapacityPpb = maximumMachineCapacity
  }

  return .built(
    clusterCount: clusterCount, normalizedStateCount: firmwareStates.count,
    frequencyPointCount: pointCount)
}

/// Rebind one domain's coordinated frequency points. Composition code keeps
/// the flattened table pinned and passes this slice to tarwin-sched's
/// frequency governor; a malformed domain is refused rather than partially
/// sliced.
// Invariant: The range is checked against `points` before the returned buffer
// is formed, so every element it can read is an element of `points`.
@_semantics("tarwin.context.any")
public func coordinatedFrequencyPoints(
  _ domain: ClusterFrequencyDomain, in points: UnsafeBufferPointer<FrequencyPoint>
) -> UnsafeBufferPointer<FrequencyPoint>? {
  guard domain.pointCount != 0, domain.pointOffset <= UInt32(points.count),
    UInt64(domain.pointOffset) + UInt64(domain.pointCount) <= UInt64(points.count),
    let base = unsafe points.baseAddress
  else { return nil }
  return unsafe UnsafeBufferPointer(
    start: base.advanced(by: Int(domain.pointOffset)), count: Int(domain.pointCount))
}

/// Rebind one CPU's normalized performance-state range after a successful
/// coordination build.
// Invariant: The range is checked against `states` before the returned buffer
// is formed, so every element it can read is an element of `states`.
@_semantics("tarwin.context.any")
public func normalizedPerformanceStates(
  _ range: PerformanceStateRange, in states: UnsafeBufferPointer<CPUPerformanceState>
) -> UnsafeBufferPointer<CPUPerformanceState>? {
  guard range.count != 0, range.offset <= UInt32(states.count),
    UInt64(range.offset) + UInt64(range.count) <= UInt64(states.count),
    let base = unsafe states.baseAddress
  else { return nil }
  return unsafe UnsafeBufferPointer(
    start: base.advanced(by: Int(range.offset)), count: Int(range.count))
}
