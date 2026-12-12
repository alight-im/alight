import TarwinFirmware

// ACPI low-power-idle resource dependencies (ACPI 6.5 §8.4.3.4). `_RDI`
// belongs to the singular root processor container and names the power
// resources that must already be off, or have no device reference, before an
// OS-initiated system-level LPI state is requested. The decoder preserves
// that evidence exactly: hierarchy admission, package indexing, firmware
// reference order and whether each resource is traditional or passive. It
// does not decide that an idle state may be entered, because that decision
// joins live device reference counts, power-resource state and the idle
// coordination mode the platform `_OSC` negotiation granted.

/// Whether a power resource in `_RDI` is controlled directly by OSPM or is
/// passive platform-managed evidence.
///
/// ACPI defines a passive power resource as one with no `_ON`, `_OFF` or
/// `_STA` method. A traditional resource has all three. A partial set is
/// neither the passive contract nor the complete traditional control surface
/// and is malformed dependency evidence.
public enum AcpiPowerResourceControlKind: UInt8, Equatable, Sendable {
  /// `_ON`, `_OFF` and `_STA` all exist as zero-argument control methods.
  case traditional = 0
  /// None of `_ON`, `_OFF` or `_STA` exists; the platform manages the
  /// resource through low-power-idle entry and OSPM can use only the device
  /// reference count as dependency evidence.
  case passive = 1
}

/// One power-resource reference inside one `_RDI` state package.
///
/// References remain in firmware order and duplicates remain duplicates:
/// ACPI gives no duplicate-removal rule, while exact order is evidence when
/// the machine audits firmware. The node is resolved in the loaded namespace
/// generation; the control kind is structural method evidence, not the
/// resource's live on/off state.
public struct AcpiIdleResourcePowerReference: Equatable, Sendable {
  public let node: AcpiNodeID
  public let control: AcpiPowerResourceControlKind

  public init(node: AcpiNodeID, control: AcpiPowerResourceControlKind) {
    self.node = node
    self.control = control
  }
}

/// The dependencies of one system-level `_LPI` state.
///
/// `systemStateIndex` is the zero-based position of the state package in the
/// root processor container's `_LPI` object. ACPI describes the first state
/// as state one, so the corresponding `_RDI` subpackage index is
/// `systemStateIndex + 1`; the public row uses the zero-based position that
/// indexing into the `_LPI` state evidence requires. Disabled `_LPI` entries
/// still occupy positions and therefore still have corresponding `_RDI`
/// packages. `powerResourceStart` and `powerResourceCount` select this row's
/// slice of the flat reference output; an empty package is exact evidence
/// and has count zero.
public struct AcpiIdleResourceDependency: Equatable, Sendable {
  public let systemStateIndex: Int
  public let powerResourceStart: Int
  public let powerResourceCount: Int

  public init(systemStateIndex: Int, powerResourceStart: Int, powerResourceCount: Int) {
    self.systemStateIndex = systemStateIndex
    self.powerResourceStart = powerResourceStart
    self.powerResourceCount = powerResourceCount
  }
}

/// How much fixed output `acpiIdleResourceDependencies` published.
public struct AcpiIdleResourceDependencyTables: Equatable, Sendable {
  /// The singular root processor container carrying `_RDI`, or nil when no
  /// supported root `_RDI` object exists. Non-root `_RDI` objects are ignored
  /// exactly as ACPI requires and do not make this non-nil.
  public let rootContainer: AcpiNodeID?
  /// Initialized leading elements of the dependency-row output.
  public let dependencyCount: Int
  /// Initialized leading elements of the flat power-reference output.
  public let referenceCount: Int

  public init(rootContainer: AcpiNodeID?, dependencyCount: Int, referenceCount: Int) {
    self.rootContainer = rootContainer
    self.dependencyCount = dependencyCount
    self.referenceCount = referenceCount
  }
}

/// Why ACPI low-power-idle resource dependencies could not be decoded.
public enum AcpiIdleResourceDependencyFailure: UInt8, Equatable, Sendable, Error {
  /// A CPU the kernel runs has no processor object with its `_UID`, or two
  /// objects have it.
  case processors = 1
  /// The root `_RDI` or `_LPI` object exists but could not be evaluated.
  case evaluation = 2
  /// The root `_RDI` shape, revision, cardinality, references or power
  /// resource control surface violates ACPI's contract.
  case malformedDependencies = 3
  /// Caller-pinned row or reference output is too small.
  case capacity = 4
  /// `_RDI` is present where ACPI cannot support it: the machine does not
  /// have exactly one top-level processor container, or that container does
  /// not encompass every kernel processor.
  case unsupportedHierarchy = 5
}

private struct PendingIdleDependency {
  let systemStateIndex: Int
  var resources: [AcpiIdleResourcePowerReference]
}

private func acpiIdleDependencyAbsent()
  -> Result<AcpiIdleResourceDependencyTables, AcpiIdleResourceDependencyFailure>
{
  .success(AcpiIdleResourceDependencyTables(rootContainer: nil, dependencyCount: 0, referenceCount: 0))
}

private func acpiIsProcessorContainer<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ node: AcpiNodeID
) -> Bool {
  acpi.kind(of: node) == .device
    && acpi.hardwareIdentifier(of: node, is: Array("ACPI0010".utf8))
}

/// Whether a power-resource object carries ACPI's exact zero-argument
/// traditional control methods. `_ON` is spelled in ACPI prose with three
/// significant letters and is the four-character namespace name `_ON_`.
private func acpiIdlePowerResourceControl<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, resource: AcpiNodeID
) -> AcpiPowerResourceControlKind? {
  var methodCount = 0
  for name in [acpiName("_OFF"), acpiName("_ON_"), acpiName("_STA")] {
    guard let method = acpi.ownObject(resource, name) else { continue }
    guard acpi.argumentCount(of: method) == 0 else { return nil }
    methodCount += 1
  }
  switch methodCount {
  case 0: return .passive
  case 3: return .traditional
  default: return nil
  }
}

/// Read the root processor container's `_RDI` into fixed rows and a flat
/// power-resource reference table.
///
/// `processorUIDs` is the kernel's CPU order, as in `acpiIdleStates`. When a
/// supported `_RDI` exists every one of those processors must be below the
/// singular top-level `ACPI0010` container carrying it. `_RDI` objects on
/// nested containers, leaf processors or ordinary devices are not evaluated:
/// ACPI explicitly requires OSPM to ignore them. More than one top-level
/// processor container, or a root that does not encompass the machine's
/// processors, makes present container `_RDI` evidence unsupported rather
/// than partially usable.
///
/// The root `_RDI` package is revision zero followed by exactly as many
/// dependency packages as the root container's `_LPI` package has state
/// entries, including disabled entries. Every element of a dependency
/// package must resolve to a namespace `PowerResource` object. The decoder
/// also validates the passive/traditional boundary: either none of `_ON`,
/// `_OFF` and `_STA` exists (passive) or all three exist as zero-argument
/// methods (traditional). Live state, reference counting, demotion in a
/// platform-coordinated machine and enforcement in an OS-initiated machine
/// remain composition responsibilities.
///
/// The whole hierarchy and package validate before the first output element
/// is initialized. Capacity and malformed-firmware failures therefore leave
/// both caller-pinned outputs untouched. Evaluation and validation allocate
/// as the AML interpreter does and belong to cold boot or firmware-table
/// reload composition, never to the idle path.
public func acpiIdleResourceDependencies<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, processorUIDs: [UInt64],
  dependencies: UnsafeMutableBufferPointer<AcpiIdleResourceDependency>,
  powerResources: UnsafeMutableBufferPointer<AcpiIdleResourcePowerReference>
) -> Result<AcpiIdleResourceDependencyTables, AcpiIdleResourceDependencyFailure> {
  var roots: [AcpiNodeID] = []
  var rootsWithDependencies = 0
  // `namespaceObjects` is a preorder walk, so the nearest container known at
  // a parent can be inherited by every child in one pass. Deep hierarchies
  // therefore cost nodes, not nodes times depth.
  var nearestContainer: [AcpiNodeID: AcpiNodeID] = [:]
  for node in acpi.namespaceObjects(where: { _ in true }) {
    let inherited = acpi.parent(of: node).flatMap { nearestContainer[$0] }
    guard acpi.kind(of: node) == .device, acpiIsProcessorContainer(&acpi, node) else {
      if let inherited { nearestContainer[node] = inherited }
      continue
    }
    if inherited == nil {
      roots.append(node)
      if acpi.ownObject(node, acpiName("_RDI")) != nil { rootsWithDependencies += 1 }
    }
    nearestContainer[node] = node
  }

  guard roots.count <= 1 else {
    if rootsWithDependencies == 0 {
      return acpiIdleDependencyAbsent()
    }
    return .failure(.unsupportedHierarchy)
  }
  guard let root = roots.first, acpi.ownObject(root, acpiName("_RDI")) != nil else {
    // Without the singular root object every other `_RDI` is at a node ACPI
    // tells OSPM to ignore. The machine has no resource-dependency evidence.
    return acpiIdleDependencyAbsent()
  }

  guard !processorUIDs.isEmpty, let processors = acpi.processorNodes(processorUIDs) else {
    return .failure(.processors)
  }
  // Prove containment once per namespace node, not once per processor at
  // every depth. A negative answer is as cacheable as a positive one because
  // the root and parent links are immutable for this loaded-table generation.
  var belowRoot: [AcpiNodeID: Bool] = [:]
  for processor in processors {
    var path: [AcpiNodeID] = []
    var cursor = processor
    var contained = false
    while true {
      if let cached = belowRoot[cursor] {
        contained = cached
        break
      }
      if cursor == root {
        contained = true
        break
      }
      path.append(cursor)
      guard let parent = acpi.parent(of: cursor) else { break }
      cursor = parent
    }
    for node in path { belowRoot[node] = contained }
    guard contained else { return .failure(.unsupportedHierarchy) }
  }

  let stateCount: Int
  switch acpi.ownValue(root, acpiName("_LPI")) {
  case .failed: return .failure(.evaluation)
  case .absent: return .failure(.malformedDependencies)
  case .value(let lpi):
    guard let count = acpiLowPowerIdleEntryCount(&acpi, lpi) else {
      return .failure(.malformedDependencies)
    }
    stateCount = count
  }

  var pending: [PendingIdleDependency] = []
  var referenceCount = 0
  switch acpi.ownValue(root, acpiName("_RDI")) {
  case .failed: return .failure(.evaluation)
  case .absent: return acpiIdleDependencyAbsent()
  case .value(let value):
    guard case .package(let package) = value, package.elements.count == stateCount + 1,
      let revision = acpi.plain(package.elements[0]), case .integer(0) = revision
    else { return .failure(.malformedDependencies) }
    pending.reserveCapacity(stateCount)
    for position in 0..<stateCount {
      guard let element = acpi.plain(package.elements[position + 1]),
        case .package(let resourcePackage) = element
      else { return .failure(.malformedDependencies) }
      var row = PendingIdleDependency(
        systemStateIndex: position, resources: [])
      row.resources.reserveCapacity(resourcePackage.elements.count)
      for reference in resourcePackage.elements {
        guard let resource = acpi.acpiPackageObjectNode(reference),
          acpi.kind(of: resource) == .powerResource,
          let control = acpiIdlePowerResourceControl(&acpi, resource: resource)
        else { return .failure(.malformedDependencies) }
        row.resources.append(
          AcpiIdleResourcePowerReference(node: resource, control: control))
      }
      referenceCount += row.resources.count
      pending.append(row)
    }
  }

  guard pending.count <= dependencies.count, referenceCount <= powerResources.count else {
    return .failure(.capacity)
  }
  var referenceAt = 0
  for (rowIndex, row) in pending.enumerated() {
    let start = referenceAt
    for reference in row.resources {
      powerResources.initializeElement(at: referenceAt, to: reference)
      referenceAt += 1
    }
    dependencies.initializeElement(
      at: rowIndex,
      to: AcpiIdleResourceDependency(
        systemStateIndex: row.systemStateIndex,
        powerResourceStart: start,
        powerResourceCount: row.resources.count))
  }
  return .success(
    AcpiIdleResourceDependencyTables(
      rootContainer: root, dependencyCount: pending.count, referenceCount: referenceCount))
}
