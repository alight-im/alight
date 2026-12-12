// Typed Smart Battery command transport over an EC-based SMBus host.
//
// The host controller speaks protocol numbers and byte arrays. Smart Battery
// devices speak command bytes with word, block and string shapes. This file
// keeps those layers separate: command numbers and bit fields are exact,
// while every SMBus status remains visible instead of being retried or
// converted into a guessed battery condition.

import TarwinDeviceKit

/// Smart Battery Data Specification command bytes. Commands 0x1d through
/// 0x1f are reserved by the specification; the optional manufacturer
/// function commands are named here but carry no invented semantics.
public enum SmartBatteryCommand {
  public static let manufacturerAccess: UInt8 = 0x00
  public static let remainingCapacityAlarm: UInt8 = 0x01
  public static let remainingTimeAlarm: UInt8 = 0x02
  public static let batteryMode: UInt8 = 0x03
  public static let atRate: UInt8 = 0x04
  public static let atRateTimeToFull: UInt8 = 0x05
  public static let atRateTimeToEmpty: UInt8 = 0x06
  public static let atRateOK: UInt8 = 0x07
  public static let temperature: UInt8 = 0x08
  public static let voltage: UInt8 = 0x09
  public static let current: UInt8 = 0x0a
  public static let averageCurrent: UInt8 = 0x0b
  public static let maxError: UInt8 = 0x0c
  public static let relativeStateOfCharge: UInt8 = 0x0d
  public static let absoluteStateOfCharge: UInt8 = 0x0e
  public static let remainingCapacity: UInt8 = 0x0f
  public static let fullChargeCapacity: UInt8 = 0x10
  public static let runTimeToEmpty: UInt8 = 0x11
  public static let averageTimeToEmpty: UInt8 = 0x12
  public static let averageTimeToFull: UInt8 = 0x13
  public static let chargingCurrent: UInt8 = 0x14
  public static let chargingVoltage: UInt8 = 0x15
  public static let batteryStatus: UInt8 = 0x16
  public static let cycleCount: UInt8 = 0x17
  public static let designCapacity: UInt8 = 0x18
  public static let designVoltage: UInt8 = 0x19
  public static let specificationInfo: UInt8 = 0x1a
  public static let manufactureDate: UInt8 = 0x1b
  public static let serialNumber: UInt8 = 0x1c
  public static let manufacturerName: UInt8 = 0x20
  public static let deviceName: UInt8 = 0x21
  public static let deviceChemistry: UInt8 = 0x22
  public static let manufacturerData: UInt8 = 0x23
  public static let optionalManufacturerFunction5: UInt8 = 0x2f
  public static let optionalManufacturerFunction4: UInt8 = 0x3c
  public static let optionalManufacturerFunction3: UInt8 = 0x3d
  public static let optionalManufacturerFunction2: UInt8 = 0x3e
  public static let optionalManufacturerFunction1: UInt8 = 0x3f
}

/// Smart Battery Charger Specification command bytes. ChargerMode,
/// ChargingCurrent, ChargingVoltage and AlarmWarning are write-only charger
/// slave functions; ChargerSpecInfo and ChargerStatus are the read-only
/// evidence. Commands 0x21, 0x22 and 0x24 are the optional selector register
/// set of a combined charger/selector component, the corresponding selector
/// command numbers ORed with 0x20.
public enum SmartBatteryChargerCommand {
  public static let chargerSpecificationInfo: UInt8 = 0x11
  public static let chargerMode: UInt8 = 0x12
  public static let chargerStatus: UInt8 = 0x13
  public static let chargingCurrent: UInt8 = 0x14
  public static let chargingVoltage: UInt8 = 0x15
  public static let alarmWarning: UInt8 = 0x16
  public static let selectorState: UInt8 = 0x21
  public static let selectorPresets: UInt8 = 0x22
  public static let selectorInformation: UInt8 = 0x24
}

/// Smart Battery System Manager command bytes used to inspect or select
/// the batteries behind the single smart-battery interface.
public enum SmartBatteryManagerCommand {
  /// BatterySystemState: presence, charging, powering and SMB selection
  /// nibbles. The same command number is SelectorState on a selector.
  public static let state: UInt8 = 0x01
  /// BatterySystemStateCont: AC and power-quality evidence plus charging
  /// inhibit, charger reset and calibration controls. A selector uses this
  /// command number for the different SelectorPresets word instead.
  public static let stateContinuation: UInt8 = 0x02
  /// BatterySystemInfo: bit zero through three are supported slots one
  /// through four. A selector uses this command number for SelectorInfo.
  public static let information: UInt8 = 0x04
}

/// Smart Battery Selector command bytes. State and information share the
/// manager's command numbers but command 0x02 is a different word; a caller
/// must first know which kind of device it is speaking to.
public enum SmartBatterySelectorCommand {
  public static let state: UInt8 = 0x01
  public static let presets: UInt8 = 0x02
  public static let information: UInt8 = 0x04
}

/// Why one typed smart-battery command did not produce its value.
public enum SmartBatteryCommandError: Error, Equatable, Sendable {
  /// EC access, timeout or locally invalid transaction input.
  case transport(DriverError)
  /// The SMBus transaction completed with this exact five-bit status code.
  case deviceStatus(UInt8)
  /// A read whose protocol defines a fixed word answer returned another
  /// byte count. The bytes themselves are not interpreted.
  case malformedWordReply(command: UInt8, byteCount: Int)
}

/// The bit fields of `BatteryMode()` (command 0x03). Some bits are controls
/// and some are capabilities; writing the word preserves exactly what the
/// caller chooses rather than inferring which subset is writable.
public struct SmartBatteryMode: Equatable, Sendable {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  public var internalChargeController: Bool { rawValue & 0x0001 != 0 }
  public var primaryBatterySupport: Bool { rawValue & 0x0002 != 0 }
  public var conditionCycle: Bool { rawValue & 0x0080 != 0 }
  public var chargeControllerEnabled: Bool { rawValue & 0x0100 != 0 }
  public var primaryBattery: Bool { rawValue & 0x0200 != 0 }
  public var alarm: Bool { rawValue & 0x2000 != 0 }
  public var charger: Bool { rawValue & 0x4000 != 0 }
  /// Capacity values are power in tenths of a watt-hour rather than charge
  /// in milliampere-hours.
  public var capacityInPowerUnits: Bool { rawValue & 0x8000 != 0 }
}

/// The bit fields of `SpecificationInfo()` (command 0x1a). Scale fields are
/// powers of ten applied to the voltage and current-capacity values; they
/// are preserved as exponents because unsupported values remain hardware
/// evidence.
public struct SmartBatterySpecificationInfo: Equatable, Sendable {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  public var revision: UInt8 { UInt8(rawValue & 0x000f) }
  public var version: UInt8 { UInt8((rawValue & 0x00f0) >> 4) }
  public var voltageScaleExponent: UInt8 { UInt8((rawValue & 0x0f00) >> 8) }
  public var currentScaleExponent: UInt8 { UInt8((rawValue & 0xf000) >> 12) }
}

/// The packed fields of `ManufactureDate()` (command 0x1b). No calendar
/// validation is applied: a battery's exact day, month and year fields are
/// evidence even when they cannot form a valid date.
public struct SmartBatteryManufactureDate: Equatable, Sendable {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  public var day: UInt8 { UInt8(rawValue & 0x001f) }
  public var month: UInt8 { UInt8((rawValue & 0x01e0) >> 5) }
  public var year: UInt16 { (rawValue >> 9) + 1980 }
}

/// The bit fields of charger `ChargeMode()` (command 0x12).
public struct SmartBatteryChargerMode: Equatable, Sendable {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  public var inhibitCharge: Bool { rawValue & 0x0001 != 0 }
  public var enablePolling: Bool { rawValue & 0x0002 != 0 }
  public var powerOnReset: Bool { rawValue & 0x0004 != 0 }
  public var resetToZero: Bool { rawValue & 0x0008 != 0 }
}

/// The fields of charger `ChargerSpecInfo()` (command 0x11).
public struct SmartBatteryChargerSpecificationInfo: Equatable, Sendable {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  /// One is charger specification 1.0, two is 1.1 and three is 1.1 with
  /// optional packet-error-checking support. Other values are reserved.
  public var specification: UInt8 { UInt8(rawValue & 0x000f) }
  public var selectorSupport: Bool { rawValue & 0x0010 != 0 }
  public var declaresPacketErrorChecking: Bool { specification == 3 }
  public var reservedBits: UInt16 { rawValue & 0xffe0 }
}

/// Which command interpretation the revision nibble of command 0x04
/// declares. A selector and a system manager share command numbers 0x01
/// and 0x04 but command 0x02 has unrelated meanings, so this evidence is
/// the boundary before either kind-specific command set is read.
public enum SmartBatteryControlDeviceKind: Equatable, Sendable {
  case selector
  case systemManager(packetErrorChecking: Bool)
  /// A revision code reserved by both specifications. It remains evidence;
  /// it must not be rounded into either command interpretation.
  case reserved(UInt8)

  public init(revisionCode: UInt8) {
    switch revisionCode {
    case 1: self = .selector
    case 8: self = .systemManager(packetErrorChecking: false)
    case 9: self = .systemManager(packetErrorChecking: true)
    default: self = .reserved(revisionCode)
    }
  }
}

/// The common low nibble of manager `BatterySystemInfo()` and selector
/// `SelectorInfo()` (both command 0x04). Bits above the supported-slot mask
/// are kind-specific and decoded by `SmartBatterySystemManagerInfo` or
/// `SmartBatterySelectorInfo` once the caller knows the command kind.
public struct SmartBatterySystemInfo: Equatable, Sendable {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  /// Bit zero is slot one through bit three slot four.
  public var supportedBatteryMask: UInt8 { UInt8(rawValue & 0x000f) }

  /// The encoded revision nibble shared by both information commands. The
  /// values are disjoint by specification: one is selector revision 1.0,
  /// while eight and nine are manager revision 1.0 without and with packet
  /// error checking. Other values are reserved evidence, not a kind guess.
  public var revisionCode: UInt8 { UInt8((rawValue & 0x00f0) >> 4) }
  public var deviceKind: SmartBatteryControlDeviceKind {
    SmartBatteryControlDeviceKind(revisionCode: revisionCode)
  }
}

/// The fields of a Smart Battery System Manager's `BatterySystemInfo()`.
public struct SmartBatterySystemManagerInfo: Equatable, Sendable {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  public var supportedBatteryMask: UInt8 { UInt8(rawValue & 0x000f) }
  /// Eight is manager specification revision 1.0; nine is revision 1.0
  /// with optional packet-error-checking support. Other values are reserved.
  public var revisionCode: UInt8 { UInt8((rawValue & 0x00f0) >> 4) }
  /// Decimal exponent applied to composite voltage values the manager
  /// produces when it intercepts battery commands.
  public var voltageScaleExponent: UInt8 { UInt8((rawValue & 0x0f00) >> 8) }
  /// Decimal exponent applied to composite current and capacity values the
  /// manager produces when it intercepts battery commands.
  public var currentScaleExponent: UInt8 { UInt8((rawValue & 0xf000) >> 12) }
  public var declaresPacketErrorChecking: Bool { revisionCode == 9 }
}

/// The fields of a Smart Battery System Manager's
/// `BatterySystemStateCont()` word (command 0x02). Read-only evidence,
/// writable controls and write-only pulse bits are kept in the one raw word;
/// sending it is exact transport behavior, while choosing power policy is
/// the caller's operation.
public struct SmartBatterySystemStateContinuation: Equatable, Sendable {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  public var acPowerPresent: Bool { rawValue & 0x0001 != 0 }
  public var powerNotGood: Bool { rawValue & 0x0002 != 0 }
  public var calibrationRequestSupported: Bool { rawValue & 0x0004 != 0 }
  public var calibrationRequested: Bool { rawValue & 0x0008 != 0 }
  public var chargingInhibited: Bool { rawValue & 0x0010 != 0 }
  /// Bit five always reads zero; writing one requests charger power-on
  /// reset. This property is the raw bit exactly as read.
  public var chargerPowerOnResetBit: Bool { rawValue & 0x0020 != 0 }
  public var calibrationActive: Bool { rawValue & 0x0040 != 0 }
  /// Bit zero is slot one through bit three slot four. At most one bit is
  /// meaningful to the calibration operation.
  public var calibrationBatteryMask: UInt8 { UInt8((rawValue & 0x0f00) >> 8) }
  /// Bits seven and twelve through fifteen are reserved by the manager
  /// specification and are expected to read as zero; they remain visible
  /// here rather than being corrected.
  public var reservedBits: UInt16 { rawValue & 0xf080 }
}

/// The fields of a Smart Battery Selector's `SelectorPresets()` word
/// (command 0x02). The high byte is reserved except the USE_NEXT nibble;
/// the low nibble is independent OK_TO_USE slot state.
public struct SmartBatterySelectorPresets: Equatable, Sendable {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  /// Bit zero is slot one through bit three slot four. Zero means the
  /// selector's own next-battery algorithm is in use.
  public var useNextBatteryMask: UInt8 { UInt8((rawValue & 0x0f00) >> 8) }
  /// Bit zero is slot one through bit three slot four. A present battery
  /// whose bit is zero must not be connected to either power bus.
  public var okToUseBatteryMask: UInt8 { UInt8(rawValue & 0x000f) }
  /// Bits four through seven and twelve through fifteen are reserved.
  public var reservedBits: UInt16 { rawValue & 0xf0f0 }
}

/// The fields of a Smart Battery Selector's `SelectorInfo()` word
/// (command 0x04).
public struct SmartBatterySelectorInfo: Equatable, Sendable {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  public var supportedBatteryMask: UInt8 { UInt8(rawValue & 0x000f) }
  /// One is selector specification revision 1.0; all other values are
  /// reserved.
  public var revisionCode: UInt8 { UInt8((rawValue & 0x00f0) >> 4) }
  /// Whether SelectorState reports charger status by inverting POWER_BY.
  public var chargingIndicator: Bool { rawValue & 0x0100 != 0 }
  public var reservedBits: UInt16 { rawValue & 0xfe00 }
}

/// A typed command channel to one smart-battery subsystem slave. The host
/// endpoint already serializes the register block; this value adds the
/// reserved slave address, packet-error-checking choice and command shapes.
/// Depending on the endpoint interface rather than the concrete register
/// owner lets the platform composition probe the same host endpoint it uses
/// for SMBus operation regions.
public struct SmartBatterySMBusClient: Sendable {
  public let bus: any EmbeddedControllerSMBusEndpoint
  public let address: SmartBatteryAddress
  public let usesPacketErrorChecking: Bool

  public init(
    bus: any EmbeddedControllerSMBusEndpoint, address: SmartBatteryAddress,
    usesPacketErrorChecking: Bool = false
  ) {
    self.bus = bus
    self.address = address
    self.usesPacketErrorChecking = usesPacketErrorChecking
  }

  /// Runs one exact protocol and requires SMBus status zero. Nonzero status
  /// is a completed device answer, not a transport failure.
  public func execute(
    protocol protocolNumber: UInt8, command: UInt8, data: [UInt8] = []
  ) -> Result<ECSMBusReply, SmartBatteryCommandError> {
    precondition(protocolNumber & ECSMBusProtocol.packetErrorChecking == 0)
    let protocolValue =
      protocolNumber | (usesPacketErrorChecking ? ECSMBusProtocol.packetErrorChecking : 0)
    switch bus.execute(
      protocol: protocolValue, address: address.rawValue, command: command, data: data)
    {
    case .failure(let error): return .failure(.transport(error))
    case .success(let reply):
      guard reply.status == ECSMBusStatus.ok else { return .failure(.deviceStatus(reply.status)) }
      return .success(reply)
    }
  }

  /// Reads one word. SMBus carries the low byte first; the answer is not
  /// byte-swapped or sign-interpreted here.
  public func readWord(_ command: UInt8) -> Result<UInt16, SmartBatteryCommandError> {
    execute(protocol: ECSMBusProtocol.readWord, command: command).requireWord(command: command)
  }

  /// Writes one word in the smart-battery byte order: low byte first.
  public func writeWord(_ command: UInt8, _ value: UInt16) -> Result<Void, SmartBatteryCommandError> {
    execute(
      protocol: ECSMBusProtocol.writeWord, command: command,
      data: [UInt8(truncatingIfNeeded: value), UInt8(value >> 8)]
    ).map { _ in () }
  }

  /// Reads one SMBus block. The host reply's byte count is part of the
  /// answer and is preserved in the array length.
  public func readBlock(_ command: UInt8) -> Result<[UInt8], SmartBatteryCommandError> {
    execute(protocol: ECSMBusProtocol.readBlock, command: command).map(\.data)
  }

  /// Writes one SMBus block without adding a count byte to `bytes`; the
  /// host's block-count register carries the count.
  public func writeBlock(_ command: UInt8, _ bytes: [UInt8]) -> Result<Void, SmartBatteryCommandError> {
    execute(protocol: ECSMBusProtocol.writeBlock, command: command, data: bytes).map { _ in () }
  }

  /// One word process call. The input word is sent low byte first and the
  /// reply is decoded with the same exact shape as `readWord`.
  public func processCall(_ command: UInt8, _ value: UInt16) -> Result<UInt16, SmartBatteryCommandError> {
    execute(
      protocol: ECSMBusProtocol.processCall, command: command,
      data: [UInt8(truncatingIfNeeded: value), UInt8(value >> 8)]
    ).requireWord(command: command)
  }

  /// One block process call. Input and output byte counts are the SMBus
  /// block counts of their respective directions.
  public func blockProcessCall(_ command: UInt8, _ bytes: [UInt8])
    -> Result<[UInt8], SmartBatteryCommandError>
  {
    execute(protocol: ECSMBusProtocol.blockProcessCall, command: command, data: bytes).map(\.data)
  }
}

extension Result where Success == ECSMBusReply, Failure == SmartBatteryCommandError {
  fileprivate func requireWord(command: UInt8) -> Result<UInt16, SmartBatteryCommandError> {
    flatMap { reply in
      guard reply.data.count == 2 else {
        return .failure(.malformedWordReply(command: command, byteCount: reply.data.count))
      }
      return .success(UInt16(reply.data[0]) | UInt16(reply.data[1]) << 8)
    }
  }
}

extension SmartBatterySMBusClient {
  // MARK: Smart Battery words

  public func manufacturerAccess() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.manufacturerAccess)
  }
  public func writeManufacturerAccess(_ value: UInt16) -> Result<Void, SmartBatteryCommandError> {
    writeWord(SmartBatteryCommand.manufacturerAccess, value)
  }
  public func remainingCapacityAlarm() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.remainingCapacityAlarm)
  }
  public func writeRemainingCapacityAlarm(_ value: UInt16) -> Result<Void, SmartBatteryCommandError> {
    writeWord(SmartBatteryCommand.remainingCapacityAlarm, value)
  }
  public func remainingTimeAlarm() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.remainingTimeAlarm)
  }
  public func writeRemainingTimeAlarm(_ value: UInt16) -> Result<Void, SmartBatteryCommandError> {
    writeWord(SmartBatteryCommand.remainingTimeAlarm, value)
  }
  public func batteryMode() -> Result<SmartBatteryMode, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.batteryMode).map(SmartBatteryMode.init(rawValue:))
  }
  public func writeBatteryMode(_ mode: SmartBatteryMode) -> Result<Void, SmartBatteryCommandError> {
    writeWord(SmartBatteryCommand.batteryMode, mode.rawValue)
  }
  /// Writes the signed charge or discharge rate used by the AtRate commands.
  public func writeAtRate(_ rate: Int16) -> Result<Void, SmartBatteryCommandError> {
    writeWord(SmartBatteryCommand.atRate, UInt16(bitPattern: rate))
  }
  public func atRateTimeToFull() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.atRateTimeToFull)
  }
  public func atRateTimeToEmpty() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.atRateTimeToEmpty)
  }
  public func atRateOK() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.atRateOK)
  }
  /// Temperature in tenths of a kelvin, exactly as the word encodes it.
  public func temperature() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.temperature)
  }
  public func voltage() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.voltage)
  }
  /// Signed current; positive values charge and negative values discharge.
  public func current() -> Result<Int16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.current).map { Int16(bitPattern: $0) }
  }
  public func averageCurrent() -> Result<Int16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.averageCurrent).map { Int16(bitPattern: $0) }
  }
  public func maxError() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.maxError)
  }
  public func relativeStateOfCharge() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.relativeStateOfCharge)
  }
  public func absoluteStateOfCharge() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.absoluteStateOfCharge)
  }
  public func remainingCapacity() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.remainingCapacity)
  }
  public func fullChargeCapacity() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.fullChargeCapacity)
  }
  public func runTimeToEmpty() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.runTimeToEmpty)
  }
  public func averageTimeToEmpty() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.averageTimeToEmpty)
  }
  public func averageTimeToFull() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.averageTimeToFull)
  }
  public func chargingCurrent() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.chargingCurrent)
  }
  public func chargingVoltage() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.chargingVoltage)
  }
  public func batteryStatus() -> Result<SmartBatteryStatus, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.batteryStatus).map(SmartBatteryStatus.init(rawValue:))
  }
  public func cycleCount() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.cycleCount)
  }
  public func designCapacity() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.designCapacity)
  }
  public func designVoltage() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.designVoltage)
  }
  public func specificationInfo() -> Result<SmartBatterySpecificationInfo, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.specificationInfo).map(SmartBatterySpecificationInfo.init(rawValue:))
  }
  public func manufactureDate() -> Result<SmartBatteryManufactureDate, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.manufactureDate).map(SmartBatteryManufactureDate.init(rawValue:))
  }
  public func serialNumber() -> Result<UInt16, SmartBatteryCommandError> {
    readWord(SmartBatteryCommand.serialNumber)
  }

  // MARK: Smart Battery blocks

  /// The exact block bytes of the manufacturer-name string command. String
  /// termination, padding and character validation are presentation policy
  /// of the consumer, not transport behavior.
  public func manufacturerNameBytes() -> Result<[UInt8], SmartBatteryCommandError> {
    readBlock(SmartBatteryCommand.manufacturerName)
  }
  public func deviceNameBytes() -> Result<[UInt8], SmartBatteryCommandError> {
    readBlock(SmartBatteryCommand.deviceName)
  }
  public func deviceChemistryBytes() -> Result<[UInt8], SmartBatteryCommandError> {
    readBlock(SmartBatteryCommand.deviceChemistry)
  }
  public func manufacturerData() -> Result<[UInt8], SmartBatteryCommandError> {
    readBlock(SmartBatteryCommand.manufacturerData)
  }

  // MARK: Smart Battery Charger

  public func chargerSpecificationInfo()
    -> Result<SmartBatteryChargerSpecificationInfo, SmartBatteryCommandError>
  {
    readWord(SmartBatteryChargerCommand.chargerSpecificationInfo)
      .map(SmartBatteryChargerSpecificationInfo.init(rawValue:))
  }
  /// Writes the write-only ChargerMode control word. Its inhibit and
  /// polling effects are read back through ChargerStatus; the specification
  /// explicitly leaves a read of command 0x12 undefined, so no typed read
  /// operation exists for it.
  public func writeChargerMode(_ mode: SmartBatteryChargerMode)
    -> Result<Void, SmartBatteryCommandError>
  {
    writeWord(SmartBatteryChargerCommand.chargerMode, mode.rawValue)
  }
  public func chargerStatus() -> Result<SmartBatteryChargerStatus, SmartBatteryCommandError> {
    readWord(SmartBatteryChargerCommand.chargerStatus).map(SmartBatteryChargerStatus.init(rawValue:))
  }
  /// Writes the write-only charging-current request in milliamperes.
  public func writeChargerChargingCurrent(_ milliamperes: UInt16)
    -> Result<Void, SmartBatteryCommandError>
  {
    writeWord(SmartBatteryChargerCommand.chargingCurrent, milliamperes)
  }
  /// Writes the write-only charging-voltage request in millivolts.
  public func writeChargerChargingVoltage(_ millivolts: UInt16)
    -> Result<Void, SmartBatteryCommandError>
  {
    writeWord(SmartBatteryChargerCommand.chargingVoltage, millivolts)
  }
  /// Writes an AlarmWarning word to the charger. A battery ordinarily
  /// masters this message; the host operation is exact transport where the
  /// platform composition requires it.
  public func writeChargerAlarmWarning(_ value: UInt16) -> Result<Void, SmartBatteryCommandError> {
    writeWord(SmartBatteryChargerCommand.alarmWarning, value)
  }

  // MARK: Optional charger selector registers

  /// Reads SelectorState through a combined charger/selector's command
  /// 0x21. ChargerSpecInfo's SELECTOR_SUPPORT bit is the exact evidence that
  /// this optional register exists.
  public func chargerSelectorState() -> Result<SmartBatterySystemState, SmartBatteryCommandError> {
    readWord(SmartBatteryChargerCommand.selectorState).map(SmartBatterySystemState.init(rawValue:))
  }
  public func writeChargerSelectorState(_ state: SmartBatterySystemState)
    -> Result<Void, SmartBatteryCommandError>
  {
    writeWord(SmartBatteryChargerCommand.selectorState, state.rawValue)
  }
  public func chargerSelectorPresets()
    -> Result<SmartBatterySelectorPresets, SmartBatteryCommandError>
  {
    readWord(SmartBatteryChargerCommand.selectorPresets)
      .map(SmartBatterySelectorPresets.init(rawValue:))
  }
  public func writeChargerSelectorPresets(_ presets: SmartBatterySelectorPresets)
    -> Result<Void, SmartBatteryCommandError>
  {
    writeWord(SmartBatteryChargerCommand.selectorPresets, presets.rawValue)
  }
  public func chargerSelectorInformation()
    -> Result<SmartBatterySelectorInfo, SmartBatteryCommandError>
  {
    readWord(SmartBatteryChargerCommand.selectorInformation)
      .map(SmartBatterySelectorInfo.init(rawValue:))
  }

  // MARK: Smart Battery System Manager and Selector common state

  /// Reads the state word at the command number shared by a manager's
  /// BatterySystemState and a selector's SelectorState. Which bits are
  /// writable and whether a selector inverts charging indications belong to
  /// the command kind; the raw nibble positions are common.
  public func managerState() -> Result<SmartBatterySystemState, SmartBatteryCommandError> {
    readWord(SmartBatteryManagerCommand.state).map(SmartBatterySystemState.init(rawValue:))
  }
  /// Writes the exact state word the caller supplies. Prefer the explicit
  /// manager or selector selection operations below: selector state uses
  /// all-ones nibbles as do-not-modify masks, so copying a read word back is
  /// not a neutral write.
  public func writeManagerState(_ state: SmartBatterySystemState)
    -> Result<Void, SmartBatteryCommandError>
  {
    writeWord(SmartBatteryManagerCommand.state, state.rawValue)
  }
  /// Reads the information word at the command number shared by
  /// BatterySystemInfo and SelectorInfo, exposing only the common slot mask
  /// and revision-code position.
  public func managerInformation() -> Result<SmartBatterySystemInfo, SmartBatteryCommandError> {
    readWord(SmartBatteryManagerCommand.information).map(SmartBatterySystemInfo.init(rawValue:))
  }

  // MARK: Smart Battery System Manager

  public func systemManagerInformation()
    -> Result<SmartBatterySystemManagerInfo, SmartBatteryCommandError>
  {
    readWord(SmartBatteryManagerCommand.information)
      .map(SmartBatterySystemManagerInfo.init(rawValue:))
  }
  public func systemManagerStateContinuation()
    -> Result<SmartBatterySystemStateContinuation, SmartBatteryCommandError>
  {
    readWord(SmartBatteryManagerCommand.stateContinuation)
      .map(SmartBatterySystemStateContinuation.init(rawValue:))
  }
  public func writeSystemManagerStateContinuation(
    _ state: SmartBatterySystemStateContinuation
  ) -> Result<Void, SmartBatteryCommandError> {
    writeWord(SmartBatteryManagerCommand.stateContinuation, state.rawValue)
  }

  /// Selects one battery slot, one through four, for host SMBus access
  /// through a system manager. Writes outside the SMB nibble are ignored by
  /// a manager, so the exact word carries only that one-hot selection.
  public func selectSystemManagerBattery(slot: UInt8) -> Result<Void, SmartBatteryCommandError> {
    precondition((1...4).contains(slot))
    return writeManagerState(
      SmartBatterySystemState(rawValue: UInt16(1) << UInt16(11 + slot)))
  }

  /// Selects the manager's composite view of the batteries powering the
  /// system, the all-ones SMB nibble of BatterySystemState.
  public func selectSystemManagerCompositeBattery() -> Result<Void, SmartBatteryCommandError> {
    writeManagerState(SmartBatterySystemState(rawValue: 0xf000))
  }

  // MARK: Smart Battery Selector

  public func selectorInformation() -> Result<SmartBatterySelectorInfo, SmartBatteryCommandError> {
    readWord(SmartBatterySelectorCommand.information).map(SmartBatterySelectorInfo.init(rawValue:))
  }
  public func selectorPresets() -> Result<SmartBatterySelectorPresets, SmartBatteryCommandError> {
    readWord(SmartBatterySelectorCommand.presets).map(SmartBatterySelectorPresets.init(rawValue:))
  }
  public func writeSelectorPresets(_ presets: SmartBatterySelectorPresets)
    -> Result<Void, SmartBatteryCommandError>
  {
    writeWord(SmartBatterySelectorCommand.presets, presets.rawValue)
  }

  /// Selects one battery slot for host SMBus access without asking to
  /// modify the selector's power or charging connections. SelectorState
  /// defines all-ones POWER_BY and CHARGE nibbles as do-not-modify masks;
  /// the present-state nibble is read-only and is written masked as well.
  public func selectSelectorBatteryForCommunication(slot: UInt8)
    -> Result<Void, SmartBatteryCommandError>
  {
    precondition((1...4).contains(slot))
    let bit = UInt16(1) << UInt16(slot - 1)
    return writeManagerState(SmartBatterySystemState(rawValue: bit << 12 | 0x0fff))
  }

  /// Selects the battery that powers the system. SelectorState requires
  /// POWER_BY and SMB to name the same battery; CHARGE is masked with all
  /// ones so this operation does not change the charging connection.
  public func selectSelectorBatteryForPower(slot: UInt8) -> Result<Void, SmartBatteryCommandError> {
    precondition((1...4).contains(slot))
    let bit = UInt16(1) << UInt16(slot - 1)
    return writeManagerState(
      SmartBatterySystemState(rawValue: bit << 12 | bit << 8 | 0x00ff))
  }

  /// Selects AC as the system power source through a selector. POWER_BY is
  /// zero, the selector encoding for AC power. SMB and CHARGE are masked
  /// with all ones so host communication and charging connections do not
  /// change; unlike battery power selection, AC power does not require SMB
  /// to name the power source.
  public func selectSelectorACPower() -> Result<Void, SmartBatteryCommandError> {
    writeManagerState(SmartBatterySystemState(rawValue: 0xf0ff))
  }

  /// Selects the battery connected to the charger, or zero for no battery.
  /// POWER_BY and SMB are masked with all ones so this operation does not
  /// change which battery powers the system or is on the host SMBus.
  public func selectSelectorChargingBattery(slot: UInt8?) -> Result<Void, SmartBatteryCommandError> {
    if let slot { precondition((1...4).contains(slot)) }
    let bit = slot.map { UInt16(1) << UInt16($0 - 1) } ?? 0
    return writeManagerState(SmartBatterySystemState(rawValue: 0xff00 | bit << 4 | 0x000f))
  }

  /// Deselects every battery from host SMBus communication through a Smart
  /// Battery Selector while leaving power and charging connections untouched.
  /// SelectorState's POWER_BY, CHARGE and present-state nibbles are written
  /// with their all-ones do-not-modify masks; the SMB nibble is zero, the
  /// encoding for no selected battery.
  public func deselectSelectorBatteryForCommunication() -> Result<Void, SmartBatteryCommandError> {
    writeManagerState(SmartBatterySystemState(rawValue: 0x0fff))
  }

  // MARK: Combined Smart Battery Charger and Selector

  /// Selects one battery slot for host SMBus communication through a
  /// combined charger/selector's optional SelectorState register (command
  /// 0x21), using the same all-ones do-not-modify masks as the selector's
  /// own command 0x01.
  public func selectChargerSelectorBatteryForCommunication(slot: UInt8)
    -> Result<Void, SmartBatteryCommandError>
  {
    precondition((1...4).contains(slot))
    let bit = UInt16(1) << UInt16(slot - 1)
    return writeChargerSelectorState(
      SmartBatterySystemState(rawValue: bit << 12 | 0x0fff))
  }

  /// Deselects every battery from host SMBus communication through a
  /// combined charger/selector's optional SelectorState register without
  /// modifying power or charging connections.
  public func deselectChargerSelectorBatteryForCommunication()
    -> Result<Void, SmartBatteryCommandError>
  {
    writeChargerSelectorState(SmartBatterySystemState(rawValue: 0x0fff))
  }

  /// Selects the battery that powers the system through a combined
  /// charger/selector. SelectorState requires POWER_BY and SMB to name the
  /// same battery; CHARGE is masked with all ones so the operation does not
  /// change the charging connection.
  public func selectChargerSelectorBatteryForPower(slot: UInt8)
    -> Result<Void, SmartBatteryCommandError>
  {
    precondition((1...4).contains(slot))
    let bit = UInt16(1) << UInt16(slot - 1)
    return writeChargerSelectorState(
      SmartBatterySystemState(rawValue: bit << 12 | bit << 8 | 0x00ff))
  }

  /// Selects AC as the system power source through a combined
  /// charger/selector. POWER_BY is zero while SMB and CHARGE carry their
  /// all-ones do-not-modify masks.
  public func selectChargerSelectorACPower() -> Result<Void, SmartBatteryCommandError> {
    writeChargerSelectorState(SmartBatterySystemState(rawValue: 0xf0ff))
  }

  /// Selects the battery connected to the charger through a combined
  /// charger/selector, or zero for no battery. POWER_BY and SMB are masked
  /// with all ones so the operation changes neither system power nor host
  /// SMBus communication.
  public func selectChargerSelectorChargingBattery(slot: UInt8?)
    -> Result<Void, SmartBatteryCommandError>
  {
    if let slot { precondition((1...4).contains(slot)) }
    let bit = slot.map { UInt16(1) << UInt16($0 - 1) } ?? 0
    return writeChargerSelectorState(
      SmartBatterySystemState(rawValue: 0xff00 | bit << 4 | 0x000f))
  }
}
