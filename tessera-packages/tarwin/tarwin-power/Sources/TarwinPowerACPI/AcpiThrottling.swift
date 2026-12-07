import TarwinFirmware

// ACPI processor throttling (Tarwin §26.4's performance-reduction input):
// the legacy `_TSS`/`_PTC`/`_TPC`/`_TSD` objects. These states are duty-cycle
// evidence separate from `_PSS` frequency states and CPPC levels. The decoder
// therefore keeps their percentages, control values and coordination domains
// exact instead of pretending they are extra frequency points.

/// One entry of a processor's `_TSS` package.
///
/// `percent` is the percentage of full processor performance the state
/// provides, one through 100. `powerMicrowatts` is the table's milliwatts as
/// microwatts, or zero when firmware states none or one that does not fit.
/// `control` is what the `_PTC` control register is written with and `status`
/// what its status register then reports. `firmwareIndex` is the zero-based
/// position in the firmware table, which `_TPC` counts in.
public struct AcpiThrottlingState: Equatable, Sendable {
  public let percent: UInt32
  public let powerMicrowatts: UInt32
  public let transitionLatencyUS: UInt32
  public let control: UInt32
  public let status: UInt32
  public let firmwareIndex: UInt32

  public init(
    percent: UInt32, powerMicrowatts: UInt32, transitionLatencyUS: UInt32,
    control: UInt32, status: UInt32, firmwareIndex: UInt32
  ) {
    self.percent = percent
    self.powerMicrowatts = powerMicrowatts
    self.transitionLatencyUS = transitionLatencyUS
    self.control = control
    self.status = status
    self.firmwareIndex = firmwareIndex
  }
}

/// A processor's `_TSD` entry. `_TSD` uses the same coordination vocabulary
/// as `_PSD`, represented here by `AcpiPerformanceCoordination`.
public struct AcpiThrottlingDomain: Equatable, Sendable {
  public let domain: UInt32
  public let coordination: AcpiPerformanceCoordination
  /// How many processors firmware puts in the domain, including any the
  /// kernel does not run.
  public let processorCount: UInt32

  public init(
    domain: UInt32, coordination: AcpiPerformanceCoordination, processorCount: UInt32
  ) {
    self.domain = domain
    self.coordination = coordination
    self.processorCount = processorCount
  }
}

/// What one kernel CPU's processor object says about duty-cycle throttling.
public struct AcpiCPUThrottling: Equatable, Sendable {
  /// The processor's namespace node, for `acpiThrottlingLimit`.
  public let node: AcpiNodeID
  /// The CPU's `_TSS` states: `states[stateStart ..< stateStart + stateCount]`,
  /// descending in performance percentage. Empty without a `_TSS`.
  public let stateStart: Int
  public let stateCount: Int
  /// The highest performance percentage of the table; zero without one.
  public let maximumPercent: UInt32
  /// `_PTC`: the registers the states' control and status values belong to.
  public let control: AcpiPerformanceRegister?
  public let status: AcpiPerformanceRegister?
  /// Whether the processor has a `_TPC` for `acpiThrottlingLimit` to read.
  public let hasLimit: Bool
  /// `_TSD`; nil when the processor changes state by itself.
  public let domain: AcpiThrottlingDomain?
}

/// Why an ACPI namespace gave no throttling tables.
public enum AcpiThrottlingFailure: UInt8, Equatable, Sendable, Error {
  /// A CPU the kernel runs has no processor object with its `_UID`, or two
  /// objects have it.
  case processors = 1
  /// A processor's throttling object could not be evaluated.
  case evaluation = 2
  /// `_TSS`, `_PTC` or `_TSD` is not the package the specification defines,
  /// a `_TSS` states one percentage twice or has no usable state, or the
  /// processors of one domain disagree about the domain.
  case malformedTable = 3
  /// The caller's storage is too small for the states or CPUs.
  case capacity = 4
}

/// How much of the caller's storage `acpiThrottlingStates` filled.
public struct AcpiThrottlingTables: Equatable, Sendable {
  /// Initialized leading elements of `states`.
  public let stateCount: Int
  /// Initialized leading elements of `cpus`.
  public let cpuCount: Int

  public init(stateCount: Int, cpuCount: Int) {
    self.stateCount = stateCount
    self.cpuCount = cpuCount
  }
}

private struct AcpiThrottlingDomainTally {
  let entry: AcpiThrottlingDomain
  var kernelCPUs: UInt32
}

private struct AcpiThrottlingWrittenTable {
  let stateStart: Int
  let stateCount: Int
}

private struct AcpiDecodedCPUThrottling {
  let node: AcpiNodeID
  var states: [AcpiThrottlingState]
  let control: AcpiPerformanceRegister?
  let status: AcpiPerformanceRegister?
  let hasLimit: Bool
  let domain: AcpiThrottlingDomain?
}

/// Read every CPU's duty-cycle throttling states from an ACPI namespace:
/// each processor's `_TSS` with its `_PTC` and `_TSD`.
///
/// `processorUIDs` is the kernel's CPU order, as for `acpiPerformanceStates`.
/// On success `states` holds each distinct `_TSS`, descending in performance
/// percentage; `cpus` says which states each kernel CPU has and carries its
/// registers, domain and whether `_TPC` exists. CPUs with the same `_TSS`
/// share one slice. A processor with no `_TSS` has an empty slice and is not
/// throttling-capable. `_TSS` without `_PTC` is malformed because its control
/// values have no register meaning; `_TSD` without `_TSS` is malformed for
/// the same reason.
///
/// The interpreter allocates, and so does this boot-time decoder. Every CPU
/// and domain is validated before the first output write, so failure leaves
/// both caller-pinned outputs untouched.
public func acpiThrottlingStates<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, processorUIDs: [UInt64],
  states: UnsafeMutableBufferPointer<AcpiThrottlingState>,
  cpus: UnsafeMutableBufferPointer<AcpiCPUThrottling>
) -> Result<AcpiThrottlingTables, AcpiThrottlingFailure> {
  let cpuCount = processorUIDs.count
  guard cpuCount != 0, cpus.count >= cpuCount else { return .failure(.capacity) }
  guard let nodes = acpi.processorNodes(processorUIDs) else { return .failure(.processors) }

  var decoded: [AcpiDecodedCPUThrottling] = []
  decoded.reserveCapacity(cpuCount)
  var domains: [UInt32: AcpiThrottlingDomainTally] = [:]
  for cpu in 0..<cpuCount {
    let node = nodes[cpu]
    var table: [AcpiThrottlingState] = []
    var control: AcpiPerformanceRegister?
    var status: AcpiPerformanceRegister?
    switch acpi.ownValue(node, acpiName("_TSS")) {
    case .failed: return .failure(.evaluation)
    case .absent: break
    case .value(let value):
      guard readThrottlingStates(&acpi, value, into: &table) else {
        return .failure(.malformedTable)
      }
      switch acpi.ownValue(node, acpiName("_PTC")) {
      case .failed: return .failure(.evaluation)
      case .absent: return .failure(.malformedTable)
      case .value(let registers):
        guard let pair = throttlingControlRegisters(&acpi, registers) else {
          return .failure(.malformedTable)
        }
        (control, status) = pair
      }
    }

    var domain: AcpiThrottlingDomain?
    switch acpi.ownValue(node, acpiName("_TSD")) {
    case .failed: return .failure(.evaluation)
    case .absent: break
    case .value(let value):
      guard !table.isEmpty, let entry = throttlingDomain(&acpi, value) else {
        return .failure(.malformedTable)
      }
      if var tally = domains[entry.domain] {
        guard tally.entry == entry, tally.kernelCPUs < entry.processorCount else {
          return .failure(.malformedTable)
        }
        tally.kernelCPUs += 1
        domains[entry.domain] = tally
      } else {
        domains[entry.domain] = AcpiThrottlingDomainTally(entry: entry, kernelCPUs: 1)
      }
      domain = entry
    }

    decoded.append(
      AcpiDecodedCPUThrottling(
        node: node, states: table, control: control, status: status,
        hasLimit: acpi.ownObject(node, acpiName("_TPC")) != nil, domain: domain))
  }

  // Deduplicate in memory and prove capacity before the first output write.
  // The digest is only a candidate index; equality of the decoded tables is
  // what shares a slice.
  var candidates: [UInt64: [Int]] = [:]
  var uniqueTables: [[AcpiThrottlingState]] = []
  var uniqueStarts: [Int] = []
  var assignments: [AcpiThrottlingWrittenTable] = []
  assignments.reserveCapacity(decoded.count)
  var stateCount = 0
  for cpu in decoded.indices {
    let table = decoded[cpu].states
    var key = UInt64(table.count)
    for state in table {
      key = (key ^ UInt64(state.percent)) &* 0x0000_0100_0000_01b3
      key = (key ^ UInt64(state.powerMicrowatts)) &* 0x0000_0100_0000_01b3
      key = (key ^ UInt64(state.control)) &* 0x0000_0100_0000_01b3
    }
    var assignment: AcpiThrottlingWrittenTable?
    for candidate in candidates[key] ?? [] where uniqueTables[candidate].count == table.count {
      var same = true
      for index in 0..<table.count where uniqueTables[candidate][index] != table[index] {
        same = false
        break
      }
      if same {
        assignment = AcpiThrottlingWrittenTable(
          stateStart: uniqueStarts[candidate], stateCount: table.count)
        break
      }
    }
    if assignment == nil {
      guard table.count <= Int.max - stateCount else { return .failure(.capacity) }
      assignment = AcpiThrottlingWrittenTable(stateStart: stateCount, stateCount: table.count)
      candidates[key, default: []].append(uniqueTables.count)
      uniqueTables.append(table)
      uniqueStarts.append(stateCount)
      stateCount += table.count
    }
    guard let assignment else { return .failure(.malformedTable) }
    assignments.append(assignment)
  }
  guard stateCount <= states.count else { return .failure(.capacity) }

  var write = 0
  for table in uniqueTables {
    for state in table {
      states.initializeElement(at: write, to: state)
      write += 1
    }
  }
  for cpu in decoded.indices {
    let table = decoded[cpu].states
    cpus.initializeElement(
      at: cpu,
      to: AcpiCPUThrottling(
        node: decoded[cpu].node, stateStart: assignments[cpu].stateStart,
        stateCount: assignments[cpu].stateCount,
        maximumPercent: table.first?.percent ?? 0, control: decoded[cpu].control,
        status: decoded[cpu].status, hasLimit: decoded[cpu].hasLimit, domain: decoded[cpu].domain))
  }
  return .success(AcpiThrottlingTables(stateCount: stateCount, cpuCount: cpuCount))
}

/// The highest duty-cycle performance percentage firmware allows a CPU now.
///
/// `_TPC` is the position in `_TSS` of the fastest throttling state usable;
/// zero therefore means no firmware-imposed duty-cycle reduction. Firmware
/// changes it with Notify `0x82` on the processor. `states` is the storage
/// `acpiThrottlingStates` filled. A CPU without `_TPC` may use its whole
/// table. Nil when the CPU has no states, the evaluation fails or the
/// position is outside the table: the caller must fail the affected input
/// closed rather than keep a stale limit fresh.
public func acpiThrottlingLimit<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, cpu: AcpiCPUThrottling,
  states: UnsafeBufferPointer<AcpiThrottlingState>
) -> UInt32? {
  guard cpu.stateCount > 0, cpu.stateStart >= 0,
    cpu.stateCount <= states.count - cpu.stateStart
  else { return nil }
  let first: UInt64
  switch acpi.ownValue(cpu.node, acpiName("_TPC")) {
  case .absent: return cpu.maximumPercent
  case .failed: return nil
  case .value(.integer(let position)): first = position
  case .value: return nil
  }
  guard first < UInt64(cpu.stateCount) else { return nil }
  var highest: UInt32 = 0
  for index in cpu.stateStart..<cpu.stateStart + cpu.stateCount
  where UInt64(states[index].firmwareIndex) >= first {
    highest = max(highest, states[index].percent)
  }
  return highest == 0 ? nil : highest
}

/// The lowest performance percentage ACPI passive thermal control may
/// select through `_TDL`.
///
/// `_TDL` is positional in the original `_TSS`: it names the entry number of
/// the lowest-power throttling state OSPM may use. The decoded slice is
/// descending in percentage while `firmwareIndex` preserves that original
/// position. A processor without `_TDL` may use the lowest-percentage state
/// in its table. Nil means the CPU has no states, evaluation failed, the
/// object is not an integer or the position is outside the table.
public func acpiThrottlingDepthLimit<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, cpu: AcpiCPUThrottling,
  states: UnsafeBufferPointer<AcpiThrottlingState>
) -> UInt32? {
  guard cpu.stateCount > 0, cpu.stateStart >= 0, cpu.stateCount <= states.count - cpu.stateStart
  else { return nil }
  let position: UInt64
  switch acpi.ownValue(cpu.node, acpiName("_TDL")) {
  case .absent: return states[cpu.stateStart + cpu.stateCount - 1].percent
  case .failed: return nil
  case .value(.integer(let value)): position = value
  case .value: return nil
  }
  guard position < UInt64(cpu.stateCount) else { return nil }
  for index in cpu.stateStart..<cpu.stateStart + cpu.stateCount
  where UInt64(states[index].firmwareIndex) == position {
    return states[index].percent
  }
  return nil
}

/// The duty-cycle performance range ACPI passive thermal control may use
/// after joining `_TPC` and `_TDL`.
public struct AcpiThrottlingControlRange: Equatable, Sendable {
  /// The lowest percentage `_TDL` permits, clamped to `_TPC` on conflict.
  public let minimumPercent: UInt32
  /// The highest percentage `_TPC` permits.
  public let maximumPercent: UInt32

  public init(minimumPercent: UInt32, maximumPercent: UInt32) {
    self.minimumPercent = minimumPercent
    self.maximumPercent = maximumPercent
  }
}

/// Evaluate the `_TPC`/`_TDL` control range of one processor.
///
/// `_TDL` bounds how far passive thermal control may reduce duty-cycle
/// performance and `_TPC` bounds the fastest currently usable state. ACPI
/// gives `_TPC` precedence when firmware contradicts itself because that is
/// the power-limiting answer; a contradictory floor above the ceiling
/// therefore collapses to the ceiling. Nil means either object is malformed
/// or unevaluable, or the CPU has no throttling table.
public func acpiThrottlingControlRange<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, cpu: AcpiCPUThrottling,
  states: UnsafeBufferPointer<AcpiThrottlingState>
) -> AcpiThrottlingControlRange? {
  guard let maximum = acpiThrottlingLimit(&acpi, cpu: cpu, states: states),
    let floor = acpiThrottlingDepthLimit(&acpi, cpu: cpu, states: states)
  else { return nil }
  return AcpiThrottlingControlRange(
    minimumPercent: min(floor, maximum), maximumPercent: maximum)
}

/// The flat state index that provides the greatest firmware-certified
/// performance percentage not above `ceilingPercent`. Nil when the CPU or
/// slice is invalid, the ceiling is zero, or no state satisfies it. The
/// search is binary because states are stored descending in percentage.
public func acpiThrottlingStateIndex(
  notAbove ceilingPercent: UInt32, cpu: AcpiCPUThrottling,
  states: UnsafeBufferPointer<AcpiThrottlingState>
) -> Int? {
  guard ceilingPercent != 0, cpu.stateCount > 0, cpu.stateStart >= 0,
    cpu.stateCount <= states.count - cpu.stateStart
  else { return nil }
  var low = 0
  var high = cpu.stateCount
  while low < high {
    let middle = (low + high) / 2
    let state = states[cpu.stateStart + middle]
    if state.percent > ceilingPercent {
      low = middle + 1
    } else {
      high = middle
    }
  }
  guard low < cpu.stateCount else { return nil }
  let index = cpu.stateStart + low
  return states[index].percent <= ceilingPercent ? index : nil
}

// MARK: _TSS, _PTC and _TSD shape validation

/// The states of a `_TSS` package, descending in performance percentage.
/// False when it is not a nonempty package of five-integer packages, a
/// percentage is not in 1...100, or two states have one percentage.
private func readThrottlingStates<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue,
  into table: inout [AcpiThrottlingState]
) -> Bool {
  guard case .package(let package) = value, !package.elements.isEmpty,
    package.elements.count <= Int(UInt32.max)
  else { return false }
  table.reserveCapacity(package.elements.count)
  for position in 0..<package.elements.count {
    guard let element = acpi.plain(package.elements[position]),
      case .package(let state) = element, state.elements.count == 5
    else { return false }
    var fields: (UInt32, UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0)
    for field in 0..<5 {
      guard let plain = acpi.plain(state.elements[field]), let number = acpiUInt32(plain) else {
        return false
      }
      switch field {
      case 0: fields.0 = number
      case 1: fields.1 = number
      case 2: fields.2 = number
      case 3: fields.3 = number
      default: fields.4 = number
      }
    }
    guard fields.0 >= 1, fields.0 <= 100 else { return false }
    let power = UInt64(fields.1) * 1_000
    table.append(
      AcpiThrottlingState(
        percent: fields.0,
        powerMicrowatts: power <= UInt64(UInt32.max) ? UInt32(power) : 0,
        transitionLatencyUS: fields.2, control: fields.3, status: fields.4,
        firmwareIndex: UInt32(position)))
  }
  table.sort { $0.percent > $1.percent }
  for index in 1..<table.count where table[index].percent == table[index - 1].percent {
    return false
  }
  return true
}

/// The control and status registers of a `_PTC` package.
private func throttlingControlRegisters<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> (AcpiPerformanceRegister, AcpiPerformanceRegister)? {
  guard case .package(let package) = value, package.elements.count == 2,
    let first = acpi.plain(package.elements[0]), case .buffer(let controlBytes) = first,
    let control = AcpiRegister(controlBytes.bytes),
    let second = acpi.plain(package.elements[1]), case .buffer(let statusBytes) = second,
    let status = AcpiRegister(statusBytes.bytes)
  else { return nil }
  return (AcpiPerformanceRegister(control), AcpiPerformanceRegister(status))
}

/// The one entry of a `_TSD` package.
private func throttlingDomain<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> AcpiThrottlingDomain? {
  guard case .package(let package) = value, package.elements.count == 1,
    let element = acpi.plain(package.elements[0]), case .package(let entry) = element,
    entry.elements.count == 5,
    let counted = acpi.plain(entry.elements[0]), case .integer(5) = counted,
    let revision = acpi.plain(entry.elements[1]), case .integer(0) = revision,
    let domainValue = acpi.plain(entry.elements[2]), let domain = acpiUInt32(domainValue),
    let typeValue = acpi.plain(entry.elements[3]), let type = acpiUInt32(typeValue),
    type <= UInt32(UInt8.max),
    let coordination = AcpiPerformanceCoordination(rawValue: UInt8(type)),
    let countValue = acpi.plain(entry.elements[4]), let count = acpiUInt32(countValue), count != 0
  else { return nil }
  return AcpiThrottlingDomain(
    domain: domain, coordination: coordination, processorCount: count)
}

// MARK: Dynamic _TPC input

/// The binding of one ACPI processor namespace node to the kernel CPU that
/// runs it and the compact throttling domain the composition assigns. The
/// domain is compact so domain aggregation follows only live members rather
/// than capacity-sized arrays.
public struct AcpiThrottlingEventBinding: Equatable, Sendable {
  public let node: AcpiNodeID
  public let cpu: UInt32
  public let domain: UInt32

  public init(node: AcpiNodeID, cpu: UInt32, domain: UInt32) {
    self.node = node
    self.cpu = cpu
    self.domain = domain
  }
}

/// Fixed slot storage of `AcpiThrottlingEventTable`. Callers pin and
/// zero-init the slots; the table owns the intrusive links after validation.
public struct AcpiThrottlingEventSlot {
  fileprivate var binding: AcpiThrottlingEventBinding?
  fileprivate var ceilingPercent: UInt32 = 0
  fileprivate var ceilingValid = true
  fileprivate var nextFree = 0
  fileprivate var nodePrevious = -1, nodeNext = -1
  fileprivate var cpuPrevious = -1, cpuNext = -1
  fileprivate var domainPrevious = -1, domainNext = -1
  public init() {}
}

/// The firmware throttling ceiling of one domain: the lowest valid
/// performance percentage of its bound processors. `valid` false dominates
/// every number because firmware reported changed input whose replacement
/// could not be evaluated.
public struct AcpiThrottlingDomainCeiling: Equatable, Sendable {
  public let valid: Bool
  public let percent: UInt32

  public init(valid: Bool, percent: UInt32) {
    self.valid = valid
    self.percent = percent
  }
}

/// What one processor Notify `0x82` did to throttling input. The outcome
/// carries the whole coordinated domain's aggregate because a `_TSD` domain
/// is one duty-cycle decision even when only one processor was notified.
public enum AcpiThrottlingNotifyOutcome: Equatable, Sendable {
  case unboundNode
  case staleBinding(cpu: UInt32, domain: UInt32)
  case ceilingUnchanged(cpu: UInt32, domain: UInt32, percent: UInt32)
  case ceilingChanged(cpu: UInt32, domain: UInt32, percent: UInt32)
  case ceilingInvalidated(cpu: UInt32, domain: UInt32)
}

/// The fixed dispatch and aggregation table for dynamic `_TPC` input.
/// Nodes, CPUs and compact domains have separate power-of-two hash indexes:
/// validation follows one node or CPU chain and aggregation follows only the
/// domain's members. The table performs no locking; composition serializes
/// it with the firmware notifier and the throttling actuator.
public struct AcpiThrottlingEventTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<AcpiThrottlingEventSlot>
  private let nodeBuckets: UnsafeMutableBufferPointer<Int>
  private let cpuBuckets: UnsafeMutableBufferPointer<Int>
  private let domainBuckets: UnsafeMutableBufferPointer<Int>
  private var freeHead = -1
  public private(set) var count = 0

  /// `slots` is caller-pinned fixed empty storage. All bucket tables are
  /// caller-pinned power-of-two storage initialized to -1.
  public init?(
    slots: UnsafeMutableBufferPointer<AcpiThrottlingEventSlot>,
    nodeBuckets: UnsafeMutableBufferPointer<Int>,
    cpuBuckets: UnsafeMutableBufferPointer<Int>,
    domainBuckets: UnsafeMutableBufferPointer<Int>
  ) {
    guard nodeBuckets.count > 0, nodeBuckets.count & (nodeBuckets.count - 1) == 0,
      cpuBuckets.count == nodeBuckets.count, domainBuckets.count == nodeBuckets.count
    else { return nil }
    for bucket in 0..<nodeBuckets.count {
      guard nodeBuckets[bucket] == -1, cpuBuckets[bucket] == -1, domainBuckets[bucket] == -1
      else { return nil }
    }
    for index in 0..<slots.count {
      guard slots[index].binding == nil, slots[index].nextFree == 0,
        slots[index].nodePrevious == -1, slots[index].nodeNext == -1,
        slots[index].cpuPrevious == -1, slots[index].cpuNext == -1,
        slots[index].domainPrevious == -1, slots[index].domainNext == -1
      else { return nil }
    }
    for index in 0..<slots.count {
      slots[index].nextFree = index + 1 < slots.count ? index + 1 : -1
    }
    if !slots.isEmpty { freeHead = 0 }
    self.slots = slots
    self.nodeBuckets = nodeBuckets
    self.cpuBuckets = cpuBuckets
    self.domainBuckets = domainBuckets
  }

  private func mixedBucket(index: UInt32, generation: UInt32) -> Int {
    let mixed = UInt64(index) ^ UInt64(generation) &* 0x9e37_79b9_7f4a_7c15
    return Int(mixed & UInt64(nodeBuckets.count - 1))
  }

  private func nodeBucket(_ node: AcpiNodeID) -> Int {
    mixedBucket(index: UInt32(bitPattern: node.index), generation: node.generation)
  }

  private func smallBucket(_ value: UInt32) -> Int {
    Int((UInt64(value) &* 0x9e37_79b9) & UInt64(nodeBuckets.count - 1))
  }

  private mutating func link(
    _ slot: Int, bucket: Int, buckets: UnsafeMutableBufferPointer<Int>,
    previous: WritableKeyPath<AcpiThrottlingEventSlot, Int>,
    next: WritableKeyPath<AcpiThrottlingEventSlot, Int>
  ) {
    slots[slot][keyPath: previous] = -1
    slots[slot][keyPath: next] = buckets[bucket]
    if buckets[bucket] >= 0 { slots[buckets[bucket]][keyPath: previous] = slot }
    buckets[bucket] = slot
  }

  private mutating func unlink(
    _ slot: Int, bucket: Int, buckets: UnsafeMutableBufferPointer<Int>,
    previous: WritableKeyPath<AcpiThrottlingEventSlot, Int>,
    next: WritableKeyPath<AcpiThrottlingEventSlot, Int>
  ) {
    let before = slots[slot][keyPath: previous]
    let after = slots[slot][keyPath: next]
    if before >= 0 {
      slots[before][keyPath: next] = after
    } else {
      buckets[bucket] = after
    }
    if after >= 0 { slots[after][keyPath: previous] = before }
    slots[slot][keyPath: previous] = -1
    slots[slot][keyPath: next] = -1
  }

  /// The live binding of one namespace node or kernel CPU.
  public func binding(node: AcpiNodeID) -> AcpiThrottlingEventBinding? {
    var slot = nodeBuckets[nodeBucket(node)]
    while slot >= 0 {
      if slots[slot].binding?.node == node { return slots[slot].binding }
      slot = slots[slot].nodeNext
    }
    return nil
  }

  public func binding(cpu: UInt32) -> AcpiThrottlingEventBinding? {
    var slot = cpuBuckets[smallBucket(cpu)]
    while slot >= 0 {
      if slots[slot].binding?.cpu == cpu { return slots[slot].binding }
      slot = slots[slot].cpuNext
    }
    return nil
  }

  /// The domain aggregate: the lowest valid member percentage, invalid if
  /// any member is invalid. Nil means no live binding names the domain.
  public func domainCeiling(_ domain: UInt32) -> AcpiThrottlingDomainCeiling? {
    var valid = true
    var ceiling: UInt32 = 0
    var seen = false
    var slot = domainBuckets[smallBucket(domain)]
    while slot >= 0 {
      if let binding = slots[slot].binding, binding.domain == domain {
        seen = true
        if !slots[slot].ceilingValid {
          valid = false
        } else {
          let member = slots[slot].ceilingPercent
          if member != 0 { ceiling = ceiling == 0 ? member : min(ceiling, member) }
        }
      }
      slot = slots[slot].domainNext
    }
    guard seen else { return nil }
    return AcpiThrottlingDomainCeiling(valid: valid, percent: ceiling)
  }

  /// Bind one namespace node, kernel CPU and compact domain. A duplicate
  /// node or CPU, a full table and a percentage outside 1...100 are refused
  /// without mutation. `ceilingValid` false represents boot input already
  /// known to be unreadable; `ceilingPercent` then remains audit evidence.
  @discardableResult
  public mutating func bind(
    node: AcpiNodeID, cpu: UInt32, domain: UInt32,
    ceilingPercent: UInt32, ceilingValid: Bool
  ) -> Bool {
    guard freeHead >= 0, ceilingPercent >= 1, ceilingPercent <= 100,
      binding(node: node) == nil, binding(cpu: cpu) == nil
    else { return false }
    let slot = freeHead
    freeHead = slots[slot].nextFree
    slots[slot].nextFree = -1
    slots[slot].binding = AcpiThrottlingEventBinding(node: node, cpu: cpu, domain: domain)
    slots[slot].ceilingPercent = ceilingPercent
    slots[slot].ceilingValid = ceilingValid
    link(
      slot, bucket: nodeBucket(node), buckets: nodeBuckets,
      previous: \.nodePrevious, next: \.nodeNext)
    link(
      slot, bucket: smallBucket(cpu), buckets: cpuBuckets,
      previous: \.cpuPrevious, next: \.cpuNext)
    link(
      slot, bucket: smallBucket(domain), buckets: domainBuckets,
      previous: \.domainPrevious, next: \.domainNext)
    count += 1
    return true
  }

  /// Remove one CPU's binding, normally while replacing the machine's
  /// throttling composition. False means no live binding.
  @discardableResult
  public mutating func unbind(cpu: UInt32) -> Bool {
    guard let slotIndex = cpuSlot(cpu), let binding = slots[slotIndex].binding else { return false }
    unlink(
      slotIndex, bucket: nodeBucket(binding.node), buckets: nodeBuckets,
      previous: \.nodePrevious, next: \.nodeNext)
    unlink(
      slotIndex, bucket: smallBucket(cpu), buckets: cpuBuckets,
      previous: \.cpuPrevious, next: \.cpuNext)
    unlink(
      slotIndex, bucket: smallBucket(binding.domain), buckets: domainBuckets,
      previous: \.domainPrevious, next: \.domainNext)
    slots[slotIndex].binding = nil
    slots[slotIndex].ceilingPercent = 0
    slots[slotIndex].ceilingValid = true
    slots[slotIndex].nextFree = freeHead
    freeHead = slotIndex
    count -= 1
    return true
  }

  private func cpuSlot(_ cpu: UInt32) -> Int? {
    var slot = cpuBuckets[smallBucket(cpu)]
    while slot >= 0 {
      if slots[slot].binding?.cpu == cpu { return slot }
      slot = slots[slot].cpuNext
    }
    return nil
  }

  /// Handle the processor Notify `0x82` routed by
  /// `AcpiPerformanceEventTable` as `.throttlingChanged`. `cpus` and
  /// `states` are the tables `acpiThrottlingStates` filled. A successful
  /// re-read replaces exactly that member's input; a failure invalidates it
  /// and therefore the whole coordinated domain, never leaving stale input
  /// fresh.
  public mutating func throttlingChanged<Host: AcpiHost>(
    _ acpi: inout AcpiInterpreter<Host>, node: AcpiNodeID,
    cpus: UnsafeBufferPointer<AcpiCPUThrottling>,
    states: UnsafeBufferPointer<AcpiThrottlingState>
  ) -> AcpiThrottlingNotifyOutcome {
    guard let slot = nodeSlot(node), let binding = slots[slot].binding else {
      return .unboundNode
    }
    guard let cpuIndex = Int(exactly: binding.cpu), cpuIndex < cpus.count,
      cpus[cpuIndex].node == node
    else { return .staleBinding(cpu: binding.cpu, domain: binding.domain) }
    let before = domainCeiling(binding.domain)
    if let ceiling = acpiThrottlingLimit(&acpi, cpu: cpus[cpuIndex], states: states) {
      slots[slot].ceilingPercent = ceiling
      slots[slot].ceilingValid = true
    } else {
      slots[slot].ceilingValid = false
    }
    guard let after = domainCeiling(binding.domain), after.valid else {
      return .ceilingInvalidated(cpu: binding.cpu, domain: binding.domain)
    }
    if before == after {
      return .ceilingUnchanged(cpu: binding.cpu, domain: binding.domain, percent: after.percent)
    }
    return .ceilingChanged(cpu: binding.cpu, domain: binding.domain, percent: after.percent)
  }

  private func nodeSlot(_ node: AcpiNodeID) -> Int? {
    var slot = nodeBuckets[nodeBucket(node)]
    while slot >= 0 {
      if slots[slot].binding?.node == node { return slot }
      slot = slots[slot].nodeNext
    }
    return nil
  }
}
