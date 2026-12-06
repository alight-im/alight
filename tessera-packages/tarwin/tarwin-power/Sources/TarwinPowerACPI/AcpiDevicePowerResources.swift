import TarwinFirmware

// ACPI device power-resource state evidence. `_PR0` through `_PR3` are the
// firmware's exact lists of power resources a device needs in each D-state.
// DeviceKit's inventory uses their existence to form its power-state mask;
// this reader preserves their contents so a power plane can order and retain
// the rails rather than treating a present method as a boolean.

/// The power resources one ACPI device needs in one device power state.
///
/// `state` is the D-state number named by the object: 0 for `_PR0` through 3
/// for `_PR3`. References are in firmware order in the flat caller-pinned
/// slice `powerResourceStart ..< powerResourceStart + powerResourceCount`.
/// An empty package is exact evidence and produces a row with count zero:
/// presence of `_PRn` is itself part of ACPI's power-state vocabulary.
public struct AcpiDevicePowerResourceList: Equatable, Sendable {
  /// The device whose `_PRn` object this row decoded.
  public let node: AcpiNodeID
  /// Device power state number, 0 through 3.
  public let state: UInt8
  /// Start of this list in the caller's power-resource output.
  public let powerResourceStart: Int
  /// Number of initialized power-resource references in the list.
  public let powerResourceCount: Int

  public init(
    node: AcpiNodeID, state: UInt8, powerResourceStart: Int, powerResourceCount: Int
  ) {
    self.node = node
    self.state = state
    self.powerResourceStart = powerResourceStart
    self.powerResourceCount = powerResourceCount
  }
}

/// How much caller-pinned output `acpiDevicePowerResources` filled.
public struct AcpiDevicePowerResourceTables: Equatable, Sendable {
  /// Initialized leading elements of the list row output.
  public let listCount: Int
  /// Initialized leading elements of the flat power-resource reference output.
  public let referenceCount: Int

  public init(listCount: Int, referenceCount: Int) {
    self.listCount = listCount
    self.referenceCount = referenceCount
  }
}

/// Why ACPI device power-resource state evidence could not be read.
public enum AcpiDevicePowerResourceFailure: UInt8, Equatable, Sendable, Error {
  /// A `_PR0`…`_PR3` object exists but could not be evaluated.
  case evaluation = 1
  /// A `_PR0`…`_PR3` object is not a package of references to namespace
  /// power resources.
  case malformedPowerResources = 2
  /// The caller's list or power-reference output is too small.
  case capacity = 3
}

private struct PendingPowerResourceList {
  let node: AcpiNodeID
  let state: UInt8
  var resources: [AcpiNodeID]
}

private func acpiPowerStateReferenceNode<Host: AcpiHost>(
  _ value: AcpiValue, in acpi: inout AcpiInterpreter<Host>
) -> AcpiNodeID? {
  guard case .reference(let reference) = value else { return nil }
  switch reference {
  case .node(let node): return acpi.path(of: node) == nil ? nil : node
  case .unresolved(let path, let scope): return acpi.lookup(path.bytes, from: scope)
  case .local(_, _), .argument(_, _), .element(_, _), .byte(_, _): return nil
  }
}

private func acpiPowerResourceStateName(_ state: UInt8) -> [UInt8] {
  switch state {
  case 0: return acpiName("_PR0")
  case 1: return acpiName("_PR1")
  case 2: return acpiName("_PR2")
  default: return acpiName("_PR3")
  }
}

private func acpiPowerResourceStateList<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID, state: UInt8
) -> Result<PendingPowerResourceList?, AcpiDevicePowerResourceFailure> {
  switch acpi.ownValue(node, acpiPowerResourceStateName(state)) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard case .package(let package) = value else { return .failure(.malformedPowerResources) }
    var row = PendingPowerResourceList(node: node, state: state, resources: [])
    row.resources.reserveCapacity(package.elements.count)
    for element in package.elements {
      guard let resource = acpiPowerStateReferenceNode(element, in: &acpi),
        acpi.kind(of: resource) == .powerResource
      else { return .failure(.malformedPowerResources) }
      row.resources.append(resource)
    }
    return .success(row)
  }
}

/// Read every ACPI device's `_PR0`…`_PR3` power-resource lists in namespace
/// order, with D-state order inside each device.
///
/// On success `lists` receives one row for each object that exists, including
/// a row for an empty package, and `powerResources` receives the flat
/// references those rows point into. Every element must resolve to a namespace
/// `PowerResource` object; a device reference, integer or unresolved name is
/// malformed rather than silently dropped. Methods are evaluated at most once
/// each. No `_PSn` method is executed here: resource lists are topology and
/// retention evidence, while power-state control methods are effects owned by
/// the device transition composition.
///
/// The interpreter allocates, and validation uses bounded temporary arrays of
/// the same cold-boot character, but caller output remains fixed and atomic:
/// the whole namespace shape validates before the first output byte is
/// written, and capacity or malformed firmware leaves both output buffers
/// untouched. Run this at boot or firmware-table reload composition, never on
/// an interrupt or idle path.
public func acpiDevicePowerResources<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  lists: UnsafeMutableBufferPointer<AcpiDevicePowerResourceList>,
  powerResources: UnsafeMutableBufferPointer<AcpiNodeID>
) -> Result<AcpiDevicePowerResourceTables, AcpiDevicePowerResourceFailure> {
  var pending: [PendingPowerResourceList] = []
  var referenceCount = 0
  for node in acpi.namespaceObjects(where: { $0 == .device }) {
    for state in UInt8(0)...UInt8(3) {
      switch acpiPowerResourceStateList(&acpi, device: node, state: state) {
      case .success(.none): continue
      case .success(.some(let row)):
        referenceCount += row.resources.count
        pending.append(row)
      case .failure(let failure): return .failure(failure)
      }
    }
  }

  guard pending.count <= lists.count, referenceCount <= powerResources.count else {
    return .failure(.capacity)
  }
  var referenceAt = 0
  for (listIndex, row) in pending.enumerated() {
    let start = referenceAt
    for resource in row.resources {
      powerResources.initializeElement(at: referenceAt, to: resource)
      referenceAt += 1
    }
    lists.initializeElement(
      at: listIndex,
      to: AcpiDevicePowerResourceList(
        node: row.node, state: row.state,
        powerResourceStart: start, powerResourceCount: row.resources.count))
  }
  return .success(
    AcpiDevicePowerResourceTables(listCount: pending.count, referenceCount: referenceCount))
}
