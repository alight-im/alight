import TarwinFirmware

// Runtime control-method battery objects beyond the static information and
// `_BST` status scan. These methods are the firmware boundary a battery
// driver uses when policy changes or firmware notifies a battery; they are
// deliberately exact DWORD/object surfaces rather than a cached power-source
// model.

/// Evaluate one battery object and resolve a reference to a named data
/// object, as the other battery readers do.
private func acpiBatteryControlValue<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID,
  name: [UInt8], arguments: [AcpiValue]
) -> Result<AcpiValue, AcpiBatteryFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  guard let object = acpi.ownObject(node, name) else { return .failure(.absent) }
  guard case .success(let value) = acpi.evaluate(object, arguments),
    let plain = acpi.plain(value)
  else { return .failure(.evaluation) }
  return .success(plain)
}

/// Evaluate a battery control whose answer is one DWORD.
private func acpiBatteryControlDword<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID,
  name: [UInt8], arguments: [AcpiValue]
) -> Result<UInt32, AcpiBatteryFailure> {
  switch acpiBatteryControlValue(&acpi, battery: node, name: name, arguments: arguments) {
  case .failure(let failure): return .failure(failure)
  case .success(let value):
    guard let integer = acpiUInt32(value) else { return .failure(.malformedBattery) }
    return .success(integer)
  }
}

/// Evaluate a battery control that ACPI says returns nothing.
private func acpiBatteryControlVoid<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID,
  name: [UInt8], arguments: [AcpiValue]
) -> Result<Void, AcpiBatteryFailure> {
  switch acpiBatteryControlValue(&acpi, battery: node, name: name, arguments: arguments) {
  case .failure(let failure): return .failure(failure)
  case .success(.uninitialized): return .success(())
  case .success: return .failure(.malformedBattery)
  }
}

/// The operating-system feature support a control-method battery `_OSC`
/// invocation communicates in revision one's capabilities DWORD2.
///
/// These bits are one-way operating-system input. They are not platform
/// feature bits and are not interpreted as acknowledgement in the returned
/// DWORD2.
public struct AcpiBatteryOscSupport: Equatable, Sendable {
  public let revisedGranularity: Bool
  public let wakeOnLowBatteryUserPreference: Bool
  public let powerDeliveryCapabilityThresholdNotifications: Bool

  public init(
    revisedGranularity: Bool, wakeOnLowBatteryUserPreference: Bool,
    powerDeliveryCapabilityThresholdNotifications: Bool
  ) {
    self.revisedGranularity = revisedGranularity
    self.wakeOnLowBatteryUserPreference = wakeOnLowBatteryUserPreference
    self.powerDeliveryCapabilityThresholdNotifications = powerDeliveryCapabilityThresholdNotifications
  }

  public var capabilityBits: UInt32 {
    (revisedGranularity ? 1 : 0)
      | (wakeOnLowBatteryUserPreference ? 2 : 0)
      | (powerDeliveryCapabilityThresholdNotifications ? 4 : 0)
  }
}

/// The exact returned DWORDs of one control-method battery `_OSC`
/// invocation.
///
/// `returnedCapabilityBits` is preserved only as evidence. ACPI's battery
/// `_OSC` definition says DWORD2 is one-way input and the operating system
/// disregards the corresponding bits in the return, so those bits are never
/// exposed as granted feature support. Only the four standard error bits are
/// valid in `statusBits`; malformed reserved input is rejected before this
/// value exists.
public struct AcpiBatteryOscResult: Equatable, Sendable {
  public let statusBits: UInt32
  public let returnedCapabilityBits: UInt32

  public init(statusBits: UInt32, returnedCapabilityBits: UInt32) {
    self.statusBits = statusBits
    self.returnedCapabilityBits = returnedCapabilityBits
  }

  public var oscFailed: Bool { statusBits & 2 != 0 }
  public var unrecognizedUUID: Bool { statusBits & 4 != 0 }
  public var unrecognizedRevision: Bool { statusBits & 8 != 0 }
  public var capabilitiesMasked: Bool { statusBits & 0x10 != 0 }
}

// ACPI's `ToUUID` byte order for
// F18FC78B-0F15-4978-B793-53F833A1D35B.
private let acpiBatteryOscUUID: [UInt8] = [
  0x8b, 0xc7, 0x8f, 0xf1, 0x15, 0x0f, 0x78, 0x49,
  0xb7, 0x93, 0x53, 0xf8, 0x33, 0xa1, 0xd3, 0x5b,
]

private func acpiBatteryOscDwordBytes(_ first: UInt32, _ second: UInt32) -> [UInt8] {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(8)
  for value in [first, second] {
    for shift in [UInt32(0), 8, 16, 24] {
      bytes.append(UInt8(truncatingIfNeeded: value >> shift))
    }
  }
  return bytes
}

private func acpiBatteryOscDword(_ bytes: [UInt8], at offset: Int) -> UInt32 {
  UInt32(bytes[offset])
    | UInt32(bytes[offset + 1]) << 8
    | UInt32(bytes[offset + 2]) << 16
    | UInt32(bytes[offset + 3]) << 24
}

/// Invoke revision-one `_OSC` for one control-method battery.
///
/// The invocation always sends the battery UUID, revision one, count two and
/// exactly two capabilities DWORDs. DWORD0 carries only the query flag; all
/// other input bits are zero because ACPI reserves them. `query` true asks
/// the platform whether control may be taken; false is the control attempt.
/// Whether composition must perform a query first and how it acts on error
/// bits remain policy, while this boundary preserves the exact standard
/// error DWORD and the disregarded DWORD2 echo rather than inventing feature
/// acknowledgement bits ACPI explicitly does not define.
public func acpiBatteryOscCapabilities<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID,
  query: Bool, support: AcpiBatteryOscSupport
) -> Result<AcpiBatteryOscResult, AcpiBatteryFailure> {
  let capabilityBits = support.capabilityBits
  let capabilities = acpiBatteryOscDwordBytes(query ? 1 : 0, capabilityBits)
  switch acpiBatteryControlValue(
    &acpi, battery: node, name: acpiName("_OSC"),
    arguments: [
      .buffer(AcpiBytes(acpiBatteryOscUUID)), .integer(1), .integer(2),
      .buffer(AcpiBytes(capabilities)),
    ])
  {
  case .failure(let failure): return .failure(failure)
  case .success(let value):
    guard case .buffer(let buffer) = value, buffer.bytes.count == 8 else {
      return .failure(.malformedBattery)
    }
    let status = acpiBatteryOscDword(buffer.bytes, at: 0)
    guard status & ~UInt32(0x1e) == 0 else { return .failure(.malformedBattery) }
    return .success(
      AcpiBatteryOscResult(
        statusBits: status,
        returnedCapabilityBits: acpiBatteryOscDword(buffer.bytes, at: 4)))
  }
}

/// `_BCT`: the estimated seconds until the battery reaches a percentage of
/// its last-full-charge capacity.
///
/// ACPI defines zero as "the target is not above the present charge or is
/// outside the battery", one through `0xfffffffe` as seconds and
/// `0xffffffff` as unknown. The exact word is returned so the driver never
/// mistakes unknown for zero time. `chargeLevelPercent` is validated before
/// firmware is invoked; valid input is one through 100.
public func acpiBatteryChargeTime<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID,
  chargeLevelPercent: UInt32
) -> Result<UInt32, AcpiBatteryFailure> {
  guard (1...100).contains(chargeLevelPercent) else { return .failure(.invalidInput) }
  return acpiBatteryControlDword(
    &acpi, battery: node, name: acpiName("_BCT"),
    arguments: [.integer(UInt64(chargeLevelPercent))])
}

/// `_BMA`: ask firmware to use one measurement averaging interval in
/// milliseconds.
///
/// The returned DWORD is ACPI's exact result code: zero success, one when
/// the interval is outside the battery's measurement capability and two or
/// above reserved. A zero interval is invalid before invocation because the
/// method's defined input starts at one.
public func acpiBatterySetMeasurementAveraging<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID,
  intervalMilliseconds: UInt32
) -> Result<UInt32, AcpiBatteryFailure> {
  guard intervalMilliseconds != 0 else { return .failure(.invalidInput) }
  return acpiBatteryControlDword(
    &acpi, battery: node, name: acpiName("_BMA"),
    arguments: [.integer(UInt64(intervalMilliseconds))])
}

/// `_BMS`: ask firmware to use one measurement sampling time in
/// milliseconds. The result-word contract is `_BMA`'s.
public func acpiBatterySetMeasurementSampling<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID,
  samplingMilliseconds: UInt32
) -> Result<UInt32, AcpiBatteryFailure> {
  guard samplingMilliseconds != 0 else { return .failure(.invalidInput) }
  return acpiBatteryControlDword(
    &acpi, battery: node, name: acpiName("_BMS"),
    arguments: [.integer(UInt64(samplingMilliseconds))])
}

/// `_BMD`: maintenance capability and status evidence of one battery.
///
/// The words are ACPI's exact DWORDs. Bit zero of `statusBits` means an AML
/// calibration cycle is running, bits one and two mean charging is disabled
/// or discharge on AC is selected, bit three requests recalibration, bit
/// four recommends standby to speed charging and bits five and six say why
/// charge limiting cannot be suspended. Capability bits zero through five
/// describe which of those controls the battery system implements.
public struct AcpiBatteryMaintenanceData: Equatable, Sendable {
  public let statusBits: UInt32
  public let capabilityBits: UInt32
  public let recalibrateCount: UInt32
  public let quickRecalibrateSeconds: UInt32
  public let slowRecalibrateSeconds: UInt32

  public init(
    statusBits: UInt32, capabilityBits: UInt32, recalibrateCount: UInt32,
    quickRecalibrateSeconds: UInt32, slowRecalibrateSeconds: UInt32
  ) {
    self.statusBits = statusBits
    self.capabilityBits = capabilityBits
    self.recalibrateCount = recalibrateCount
    self.quickRecalibrateSeconds = quickRecalibrateSeconds
    self.slowRecalibrateSeconds = slowRecalibrateSeconds
  }

  public var calibrationRunning: Bool { statusBits & 1 != 0 }
  public var chargingDisabled: Bool { statusBits & 2 != 0 }
  public var dischargeOnACSelected: Bool { statusBits & 4 != 0 }
  public var recalibrationRequested: Bool { statusBits & 8 != 0 }
  public var standbySpeedsCalibration: Bool { statusBits & 0x10 != 0 }
  public var supportsCalibrationCycle: Bool { capabilityBits & 1 != 0 }
  public var supportsChargeDisable: Bool { capabilityBits & 2 != 0 }
  public var supportsDischargeOnAC: Bool { capabilityBits & 4 != 0 }
  public var controlsAllBatteriesTogether: Bool { capabilityBits & 8 != 0 }
  public var calibrationChargesFirst: Bool { capabilityBits & 0x10 != 0 }
  public var supportsChargeLimitingSuspension: Bool { capabilityBits & 0x20 != 0 }
}

/// Evaluate `_BMD`. Reserved status and capability bits are malformed rather
/// than silently ignored. ACPI also makes calibration state mutually
/// exclusive with manual charge/discharge control, so a contradiction is not
/// trusted as maintenance evidence.
public func acpiBatteryMaintenanceData<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID
) -> Result<AcpiBatteryMaintenanceData, AcpiBatteryFailure> {
  switch acpiBatteryControlValue(&acpi, battery: node, name: acpiName("_BMD"), arguments: []) {
  case .failure(let failure): return .failure(failure)
  case .success(let value):
    guard case .package(let package) = value, package.elements.count == 5,
      let status = acpiBatteryPackageInteger(&acpi, package.elements[0]),
      let capabilities = acpiBatteryPackageInteger(&acpi, package.elements[1]),
      let count = acpiBatteryPackageInteger(&acpi, package.elements[2]),
      let quick = acpiBatteryPackageInteger(&acpi, package.elements[3]),
      let slow = acpiBatteryPackageInteger(&acpi, package.elements[4]),
      status & ~UInt32(0x7f) == 0, capabilities & ~UInt32(0x3f) == 0,
      status & 1 == 0 || status & 0x6 == 0
    else { return .failure(.malformedBattery) }
    return .success(
      AcpiBatteryMaintenanceData(
        statusBits: status, capabilityBits: capabilities, recalibrateCount: count,
        quickRecalibrateSeconds: quick, slowRecalibrateSeconds: slow))
  }
}

private func acpiBatteryPackageInteger<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> UInt32? {
  guard let plain = acpi.plain(value) else { return nil }
  return acpiUInt32(plain)
}

/// `_BMC`: control calibration, charging and battery discharge while AC is
/// present. Only ACPI's defined low four control bits may be sent; bit zero
/// starts or ends the AML calibration cycle and overrides the manual bits as
/// ACPI specifies. The method returns nothing.
public func acpiBatteryMaintenanceControl<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID,
  controlBits: UInt32
) -> Result<Void, AcpiBatteryFailure> {
  guard controlBits & ~UInt32(0xf) == 0 else { return .failure(.invalidInput) }
  return acpiBatteryControlVoid(
    &acpi, battery: node, name: acpiName("_BMC"),
    arguments: [.integer(UInt64(controlBits))])
}

/// `_BPC`: static battery peak-power threshold capabilities.
public struct AcpiBatteryPowerCharacteristics: Equatable, Sendable {
  public let thresholdSupportBits: UInt32
  public let maximumInstantaneousPeakPowerThreshold: UInt32
  public let maximumSustainablePeakPowerThreshold: UInt32

  public init(
    thresholdSupportBits: UInt32, maximumInstantaneousPeakPowerThreshold: UInt32,
    maximumSustainablePeakPowerThreshold: UInt32
  ) {
    self.thresholdSupportBits = thresholdSupportBits
    self.maximumInstantaneousPeakPowerThreshold = maximumInstantaneousPeakPowerThreshold
    self.maximumSustainablePeakPowerThreshold = maximumSustainablePeakPowerThreshold
  }

  public var supportsInstantaneousPeakThreshold: Bool { thresholdSupportBits & 1 != 0 }
  public var supportsSustainablePeakThreshold: Bool { thresholdSupportBits & 2 != 0 }
}

/// Evaluate `_BPC`. Only revision one and the two defined support bits are
/// valid; the threshold units remain the battery information object's power
/// unit rather than being rewritten here.
public func acpiBatteryPowerCharacteristics<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID
) -> Result<AcpiBatteryPowerCharacteristics, AcpiBatteryFailure> {
  switch acpiBatteryControlValue(&acpi, battery: node, name: acpiName("_BPC"), arguments: []) {
  case .failure(let failure): return .failure(failure)
  case .success(let value):
    guard case .package(let package) = value, package.elements.count == 4,
      acpiBatteryPackageInteger(&acpi, package.elements[0]) == 1,
      let support = acpiBatteryPackageInteger(&acpi, package.elements[1]),
      let instantaneous = acpiBatteryPackageInteger(&acpi, package.elements[2]),
      let sustainable = acpiBatteryPackageInteger(&acpi, package.elements[3]),
      support & ~UInt32(3) == 0
    else { return .failure(.malformedBattery) }
    return .success(
      AcpiBatteryPowerCharacteristics(
        thresholdSupportBits: support,
        maximumInstantaneousPeakPowerThreshold: instantaneous,
        maximumSustainablePeakPowerThreshold: sustainable))
  }
}

/// `_BPS`: the battery's present power-delivery capability.
///
/// Levels use the battery power unit and periods milliseconds. Zero remains
/// ACPI's exact unsupported-feature marker.
public struct AcpiBatteryPowerState: Equatable, Sendable {
  public let instantaneousPeakPowerLevel: UInt32
  public let instantaneousPeakPowerMilliseconds: UInt32
  public let sustainablePeakPowerLevel: UInt32
  public let sustainablePeakPowerMilliseconds: UInt32

  public init(
    instantaneousPeakPowerLevel: UInt32, instantaneousPeakPowerMilliseconds: UInt32,
    sustainablePeakPowerLevel: UInt32, sustainablePeakPowerMilliseconds: UInt32
  ) {
    self.instantaneousPeakPowerLevel = instantaneousPeakPowerLevel
    self.instantaneousPeakPowerMilliseconds = instantaneousPeakPowerMilliseconds
    self.sustainablePeakPowerLevel = sustainablePeakPowerLevel
    self.sustainablePeakPowerMilliseconds = sustainablePeakPowerMilliseconds
  }
}

/// Evaluate revision-one `_BPS` without summing or caching batteries.
public func acpiBatteryPowerState<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID
) -> Result<AcpiBatteryPowerState, AcpiBatteryFailure> {
  switch acpiBatteryControlValue(&acpi, battery: node, name: acpiName("_BPS"), arguments: []) {
  case .failure(let failure): return .failure(failure)
  case .success(let value):
    guard case .package(let package) = value, package.elements.count == 5,
      acpiBatteryPackageInteger(&acpi, package.elements[0]) == 1,
      let instantaneous = acpiBatteryPackageInteger(&acpi, package.elements[1]),
      let instantaneousPeriod = acpiBatteryPackageInteger(&acpi, package.elements[2]),
      let sustainable = acpiBatteryPackageInteger(&acpi, package.elements[3]),
      let sustainablePeriod = acpiBatteryPackageInteger(&acpi, package.elements[4])
    else { return .failure(.malformedBattery) }
    return .success(
      AcpiBatteryPowerState(
        instantaneousPeakPowerLevel: instantaneous,
        instantaneousPeakPowerMilliseconds: instantaneousPeriod,
        sustainablePeakPowerLevel: sustainable,
        sustainablePeakPowerMilliseconds: sustainablePeriod))
  }
}

/// The threshold operand `_BPT` can program.
public enum AcpiBatteryPowerThreshold: UInt32, Equatable, Sendable {
  /// Clear every battery power threshold trip point. The value must be zero.
  case clearAll = 0
  case instantaneousPeakPower = 1
  case sustainablePeakPower = 2
}

/// Program `_BPT` at revision one and return ACPI's exact status DWORD.
///
/// The caller passes the `_BPC` maximum for the selected threshold when one
/// exists. A nonzero value above that maximum is invalid before firmware is
/// invoked; zero disables the selected threshold. Firmware's returned status
/// is preserved exactly: zero success, one invalid value, two timeout, three
/// unknown hardware error, four unsupported type, five unsupported revision
/// and six or above reserved.
public func acpiBatterySetPowerThreshold<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID,
  threshold: AcpiBatteryPowerThreshold, value: UInt32, maximum: UInt32?
) -> Result<UInt32, AcpiBatteryFailure> {
  if threshold == .clearAll {
    guard value == 0 else { return .failure(.invalidInput) }
  } else if let maximum, value > maximum {
    return .failure(.invalidInput)
  }
  return acpiBatteryControlDword(
    &acpi, battery: node, name: acpiName("_BPT"),
    arguments: [
      .integer(1), .integer(UInt64(threshold.rawValue)), .integer(UInt64(value)),
    ])
}

/// `_BTH`: communicate the battery thermal charge throttle as a percentage,
/// where 100 permits maximum charge current. Out-of-range policy never reaches
/// firmware.
public func acpiBatterySetThrottleLimit<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID,
  percent: UInt32
) -> Result<Void, AcpiBatteryFailure> {
  guard percent <= 100 else { return .failure(.invalidInput) }
  return acpiBatteryControlVoid(
    &acpi, battery: node, name: acpiName("_BTH"), arguments: [.integer(UInt64(percent))])
}

/// `_BTM`: the estimated seconds of runtime at a discharge rate in the
/// battery's power unit. Zero asks for the current average rate. Rates above
/// `0x7fffffff` are outside the method's input range. The exact result word
/// is preserved: zero means the rate cannot be supplied (or the battery is
/// critical for a current-rate query), one through `0xfffffffe` is seconds
/// and `0xffffffff` is unknown.
public func acpiBatteryTime<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID,
  dischargeRate: UInt32
) -> Result<UInt32, AcpiBatteryFailure> {
  guard dischargeRate <= 0x7fff_ffff else { return .failure(.invalidInput) }
  return acpiBatteryControlDword(
    &acpi, battery: node, name: acpiName("_BTM"),
    arguments: [.integer(UInt64(dischargeRate))])
}

/// `_BTP`: arm or clear the remaining-capacity trip point in the battery's
/// capacity unit. Zero clears it; one through `0x7fffffff` arms it. The
/// method returns nothing.
public func acpiBatterySetTripPoint<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, battery node: AcpiNodeID,
  capacity: UInt32
) -> Result<Void, AcpiBatteryFailure> {
  guard capacity <= 0x7fff_ffff else { return .failure(.invalidInput) }
  return acpiBatteryControlVoid(
    &acpi, battery: node, name: acpiName("_BTP"), arguments: [.integer(UInt64(capacity))])
}
