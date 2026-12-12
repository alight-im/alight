import TarwinFirmware
import TarwinPower
import TarwinSched

/// A Generic Register Descriptor (ACPI 6.5 §6.4.3.7) that a processor's
/// performance objects name: where the port writes a performance request or
/// reads a status or a counter. What an address means in a space (a model
/// specific register under functional fixed hardware, a PCC subspace) is the
/// architecture's.
public struct AcpiPerformanceRegister: Equatable, Sendable {
  /// The address space identifier: 0 system memory, 1 system I/O, 0x0A a
  /// platform communications channel, 0x7F functional fixed hardware.
  public let space: UInt8
  public let bitWidth: UInt8
  public let bitOffset: UInt8
  /// The access size code (0 undefined, 1 byte ... 4 quadword); for a
  /// platform communications channel, the subspace.
  public let accessSize: UInt8
  public let address: UInt64

  init(_ register: AcpiRegister) {
    space = register.space
    bitWidth = register.bitWidth
    bitOffset = register.bitOffset
    accessSize = register.accessSize
    address = register.address
  }

  /// The descriptor firmware writes for a register it does not have.
  var isNull: Bool { space == 0 && bitWidth == 0 && bitOffset == 0 && address == 0 }
}

/// One entry of `_CPC`: firmware states it once as a number, or names the
/// register that holds it, or does not have it.
public enum AcpiPerformanceValue: Equatable, Sendable {
  case absent
  case value(UInt32)
  case register(AcpiPerformanceRegister)

  /// The number, when firmware stated one.
  public var stated: UInt32? {
    if case .value(let value) = self { return value }
    return nil
  }
}

/// One state of a processor's `_PSS` (ACPI 6.5 §8.4.5.2).
public struct AcpiPerformanceState: Equatable, Sendable {
  /// The state's core frequency: the table's megahertz as hertz.
  public let frequencyHz: UInt64
  /// The state's power, the table's milliwatts as microwatts; zero when the
  /// table states none or one that does not fit, and then the state has no
  /// energy point.
  public let powerMicrowatts: UInt32
  /// Worst-case time during which the processor is unavailable in a change
  /// to this state.
  public let transitionLatencyUS: UInt32
  /// Worst-case time during which bus masters cannot access memory.
  public let busMasterLatencyUS: UInt32
  /// What the port writes to the control register to enter the state, and
  /// what the status register then reads.
  public let control: UInt32
  public let status: UInt32
  /// The state's position in the firmware's `_PSS`, which `_PPC` counts in.
  public let firmwareIndex: UInt32
}

/// How the processors of one `_PSD` domain change state together.
public enum AcpiPerformanceCoordination: UInt8, Equatable, Sendable {
  /// The kernel makes the change on every processor of the domain.
  case softwareAll = 0xfc
  /// The kernel makes the change on any one processor of the domain.
  case softwareAny = 0xfd
  /// The kernel states each processor's request and hardware coordinates.
  case hardwareAll = 0xfe
}

/// A processor's `_PSD` entry (ACPI 6.5 §8.4.5.5).
public struct AcpiPerformanceDomain: Equatable, Sendable {
  public let domain: UInt32
  public let coordination: AcpiPerformanceCoordination
  /// How many processors firmware puts in the domain, including any the
  /// kernel does not run.
  public let processorCount: UInt32
}

/// A processor's `_CPC` (ACPI 6.5 §8.4.6.1): collaborative processor
/// performance control, on an abstract performance scale.
public struct AcpiCollaborativeControl: Equatable, Sendable {
  public let revision: UInt8
  public let highestPerformance: AcpiPerformanceValue
  public let nominalPerformance: AcpiPerformanceValue
  public let lowestNonlinearPerformance: AcpiPerformanceValue
  public let lowestPerformance: AcpiPerformanceValue
  public let guaranteedPerformance: AcpiPerformanceValue
  /// Where the port writes the performance it wants.
  public let desiredPerformance: AcpiPerformanceValue
  public let minimumPerformance: AcpiPerformanceValue
  public let maximumPerformance: AcpiPerformanceValue
  /// Optional register for the least performance the platform may deliver
  /// while optimising below the desired-performance request.
  public let performanceReductionTolerance: AcpiPerformanceValue
  /// Optional read/write register carrying the evaluation window in
  /// milliseconds; when autonomous selection is enabled, reads instead carry
  /// the minimum spacing of feedback-counter reads.
  public let timeWindow: AcpiPerformanceValue
  /// Minimum seconds in which either feedback counter may wrap. Integer zero
  /// and a null register both carry ACPI's explicit never-wraps meaning.
  public let counterWraparoundTime: AcpiPerformanceValue
  /// The counter pair whose ratio is the performance delivered.
  public let referenceCounter: AcpiPerformanceRegister
  public let deliveredCounter: AcpiPerformanceRegister
  /// Sticky register whose low bits report desired and minimum-performance
  /// excursions; decode a read with `AcpiPerformanceLimitation`.
  public let performanceLimited: AcpiPerformanceValue
  public let enable: AcpiPerformanceValue
  /// Integer one or a writable register enabling autonomous performance
  /// selection. Zero or a null register means unsupported.
  public let autonomousSelectionEnable: AcpiPerformanceValue
  /// Optional autonomous-selection activity-window register. Values written
  /// to it use ACPI's ten-bit significand/exponent encoding decoded by
  /// `acpiAutonomousActivityWindowNanoseconds`.
  public let autonomousActivityWindow: AcpiPerformanceValue
  /// Optional autonomous-selection energy/performance preference register.
  public let energyPerformancePreference: AcpiPerformanceValue
  /// Revision 2 on: the reference counter's rate; absent means nominal.
  public let referencePerformance: AcpiPerformanceValue
  /// Revision 3 on: megahertz at lowest and at nominal performance.
  public let lowestFrequencyMHz: AcpiPerformanceValue
  public let nominalFrequencyMHz: AcpiPerformanceValue

  /// Whether ACPI permits Desired Performance to be absent for immutable
  /// autonomous operation under the machine's platform `_OSC` grant.
  ///
  /// Integer-one Autonomous Selection Enable is the `_CPC` half of that
  /// contract; CPPC2 acknowledgement in the platform-wide `_OSC` grant is the
  /// other half. Both must hold. A control whose Desired Performance entry is
  /// present does not need this permission, while one whose entry is absent is
  /// unusable without it.
  public func desiredPerformanceMayBeAbsent(
    collaborativePerformance2Acknowledged: Bool
  ) -> Bool {
    collaborativePerformance2Acknowledged && autonomousSelectionEnable == .value(1)
  }

  /// The scheduler's capacity evidence for this CPU (§12.7) when firmware
  /// stated the highest and nominal performance as numbers. When they are
  /// registers the port reads them and makes the evidence from the values.
  public var firmwareCapacity: CPUFirmwareCapacity? {
    guard let highest = highestPerformance.stated, let nominal = nominalPerformance.stated
    else { return nil }
    return .acpiCPPC(highestPerformance: highest, nominalPerformance: nominal)
  }
}

/// What one kernel CPU's processor object says about its performance.
public struct AcpiCPUPerformance: Equatable, Sendable {
  /// The processor's namespace node, for `acpiPerformanceLimit`.
  public let node: AcpiNodeID
  /// The CPU's `_PSS` states: `states[stateStart ..< stateStart + stateCount]`,
  /// ascending in frequency. Empty without a `_PSS`.
  public let stateStart: Int
  public let stateCount: Int
  /// The highest frequency of the table; zero without one.
  public let maximumFrequencyHz: UInt64
  /// `_PCT`: the registers the states' control and status values belong to.
  public let control: AcpiPerformanceRegister?
  public let status: AcpiPerformanceRegister?
  /// Whether the processor has a `_PPC` for `acpiPerformanceLimit` to read.
  public let hasLimit: Bool
  /// `_PSD`; nil when the processor changes state by itself.
  public let domain: AcpiPerformanceDomain?
  /// `_CPC`; nil when the processor has none.
  public let collaborative: AcpiCollaborativeControl?
}

/// Why an ACPI namespace gave no performance tables.
public enum AcpiPerformanceFailure: UInt8, Equatable, Sendable, Error {
  /// A CPU the kernel runs has no processor object with its `_UID`, or two
  /// objects have it.
  case processors = 1
  /// A processor's performance object could not be evaluated.
  case evaluation = 2
  /// `_PSS`, `_PCT`, `_PSD` or `_CPC` is not the package the specification
  /// defines, a `_PSS` states one frequency twice, or the processors of one
  /// domain disagree about it.
  case malformedTable = 3
  /// The caller's storage is too small for the states, points or CPUs.
  case capacity = 4
  /// The energy points do not form a table `CPUEnergyModelSet` accepts.
  case invalidTable = 5
}

/// How much of the caller's storage `acpiPerformanceStates` filled.
public struct AcpiPerformanceTables: Equatable, Sendable {
  /// Initialized leading elements of `states`.
  public let stateCount: Int
  /// Initialized leading elements of `energyPoints`.
  public let energyPointCount: Int
  /// Initialized leading elements of `cpus` and `energyRanges`.
  public let cpuCount: Int
}

private struct DomainTally {
  let entry: AcpiPerformanceDomain
  var kernelCPUs: UInt32
}

private struct WrittenTable {
  let stateStart: Int
  let stateCount: Int
  let energy: CPUEnergyRange
}

/// Read every CPU's performance states and its energy model from an ACPI
/// namespace (Tarwin §26.5, §12.7): each processor's `_PSS` with its `_PCT`,
/// `_PSD` and `_CPC`.
///
/// `processorUIDs` is the kernel's CPU order, as for `acpiIdleStates`. On
/// success `states` holds each distinct `_PSS`, ascending in frequency;
/// `cpus` says which states each kernel CPU has and carries its registers,
/// domain and collaborative control; and `energyPoints` with `energyRanges`
/// make a valid `CPUEnergyModelSet`: a state's power is the table's, a state
/// without one has no energy point, so time at its frequency is unmodelled,
/// and a CPU without a `_PSS` has an empty range. CPUs with the same `_PSS`
/// share one slice of each.
///
/// The interpreter allocates, and so does this; it runs once at boot. The
/// namespace is walked once and each processor's objects evaluated once.
public func acpiPerformanceStates<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, processorUIDs: [UInt64],
  states: UnsafeMutableBufferPointer<AcpiPerformanceState>,
  cpus: UnsafeMutableBufferPointer<AcpiCPUPerformance>,
  energyPoints: UnsafeMutableBufferPointer<CPUEnergyPoint>,
  energyRanges: UnsafeMutableBufferPointer<CPUEnergyRange>
) -> Result<AcpiPerformanceTables, AcpiPerformanceFailure> {
  let cpuCount = processorUIDs.count
  guard cpuCount != 0, cpus.count >= cpuCount, energyRanges.count >= cpuCount else {
    return .failure(.capacity)
  }
  guard let nodes = acpi.processorNodes(processorUIDs) else { return .failure(.processors) }

  var table: [AcpiPerformanceState] = []
  // The distinct tables already written, for CPUs to share, under a digest
  // of their states.
  var distinct: [UInt64: [WrittenTable]] = [:]
  var domains: [UInt32: DomainTally] = [:]
  var stateCount = 0
  var energyCount = 0
  for cpu in 0..<cpuCount {
    let node = nodes[cpu]
    table.removeAll(keepingCapacity: true)
    var control: AcpiPerformanceRegister?
    var status: AcpiPerformanceRegister?
    switch acpi.ownValue(node, acpiName("_PSS")) {
    case .failed: return .failure(.evaluation)
    case .absent: break
    case .value(let value):
      guard readPerformanceStates(&acpi, value, into: &table) else {
        return .failure(.malformedTable)
      }
      // States nothing can enter are no table: `_PCT` comes with `_PSS`.
      switch acpi.ownValue(node, acpiName("_PCT")) {
      case .failed: return .failure(.evaluation)
      case .absent: return .failure(.malformedTable)
      case .value(let value):
        guard let registers = controlRegisters(&acpi, value) else {
          return .failure(.malformedTable)
        }
        (control, status) = registers
      }
    }

    var domain: AcpiPerformanceDomain?
    switch acpi.ownValue(node, acpiName("_PSD")) {
    case .failed: return .failure(.evaluation)
    case .absent: break
    case .value(let value):
      guard let entry = performanceDomain(&acpi, value) else { return .failure(.malformedTable) }
      if var tally = domains[entry.domain] {
        guard tally.entry == entry, tally.kernelCPUs < entry.processorCount else {
          return .failure(.malformedTable)
        }
        tally.kernelCPUs += 1
        domains[entry.domain] = tally
      } else {
        domains[entry.domain] = DomainTally(entry: entry, kernelCPUs: 1)
      }
      domain = entry
    }

    var collaborative: AcpiCollaborativeControl?
    switch acpi.ownValue(node, acpiName("_CPC")) {
    case .failed: return .failure(.evaluation)
    case .absent: break
    case .value(let value):
      guard let read = collaborativeControl(&acpi, value) else {
        return .failure(.malformedTable)
      }
      collaborative = read
    }

    let hasLimit = acpi.ownObject(node, acpiName("_PPC")) != nil

    var key = UInt64(table.count)
    for state in table {
      key = (key ^ state.frequencyHz) &* 0x0000_0100_0000_01b3
      key = (key ^ UInt64(state.powerMicrowatts)) &* 0x0000_0100_0000_01b3
      key = (key ^ UInt64(state.control)) &* 0x0000_0100_0000_01b3
    }
    var written: WrittenTable?
    for candidate in distinct[key] ?? [] where candidate.stateCount == table.count {
      var same = true
      for index in 0..<table.count where states[candidate.stateStart + index] != table[index] {
        same = false
        break
      }
      if same {
        written = candidate
        break
      }
    }
    if written == nil {
      guard table.count <= states.count - stateCount else { return .failure(.capacity) }
      let energyStart = energyCount
      for index in 0..<table.count {
        let state = table[index]
        states.initializeElement(at: stateCount + index, to: state)
        guard
          let point = CPUEnergyPoint(
            frequencyHz: state.frequencyHz, powerMicrowatts: state.powerMicrowatts)
        else { continue }
        guard energyCount < energyPoints.count else { return .failure(.capacity) }
        energyPoints.initializeElement(at: energyCount, to: point)
        energyCount += 1
      }
      guard let energy = CPUEnergyRange(start: energyStart, count: energyCount - energyStart)
      else { return .failure(.invalidTable) }
      let made = WrittenTable(stateStart: stateCount, stateCount: table.count, energy: energy)
      stateCount += table.count
      distinct[key, default: []].append(made)
      written = made
    }
    guard let written else { return .failure(.invalidTable) }
    energyRanges.initializeElement(at: cpu, to: written.energy)
    cpus.initializeElement(
      at: cpu,
      to: AcpiCPUPerformance(
        node: node, stateStart: written.stateStart, stateCount: written.stateCount,
        maximumFrequencyHz: table.last?.frequencyHz ?? 0, control: control, status: status,
        hasLimit: hasLimit, domain: domain, collaborative: collaborative))
  }

  guard
    CPUEnergyModelSet(
      points: UnsafeBufferPointer(rebasing: energyPoints[0..<energyCount]),
      ranges: UnsafeBufferPointer(rebasing: energyRanges[0..<cpuCount])) != nil
  else { return .failure(.invalidTable) }
  return .success(
    AcpiPerformanceTables(stateCount: stateCount, energyPointCount: energyCount, cpuCount: cpuCount))
}

/// The highest frequency firmware allows a CPU now (ACPI 6.5 §8.4.5.3):
/// `_PPC` is the position in `_PSS` of the fastest state available, and
/// firmware changes it with a Notify of 0x80 on the processor, at which the
/// port asks again. `states` is the storage `acpiPerformanceStates` filled.
/// A CPU without a `_PPC` may use its whole table. Nil when the CPU has no
/// states, the evaluation fails or the position is outside the table: the
/// caller then holds the ceiling it had.
public func acpiPerformanceLimit<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, cpu: AcpiCPUPerformance,
  states: UnsafeBufferPointer<AcpiPerformanceState>
) -> UInt64? {
  guard cpu.stateCount > 0, cpu.stateStart >= 0, cpu.stateCount <= states.count - cpu.stateStart
  else { return nil }
  let first: UInt64
  switch acpi.ownValue(cpu.node, acpiName("_PPC")) {
  case .absent: return cpu.maximumFrequencyHz
  case .failed: return nil
  case .value(.integer(let position)): first = position
  case .value: return nil
  }
  guard first < UInt64(cpu.stateCount) else { return nil }
  var highest: UInt64 = 0
  for index in cpu.stateStart..<cpu.stateStart + cpu.stateCount
  where UInt64(states[index].firmwareIndex) >= first {
    highest = max(highest, states[index].frequencyHz)
  }
  return highest == 0 ? nil : highest
}

/// The lowest frequency ACPI passive thermal control may select through
/// `_PDL`, as a frequency floor.
///
/// `_PDL` is positional in the original `_PSS`: it names the entry number of
/// the lowest-performance state OSPM may use. Because the decoded state
/// slice is ascending in frequency while `firmwareIndex` preserves the
/// original position, this function resolves the position back to exact
/// frequency evidence. A processor without `_PDL` may use the slowest state
/// in its table. Nil means the CPU has no states, evaluation failed, the
/// object is not an integer, or the position is outside the table; callers
/// fail the affected input closed rather than trusting stale evidence.
public func acpiPerformanceDepthLimit<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, cpu: AcpiCPUPerformance,
  states: UnsafeBufferPointer<AcpiPerformanceState>
) -> UInt64? {
  guard cpu.stateCount > 0, cpu.stateStart >= 0, cpu.stateCount <= states.count - cpu.stateStart
  else { return nil }
  let position: UInt64
  switch acpi.ownValue(cpu.node, acpiName("_PDL")) {
  case .absent: return states[cpu.stateStart].frequencyHz
  case .failed: return nil
  case .value(.integer(let value)): position = value
  case .value: return nil
  }
  guard position < UInt64(cpu.stateCount) else { return nil }
  for index in cpu.stateStart..<cpu.stateStart + cpu.stateCount
  where UInt64(states[index].firmwareIndex) == position {
    return states[index].frequencyHz
  }
  return nil
}

/// The frequency range ACPI passive thermal control may use after joining
/// `_PPC` and `_PDL`.
public struct AcpiPerformanceControlRange: Equatable, Sendable {
  /// The lowest frequency `_PDL` permits, clamped to `_PPC` on conflict.
  public let minimumFrequencyHz: UInt64
  /// The highest frequency `_PPC` permits.
  public let maximumFrequencyHz: UInt64

  public init(minimumFrequencyHz: UInt64, maximumFrequencyHz: UInt64) {
    self.minimumFrequencyHz = minimumFrequencyHz
    self.maximumFrequencyHz = maximumFrequencyHz
  }
}

/// Evaluate the `_PPC`/`_PDL` control range of one processor.
///
/// `_PDL` bounds how far passive thermal control may reduce performance and
/// `_PPC` bounds the fastest currently usable state. ACPI requires `_PPC` to
/// win a contradictory pair because that is the power-limiting answer; when
/// the depth floor is above the present ceiling the range therefore collapses
/// to the ceiling rather than inventing states outside it. Nil means either
/// input is absent from a stateless CPU, malformed or unevaluable.
public func acpiPerformanceControlRange<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, cpu: AcpiCPUPerformance,
  states: UnsafeBufferPointer<AcpiPerformanceState>
) -> AcpiPerformanceControlRange? {
  guard let maximum = acpiPerformanceLimit(&acpi, cpu: cpu, states: states),
    let floor = acpiPerformanceDepthLimit(&acpi, cpu: cpu, states: states)
  else { return nil }
  return AcpiPerformanceControlRange(
    minimumFrequencyHz: min(floor, maximum), maximumFrequencyHz: maximum)
}

/// The scheduler's firmware power states (§12.7) for one CPU's energy slice
/// as `acpiPerformanceStates` wrote it. Performance is the frequency in
/// megahertz, the unit `_PSS` states it in; only ratios within one CPU
/// matter. Returns how many states were written, nil when `states` is too
/// small.
public func acpiSchedulerPowerStates(
  _ energy: UnsafeBufferPointer<CPUEnergyPoint>,
  into states: UnsafeMutableBufferPointer<CPUFirmwarePowerState>
) -> Int? {
  guard states.count >= energy.count else { return nil }
  for point in energy {
    let megahertz = point.frequencyHz / 1_000_000
    guard megahertz != 0, megahertz <= UInt64(UInt32.max) else { return nil }
  }
  for index in energy.indices {
    let point = energy[index]
    guard
      let state = CPUFirmwarePowerState(
        performance: UInt32(point.frequencyHz / 1_000_000), frequencyHz: point.frequencyHz,
        powerMicrowatts: point.powerMicrowatts)
    else { return nil }
    states.initializeElement(at: index, to: state)
  }
  return energy.count
}

// MARK: _PSS, _PCT, _PSD

/// The states of a `_PSS` package, ascending in frequency, into `table`.
/// False when it is not a package of six-integer packages, has no state, a
/// state has no frequency, or two states have one frequency.
private func readPerformanceStates<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue, into table: inout [AcpiPerformanceState]
) -> Bool {
  guard case .package(let package) = value, !package.elements.isEmpty,
    package.elements.count <= Int(UInt32.max)
  else { return false }
  table.reserveCapacity(package.elements.count)
  for position in 0..<package.elements.count {
    guard let element = acpi.plain(package.elements[position]),
      case .package(let state) = element, state.elements.count == 6
    else { return false }
    var fields: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0, 0)
    for field in 0..<6 {
      guard let plain = acpi.plain(state.elements[field]), let number = acpiUInt32(plain) else {
        return false
      }
      switch field {
      case 0: fields.0 = number
      case 1: fields.1 = number
      case 2: fields.2 = number
      case 3: fields.3 = number
      case 4: fields.4 = number
      default: fields.5 = number
      }
    }
    guard fields.0 != 0 else { return false }
    // Milliwatts that do not fit 32 bits of microwatts are no evidence.
    let power = UInt64(fields.1) * 1_000
    table.append(
      AcpiPerformanceState(
        frequencyHz: UInt64(fields.0) * 1_000_000,
        powerMicrowatts: power <= UInt64(UInt32.max) ? UInt32(power) : 0,
        transitionLatencyUS: fields.2, busMasterLatencyUS: fields.3, control: fields.4,
        status: fields.5, firmwareIndex: UInt32(position)))
  }
  // Firmware lists the fastest first; the lookup wants the slowest first.
  table.sort { $0.frequencyHz < $1.frequencyHz }
  for index in 1..<table.count where table[index].frequencyHz == table[index - 1].frequencyHz {
    return false
  }
  return true
}

/// The control and status registers of a `_PCT` package.
private func controlRegisters<Host: AcpiHost>(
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

/// The one entry of a `_PSD` package.
private func performanceDomain<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> AcpiPerformanceDomain? {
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
  return AcpiPerformanceDomain(domain: domain, coordination: coordination, processorCount: count)
}

// MARK: _CPC

/// Re-evaluate one processor node's own `_CPC` object.
///
/// This is the runtime counterpart of the boot-time scan in
/// `acpiPerformanceStates`: after processor Notify 0x83 or 0x85 the event
/// composition evaluates the object again and passes the complete replacement
/// to `AcpiPerformanceEventTable.refreshCollaborative`. Success(nil) means
/// the processor has no `_CPC`; a present object that cannot be evaluated is
/// `.evaluation`, and one whose shape or value vocabulary violates the same
/// revision 1...3 contract enforced at boot is `.malformedTable`. AML
/// evaluation may allocate and may run firmware control methods, so this is
/// notifier/boot composition rather than scheduler or interrupt machinery.
public func acpiEvaluateCollaborativeControl<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, node: AcpiNodeID
) -> Result<AcpiCollaborativeControl?, AcpiPerformanceFailure> {
  switch acpi.ownValue(node, acpiName("_CPC")) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard let control = collaborativeControl(&acpi, value) else {
      return .failure(.malformedTable)
    }
    return .success(control)
  }
}

/// A `_CPC` package: the entry count, the revision, then the entries of that
/// revision (17, 21 or 23 elements for revisions 1, 2 and 3). Nil when it is
/// not that, an entry is neither a 32-bit integer nor a register, a
/// performance level or counter the specification requires is missing, or
/// the stated levels are out of order.
private func collaborativeControl<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> AcpiCollaborativeControl? {
  guard case .package(let package) = value, package.elements.count >= 2,
    let counted = acpi.plain(package.elements[0]), case .integer(let count) = counted,
    count == UInt64(package.elements.count),
    let revisionValue = acpi.plain(package.elements[1]), case .integer(let revision) = revisionValue
  else { return nil }
  switch (revision, count) {
  case (1, 17), (2, 21), (3, 23): break
  default: return nil
  }
  var entries: [AcpiPerformanceValue] = []
  entries.reserveCapacity(package.elements.count)
  for index in 0..<package.elements.count {
    guard let plain = acpi.plain(package.elements[index]) else { return nil }
    switch plain {
    case .integer(let integer):
      guard integer <= UInt64(UInt32.max) else { return nil }
      entries.append(.value(UInt32(integer)))
    case .buffer(let buffer):
      guard let register = AcpiRegister(buffer.bytes) else { return nil }
      let made = AcpiPerformanceRegister(register)
      entries.append(made.isNull ? .absent : .register(made))
    default: return nil
    }
  }
  /// An entry firmware may leave out: a null register or a zero.
  func optional(_ index: Int) -> AcpiPerformanceValue {
    guard index < entries.count else { return .absent }
    if case .value(0) = entries[index] { return .absent }
    return entries[index]
  }
  /// ACPI defines several `_CPC` entries as register descriptors rather than
  /// scalar evidence. Integer zero is still accepted as the historical
  /// unsupported marker because it carries no writable value; any other
  /// integer where only hardware register access can mean anything is
  /// malformed rather than silently recast as a scalar.
  func optionalRegister(_ index: Int) -> AcpiPerformanceValue? {
    switch optional(index) {
    case .absent: return .absent
    case .register: return optional(index)
    case .value: return nil
    }
  }
  /// Integer evidence is a DWORD and therefore satisfies every scalar field
  /// width ACPI states in terms of bits. Width validation here is for
  /// register descriptors; unsupported/null entries carry no width.
  func registerWidth(_ value: AcpiPerformanceValue, in widths: ClosedRange<UInt8>) -> Bool {
    guard case .register(let register) = value else { return true }
    return widths.contains(register.bitWidth)
  }
  func registerWidth(_ value: AcpiPerformanceValue, atLeast minimum: UInt8) -> Bool {
    guard case .register(let register) = value else { return true }
    return register.bitWidth >= minimum
  }

  let highest = optional(2)
  let nominal = optional(3)
  let lowestNonlinear = optional(4)
  let lowest = optional(5)
  guard highest != .absent, nominal != .absent, lowestNonlinear != .absent, lowest != .absent,
    case .register(let reference) = entries[13], case .register(let delivered) = entries[14],
    let guaranteed = optionalRegister(6), let desired = optionalRegister(7),
    let minimum = optionalRegister(8), let maximum = optionalRegister(9),
    let reductionTolerance = optionalRegister(10), let timeWindow = optionalRegister(11),
    let performanceLimited = optionalRegister(15), let enable = optionalRegister(16),
    let activityWindow = optionalRegister(18), let energyPreference = optionalRegister(19)
  else { return nil }
  let autonomousSelection = optional(17)
  let wraparound = optional(12)
  let referencePerformance = optional(20)
  let lowestFrequency = optional(21)
  let nominalFrequency = optional(22)
  guard registerWidth(highest, in: 8...32), registerWidth(nominal, in: 8...32),
    registerWidth(lowestNonlinear, in: 8...32), registerWidth(lowest, in: 8...32),
    registerWidth(guaranteed, in: 8...32), registerWidth(desired, in: 8...32),
    registerWidth(minimum, in: 8...32), registerWidth(maximum, in: 8...32),
    registerWidth(reductionTolerance, in: 8...32), registerWidth(timeWindow, in: 8...32),
    registerWidth(performanceLimited, atLeast: 2), registerWidth(enable, atLeast: 1),
    registerWidth(autonomousSelection, atLeast: 1), registerWidth(activityWindow, in: 10...10),
    registerWidth(energyPreference, in: 4...8), registerWidth(referencePerformance, in: 8...32),
    registerWidth(lowestFrequency, in: 32...32), registerWidth(nominalFrequency, in: 32...32),
    reference.bitWidth == 32 || reference.bitWidth == 64,
    delivered.bitWidth == 32 || delivered.bitWidth == 64
  else { return nil }
  // Minimum and Maximum Performance are one optional facility in ACPI: the
  // platform implements both or neither, never one half of the bounds pair.
  guard (minimum == .absent) == (maximum == .absent) else { return nil }
  if case .value(let selection) = autonomousSelection {
    guard selection <= 1 else { return nil }
  }
  if case .register(let wraparoundRegister) = wraparound {
    guard wraparoundRegister.bitWidth == 32 || wraparoundRegister.bitWidth == 64 else { return nil }
  }
  // Desired Performance can be absent only in the autonomous-selection form
  // ACPI defines. Whether the machine also negotiated CPPC2 through `_OSC` is
  // composition evidence joined by `desiredPerformanceMayBeAbsent`, but
  // without even the integer-one autonomous marker there is no possible valid
  // absent-desired package.
  guard desired != .absent || autonomousSelection == .value(1) else { return nil }
  // Lowest ≤ lowest nonlinear ≤ nominal ≤ highest, wherever two neighbours
  // are both stated as numbers.
  let levels = [lowest, lowestNonlinear, nominal, highest]
  var previous: UInt32 = 0
  for level in levels {
    guard let stated = level.stated else { continue }
    guard stated >= previous else { return nil }
    previous = stated
  }
  return AcpiCollaborativeControl(
    revision: UInt8(revision), highestPerformance: highest, nominalPerformance: nominal,
    lowestNonlinearPerformance: lowestNonlinear, lowestPerformance: lowest,
    guaranteedPerformance: guaranteed, desiredPerformance: desired,
    minimumPerformance: minimum, maximumPerformance: maximum,
    performanceReductionTolerance: reductionTolerance, timeWindow: timeWindow,
    counterWraparoundTime: wraparound, referenceCounter: reference,
    deliveredCounter: delivered, performanceLimited: performanceLimited, enable: enable,
    autonomousSelectionEnable: autonomousSelection, autonomousActivityWindow: activityWindow,
    energyPerformancePreference: energyPreference, referencePerformance: referencePerformance,
    lowestFrequencyMHz: lowestFrequency, nominalFrequencyMHz: nominalFrequency)
}
