// Smart Battery information and present-state samples over the typed
// command channel.
//
// The Smart Battery interface separates slow identity evidence from the
// dynamic measurements a power consumer rereads. These probe types preserve
// both the raw command words and the exact decimal scale fields of
// SpecificationInfo. Nothing substitutes a configurable alarm threshold for
// the machine's warning or low capacity and nothing pretends that a failed
// command produced a measurement.

/// One decimal scale nibble from Smart Battery `SpecificationInfo`. The
/// nibble is the exponent in a power-of-ten multiplier; even the largest
/// encodable multiplier fits UInt64, while multiplying a real measurement
/// can still overflow and is checked at that use.
public struct SmartBatteryDecimalScale: Equatable, Sendable {
  public let exponent: UInt8

  public init(exponent: UInt8) {
    precondition(exponent <= 15)
    self.exponent = exponent
  }

  public var multiplier: UInt64 {
    var value: UInt64 = 1
    for _ in 0..<exponent { value *= 10 }
    return value
  }

  public func scaled(_ rawValue: UInt16) -> UInt64? {
    let scaled = UInt64(rawValue).multipliedReportingOverflow(by: multiplier)
    return scaled.overflow ? nil : scaled.partialValue
  }
}

/// The static Smart Battery command set: capacity and alarm configuration,
/// mode, design evidence, manufacture date, specification scaling, serial
/// number and identity blocks. Strings remain bytes because termination, padding and printable
/// presentation belong to the consumer rather than the command transport.
public struct SmartBatteryIdentitySample: Equatable, Sendable {
  public let remainingCapacityAlarm: UInt16
  public let remainingTimeAlarm: UInt16
  public let mode: SmartBatteryMode
  public let fullChargeCapacity: UInt16
  public let cycleCount: UInt16
  public let designCapacity: UInt16
  public let designVoltage: UInt16
  public let specification: SmartBatterySpecificationInfo
  public let manufactureDate: SmartBatteryManufactureDate
  public let serialNumber: UInt16
  public let manufacturerName: [UInt8]
  public let deviceName: [UInt8]
  public let deviceChemistry: [UInt8]

  public init(
    remainingCapacityAlarm: UInt16, remainingTimeAlarm: UInt16, mode: SmartBatteryMode,
    fullChargeCapacity: UInt16, cycleCount: UInt16, designCapacity: UInt16, designVoltage: UInt16,
    specification: SmartBatterySpecificationInfo, manufactureDate: SmartBatteryManufactureDate,
    serialNumber: UInt16, manufacturerName: [UInt8], deviceName: [UInt8], deviceChemistry: [UInt8]
  ) {
    self.remainingCapacityAlarm = remainingCapacityAlarm
    self.remainingTimeAlarm = remainingTimeAlarm
    self.mode = mode
    self.fullChargeCapacity = fullChargeCapacity
    self.cycleCount = cycleCount
    self.designCapacity = designCapacity
    self.designVoltage = designVoltage
    self.specification = specification
    self.manufactureDate = manufactureDate
    self.serialNumber = serialNumber
    self.manufacturerName = manufacturerName
    self.deviceName = deviceName
    self.deviceChemistry = deviceChemistry
  }

  public var voltageScale: SmartBatteryDecimalScale {
    SmartBatteryDecimalScale(exponent: specification.voltageScaleExponent)
  }
  public var currentScale: SmartBatteryDecimalScale {
    SmartBatteryDecimalScale(exponent: specification.currentScaleExponent)
  }

  /// Multiplier for capacity words in their mode-selected unit. Charge mode
  /// counts current-based capacity in milliampere-hours times the current
  /// scale. Power mode counts energy in tenths of a watt-hour times the same
  /// scale, hence the additional factor of ten.
  public var capacityMultiplier: UInt64 {
    currentScale.multiplier * (mode.capacityInPowerUnits ? 10 : 1)
  }

  /// A capacity word scaled to milliampere-hours in charge mode or
  /// milliwatt-hours in power mode. Nil means the hardware's exact value
  /// cannot fit UInt64, never a clamped capacity.
  public func scaledCapacity(_ rawValue: UInt16) -> UInt64? {
    let scaled = UInt64(rawValue).multipliedReportingOverflow(by: capacityMultiplier)
    return scaled.overflow ? nil : scaled.partialValue
  }

  /// A voltage word scaled to millivolts.
  public func scaledVoltage(_ rawValue: UInt16) -> UInt64? {
    voltageScale.scaled(rawValue)
  }

  /// The magnitude of a current word scaled to milliamperes. The sign of
  /// the current remains in `SmartBatteryStateSample`; this scale is only
  /// its unit multiplier.
  public func scaledCurrentMagnitude(_ rawValue: UInt16) -> UInt64? {
    currentScale.scaled(rawValue)
  }
}

/// The present-state Smart Battery command set this probe reads. Temperature
/// is in tenths of a kelvin. Current and average current are signed
/// two's-complement words: positive charge and negative discharge. Capacity
/// and voltage use the scale of the accompanying identity sample.
public struct SmartBatteryStateSample: Equatable, Sendable {
  public let temperatureDeciKelvin: UInt16
  public let voltage: UInt16
  public let current: Int16
  public let averageCurrent: Int16
  public let remainingCapacity: UInt16
  public let relativeStateOfCharge: UInt16
  public let status: SmartBatteryStatus

  public init(
    temperatureDeciKelvin: UInt16, voltage: UInt16, current: Int16, averageCurrent: Int16,
    remainingCapacity: UInt16, relativeStateOfCharge: UInt16, status: SmartBatteryStatus
  ) {
    self.temperatureDeciKelvin = temperatureDeciKelvin
    self.voltage = voltage
    self.current = current
    self.averageCurrent = averageCurrent
    self.remainingCapacity = remainingCapacity
    self.relativeStateOfCharge = relativeStateOfCharge
    self.status = status
  }

  /// Magnitude of the present current before the identity sample's decimal
  /// scale is applied. `Int16.min` has no positive Int16 magnitude, so its
  /// magnitude is represented exactly in UInt16.
  public var currentMagnitude: UInt16 {
    if current == Int16.min { return 0x8000 }
    return UInt16(current < 0 ? -current : current)
  }

  public var averageCurrentMagnitude: UInt16 {
    if averageCurrent == Int16.min { return 0x8000 }
    return UInt16(averageCurrent < 0 ? -averageCurrent : averageCurrent)
  }
}

/// Which smart-battery command failed and the exact command-channel error
/// it produced. A probe stops at the first failed command rather than
/// publishing a sample half old and half new.
public struct SmartBatteryProbeFailure: Error, Equatable, Sendable {
  public let command: UInt8
  public let error: SmartBatteryCommandError

  public init(command: UInt8, error: SmartBatteryCommandError) {
    self.command = command
    self.error = error
  }
}

/// Sequential probing of one selected Smart Battery. The command channel is
/// already serialized by the host; probe order matters because a manager or
/// selector may have to keep the intended battery selected while every
/// command is read.
public struct SmartBatteryProbe: Sendable {
  public let client: SmartBatterySMBusClient

  public init(client: SmartBatterySMBusClient) { self.client = client }

  private func value<Value>(
    _ command: UInt8, _ read: () -> Result<Value, SmartBatteryCommandError>
  ) throws(SmartBatteryProbeFailure) -> Value {
    switch read() {
    case .success(let answer): return answer
    case .failure(let error): throw SmartBatteryProbeFailure(command: command, error: error)
    }
  }

  /// Reads the slow-changing identity sample in specification command
  /// order. Every command in the sample must answer; optional manufacturer blocks
  /// are not treated as interchangeable substitutes for missing standard
  /// evidence.
  public func identity() throws(SmartBatteryProbeFailure) -> SmartBatteryIdentitySample {
    let alarm = try value(SmartBatteryCommand.remainingCapacityAlarm) {
      client.remainingCapacityAlarm()
    }
    let timeAlarm = try value(SmartBatteryCommand.remainingTimeAlarm) {
      client.remainingTimeAlarm()
    }
    let mode = try value(SmartBatteryCommand.batteryMode) { client.batteryMode() }
    let full = try value(SmartBatteryCommand.fullChargeCapacity) {
      client.fullChargeCapacity()
    }
    let cycles = try value(SmartBatteryCommand.cycleCount) { client.cycleCount() }
    let design = try value(SmartBatteryCommand.designCapacity) { client.designCapacity() }
    let voltage = try value(SmartBatteryCommand.designVoltage) { client.designVoltage() }
    let specification = try value(SmartBatteryCommand.specificationInfo) {
      client.specificationInfo()
    }
    let manufactureDate = try value(SmartBatteryCommand.manufactureDate) {
      client.manufactureDate()
    }
    let serial = try value(SmartBatteryCommand.serialNumber) { client.serialNumber() }
    let manufacturer = try value(SmartBatteryCommand.manufacturerName) {
      client.manufacturerNameBytes()
    }
    let name = try value(SmartBatteryCommand.deviceName) { client.deviceNameBytes() }
    let chemistry = try value(SmartBatteryCommand.deviceChemistry) {
      client.deviceChemistryBytes()
    }
    return SmartBatteryIdentitySample(
      remainingCapacityAlarm: alarm, remainingTimeAlarm: timeAlarm, mode: mode,
      fullChargeCapacity: full, cycleCount: cycles, designCapacity: design,
      designVoltage: voltage, specification: specification, manufactureDate: manufactureDate,
      serialNumber: serial,
      manufacturerName: manufacturer, deviceName: name, deviceChemistry: chemistry)
  }

  /// Reads the seven-measurement present-state sample in specification
  /// command order. All seven measurements are one sample boundary: a failure
  /// in the middle discards the whole sample.
  public func state() throws(SmartBatteryProbeFailure) -> SmartBatteryStateSample {
    let temperature = try value(SmartBatteryCommand.temperature) { client.temperature() }
    let voltage = try value(SmartBatteryCommand.voltage) { client.voltage() }
    let current = try value(SmartBatteryCommand.current) { client.current() }
    let average = try value(SmartBatteryCommand.averageCurrent) { client.averageCurrent() }
    let remaining = try value(SmartBatteryCommand.remainingCapacity) {
      client.remainingCapacity()
    }
    let charge = try value(SmartBatteryCommand.relativeStateOfCharge) {
      client.relativeStateOfCharge()
    }
    let status = try value(SmartBatteryCommand.batteryStatus) { client.batteryStatus() }
    return SmartBatteryStateSample(
      temperatureDeciKelvin: temperature, voltage: voltage, current: current,
      averageCurrent: average, remainingCapacity: remaining,
      relativeStateOfCharge: charge, status: status)
  }
}

/// The readable Smart Battery Charger evidence in command order. The
/// charger specification defines ChargerMode, ChargingCurrent,
/// ChargingVoltage and AlarmWarning as write-only slave functions; reading
/// them is undefined, so this sample is exactly ChargerSpecInfo and
/// ChargerStatus. No AC-online inference is made here.
public struct SmartBatteryChargerSample: Equatable, Sendable {
  public let specification: SmartBatteryChargerSpecificationInfo
  public let status: SmartBatteryChargerStatus

  public init(
    specification: SmartBatteryChargerSpecificationInfo, status: SmartBatteryChargerStatus
  ) {
    self.specification = specification
    self.status = status
  }
}

/// The two system-level words whose command numbers and common bit
/// positions a manager and selector share. `information` preserves the
/// static supported-slot mask and revision-code position; `state` is the
/// mutable presence, selection, charging and powering evidence whose
/// command-kind-specific bit fields are decoded separately. Command 0x02 is
/// deliberately absent here because it is BatterySystemStateCont on a
/// manager but the different SelectorPresets word on a selector.
public struct SmartBatteryManagerSample: Equatable, Sendable {
  public let state: SmartBatterySystemState
  public let information: SmartBatterySystemInfo

  public init(state: SmartBatterySystemState, information: SmartBatterySystemInfo) {
    self.state = state
    self.information = information
  }

  /// The revision-code evidence at command 0x04. One denotes a selector,
  /// eight or nine a system manager; other values are reserved and do not
  /// choose a command interpretation.
  public var revisionCode: UInt8 { information.revisionCode }
}

/// The complete command set of a device known to be a Smart Battery System
/// Manager, in ascending command order. Continuation evidence is required
/// by the manager specification; it is not interchangeable with selector
/// presets at the same command number.
public struct SmartBatterySystemManagerSample: Equatable, Sendable {
  public let state: SmartBatterySystemState
  public let continuation: SmartBatterySystemStateContinuation
  public let information: SmartBatterySystemManagerInfo

  public init(
    state: SmartBatterySystemState,
    continuation: SmartBatterySystemStateContinuation,
    information: SmartBatterySystemManagerInfo
  ) {
    self.state = state
    self.continuation = continuation
    self.information = information
  }
}

/// The command set of a device known to be a Smart Battery Selector.
/// SelectorPresets is optional in the selector specification, so it remains
/// nil when command 0x02 completes with the SMBus device-error status the
/// host uses for an unsupported command. Any other failure discards the
/// sample because it cannot be distinguished from a present selector that
/// failed to answer. State and information are always required.
public struct SmartBatterySelectorSample: Equatable, Sendable {
  public let state: SmartBatterySystemState
  public let presets: SmartBatterySelectorPresets?
  public let information: SmartBatterySelectorInfo

  public init(
    state: SmartBatterySystemState, presets: SmartBatterySelectorPresets?,
    information: SmartBatterySelectorInfo
  ) {
    self.state = state
    self.presets = presets
    self.information = information
  }
}

extension SmartBatteryProbe {
  /// Reads the two charger commands whose charger-slave direction is
  /// defined as readable, in ascending command order. As with a battery
  /// sample, the first failed command discards the whole sample and is
  /// named exactly.
  public func charger() throws(SmartBatteryProbeFailure) -> SmartBatteryChargerSample {
    let specification = try value(SmartBatteryChargerCommand.chargerSpecificationInfo) {
      client.chargerSpecificationInfo()
    }
    let status = try value(SmartBatteryChargerCommand.chargerStatus) { client.chargerStatus() }
    return SmartBatteryChargerSample(specification: specification, status: status)
  }

  /// Reads the optional selector register set of a combined charger and
  /// selector through the charger's command numbers. SelectorPresets is
  /// optional there exactly as it is at the selector address. The caller
  /// uses ChargerSpecInfo's selector-support bit to know whether this probe
  /// is meaningful; a device-error answer is otherwise preserved exactly.
  public func chargerSelector() throws(SmartBatteryProbeFailure) -> SmartBatterySelectorSample {
    let state = try value(SmartBatteryChargerCommand.selectorState) {
      client.chargerSelectorState()
    }
    let presets: SmartBatterySelectorPresets?
    switch client.chargerSelectorPresets() {
    case .success(let value): presets = value
    case .failure(.deviceStatus(ECSMBusStatus.deviceError)): presets = nil
    case .failure(let error):
      throw SmartBatteryProbeFailure(
        command: SmartBatteryChargerCommand.selectorPresets, error: error)
    }
    let information = try value(SmartBatteryChargerCommand.selectorInformation) {
      client.chargerSelectorInformation()
    }
    return SmartBatterySelectorSample(state: state, presets: presets, information: information)
  }

  /// Reads the manager or selector state and system information words.
  /// Selector systems use the same two command numbers for their subset.
  public func manager() throws(SmartBatteryProbeFailure) -> SmartBatteryManagerSample {
    let state = try value(SmartBatteryManagerCommand.state) { client.managerState() }
    let information = try value(SmartBatteryManagerCommand.information) {
      client.managerInformation()
    }
    return SmartBatteryManagerSample(state: state, information: information)
  }

  /// Reads the complete required Smart Battery System Manager command set
  /// in ascending command order. Use this only once command 0x04's revision
  /// code identifies a manager; on a selector, command 0x02 is a different
  /// word and must not be decoded as continuation state.
  public func systemManager() throws(SmartBatteryProbeFailure) -> SmartBatterySystemManagerSample {
    let state = try value(SmartBatteryManagerCommand.state) { client.managerState() }
    let continuation = try value(SmartBatteryManagerCommand.stateContinuation) {
      client.systemManagerStateContinuation()
    }
    let information = try value(SmartBatteryManagerCommand.information) {
      client.systemManagerInformation()
    }
    return SmartBatterySystemManagerSample(
      state: state, continuation: continuation, information: information)
  }

  /// Reads a Smart Battery Selector's required state and information words
  /// and its optional presets word. A device-error answer to command 0x02 is
  /// the unsupported optional command; every other command failure discards
  /// the sample with its exact command number.
  public func selector() throws(SmartBatteryProbeFailure) -> SmartBatterySelectorSample {
    let state = try value(SmartBatterySelectorCommand.state) { client.managerState() }
    let presets: SmartBatterySelectorPresets?
    switch client.selectorPresets() {
    case .success(let value): presets = value
    case .failure(.deviceStatus(ECSMBusStatus.deviceError)): presets = nil
    case .failure(let error):
      throw SmartBatteryProbeFailure(command: SmartBatterySelectorCommand.presets, error: error)
    }
    let information = try value(SmartBatterySelectorCommand.information) {
      client.selectorInformation()
    }
    return SmartBatterySelectorSample(state: state, presets: presets, information: information)
  }
}
