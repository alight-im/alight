import TarwinFirmware

// ACPI power-meter devices (ACPI000D) are the firmware's measured-energy
// input. The static scan preserves `_PMC` and `_PMD` exactly; the runtime
// functions preserve measurement, averaging, trip-point and hardware-limit
// DWORDs exactly. No power-service percentage, charge policy or energy
// attribution is inferred at this boundary.

/// Whether a power meter measures input or output power.
public enum AcpiPowerMeterMeasurementType: UInt32, Equatable, Sendable {
  case input = 0
  case output = 1
}

/// Static `_PMC` capabilities plus one row's `_PMD` topology.
///
/// Numeric fields are the exact ACPI DWORDs. `0xffffffff` remains the
/// specification's unavailable marker where one is defined. The three
/// identifying strings are slices in the flat caller-pinned string output,
/// without ASCIIZ terminators. Metered-device references are in firmware
/// order in the flat caller-pinned reference output.
public struct AcpiPowerMeter: Equatable, Sendable {
  public static let unavailable: UInt32 = 0xffff_ffff

  public let node: AcpiNodeID
  public let supportedCapabilityBits: UInt32
  public let measurementType: AcpiPowerMeterMeasurementType
  /// Accuracy in thousandths of a percent.
  public let measurementAccuracy: UInt32
  public let measurementSamplingMilliseconds: UInt32
  public let minimumAveragingMilliseconds: UInt32
  public let maximumAveragingMilliseconds: UInt32
  public let hysteresisMargin: UInt32
  public let hardwareLimitConfigurable: Bool
  public let minimumHardwareLimit: UInt32
  public let maximumHardwareLimit: UInt32
  public let modelStart: Int
  public let modelCount: Int
  public let serialStart: Int
  public let serialCount: Int
  public let oemStart: Int
  public let oemCount: Int
  public let meteredStart: Int
  public let meteredCount: Int

  public init(
    node: AcpiNodeID, supportedCapabilityBits: UInt32,
    measurementType: AcpiPowerMeterMeasurementType, measurementAccuracy: UInt32,
    measurementSamplingMilliseconds: UInt32, minimumAveragingMilliseconds: UInt32,
    maximumAveragingMilliseconds: UInt32, hysteresisMargin: UInt32,
    hardwareLimitConfigurable: Bool, minimumHardwareLimit: UInt32,
    maximumHardwareLimit: UInt32, modelStart: Int, modelCount: Int,
    serialStart: Int, serialCount: Int, oemStart: Int, oemCount: Int,
    meteredStart: Int, meteredCount: Int
  ) {
    self.node = node
    self.supportedCapabilityBits = supportedCapabilityBits
    self.measurementType = measurementType
    self.measurementAccuracy = measurementAccuracy
    self.measurementSamplingMilliseconds = measurementSamplingMilliseconds
    self.minimumAveragingMilliseconds = minimumAveragingMilliseconds
    self.maximumAveragingMilliseconds = maximumAveragingMilliseconds
    self.hysteresisMargin = hysteresisMargin
    self.hardwareLimitConfigurable = hardwareLimitConfigurable
    self.minimumHardwareLimit = minimumHardwareLimit
    self.maximumHardwareLimit = maximumHardwareLimit
    self.modelStart = modelStart
    self.modelCount = modelCount
    self.serialStart = serialStart
    self.serialCount = serialCount
    self.oemStart = oemStart
    self.oemCount = oemCount
    self.meteredStart = meteredStart
    self.meteredCount = meteredCount
  }

  public var supportsMeasurement: Bool { supportedCapabilityBits & 1 != 0 }
  public var supportsTripPoints: Bool { supportedCapabilityBits & 2 != 0 }
  public var supportsHardwareLimit: Bool { supportedCapabilityBits & 4 != 0 }
  public var supportsHardwareLimitEnforcedNotify: Bool { supportedCapabilityBits & 8 != 0 }
  public var reportsOnlyWhileDischarging: Bool { supportedCapabilityBits & 0x100 != 0 }
}

/// One power meter's replacement `_PMC` evidence after Notify 0x80.
///
/// This is the capability half of `AcpiPowerMeter`, without `_PMD` topology:
/// ACPI's capabilities notification does not say the metered-device list
/// changed. String positions address the scratch byte output passed to
/// `acpiEvaluatePowerMeterCapabilities`.
public struct AcpiPowerMeterCapabilities: Equatable, Sendable {
  public let node: AcpiNodeID
  public let supportedCapabilityBits: UInt32
  public let measurementType: AcpiPowerMeterMeasurementType
  /// Accuracy in thousandths of a percent.
  public let measurementAccuracy: UInt32
  public let measurementSamplingMilliseconds: UInt32
  public let minimumAveragingMilliseconds: UInt32
  public let maximumAveragingMilliseconds: UInt32
  public let hysteresisMargin: UInt32
  public let hardwareLimitConfigurable: Bool
  public let minimumHardwareLimit: UInt32
  public let maximumHardwareLimit: UInt32
  public let modelStart: Int
  public let modelCount: Int
  public let serialStart: Int
  public let serialCount: Int
  public let oemStart: Int
  public let oemCount: Int

  public init(
    node: AcpiNodeID, supportedCapabilityBits: UInt32,
    measurementType: AcpiPowerMeterMeasurementType, measurementAccuracy: UInt32,
    measurementSamplingMilliseconds: UInt32, minimumAveragingMilliseconds: UInt32,
    maximumAveragingMilliseconds: UInt32, hysteresisMargin: UInt32,
    hardwareLimitConfigurable: Bool, minimumHardwareLimit: UInt32,
    maximumHardwareLimit: UInt32, modelStart: Int, modelCount: Int,
    serialStart: Int, serialCount: Int, oemStart: Int, oemCount: Int
  ) {
    self.node = node
    self.supportedCapabilityBits = supportedCapabilityBits
    self.measurementType = measurementType
    self.measurementAccuracy = measurementAccuracy
    self.measurementSamplingMilliseconds = measurementSamplingMilliseconds
    self.minimumAveragingMilliseconds = minimumAveragingMilliseconds
    self.maximumAveragingMilliseconds = maximumAveragingMilliseconds
    self.hysteresisMargin = hysteresisMargin
    self.hardwareLimitConfigurable = hardwareLimitConfigurable
    self.minimumHardwareLimit = minimumHardwareLimit
    self.maximumHardwareLimit = maximumHardwareLimit
    self.modelStart = modelStart
    self.modelCount = modelCount
    self.serialStart = serialStart
    self.serialCount = serialCount
    self.oemStart = oemStart
    self.oemCount = oemCount
  }

  public var supportsMeasurement: Bool { supportedCapabilityBits & 1 != 0 }
  public var supportsTripPoints: Bool { supportedCapabilityBits & 2 != 0 }
  public var supportsHardwareLimit: Bool { supportedCapabilityBits & 4 != 0 }
  public var supportsHardwareLimitEnforcedNotify: Bool { supportedCapabilityBits & 8 != 0 }
  public var reportsOnlyWhileDischarging: Bool { supportedCapabilityBits & 0x100 != 0 }
}

/// How much caller-pinned output `acpiPowerMeters` filled.
public struct AcpiPowerMeterTables: Equatable, Sendable {
  public let meterCount: Int
  public let stringByteCount: Int
  public let meteredReferenceCount: Int

  public init(meterCount: Int, stringByteCount: Int, meteredReferenceCount: Int) {
    self.meterCount = meterCount
    self.stringByteCount = stringByteCount
    self.meteredReferenceCount = meteredReferenceCount
  }
}

/// Why ACPI power-meter evidence could not be read.
public enum AcpiPowerMeterFailure: UInt8, Equatable, Sendable, Error {
  /// A power-meter object exists but its evaluation failed.
  case evaluation = 1
  /// Package shape, revision, reserved bits, units, references or object
  /// cardinality violate ACPI's power-meter vocabulary.
  case malformedPowerMeter = 2
  /// Caller-pinned row, string-byte or metered-reference output is too small.
  case capacity = 3
  /// A runtime read named a node that is not a device or lacks the object.
  case absent = 4
  /// The caller asked for a control input outside the range ACPI defines,
  /// so no firmware method was invoked.
  case invalidInput = 5
}

private struct PendingPowerMeter {
  let node: AcpiNodeID
  var capabilities: UInt32 = 0
  var type: AcpiPowerMeterMeasurementType = .input
  var accuracy: UInt32 = 0
  var sampling: UInt32 = 0
  var minimumAveraging: UInt32 = 0
  var maximumAveraging: UInt32 = 0
  var hysteresis: UInt32 = 0
  var configurable = false
  var minimumLimit: UInt32 = 0
  var maximumLimit: UInt32 = 0
  var strings: [[UInt8]] = []
  var metered: [AcpiNodeID] = []
}

/// Copy one row's three flat strings and answer their start/count pairs.
/// `_PMC` carries exactly three strings; absent optional string content is
/// represented as an empty range at the current byte position.
private func initializePowerMeterStrings(
  _ strings: [[UInt8]], byteAt: inout Int,
  stringBytes: UnsafeMutableBufferPointer<UInt8>
) -> (starts: [Int], counts: [Int]) {
  var starts: [Int] = []
  var counts: [Int] = []
  starts.reserveCapacity(3)
  counts.reserveCapacity(3)
  for text in strings {
    starts.append(byteAt)
    counts.append(text.count)
    for byte in text {
      stringBytes.initializeElement(at: byteAt, to: byte)
      byteAt += 1
    }
  }
  while starts.count < 3 {
    starts.append(byteAt)
    counts.append(0)
  }
  return (starts, counts)
}

private func acpiPowerMeterValue<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID, name: [UInt8]
) -> Result<AcpiValue?, AcpiPowerMeterFailure> {
  switch acpi.ownValue(node, name) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(let value): return .success(value)
  }
}

private func acpiPowerMeterInteger<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> UInt32? {
  guard let plain = acpi.plain(value) else { return nil }
  return acpiUInt32(plain)
}

private func acpiPowerMeterString<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> [UInt8]? {
  guard let plain = acpi.plain(value), case .string(let text) = plain, !text.bytes.contains(0)
  else { return nil }
  return text.bytes
}

private func acpiDecodePowerMeterCapabilities<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, into row: inout PendingPowerMeter, value: AcpiValue
) -> Bool {
  guard case .package(let package) = value, package.elements.count == 14,
    let capabilities = acpiPowerMeterInteger(&acpi, package.elements[0]),
    let unit = acpiPowerMeterInteger(&acpi, package.elements[1]),
    let typeValue = acpiPowerMeterInteger(&acpi, package.elements[2]),
    let type = AcpiPowerMeterMeasurementType(rawValue: typeValue),
    let accuracy = acpiPowerMeterInteger(&acpi, package.elements[3]),
    let sampling = acpiPowerMeterInteger(&acpi, package.elements[4]),
    let minimumAveraging = acpiPowerMeterInteger(&acpi, package.elements[5]),
    let maximumAveraging = acpiPowerMeterInteger(&acpi, package.elements[6]),
    let hysteresis = acpiPowerMeterInteger(&acpi, package.elements[7]),
    let configurable = acpiPowerMeterInteger(&acpi, package.elements[8]),
    let minimumLimit = acpiPowerMeterInteger(&acpi, package.elements[9]),
    let maximumLimit = acpiPowerMeterInteger(&acpi, package.elements[10])
  else { return false }
  // Only milliwatts are defined. Defined capability bits are 0...3 and 8;
  // accuracy is thousandths of a percent through 100.000 percent.
  guard unit == 0, capabilities & ~UInt32(0x10f) == 0, accuracy <= 100_000,
    configurable == 0 || configurable == .max, minimumAveraging <= maximumAveraging,
    minimumLimit <= maximumLimit
  else { return false }
  row.capabilities = capabilities
  row.type = type
  row.accuracy = accuracy
  row.sampling = sampling
  row.minimumAveraging = minimumAveraging
  row.maximumAveraging = maximumAveraging
  row.hysteresis = hysteresis
  row.configurable = configurable == .max
  row.minimumLimit = minimumLimit
  row.maximumLimit = maximumLimit
  for index in 11..<14 {
    guard let text = acpiPowerMeterString(&acpi, package.elements[index]) else { return false }
    row.strings.append(text)
  }
  return true
}

private func acpiPowerMeteredDevices<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, value: AcpiValue
) -> [AcpiNodeID]? {
  guard case .package(let package) = value, !package.elements.isEmpty else { return nil }
  var nodes: [AcpiNodeID] = []
  nodes.reserveCapacity(package.elements.count)
  for element in package.elements {
    guard let node = acpi.acpiPackageObjectNode(element), let kind = acpi.kind(of: node),
      kind == .device || kind == .scope
    else { return nil }
    nodes.append(node)
  }
  return nodes
}

private func acpiPendingPowerMeter<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID
) -> Result<PendingPowerMeter?, AcpiPowerMeterFailure> {
  let capabilitiesValue: AcpiValue?
  switch acpiPowerMeterValue(&acpi, device: node, name: acpiName("_PMC")) {
  case .success(let value): capabilitiesValue = value
  case .failure(let failure): return .failure(failure)
  }
  let meteredValue: AcpiValue?
  switch acpiPowerMeterValue(&acpi, device: node, name: acpiName("_PMD")) {
  case .success(let value): meteredValue = value
  case .failure(let failure): return .failure(failure)
  }

  let runtimeNames = [
    acpiName("_PMM"), acpiName("_PTP"), acpiName("_PAI"), acpiName("_GAI"), acpiName("_SHL"),
    acpiName("_GHL"),
  ]
  var hasRuntimeObject = false
  for name in runtimeNames {
    if acpi.ownObject(node, name) != nil { hasRuntimeObject = true }
  }
  guard capabilitiesValue != nil || meteredValue != nil || hasRuntimeObject else {
    return .success(nil)
  }
  guard let capabilitiesValue else { return .failure(.malformedPowerMeter) }
  var row = PendingPowerMeter(node: node)
  guard acpiDecodePowerMeterCapabilities(&acpi, into: &row, value: capabilitiesValue) else {
    return .failure(.malformedPowerMeter)
  }
  if let meteredValue {
    guard let metered = acpiPowerMeteredDevices(&acpi, value: meteredValue) else {
      return .failure(.malformedPowerMeter)
    }
    row.metered = metered
  }
  return .success(row)
}

/// Read every ACPI power meter's static capabilities and metered-device
/// topology in namespace order.
///
/// A device carrying `_PMC`, `_PMD` or any power-meter runtime object must
/// carry valid `_PMC`. `_PMD` is optional, but when present it is a nonempty
/// package of device or scope references, preserving the specification's
/// system meter whose sole entry is `\_SB`. Evaluation is cold-boot work;
/// every meter shape validates before output publication, and capacity or
/// malformed firmware leaves all output buffers untouched.
public func acpiPowerMeters<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  meters: UnsafeMutableBufferPointer<AcpiPowerMeter>,
  stringBytes: UnsafeMutableBufferPointer<UInt8>,
  meteredDevices: UnsafeMutableBufferPointer<AcpiNodeID>
) -> Result<AcpiPowerMeterTables, AcpiPowerMeterFailure> {
  var pending: [PendingPowerMeter] = []
  var stringCount = 0
  var referenceCount = 0
  for node in acpi.namespaceObjects(where: { $0 == .device }) {
    switch acpiPendingPowerMeter(&acpi, device: node) {
    case .success(.none): continue
    case .success(.some(let row)):
      for text in row.strings { stringCount += text.count }
      referenceCount += row.metered.count
      pending.append(row)
    case .failure(let failure): return .failure(failure)
    }
  }
  guard pending.count <= meters.count, stringCount <= stringBytes.count,
    referenceCount <= meteredDevices.count
  else { return .failure(.capacity) }

  var byteAt = 0
  var referenceAt = 0
  for (index, row) in pending.enumerated() {
    let strings = initializePowerMeterStrings(
      row.strings, byteAt: &byteAt, stringBytes: stringBytes)
    let starts = strings.starts
    let counts = strings.counts
    let firstReference = referenceAt
    for reference in row.metered {
      meteredDevices.initializeElement(at: referenceAt, to: reference)
      referenceAt += 1
    }
    meters.initializeElement(
      at: index,
      to: AcpiPowerMeter(
        node: row.node, supportedCapabilityBits: row.capabilities, measurementType: row.type,
        measurementAccuracy: row.accuracy, measurementSamplingMilliseconds: row.sampling,
        minimumAveragingMilliseconds: row.minimumAveraging,
        maximumAveragingMilliseconds: row.maximumAveraging, hysteresisMargin: row.hysteresis,
        hardwareLimitConfigurable: row.configurable, minimumHardwareLimit: row.minimumLimit,
        maximumHardwareLimit: row.maximumLimit, modelStart: starts[0], modelCount: counts[0],
        serialStart: starts[1], serialCount: counts[1], oemStart: starts[2], oemCount: counts[2],
        meteredStart: firstReference, meteredCount: row.metered.count))
  }
  return .success(
    AcpiPowerMeterTables(
      meterCount: pending.count, stringByteCount: stringCount,
      meteredReferenceCount: referenceCount))
}

/// The replacement capability evidence of one power meter after Notify 0x80.
/// Nil capabilities means the node does not currently carry `_PMC`; a meter
/// can cease to be a meter when its firmware or BMC hardware changes. The
/// byte count is the exact flat string storage the replacement used.
public struct AcpiPowerMeterCapabilitiesReplacement: Equatable, Sendable {
  public let capabilities: AcpiPowerMeterCapabilities?
  public let stringByteCount: Int

  public init(capabilities: AcpiPowerMeterCapabilities?, stringByteCount: Int) {
    self.capabilities = capabilities
    self.stringByteCount = stringByteCount
  }
}

/// Re-evaluate one power meter's `_PMC` object into uninitialized scratch.
///
/// This is the serialized notifier-path counterpart of the cold scan's
/// capability half. The same package shape, unit, reserved-bit, range and
/// flat-string validation applies. `row` must have at least one element and
/// the replacement strings are packed from byte zero only after the complete
/// object validates. Capacity failure and malformed firmware leave both
/// scratch buffers untouched. `_PMD` is deliberately not re-read: ACPI's
/// Notify 0x80 replaces capabilities, not metered-device topology.
///
/// Committing the replacement into the machine's power-meter table is machine
/// composition. This function neither compares with nor mutates that table.
public func acpiEvaluatePowerMeterCapabilities<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, meter node: AcpiNodeID,
  row: UnsafeMutableBufferPointer<AcpiPowerMeterCapabilities>,
  stringBytes: UnsafeMutableBufferPointer<UInt8>
) -> Result<AcpiPowerMeterCapabilitiesReplacement, AcpiPowerMeterFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  let value: AcpiValue?
  switch acpiPowerMeterValue(&acpi, device: node, name: acpiName("_PMC")) {
  case .success(let found): value = found
  case .failure(let failure): return .failure(failure)
  }
  guard let value else {
    return .success(AcpiPowerMeterCapabilitiesReplacement(capabilities: nil, stringByteCount: 0))
  }
  var pending = PendingPowerMeter(node: node)
  guard acpiDecodePowerMeterCapabilities(&acpi, into: &pending, value: value) else {
    return .failure(.malformedPowerMeter)
  }
  var byteCount = 0
  for text in pending.strings { byteCount += text.count }
  guard !row.isEmpty, byteCount <= stringBytes.count else { return .failure(.capacity) }
  var byteAt = 0
  let strings = initializePowerMeterStrings(
    pending.strings, byteAt: &byteAt, stringBytes: stringBytes)
  row.initializeElement(
    at: 0,
    to: AcpiPowerMeterCapabilities(
      node: node, supportedCapabilityBits: pending.capabilities, measurementType: pending.type,
      measurementAccuracy: pending.accuracy, measurementSamplingMilliseconds: pending.sampling,
      minimumAveragingMilliseconds: pending.minimumAveraging,
      maximumAveragingMilliseconds: pending.maximumAveraging,
      hysteresisMargin: pending.hysteresis, hardwareLimitConfigurable: pending.configurable,
      minimumHardwareLimit: pending.minimumLimit, maximumHardwareLimit: pending.maximumLimit,
      modelStart: strings.starts[0], modelCount: strings.counts[0],
      serialStart: strings.starts[1], serialCount: strings.counts[1],
      oemStart: strings.starts[2], oemCount: strings.counts[2]))
  return .success(
    AcpiPowerMeterCapabilitiesReplacement(capabilities: row[0], stringByteCount: byteAt))
}

private func acpiPowerMeterInvoke<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, meter node: AcpiNodeID,
  name: [UInt8], arguments: [AcpiValue] = []
) -> Result<AcpiValue, AcpiPowerMeterFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  guard let object = acpi.ownObject(node, name) else { return .failure(.absent) }
  guard case .success(let value) = acpi.evaluate(object, arguments) else {
    return .failure(.evaluation)
  }
  guard let plain = acpi.plain(value) else { return .failure(.malformedPowerMeter) }
  return .success(plain)
}

private func acpiPowerMeterDword<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, meter node: AcpiNodeID,
  name: [UInt8], arguments: [AcpiValue] = []
) -> Result<UInt32, AcpiPowerMeterFailure> {
  switch acpiPowerMeterInvoke(&acpi, meter: node, name: name, arguments: arguments) {
  case .failure(let failure): return .failure(failure)
  case .success(let value):
    guard let integer = acpiUInt32(value) else { return .failure(.malformedPowerMeter) }
    return .success(integer)
  }
}

/// `_PMM`: the latest real-power measurement in the meter's `_PMC` unit.
/// ACPI's all-ones answer remains the explicit unavailable/error marker.
public func acpiPowerMeterMeasurement<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, meter node: AcpiNodeID
) -> Result<UInt32, AcpiPowerMeterFailure> {
  acpiPowerMeterDword(&acpi, meter: node, name: acpiName("_PMM"))
}

/// `_GAI`: the averaging interval in force, in milliseconds. ACPI's all-ones
/// answer remains the explicit unavailable/error marker.
public func acpiPowerMeterAveragingInterval<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, meter node: AcpiNodeID
) -> Result<UInt32, AcpiPowerMeterFailure> {
  acpiPowerMeterDword(&acpi, meter: node, name: acpiName("_GAI"))
}

/// `_GHL`: the hardware-enforced limit in force in the meter's `_PMC` unit.
/// ACPI's all-ones answer remains the explicit unavailable/error marker.
public func acpiPowerMeterHardwareLimit<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, meter node: AcpiNodeID
) -> Result<UInt32, AcpiPowerMeterFailure> {
  acpiPowerMeterDword(&acpi, meter: node, name: acpiName("_GHL"))
}

/// `_PTP`: arm upper and lower power-measurement trip points.
///
/// The exact status DWORD is returned: zero success, one when the latest
/// measurement is outside the requested range, two hardware timeout, three
/// unknown hardware error and four or above reserved. An inverted range is
/// invalid before firmware is invoked.
public func acpiPowerMeterSetTripPoints<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, meter node: AcpiNodeID,
  upper: UInt32, lower: UInt32
) -> Result<UInt32, AcpiPowerMeterFailure> {
  guard upper >= lower else { return .failure(.invalidInput) }
  return acpiPowerMeterDword(
    &acpi, meter: node, name: acpiName("_PTP"),
    arguments: [.integer(UInt64(upper)), .integer(UInt64(lower))])
}

/// `_PAI`: set the power averaging interval in milliseconds and return
/// ACPI's exact status DWORD (zero success, one out of range, two timeout,
/// three unknown hardware error, four or above reserved). ACPI does not make
/// zero intrinsically invalid; whether it is inside the meter's `_PMC` range
/// is firmware evidence, so this invoker does not invent a narrower input
/// domain.
public func acpiPowerMeterSetAveragingInterval<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, meter node: AcpiNodeID,
  intervalMilliseconds: UInt32
) -> Result<UInt32, AcpiPowerMeterFailure> {
  acpiPowerMeterDword(
    &acpi, meter: node, name: acpiName("_PAI"),
    arguments: [.integer(UInt64(intervalMilliseconds))])
}

/// `_SHL`: set the hardware-enforced power limit in the meter's `_PMC` unit
/// and return ACPI's exact status DWORD (the same zero-through-three meaning
/// as `_PAI`, with four or above reserved). When the `_PMC` bounds are
/// supplied, a value outside them is rejected before firmware is invoked.
public func acpiPowerMeterSetHardwareLimit<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, meter node: AcpiNodeID,
  limit: UInt32, minimum: UInt32? = nil, maximum: UInt32? = nil
) -> Result<UInt32, AcpiPowerMeterFailure> {
  if let minimum, limit < minimum { return .failure(.invalidInput) }
  if let maximum, limit > maximum { return .failure(.invalidInput) }
  return acpiPowerMeterDword(
    &acpi, meter: node, name: acpiName("_SHL"), arguments: [.integer(UInt64(limit))])
}
