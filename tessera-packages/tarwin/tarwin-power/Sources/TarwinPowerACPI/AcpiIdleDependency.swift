import TarwinFirmware

// ACPI C-state dependencies (ACPI 6.5 §8.4.1.2, Tarwin §26.1 and §12.7's
// idle-state input). `_CSD` declares that a processor's idle-state entry
// must be coordinated with other processors of one domain: without this
// evidence a composition either serializes idle entry machine-wide (never
// overlapping independent sleeps) or enters states independently where
// firmware said hardware coordinates them. The decoder preserves the exact
// domain vocabulary rather than reducing it to a boolean.

/// A processor's `_CSD` entry. `_CSD` uses the same coordination vocabulary
/// as `_PSD` and `_TSD`, represented here by `AcpiPerformanceCoordination`.
///
/// For idle the coordination means: `softwareAll` requires every processor
/// of the domain to request the state before any enters it, `softwareAny`
/// lets one processor's entry act for the domain, and `hardwareAll` means
/// each processor enters by itself and hardware resolves the domain's state.
/// Which meaning constrains the scheduler's idle selection is composition
/// knowledge; what the decoder owes it is the exact firmware statement.
public struct AcpiIdleDependencyDomain: Equatable, Sendable {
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

/// What one kernel CPU's processor object says about idle-state dependency.
public struct AcpiIdleDependency: Equatable, Sendable {
  /// The processor's namespace node, so the composition can join this row
  /// with the idle tables `acpiIdleStates` decoded for the same CPU.
  public let node: AcpiNodeID
  /// The CPU's `_CSD` domain; nil when the processor declares none and its
  /// idle entry is independent of every other processor.
  public let domain: AcpiIdleDependencyDomain?

  public init(node: AcpiNodeID, domain: AcpiIdleDependencyDomain?) {
    self.node = node
    self.domain = domain
  }
}

/// Why an ACPI namespace gave no idle-dependency tables.
public enum AcpiIdleDependencyFailure: UInt8, Equatable, Sendable, Error {
  /// A CPU the kernel runs has no processor object with its `_UID`, or two
  /// objects have it.
  case processors = 1
  /// A processor's `_CSD` could not be evaluated.
  case evaluation = 2
  /// `_CSD` is not the package the specification defines, or the processors
  /// of one domain disagree about the domain.
  case malformedTable = 3
  /// The caller's storage is too small for the CPUs.
  case capacity = 4
}

private struct AcpiIdleDependencyTally {
  let entry: AcpiIdleDependencyDomain
  var kernelCPUs: UInt32
}

/// The one entry of a `_CSD` package, in the same shape as `_PSD`/`_TSD`:
/// a count of five, revision zero, the domain, the coordination type and
/// how many processors the domain holds.
private func idleDependencyDomain<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> AcpiIdleDependencyDomain? {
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
  return AcpiIdleDependencyDomain(
    domain: domain, coordination: coordination, processorCount: count)
}

/// Read every CPU's C-state dependency from an ACPI namespace: each
/// processor's `_CSD`, validated as one domain statement per processor.
///
/// `processorUIDs` is the kernel's CPU order, as for `acpiIdleStates`. On
/// success the first `processorUIDs.count` elements of `cpus` are
/// initialized, one per kernel CPU in the same order, and the answer is
/// their count. A processor without `_CSD` has no domain: its idle entry
/// depends on no other processor. Two processors naming one domain must
/// agree about it exactly, and a domain may not hold more kernel CPUs than
/// firmware says it has processors; either failure is malformed because a
/// contradiction about coordination cannot be safely resolved by guessing
/// which processor is right.
///
/// The interpreter allocates, and so does this boot-time decoder. Every CPU
/// and domain is validated before the first output write, so failure leaves
/// the caller-pinned output untouched.
public func acpiIdleDependencyDomains<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, processorUIDs: [UInt64],
  cpus: UnsafeMutableBufferPointer<AcpiIdleDependency>
) -> Result<Int, AcpiIdleDependencyFailure> {
  let cpuCount = processorUIDs.count
  guard cpuCount != 0, cpus.count >= cpuCount else { return .failure(.capacity) }
  guard let nodes = acpi.processorNodes(processorUIDs) else { return .failure(.processors) }

  var decoded: [AcpiIdleDependency] = []
  decoded.reserveCapacity(cpuCount)
  var domains: [UInt32: AcpiIdleDependencyTally] = [:]
  for cpu in 0..<cpuCount {
    let node = nodes[cpu]
    var domain: AcpiIdleDependencyDomain?
    switch acpi.ownValue(node, acpiName("_CSD")) {
    case .failed: return .failure(.evaluation)
    case .absent: break
    case .value(let value):
      guard let entry = idleDependencyDomain(&acpi, value) else {
        return .failure(.malformedTable)
      }
      if var tally = domains[entry.domain] {
        guard tally.entry == entry, tally.kernelCPUs < entry.processorCount else {
          return .failure(.malformedTable)
        }
        tally.kernelCPUs += 1
        domains[entry.domain] = tally
      } else {
        domains[entry.domain] = AcpiIdleDependencyTally(entry: entry, kernelCPUs: 1)
      }
      domain = entry
    }
    decoded.append(AcpiIdleDependency(node: node, domain: domain))
  }

  for cpu in 0..<cpuCount {
    cpus.initializeElement(at: cpu, to: decoded[cpu])
  }
  return .success(cpuCount)
}
