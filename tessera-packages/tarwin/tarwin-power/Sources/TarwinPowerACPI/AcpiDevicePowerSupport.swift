import TarwinFirmware

// ACPI enumeration and reset power-resource topology (ACPI 6.5 §7.3.12 and
// §7.3.26). `_PRE` names the rails enumeration power requires and `_PRR`
// names the one reset power resource. These are exact topology facts: the
// decoder validates references and method shape but performs no power or
// reset transition itself.

/// Which device power-management surface a resource list came from.
public enum AcpiDevicePowerSupportKind: UInt8, Equatable, Sendable {
  /// `_PRE`: resources that must be on while a parent bus enumerates the
  /// device. An empty package is exact firmware evidence and keeps a row.
  case enumeration = 0
  /// `_PRR`: the single reset power resource. ACPI requires exactly one
  /// reference in this row.
  case reset = 1
}

/// The power resources one ACPI device names for enumeration or reset.
///
/// References are in firmware order in the flat caller-pinned slice
/// `powerResourceStart ..< powerResourceStart + powerResourceCount`.
/// Duplicates are preserved because ACPI does not give the list set
/// semantics. Rows are canonical rather than firmware-property ordered:
/// namespace device order, with the device's `_PRE` row before its `_PRR`
/// row when both exist.
public struct AcpiDevicePowerSupportList: Equatable, Sendable {
  /// The device whose `_PRE` or `_PRR` object this row decoded.
  public let node: AcpiNodeID
  /// Which object produced the row.
  public let kind: AcpiDevicePowerSupportKind
  /// Start of this list in the caller's power-resource output.
  public let powerResourceStart: Int
  /// Number of initialized power-resource references in the list.
  public let powerResourceCount: Int

  public init(
    node: AcpiNodeID, kind: AcpiDevicePowerSupportKind,
    powerResourceStart: Int, powerResourceCount: Int
  ) {
    self.node = node
    self.kind = kind
    self.powerResourceStart = powerResourceStart
    self.powerResourceCount = powerResourceCount
  }
}

/// How much caller-pinned output `acpiDevicePowerSupportResources` filled.
public struct AcpiDevicePowerSupportTables: Equatable, Sendable {
  /// Initialized leading elements of the list row output.
  public let listCount: Int
  /// Initialized leading elements of the flat power-resource reference output.
  public let referenceCount: Int

  public init(listCount: Int, referenceCount: Int) {
    self.listCount = listCount
    self.referenceCount = referenceCount
  }
}

/// Why ACPI enumeration/reset power-resource evidence could not be read.
public enum AcpiDevicePowerSupportFailure: UInt8, Equatable, Sendable, Error {
  /// A `_PRE` or `_PRR` object exists but could not be evaluated.
  case evaluation = 1
  /// `_PRE` is not a package of power-resource references, `_PRR` is not a
  /// one-element package containing a power-resource reference, or that reset
  /// resource does not provide ACPI's zero-argument `_RST` method object.
  case malformedPowerResources = 2
  /// The caller's list or power-reference output is too small.
  case capacity = 3
}

private struct PendingPowerSupportList {
  let node: AcpiNodeID
  let kind: AcpiDevicePowerSupportKind
  var resources: [AcpiNodeID]
}

private func acpiPowerSupportReferences<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, object value: AcpiValue
) -> [AcpiNodeID]? {
  guard case .package(let package) = value else { return nil }
  var resources: [AcpiNodeID] = []
  resources.reserveCapacity(package.elements.count)
  for element in package.elements {
    guard let resource = acpi.acpiPackageObjectNode(element),
      acpi.kind(of: resource) == .powerResource
    else { return nil }
    resources.append(resource)
  }
  return resources
}

private func acpiEnumerationPowerList<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID
) -> Result<PendingPowerSupportList?, AcpiDevicePowerSupportFailure> {
  switch acpi.ownValue(node, acpiName("_PRE")) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard let resources = acpiPowerSupportReferences(&acpi, object: value) else {
      return .failure(.malformedPowerResources)
    }
    return .success(PendingPowerSupportList(node: node, kind: .enumeration, resources: resources))
  }
}

private func acpiResetPowerList<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID
) -> Result<PendingPowerSupportList?, AcpiDevicePowerSupportFailure> {
  switch acpi.ownValue(node, acpiName("_PRR")) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard case .package(let package) = value, package.elements.count == 1,
      let resource = acpi.acpiPackageObjectNode(package.elements[0]),
      acpi.kind(of: resource) == .powerResource,
      let reset = acpi.ownObject(resource, acpiName("_RST")),
      acpi.argumentCount(of: reset) == 0
    else { return .failure(.malformedPowerResources) }
    return .success(PendingPowerSupportList(node: node, kind: .reset, resources: [resource]))
  }
}

/// Read every ACPI device's `_PRE` and `_PRR` power-resource topology.
///
/// On success `lists` receives one row for each object that exists and
/// `powerResources` receives the flat references those rows point into. An
/// empty `_PRE` package is preserved as an empty enumeration row. `_PRR` is
/// stricter because ACPI defines it as a single-element package naming a
/// power resource that implements `_RST`; every other shape is malformed
/// firmware evidence rather than a device with no usable reset surface.
/// Encoded package references use AML's root, caret, multi-name,
/// upward-search and forward-reference semantics through the same resolver
/// as the wake and D-state resource decoders.
///
/// The interpreter allocates while evaluating firmware methods, so this is
/// boot or firmware-table-reload composition work rather than an interrupt
/// or transition hot path. Caller output remains fixed and atomic: the whole
/// namespace validates before the first output byte is written, and capacity
/// or malformed firmware leaves both output buffers untouched. No `_PSE`,
/// `_ON`, `_OFF` or `_RST` control method is executed here; enumeration and
/// reset ordering remain serialized machine composition.
public func acpiDevicePowerSupportResources<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  lists: UnsafeMutableBufferPointer<AcpiDevicePowerSupportList>,
  powerResources: UnsafeMutableBufferPointer<AcpiNodeID>
) -> Result<AcpiDevicePowerSupportTables, AcpiDevicePowerSupportFailure> {
  var pending: [PendingPowerSupportList] = []
  var referenceCount = 0
  for node in acpi.namespaceObjects(where: { $0 == .device }) {
    switch acpiEnumerationPowerList(&acpi, device: node) {
    case .success(.none): break
    case .success(.some(let row)):
      referenceCount += row.resources.count
      pending.append(row)
    case .failure(let failure): return .failure(failure)
    }
    switch acpiResetPowerList(&acpi, device: node) {
    case .success(.none): break
    case .success(.some(let row)):
      referenceCount += row.resources.count
      pending.append(row)
    case .failure(let failure): return .failure(failure)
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
      to: AcpiDevicePowerSupportList(
        node: row.node, kind: row.kind,
        powerResourceStart: start, powerResourceCount: row.resources.count))
  }
  return .success(
    AcpiDevicePowerSupportTables(listCount: pending.count, referenceCount: referenceCount))
}
