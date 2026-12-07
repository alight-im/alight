import TarwinFirmware
import TarwinPower

/// One active-cooling device list of an ACPI thermal zone.
///
/// `deviceStart` and `deviceCount` index the flat reference scratch passed to
/// `acpiThermalCooling`. The list belongs to `_AC0`…`_AC9` trip `tripIndex`;
/// `tripMillidegrees` is that trip converted to millidegrees Celsius. An
/// empty list is explicit evidence that firmware names no active device for
/// an implemented active trip.
public struct AcpiActiveCoolingList: Equatable, Sendable {
  public let tripIndex: Int
  public let tripMillidegrees: Int
  public let deviceStart: Int
  public let deviceCount: Int

  public init(tripIndex: Int, tripMillidegrees: Int, deviceStart: Int, deviceCount: Int) {
    self.tripIndex = tripIndex
    self.tripMillidegrees = tripMillidegrees
    self.deviceStart = deviceStart
    self.deviceCount = deviceCount
  }
}

/// The passive-cooling coefficients ACPI supplies for one thermal zone.
///
/// `_TSP` is tenths of a second and `_TFP` is milliseconds. ACPI 6.0 and
/// later make `_TFP` authoritative when both exist, which
/// `effectiveSamplingMilliseconds` reflects. The coefficients are valid only
/// as a pair; a zone with exactly one of `_TC1` and `_TC2` is malformed
/// firmware evidence and is refused by the reader.
public struct AcpiPassiveCooling: Equatable, Sendable {
  public let thermalConstant1: UInt32?
  public let thermalConstant2: UInt32?
  public let samplingMilliseconds: UInt32?
  public let fastSamplingMilliseconds: UInt32?

  public init(
    thermalConstant1: UInt32?, thermalConstant2: UInt32?,
    samplingMilliseconds: UInt32?, fastSamplingMilliseconds: UInt32?
  ) {
    self.thermalConstant1 = thermalConstant1
    self.thermalConstant2 = thermalConstant2
    self.samplingMilliseconds = samplingMilliseconds
    self.fastSamplingMilliseconds = fastSamplingMilliseconds
  }

  /// The sampling period a passive-cooling composer uses.
  public var effectiveSamplingMilliseconds: UInt32? {
    fastSamplingMilliseconds ?? samplingMilliseconds
  }
}

/// The cooling evidence decoded from one ACPI thermal zone.
///
/// References are stored in the caller-pinned flat scratch in this order:
/// passive processors (`_PSL`), devices thermally associated with the zone
/// (`_TZD`), then the devices of every active list in trip order. The node
/// values remain namespace evidence: this decoder deliberately does not
/// decide which fan driver or processor power mechanism owns them.
///
/// `hasActiveRelationshipTable` is recorded because ACPI requires `_ART` to
/// supersede every `_ALx` list. When it is present this legacy decoder does
/// not expose the ignored `_ALx` lists as active-cooling policy; the separate
/// `acpiActiveRelationships` reader supplies the replacement evidence before
/// active cooling is composed for that zone.
public struct AcpiThermalCooling: Equatable, Sendable {
  public let passiveProcessorStart: Int
  public let passiveProcessorCount: Int
  public let zoneDeviceStart: Int
  public let zoneDeviceCount: Int
  public let activeListCount: Int
  public let referenceCount: Int
  public let passive: AcpiPassiveCooling
  public let hasCoolingPolicyMethod: Bool
  public let hasActiveRelationshipTable: Bool

  public init(
    passiveProcessorStart: Int, passiveProcessorCount: Int,
    zoneDeviceStart: Int, zoneDeviceCount: Int,
    activeListCount: Int, referenceCount: Int,
    passive: AcpiPassiveCooling, hasCoolingPolicyMethod: Bool,
    hasActiveRelationshipTable: Bool
  ) {
    self.passiveProcessorStart = passiveProcessorStart
    self.passiveProcessorCount = passiveProcessorCount
    self.zoneDeviceStart = zoneDeviceStart
    self.zoneDeviceCount = zoneDeviceCount
    self.activeListCount = activeListCount
    self.referenceCount = referenceCount
    self.passive = passive
    self.hasCoolingPolicyMethod = hasCoolingPolicyMethod
    self.hasActiveRelationshipTable = hasActiveRelationshipTable
  }
}

/// One row of ACPI's Active Cooling Relationship Table.
///
/// `levelStart` indexes the flat `levels` output of
/// `acpiActiveRelationships`; exactly ten words belong to this row and are
/// the maximum fan performance levels for `_AC0` through `_AC9` as
/// percentages zero through 100, or `UInt32.max` where the fan must not
/// engage for that trip. `weight` is ACPI's relative cooling contribution
/// percentage. Source and target remain namespace evidence: the
/// composition decides which fan driver and cooled device they name.
public struct AcpiActiveRelationship: Equatable, Sendable {
  public let sourceDevice: AcpiNodeID
  public let targetDevice: AcpiNodeID
  public let weight: UInt32
  public let levelStart: Int

  public init(sourceDevice: AcpiNodeID, targetDevice: AcpiNodeID, weight: UInt32, levelStart: Int) {
    self.sourceDevice = sourceDevice
    self.targetDevice = targetDevice
    self.weight = weight
    self.levelStart = levelStart
  }
}

/// One row of ACPI's Thermal Relationship Table.
///
/// `influenceDeciKelvinPerWatt` is the source device's thermal influence on
/// the target in tenths of a kelvin per watt. `samplingMilliseconds` is the
/// minimum time after applying passive control to the source before its
/// effect on the target can be measured. Rows with nonzero reserved fields
/// are malformed rather than silently interpreted with unknown semantics.
public struct AcpiThermalRelationship: Equatable, Sendable {
  public let sourceDevice: AcpiNodeID
  public let targetDevice: AcpiNodeID
  public let influenceDeciKelvinPerWatt: UInt32
  public let samplingMilliseconds: UInt32

  public init(
    sourceDevice: AcpiNodeID, targetDevice: AcpiNodeID,
    influenceDeciKelvinPerWatt: UInt32, samplingMilliseconds: UInt32
  ) {
    self.sourceDevice = sourceDevice
    self.targetDevice = targetDevice
    self.influenceDeciKelvinPerWatt = influenceDeciKelvinPerWatt
    self.samplingMilliseconds = samplingMilliseconds
  }
}

private func acpiInteger(_ value: AcpiValue) -> UInt32? {
  acpiUInt32(value)
}

private func acpiRelationshipNodes<Host: AcpiHost>(
  _ package: AcpiPackage, count: Int, in acpi: inout AcpiInterpreter<Host>
) -> (source: AcpiNodeID, target: AcpiNodeID)? {
  guard package.elements.count == count,
    let source = acpiReferenceNode(package.elements[0], in: &acpi),
    let target = acpiReferenceNode(package.elements[1], in: &acpi)
  else { return nil }
  return (source, target)
}

/// Read one thermal zone's `_ART` into caller-pinned relationship and level
/// tables. Returns the number of leading initialized relationship rows.
///
/// ACPI revision zero `_ART` rows have a fan source, a cooled target, a
/// weight and ten maximum levels, one for each `_ACx` trip. The flat `levels`
/// output holds each row's ten levels contiguously at `levelStart`. The whole
/// table is validated before the first output write; malformed firmware,
/// evaluation failure or insufficient output capacity writes nothing.
public func acpiActiveRelationships<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, zone node: AcpiNodeID,
  relationships: UnsafeMutableBufferPointer<AcpiActiveRelationship>,
  levels: UnsafeMutableBufferPointer<UInt32>
) -> Result<Int, AcpiThermalFailure> {
  switch acpi.ownValue(node, acpiName("_ART")) {
  case .absent: return .success(0)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard case .package(let table) = value, !table.elements.isEmpty,
      case .integer(let revision) = table.elements[0], revision == 0
    else { return .failure(.malformedZone) }
    let rowCount = table.elements.count - 1
    guard rowCount <= relationships.count,
      rowCount <= levels.count / 10
    else { return .failure(.capacity) }

    var decoded: [(source: AcpiNodeID, target: AcpiNodeID, weight: UInt32, levels: [UInt32])] = []
    decoded.reserveCapacity(rowCount)
    for element in table.elements.dropFirst() {
      guard case .package(let row) = element,
        let nodes = acpiRelationshipNodes(row, count: 13, in: &acpi),
        let weight = acpiInteger(row.elements[2]), weight <= 100
      else { return .failure(.malformedZone) }
      var rowLevels: [UInt32] = []
      rowLevels.reserveCapacity(10)
      for index in 3..<13 {
        guard let level = acpiInteger(row.elements[index]),
          level <= 100 || level == .max
        else { return .failure(.malformedZone) }
        rowLevels.append(level)
      }
      decoded.append((nodes.source, nodes.target, weight, rowLevels))
    }

    for (rowIndex, row) in decoded.enumerated() {
      let levelStart = rowIndex * 10
      relationships.initializeElement(
        at: rowIndex,
        to: AcpiActiveRelationship(
          sourceDevice: row.source, targetDevice: row.target,
          weight: row.weight, levelStart: levelStart))
      for index in 0..<10 { levels.initializeElement(at: levelStart + index, to: row.levels[index]) }
    }
    return .success(rowCount)
  }
}

/// Read one thermal zone's `_TRT` into caller-pinned fixed rows. Returns the
/// number of leading initialized rows.
///
/// Every row is validated before the first output write. The four reserved
/// integers must be zero because a nonzero value is firmware input whose
/// meaning this revision of the decoder cannot know.
public func acpiThermalRelationships<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, zone node: AcpiNodeID,
  relationships: UnsafeMutableBufferPointer<AcpiThermalRelationship>
) -> Result<Int, AcpiThermalFailure> {
  switch acpi.ownValue(node, acpiName("_TRT")) {
  case .absent: return .success(0)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard case .package(let table) = value else { return .failure(.malformedZone) }
    guard table.elements.count <= relationships.count else { return .failure(.capacity) }

    var decoded: [AcpiThermalRelationship] = []
    decoded.reserveCapacity(table.elements.count)
    for element in table.elements {
      guard case .package(let row) = element,
        let nodes = acpiRelationshipNodes(row, count: 8, in: &acpi),
        let influence = acpiInteger(row.elements[2]),
        let samplingTenths = acpiInteger(row.elements[3]),
        samplingTenths <= UInt32.max / 100,
        acpiInteger(row.elements[4]) == 0,
        acpiInteger(row.elements[5]) == 0,
        acpiInteger(row.elements[6]) == 0,
        acpiInteger(row.elements[7]) == 0
      else { return .failure(.malformedZone) }
      decoded.append(
        AcpiThermalRelationship(
          sourceDevice: nodes.source, targetDevice: nodes.target,
          influenceDeciKelvinPerWatt: influence,
          samplingMilliseconds: samplingTenths * 100))
    }
    for (index, row) in decoded.enumerated() { relationships.initializeElement(at: index, to: row) }
    return .success(decoded.count)
  }
}

private func acpiReferenceNode<Host: AcpiHost>(
  _ value: AcpiValue, in acpi: inout AcpiInterpreter<Host>
) -> AcpiNodeID? {
  guard case .reference(let reference) = value else { return nil }
  switch reference {
  case .node(let node): return acpi.path(of: node) == nil ? nil : node
  case .unresolved(let path, let scope): return acpi.acpiResolveEncodedName(path.bytes, from: scope)
  case .local(_, _), .argument(_, _), .element(_, _), .byte(_, _): return nil
  }
}

private func acpiReferenceList<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, zone node: AcpiNodeID, name: [UInt8]
) -> Result<[AcpiNodeID]?, AcpiThermalFailure> {
  switch acpi.ownValue(node, name) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard case .package(let package) = value else { return .failure(.malformedZone) }
    var nodes: [AcpiNodeID] = []
    nodes.reserveCapacity(package.elements.count)
    for element in package.elements {
      guard let referenced = acpiReferenceNode(element, in: &acpi) else { return .failure(.malformedZone) }
      nodes.append(referenced)
    }
    return .success(nodes)
  }
}

private func acpiOptionalUInt32<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, zone node: AcpiNodeID, name: [UInt8]
) -> Result<UInt32?, AcpiThermalFailure> {
  switch acpi.ownValue(node, name) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard let integer = acpiUInt32(value) else { return .failure(.malformedZone) }
    return .success(integer)
  }
}

/// Read the cooling evidence of one thermal zone without changing kernel
/// policy.
///
/// The reader covers the legacy active/passive objects ACPI `Notify` 0x82
/// makes dynamic: `_PSL`, `_TZD`, `_AL0`…`_AL9` and their matching `_ACx`
/// trips. It also reads `_TC1`, `_TC2`, `_TSP` and `_TFP`, and reports
/// whether `_SCP` exists. `_ART` is detected because it supersedes `_ALx`;
/// its relationship rows are intentionally not approximated by this legacy
/// reader. Every object that exists must have exactly its ACPI shape: lists
/// are packages of namespace references, coefficients and periods are
/// integers, and an `_ALx` list is malformed when no corresponding `_ACx`
/// threshold exists. A failure writes nothing to either output buffer.
///
/// `references` is flat caller-pinned output backing in the order documented
/// on `AcpiThermalCooling`; `activeLists` needs room for at most ten entries.
/// The reader evaluates firmware at boot or on a bounded notification path,
/// never on an idle or scheduler hot path.
public func acpiThermalCooling<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, zone node: AcpiNodeID,
  references: UnsafeMutableBufferPointer<AcpiNodeID>,
  activeLists: UnsafeMutableBufferPointer<AcpiActiveCoolingList>
) -> Result<AcpiThermalCooling, AcpiThermalFailure> {
  let passiveProcessors: [AcpiNodeID]
  switch acpiReferenceList(&acpi, zone: node, name: acpiName("_PSL")) {
  case .success(let nodes): passiveProcessors = nodes ?? []
  case .failure(let failure): return .failure(failure)
  }
  let zoneDevices: [AcpiNodeID]
  switch acpiReferenceList(&acpi, zone: node, name: acpiName("_TZD")) {
  case .success(let nodes): zoneDevices = nodes ?? []
  case .failure(let failure): return .failure(failure)
  }

  func integer(_ name: [UInt8]) -> Result<UInt32?, AcpiThermalFailure> {
    acpiOptionalUInt32(&acpi, zone: node, name: name)
  }
  let constant1: UInt32?
  let constant2: UInt32?
  let samplingTenths: UInt32?
  let fastSampling: UInt32?
  do {
    switch integer(acpiName("_TC1")) {
    case .success(let value): constant1 = value
    case .failure(let failure): return .failure(failure)
    }
    switch integer(acpiName("_TC2")) {
    case .success(let value): constant2 = value
    case .failure(let failure): return .failure(failure)
    }
    switch integer(acpiName("_TSP")) {
    case .success(let value): samplingTenths = value
    case .failure(let failure): return .failure(failure)
    }
    switch integer(acpiName("_TFP")) {
    case .success(let value): fastSampling = value
    case .failure(let failure): return .failure(failure)
    }
  }
  if (constant1 == nil) != (constant2 == nil) { return .failure(.malformedZone) }
  let samplingMilliseconds: UInt32?
  if let samplingTenths {
    guard samplingTenths <= UInt32.max / 100 else { return .failure(.malformedZone) }
    samplingMilliseconds = samplingTenths * 100
  } else {
    samplingMilliseconds = nil
  }

  let hasART = acpi.ownObject(node, acpiName("_ART")) != nil
  var decodedActive: [(tripIndex: Int, millidegrees: Int, devices: [AcpiNodeID])] = []
  if !hasART {
    var activeName = acpiName("_AC0")
    var listName = acpiName("_AL0")
    for index in 0..<10 {
      activeName[3] = 0x30 + UInt8(index)
      listName[3] = 0x30 + UInt8(index)
      var tripMillidegrees: Int? = nil
      switch acpi.ownValue(node, activeName) {
      case .absent: break
      case .failed: return .failure(.evaluation)
      case .value(let value):
        guard let deciKelvin = acpiUInt32(value),
          let trip = ThermalTrip(kind: .active, deciKelvin: deciKelvin)
        else { return .failure(.malformedZone) }
        tripMillidegrees = trip.millidegrees
      }
      let devices: [AcpiNodeID]?
      switch acpiReferenceList(&acpi, zone: node, name: listName) {
      case .success(let found): devices = found
      case .failure(let failure): return .failure(failure)
      }
      if devices != nil, tripMillidegrees == nil { return .failure(.malformedZone) }
      if let tripMillidegrees {
        decodedActive.append((index, tripMillidegrees, devices ?? []))
      }
    }
  }

  let referenceCount = passiveProcessors.count + zoneDevices.count
    + decodedActive.reduce(0) { $0 + $1.devices.count }
  guard referenceCount <= references.count, decodedActive.count <= activeLists.count else {
    return .failure(.capacity)
  }

  var cursor = 0
  let passiveStart = cursor
  for referenced in passiveProcessors {
    references.initializeElement(at: cursor, to: referenced)
    cursor += 1
  }
  let zoneStart = cursor
  for device in zoneDevices {
    references.initializeElement(at: cursor, to: device)
    cursor += 1
  }
  for (listIndex, active) in decodedActive.enumerated() {
    let start = cursor
    for device in active.devices {
      references.initializeElement(at: cursor, to: device)
      cursor += 1
    }
    activeLists.initializeElement(
      at: listIndex,
      to: AcpiActiveCoolingList(
        tripIndex: active.tripIndex, tripMillidegrees: active.millidegrees,
        deviceStart: start, deviceCount: active.devices.count))
  }

  return .success(
    AcpiThermalCooling(
      passiveProcessorStart: passiveStart, passiveProcessorCount: passiveProcessors.count,
      zoneDeviceStart: zoneStart, zoneDeviceCount: zoneDevices.count,
      activeListCount: decodedActive.count, referenceCount: referenceCount,
      passive: AcpiPassiveCooling(
        thermalConstant1: constant1, thermalConstant2: constant2,
        samplingMilliseconds: samplingMilliseconds, fastSamplingMilliseconds: fastSampling),
      hasCoolingPolicyMethod: acpi.ownObject(node, acpiName("_SCP")) != nil,
      hasActiveRelationshipTable: hasART))
}

/// The cooling mode `_SCP` conveys to platform firmware.
public enum AcpiCoolingMode: UInt64, Equatable, Sendable {
  /// Prefer active cooling devices such as fans.
  case active = 0
  /// Prefer passive cooling through device performance reduction.
  case passive = 1
}

/// The answer to an attempted `_SCP` invocation.
public enum AcpiCoolingPolicyResult: Equatable, Sendable {
  /// Firmware accepted the method invocation.
  case applied
  /// The zone or device has no `_SCP` method.
  case unsupported
  /// The acoustic or power limit is outside ACPI's one-through-five range.
  case invalidLimit
  /// `_SCP` exists but its evaluation failed.
  case evaluationFailed
}

/// Invoke `_SCP` for one thermal zone or cooling device.
///
/// ACPI requires both limits to be in the range 1...5. The caller re-reads
/// `_ACx` and `_PSV` after a successful invocation because firmware is
/// permitted to reassign those trip points in response; in Tarwin that means
/// routing the resulting threshold evidence through the same fail-closed
/// zone replacement path used for `Notify` 0x81. The method is optional, so
/// `.unsupported` is evidence rather than a thermal failure.
public func acpiSetCoolingPolicy<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, node: AcpiNodeID, mode: AcpiCoolingMode,
  acousticLimit: UInt32, powerLimit: UInt32
) -> AcpiCoolingPolicyResult {
  guard (1...5).contains(acousticLimit), (1...5).contains(powerLimit) else {
    return .invalidLimit
  }
  guard let method = acpi.ownObject(node, acpiName("_SCP")) else { return .unsupported }
  switch acpi.evaluate(method, [
    .integer(mode.rawValue), .integer(UInt64(acousticLimit)), .integer(UInt64(powerLimit)),
  ]) {
  case .success: return .applied
  case .failure: return .evaluationFailed
  }
}
