import TarwinFirmware

// ACPI control-method battery evidence (Tarwin §26.5's energy input). Static
// `_BIF`/`_BIX` facts and mutable `_BST` state use different words for the
// same hardware. The scanner therefore validates their complete vocabulary
// rather than extracting only a percentage: unit kind, capacities, warnings,
// measurement bounds, exact identifying strings and the presence of the
// status object all decide whether the machine has a usable battery model.

/// The units a control-method battery uses for capacity and rate.
public enum AcpiBatteryPowerUnit: UInt32, Equatable, Sendable {
  /// Capacities are milliwatt-hours and rates milliwatts.
  case milliwattHours = 0
  /// Capacities are milliamp-hours and rates milliamps.
  case milliampHours = 1
}

/// Whether a battery is primary or secondary in ACPI's vocabulary.
public enum AcpiBatteryTechnology: UInt32, Equatable, Sendable {
  case primary = 0
  case secondary = 1
}

/// Which static battery information object supplied a row.
public enum AcpiBatteryInformationKind: UInt8, Equatable, Sendable {
  /// ACPI 4's extended `_BIX` object.
  case extended = 0
  /// The deprecated 13-element `_BIF` object, used when `_BIX` is absent.
  case legacy = 1
}

/// Static information for one control-method battery.
///
/// Numeric values are the exact ACPI DWORDs firmware returned. In particular
/// `0xffffffff` remains visible as the specification's unknown marker rather
/// than being changed to zero or an optional. The four identifying strings
/// live in the flat caller-pinned string output; each start/count pair is a
/// byte slice without the ASCIIZ terminator. Extended-only measurements are
/// nil for a legacy `_BIF` row.
public struct AcpiBatteryInformation: Equatable, Sendable {
  /// The exact device namespace node.
  public let node: AcpiNodeID
  public let kind: AcpiBatteryInformationKind
  /// `_BIX` revision, or nil for `_BIF`.
  public let revision: UInt32?
  public let powerUnit: AcpiBatteryPowerUnit
  public let designCapacity: UInt32
  public let lastFullChargeCapacity: UInt32
  public let technology: AcpiBatteryTechnology
  public let designVoltageMillivolts: UInt32
  public let designCapacityWarning: UInt32
  public let designCapacityLow: UInt32
  public let capacityGranularity1: UInt32
  public let capacityGranularity2: UInt32
  public let cycleCount: UInt32?
  /// Measurement accuracy in thousandths of a percent.
  public let measurementAccuracy: UInt32?
  public let maximumSamplingMilliseconds: UInt32?
  public let minimumSamplingMilliseconds: UInt32?
  public let maximumAveragingMilliseconds: UInt32?
  public let minimumAveragingMilliseconds: UInt32?
  /// ACPI's exact battery-swapping-capability DWORD.
  public let swappingCapability: UInt32?
  public let modelStart: Int
  public let modelCount: Int
  public let serialStart: Int
  public let serialCount: Int
  public let batteryTypeStart: Int
  public let batteryTypeCount: Int
  public let oemStart: Int
  public let oemCount: Int

  public init(
    node: AcpiNodeID, kind: AcpiBatteryInformationKind, revision: UInt32?,
    powerUnit: AcpiBatteryPowerUnit, designCapacity: UInt32, lastFullChargeCapacity: UInt32,
    technology: AcpiBatteryTechnology, designVoltageMillivolts: UInt32,
    designCapacityWarning: UInt32, designCapacityLow: UInt32,
    capacityGranularity1: UInt32, capacityGranularity2: UInt32,
    cycleCount: UInt32?, measurementAccuracy: UInt32?,
    maximumSamplingMilliseconds: UInt32?, minimumSamplingMilliseconds: UInt32?,
    maximumAveragingMilliseconds: UInt32?, minimumAveragingMilliseconds: UInt32?,
    swappingCapability: UInt32?, modelStart: Int, modelCount: Int,
    serialStart: Int, serialCount: Int, batteryTypeStart: Int, batteryTypeCount: Int,
    oemStart: Int, oemCount: Int
  ) {
    self.node = node
    self.kind = kind
    self.revision = revision
    self.powerUnit = powerUnit
    self.designCapacity = designCapacity
    self.lastFullChargeCapacity = lastFullChargeCapacity
    self.technology = technology
    self.designVoltageMillivolts = designVoltageMillivolts
    self.designCapacityWarning = designCapacityWarning
    self.designCapacityLow = designCapacityLow
    self.capacityGranularity1 = capacityGranularity1
    self.capacityGranularity2 = capacityGranularity2
    self.cycleCount = cycleCount
    self.measurementAccuracy = measurementAccuracy
    self.maximumSamplingMilliseconds = maximumSamplingMilliseconds
    self.minimumSamplingMilliseconds = minimumSamplingMilliseconds
    self.maximumAveragingMilliseconds = maximumAveragingMilliseconds
    self.minimumAveragingMilliseconds = minimumAveragingMilliseconds
    self.swappingCapability = swappingCapability
    self.modelStart = modelStart
    self.modelCount = modelCount
    self.serialStart = serialStart
    self.serialCount = serialCount
    self.batteryTypeStart = batteryTypeStart
    self.batteryTypeCount = batteryTypeCount
    self.oemStart = oemStart
    self.oemCount = oemCount
  }
}

/// How much caller-pinned output `acpiBatteryInformation` filled.
public struct AcpiBatteryInformationTables: Equatable, Sendable {
  public let batteryCount: Int
  public let stringByteCount: Int

  public init(batteryCount: Int, stringByteCount: Int) {
    self.batteryCount = batteryCount
    self.stringByteCount = stringByteCount
  }
}

/// Why control-method battery evidence could not be read.
public enum AcpiBatteryFailure: UInt8, Equatable, Sendable, Error {
  /// A battery object exists but its evaluation failed.
  case evaluation = 1
  /// Package shape, revision, units, state bits or cross-object consistency
  /// violate ACPI's control-method battery vocabulary.
  case malformedBattery = 2
  /// Caller-pinned row or string-byte output is too small.
  case capacity = 3
  /// A status read named a node that is not a device or has no `_BST`.
  case absent = 4
  /// The caller asked for a control input outside the range ACPI defines,
  /// so no firmware method was invoked.
  case invalidInput = 5
}

private struct PendingBattery {
  let node: AcpiNodeID
  let kind: AcpiBatteryInformationKind
  let revision: UInt32?
  let powerUnit: AcpiBatteryPowerUnit
  let technology: AcpiBatteryTechnology
  var numbers: [UInt32]
  let extendedNumbers: [UInt32]
  let swappingCapability: UInt32?
  var strings: [[UInt8]]
}

private func acpiBatteryInteger<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> UInt32? {
  guard let plain = acpi.plain(value) else { return nil }
  return acpiUInt32(plain)
}

private func acpiBatteryString<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> [UInt8]? {
  guard let plain = acpi.plain(value), case .string(let text) = plain else { return nil }
  guard !text.bytes.contains(0) else { return nil }
  return text.bytes
}

private func acpiBatteryPackage<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID, name: [UInt8]
) -> Result<AcpiPackage?, AcpiBatteryFailure> {
  switch acpi.ownValue(node, name) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard case .package(let package) = value else { return .failure(.malformedBattery) }
    return .success(package)
  }
}

private struct BatteryPackageNumbers {
  let powerUnit: AcpiBatteryPowerUnit
  let technology: AcpiBatteryTechnology
  let common: [UInt32]
  let strings: [[UInt8]]
  let revision: UInt32?
  let extended: [UInt32]
  let swapping: UInt32?
}

private func acpiBatteryPackageNumbers<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, package: AcpiPackage, extended: Bool
) -> BatteryPackageNumbers? {
  var offset = 0
  var revision: UInt32?
  if extended {
    guard package.elements.count == 20 || package.elements.count == 21,
      let found = acpiBatteryInteger(&acpi, package.elements[0]), found <= 1,
      package.elements.count == (found == 0 ? 20 : 21)
    else { return nil }
    revision = found
    offset = 1
  } else {
    guard package.elements.count == 13 else { return nil }
  }

  func integer(_ index: Int) -> UInt32? {
    acpiBatteryInteger(&acpi, package.elements[offset + index])
  }
  guard let unitValue = integer(0), let powerUnit = AcpiBatteryPowerUnit(rawValue: unitValue),
    let designCapacity = integer(1), let fullCharge = integer(2),
    let technologyValue = integer(3),
    let technology = AcpiBatteryTechnology(rawValue: technologyValue),
    let voltage = integer(4), let warning = integer(5), let low = integer(6)
  else { return nil }

  var common = [designCapacity, fullCharge, voltage, warning, low]
  var extendedNumbers: [UInt32] = []
  var granularity1: UInt32
  var granularity2: UInt32
  var stringBase: Int
  var swapping: UInt32?
  if extended {
    guard let cycle = integer(7), let accuracy = integer(8), let maxSampling = integer(9),
      let minSampling = integer(10), let maxAveraging = integer(11), let minAveraging = integer(12),
      let first = integer(13), let second = integer(14)
    else { return nil }
    extendedNumbers = [cycle, accuracy, maxSampling, minSampling, maxAveraging, minAveraging]
    granularity1 = first
    granularity2 = second
    stringBase = 15
    if revision == 1 {
      guard let capability = integer(19) else { return nil }
      swapping = capability
    }
  } else {
    guard let first = integer(7), let second = integer(8) else { return nil }
    granularity1 = first
    granularity2 = second
    stringBase = 9
  }
  common += [granularity1, granularity2]

  var strings: [[UInt8]] = []
  strings.reserveCapacity(4)
  for index in stringBase..<(stringBase + 4) {
    guard let text = acpiBatteryString(&acpi, package.elements[offset + index]) else { return nil }
    strings.append(text)
  }
  return BatteryPackageNumbers(
    powerUnit: powerUnit, technology: technology, common: common, strings: strings,
    revision: revision, extended: extendedNumbers, swapping: swapping)
}

private func acpiStaticBattery<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID
) -> Result<PendingBattery?, AcpiBatteryFailure> {
  let legacy: AcpiPackage?
  switch acpiBatteryPackage(&acpi, device: node, name: acpiName("_BIF")) {
  case .success(let package): legacy = package
  case .failure(let failure): return .failure(failure)
  }
  let extendedPackage: AcpiPackage?
  switch acpiBatteryPackage(&acpi, device: node, name: acpiName("_BIX")) {
  case .success(let package): extendedPackage = package
  case .failure(let failure): return .failure(failure)
  }
  guard extendedPackage != nil || legacy != nil else {
    switch acpi.ownObject(node, acpiName("_BST")) {
    case .some: return .failure(.malformedBattery)
    case .none: return .success(nil)
    }
  }
  guard case .some = acpi.ownObject(node, acpiName("_BST")) else {
    return .failure(.malformedBattery)
  }

  var extendedValues: BatteryPackageNumbers?
  if let extendedPackage {
    guard let values = acpiBatteryPackageNumbers(&acpi, package: extendedPackage, extended: true)
    else { return .failure(.malformedBattery) }
    extendedValues = values
  }
  var legacyValues: BatteryPackageNumbers?
  if let legacy {
    guard let values = acpiBatteryPackageNumbers(&acpi, package: legacy, extended: false)
    else { return .failure(.malformedBattery) }
    legacyValues = values
  }

  let selected: BatteryPackageNumbers
  let kind: AcpiBatteryInformationKind
  if let extendedValues {
    if let legacyValues,
      extendedValues.powerUnit != legacyValues.powerUnit
        || extendedValues.technology != legacyValues.technology
        || extendedValues.common != legacyValues.common
        || extendedValues.strings != legacyValues.strings
    {
      return .failure(.malformedBattery)
    }
    selected = extendedValues
    kind = .extended
  } else if let legacyValues {
    selected = legacyValues
    kind = .legacy
  } else {
    return .failure(.malformedBattery)
  }

  let extended = selected.extended
  return .success(
    PendingBattery(
      node: node, kind: kind, revision: selected.revision,
      powerUnit: selected.powerUnit, technology: selected.technology, numbers: selected.common,
      extendedNumbers: extended, swappingCapability: selected.swapping,
      strings: selected.strings))
}

/// Publish one validated static battery row and its four flat strings.
/// `byteAt` is the row's first string byte and is advanced past the copy.
private func initializeBatteryInformation(
  _ battery: PendingBattery, at index: Int, byteAt: inout Int,
  batteries: UnsafeMutableBufferPointer<AcpiBatteryInformation>,
  stringBytes: UnsafeMutableBufferPointer<UInt8>
) {
  var starts: [Int] = []
  var counts: [Int] = []
  starts.reserveCapacity(4)
  counts.reserveCapacity(4)
  for text in battery.strings {
    starts.append(byteAt)
    counts.append(text.count)
    for byte in text {
      stringBytes.initializeElement(at: byteAt, to: byte)
      byteAt += 1
    }
  }
  let extended = battery.extendedNumbers
  batteries.initializeElement(
    at: index,
    to: AcpiBatteryInformation(
      node: battery.node, kind: battery.kind, revision: battery.revision,
      powerUnit: battery.powerUnit, designCapacity: battery.numbers[0],
      lastFullChargeCapacity: battery.numbers[1],
      technology: battery.technology,
      designVoltageMillivolts: battery.numbers[2], designCapacityWarning: battery.numbers[3],
      designCapacityLow: battery.numbers[4], capacityGranularity1: battery.numbers[5],
      capacityGranularity2: battery.numbers[6],
      cycleCount: extended.isEmpty ? nil : extended[0],
      measurementAccuracy: extended.isEmpty ? nil : extended[1],
      maximumSamplingMilliseconds: extended.isEmpty ? nil : extended[2],
      minimumSamplingMilliseconds: extended.isEmpty ? nil : extended[3],
      maximumAveragingMilliseconds: extended.isEmpty ? nil : extended[4],
      minimumAveragingMilliseconds: extended.isEmpty ? nil : extended[5],
      swappingCapability: battery.swappingCapability,
      modelStart: starts[0], modelCount: counts[0], serialStart: starts[1],
      serialCount: counts[1], batteryTypeStart: starts[2], batteryTypeCount: counts[2],
      oemStart: starts[3], oemCount: counts[3]))
}

/// Read every control-method battery's static information in namespace order.
///
/// `_BIX` is preferred when both static objects exist. `_BIF` is still
/// validated in that case and every overlapping number or identifying string
/// must agree: the two objects are firmware statements about one battery, so
/// disagreement is malformed evidence rather than a reason to guess. A device
/// carrying either static object must also carry `_BST`; `_BST` without
/// static information is malformed because rate and capacity units would be
/// unknowable. `_BIX` revision 0 is the twenty-element form and revision 1
/// adds swapping capability; other revisions are refused rather than decoded
/// with a layout they do not define.
///
/// Strings are copied without their terminators into `stringBytes` in row
/// order. Evaluation happens once per object during the cold namespace pass,
/// all battery shapes validate before output publication, and capacity or
/// malformed firmware leaves both output buffers untouched.
public func acpiBatteryInformation<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  batteries: UnsafeMutableBufferPointer<AcpiBatteryInformation>,
  stringBytes: UnsafeMutableBufferPointer<UInt8>
) -> Result<AcpiBatteryInformationTables, AcpiBatteryFailure> {
  var pending: [PendingBattery] = []
  var stringCount = 0
  for node in acpi.namespaceObjects(where: { $0 == .device }) {
    switch acpiStaticBattery(&acpi, device: node) {
    case .success(.none): continue
    case .success(.some(let battery)):
      for text in battery.strings { stringCount += text.count }
      pending.append(battery)
    case .failure(let failure): return .failure(failure)
    }
  }
  guard pending.count <= batteries.count, stringCount <= stringBytes.count else {
    return .failure(.capacity)
  }

  var byteAt = 0
  for (index, battery) in pending.enumerated() {
    initializeBatteryInformation(
      battery, at: index, byteAt: &byteAt, batteries: batteries, stringBytes: stringBytes)
  }
  return .success(
    AcpiBatteryInformationTables(batteryCount: pending.count, stringByteCount: stringCount))
}

/// The replacement static information of one battery after Notify 0x81.
/// Nil information means the node is not currently a control-method battery;
/// a battery bay can outlive insertion and removal of the battery itself.
public struct AcpiBatteryInformationReplacement: Equatable, Sendable {
  public let information: AcpiBatteryInformation?
  public let stringByteCount: Int

  public init(information: AcpiBatteryInformation?, stringByteCount: Int) {
    self.information = information
    self.stringByteCount = stringByteCount
  }
}

/// Re-evaluate one battery device's static `_BIF`/`_BIX` evidence.
///
/// This is the serialized notifier-path counterpart of the cold scan. The
/// same object selection, cross-object agreement and malformed-shape rules
/// apply. `row` and `stringBytes` are uninitialized scratch storage: the row
/// is written at element zero and the strings are packed from byte zero only
/// after the complete replacement validates. Capacity failure and malformed
/// firmware leave both buffers untouched. Success nil means the device carries
/// no control-method battery objects, which is how a battery bay can stop
/// being a battery without disappearing from the namespace.
///
/// Committing the replacement into the machine's battery table, including
/// removal of a row and the lifetime of the old string bytes, is machine
/// composition. This function neither compares with nor mutates that table.
public func acpiEvaluateBatteryInformation<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID,
  row: UnsafeMutableBufferPointer<AcpiBatteryInformation>,
  stringBytes: UnsafeMutableBufferPointer<UInt8>
) -> Result<AcpiBatteryInformationReplacement, AcpiBatteryFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  let battery: PendingBattery
  switch acpiStaticBattery(&acpi, device: node) {
  case .failure(let failure): return .failure(failure)
  case .success(.none):
    return .success(AcpiBatteryInformationReplacement(information: nil, stringByteCount: 0))
  case .success(.some(let found)): battery = found
  }
  var byteCount = 0
  for text in battery.strings { byteCount += text.count }
  guard !row.isEmpty, byteCount <= stringBytes.count else { return .failure(.capacity) }
  var byteAt = 0
  initializeBatteryInformation(
    battery, at: 0, byteAt: &byteAt, batteries: row, stringBytes: stringBytes)
  return .success(
    AcpiBatteryInformationReplacement(information: row[0], stringByteCount: byteAt))
}

/// One mutable `_BST` battery-status sample.
///
/// The three measurements are exact ACPI DWORDs in the units of the battery's
/// static information; `0xffffffff` is the specification's unknown marker and
/// remains visible. `stateBits` contains only ACPI's defined low bits because
/// reserved bits and simultaneous charging/discharging are malformed firmware
/// input.
public struct AcpiBatteryStatus: Equatable, Sendable {
  public static let unknown: UInt32 = 0xffff_ffff

  public let stateBits: UInt32
  public let presentRate: UInt32
  public let remainingCapacity: UInt32
  public let presentVoltageMillivolts: UInt32

  public init(
    stateBits: UInt32, presentRate: UInt32, remainingCapacity: UInt32,
    presentVoltageMillivolts: UInt32
  ) {
    self.stateBits = stateBits
    self.presentRate = presentRate
    self.remainingCapacity = remainingCapacity
    self.presentVoltageMillivolts = presentVoltageMillivolts
  }

  public var discharging: Bool { stateBits & 1 != 0 }
  public var charging: Bool { stateBits & 2 != 0 }
  public var critical: Bool { stateBits & 4 != 0 }
  public var chargeLimiting: Bool { stateBits & 8 != 0 }
  public var rateIsUnknown: Bool { presentRate == Self.unknown }
  public var capacityIsUnknown: Bool { remainingCapacity == Self.unknown }
  public var voltageIsUnknown: Bool { presentVoltageMillivolts == Self.unknown }
}

/// Evaluate one control-method battery's `_BST` object.
///
/// This is the runtime read a battery driver performs when ACPI notifies a
/// battery or power-source change. It deliberately does not cache the sample
/// or infer percentage, time-to-empty or power-source policy: those belong to
/// the energy composition, while this boundary preserves the exact hardware
/// words. The caller serializes ACPI evaluation at machine scope.
public func acpiBatteryStatus<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID
) -> Result<AcpiBatteryStatus, AcpiBatteryFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  switch acpi.ownValue(node, acpiName("_BST")) {
  case .absent: return .failure(.absent)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard case .package(let package) = value, package.elements.count == 4,
      let state = acpiBatteryInteger(&acpi, package.elements[0]),
      let rate = acpiBatteryInteger(&acpi, package.elements[1]),
      let capacity = acpiBatteryInteger(&acpi, package.elements[2]),
      let voltage = acpiBatteryInteger(&acpi, package.elements[3])
    else { return .failure(.malformedBattery) }
    guard state & ~UInt32(0xf) == 0, (state & 3) != 3 else { return .failure(.malformedBattery) }
    return .success(
      AcpiBatteryStatus(
        stateBits: state, presentRate: rate, remainingCapacity: capacity,
        presentVoltageMillivolts: voltage))
  }
}
