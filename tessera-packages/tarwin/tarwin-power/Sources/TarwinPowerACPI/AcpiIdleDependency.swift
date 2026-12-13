import TarwinFirmware

// ACPI C-state dependencies (ACPI 6.5 §8.4.1.2, Tarwin §26.1 and §12.7's
// idle-state input). `_CSD` declares which `_CST` entries have cross-processor
// dependencies. One object is a variable-length list, one C-state may belong
// to several dependency domains, and every entry carries the zero-based index
// of the C-state entry in its processor's `_CST` list. The decoder preserves
// that vocabulary exactly; how a coordination kind constrains idle selection
// remains scheduler composition.

/// One `_CSD` dependency statement.
///
/// `cStateIndex` is the zero-based position in the processor's `_CST` state
/// list, not counting that object's leading state-count element. ACPI's
/// example therefore uses index one for the second, C2-type, state. The
/// coordination meanings for idle are: `softwareAll` requires every processor
/// of the domain to request the state before any enters it, `softwareAny`
/// lets a transition initiated on any processor act for the domain, and
/// `hardwareAll` means each processor enters by itself and hardware resolves
/// the domain's state. `processorCount` is how many processors firmware puts
/// in the domain, including any the kernel does not run.
public struct AcpiIdleDependencyEntry: Equatable, Sendable {
  public let cStateIndex: UInt32
  public let domain: UInt32
  public let coordination: AcpiPerformanceCoordination
  public let processorCount: UInt32

  public init(
    cStateIndex: UInt32, domain: UInt32,
    coordination: AcpiPerformanceCoordination, processorCount: UInt32
  ) {
    self.cStateIndex = cStateIndex
    self.domain = domain
    self.coordination = coordination
    self.processorCount = processorCount
  }
}

/// What one kernel CPU's processor object says about idle-state dependency.
public struct AcpiIdleDependency: Equatable, Sendable {
  /// The processor's namespace node, so the composition can join this row
  /// with the idle tables `acpiIdleStates` decoded for the same CPU.
  public let node: AcpiNodeID
  /// The half-open slice of the flat dependency output belonging to this CPU,
  /// in the firmware order of its `_CSD` object. The count is zero when the
  /// object is absent or empty, meaning independent idle entry for every
  /// C-state.
  public let dependencyStart: Int
  public let dependencyCount: Int

  public init(node: AcpiNodeID, dependencyStart: Int, dependencyCount: Int) {
    self.node = node
    self.dependencyStart = dependencyStart
    self.dependencyCount = dependencyCount
  }
}

/// How much fixed output `acpiIdleDependencyDomains` published.
public struct AcpiIdleDependencyTables: Equatable, Sendable {
  /// Initialized leading elements of the CPU-row output.
  public let cpuCount: Int
  /// Initialized leading elements of the flat dependency output.
  public let dependencyCount: Int

  public init(cpuCount: Int, dependencyCount: Int) {
    self.cpuCount = cpuCount
    self.dependencyCount = dependencyCount
  }
}

/// Why an ACPI namespace gave no idle-dependency tables.
public enum AcpiIdleDependencyFailure: UInt8, Equatable, Sendable, Error {
  /// A CPU the kernel runs has no processor object with its `_UID`, or two
  /// objects have it.
  case processors = 1
  /// A processor's `_CSD`, or the `_CST` it indexes, could not be evaluated.
  case evaluation = 2
  /// `_CSD` is not the package the specification defines, one of its indexes
  /// has no `_CST` entry, or the processors of one C-state dependency domain
  /// disagree about the domain.
  case malformedTable = 3
  /// The caller's storage is too small for the CPUs or dependency rows.
  case capacity = 4
}

private struct PendingAcpiIdleDependency {
  let node: AcpiNodeID
  var entries: [AcpiIdleDependencyEntry]
}

private struct AcpiIdleDependencyKey: Hashable {
  let cStateIndex: UInt32
  let domain: UInt32
}

private struct AcpiIdleDependencyTally {
  let coordination: AcpiPerformanceCoordination
  let processorCount: UInt32
  var kernelCPUs: Set<Int>
}

/// The declared number of entries in one processor's `_CST` package. This is
/// structural validation of the object `_CSD` indexes, not the platform's
/// later decision about which of those entries the processor can enter.
private func acpiCStateEntryCount<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> Int? {
  guard case .package(let package) = value, package.elements.count >= 1,
    let counted = acpi.plain(package.elements[0]), case .integer(let count) = counted,
    count == UInt64(package.elements.count - 1)
  else { return nil }
  var registers: Set<AcpiCStateRegisterAddress> = []
  registers.reserveCapacity(package.elements.count - 1)
  for index in 1..<package.elements.count {
    guard let element = acpi.plain(package.elements[index]), case .package(let state) = element,
      state.elements.count == 4,
      let registerValue = acpi.plain(state.elements[0]), case .buffer(let buffer) = registerValue,
      let typeValue = acpi.plain(state.elements[1]), let type = acpiUInt32(typeValue),
      type >= 1, type <= 3,
      let latencyValue = acpi.plain(state.elements[2]), let latency = acpiUInt32(latencyValue),
      latency <= UInt32(UInt16.max),
      let powerValue = acpi.plain(state.elements[3]), acpiUInt32(powerValue) != nil,
      let register = AcpiRegister(buffer.bytes),
      registers.insert(AcpiCStateRegisterAddress(register)).inserted
    else { return nil }
  }
  return Int(count)
}

/// The entries of one `_CSD` object. Every subpackage has six entries: the
/// count six, revision zero, domain, coordination type, processor count and
/// the zero-based `_CST` entry index, without yet applying that count. An
/// empty outer package is exact evidence of no dependencies.
private func acpiIdleDependencyEntries<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> [AcpiIdleDependencyEntry]? {
  guard case .package(let package) = value else { return nil }

  var entries: [AcpiIdleDependencyEntry] = []
  entries.reserveCapacity(package.elements.count)
  for element in package.elements {
    guard let dependency = acpi.plain(element), case .package(let row) = dependency,
      row.elements.count == 6,
      let counted = acpi.plain(row.elements[0]), case .integer(6) = counted,
      let revision = acpi.plain(row.elements[1]), case .integer(0) = revision,
      let domainValue = acpi.plain(row.elements[2]), let domain = acpiUInt32(domainValue),
      let typeValue = acpi.plain(row.elements[3]), let type = acpiUInt32(typeValue),
      type <= UInt32(UInt8.max),
      let coordination = AcpiPerformanceCoordination(rawValue: UInt8(type)),
      let countValue = acpi.plain(row.elements[4]), let count = acpiUInt32(countValue),
      count != 0,
      let indexValue = acpi.plain(row.elements[5]), let cStateIndex = acpiUInt32(indexValue)
    else { return nil }
    entries.append(
      AcpiIdleDependencyEntry(
        cStateIndex: cStateIndex, domain: domain,
        coordination: coordination, processorCount: count))
  }
  return entries
}

/// Read every CPU's C-state dependencies from an ACPI namespace: each
/// processor's variable-length `_CSD`, validated against the `_CST` entries
/// its indexes name.
///
/// `processorUIDs` is the kernel's CPU order, as for `acpiIdleStates`. On
/// success the first `processorUIDs.count` elements of `cpus` are initialized
/// in that order and the first returned `dependencyCount` elements of
/// `dependencies` are initialized. Each CPU row names one contiguous slice of
/// that flat table in firmware order; duplicate statements remain duplicate
/// evidence, and one C-state may appear in several domains exactly as ACPI
/// permits. A processor without `_CSD`, or with an empty one, has no entries
/// and its idle entry is independent of every other processor.
///
/// Processors naming the same C-state index and dependency domain must agree
/// about coordination and processor count, and the number of distinct kernel
/// CPUs in one domain may not exceed the processor count firmware states.
/// Domain numbers are scoped by the C-state they describe: reuse of a number
/// for another C-state is another domain, not contradictory evidence. A
/// nonempty `_CSD` requires a structurally valid `_CST` on the same processor;
/// `_CSD` never applies to `_LPI` states.
///
/// The interpreter allocates, and so does this boot-time decoder. Every CPU
/// and domain is validated before the first output write, so failure leaves
/// the caller-pinned outputs untouched.
public func acpiIdleDependencyDomains<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, processorUIDs: [UInt64],
  cpus: UnsafeMutableBufferPointer<AcpiIdleDependency>,
  dependencies: UnsafeMutableBufferPointer<AcpiIdleDependencyEntry>
) -> Result<AcpiIdleDependencyTables, AcpiIdleDependencyFailure> {
  let cpuCount = processorUIDs.count
  guard cpuCount != 0, cpus.count >= cpuCount else { return .failure(.capacity) }
  guard let nodes = acpi.processorNodes(processorUIDs) else { return .failure(.processors) }

  var decoded: [PendingAcpiIdleDependency] = []
  decoded.reserveCapacity(cpuCount)
  var domains: [AcpiIdleDependencyKey: AcpiIdleDependencyTally] = [:]
  var dependencyCount = 0
  for cpu in 0..<cpuCount {
    let node = nodes[cpu]
    var entries: [AcpiIdleDependencyEntry] = []
    switch acpi.ownValue(node, acpiName("_CSD")) {
    case .failed: return .failure(.evaluation)
    case .absent: break
    case .value(let value):
      guard let decodedEntries = acpiIdleDependencyEntries(&acpi, value)
      else { return .failure(.malformedTable) }
      if !decodedEntries.isEmpty {
        let stateCount: Int?
        switch acpi.ownValue(node, acpiName("_CST")) {
        case .failed: return .failure(.evaluation)
        case .absent: stateCount = nil
        case .value(let cst):
          guard let count = acpiCStateEntryCount(&acpi, cst) else {
            return .failure(.malformedTable)
          }
          stateCount = count
        }
        guard let stateCount else { return .failure(.malformedTable) }
        for entry in decodedEntries where UInt64(entry.cStateIndex) >= UInt64(stateCount) {
          return .failure(.malformedTable)
        }
      }
      entries = decodedEntries
    }

    for entry in entries {
      let key = AcpiIdleDependencyKey(cStateIndex: entry.cStateIndex, domain: entry.domain)
      if var tally = domains[key] {
        guard tally.coordination == entry.coordination,
          tally.processorCount == entry.processorCount
        else { return .failure(.malformedTable) }
        tally.kernelCPUs.insert(cpu)
        domains[key] = tally
      } else {
        domains[key] = AcpiIdleDependencyTally(
          coordination: entry.coordination, processorCount: entry.processorCount,
          kernelCPUs: [cpu])
      }
    }
    dependencyCount += entries.count
    decoded.append(PendingAcpiIdleDependency(node: node, entries: entries))
  }

  for tally in domains.values where tally.kernelCPUs.count > Int(tally.processorCount) {
    return .failure(.malformedTable)
  }
  guard dependencyCount <= dependencies.count else { return .failure(.capacity) }

  var output = 0
  for cpu in 0..<cpuCount {
    let start = output
    for entry in decoded[cpu].entries {
      dependencies.initializeElement(at: output, to: entry)
      output += 1
    }
    cpus.initializeElement(
      at: cpu,
      to: AcpiIdleDependency(
        node: decoded[cpu].node, dependencyStart: start,
        dependencyCount: decoded[cpu].entries.count))
  }
  return .success(
    AcpiIdleDependencyTables(cpuCount: cpuCount, dependencyCount: dependencyCount))
}
