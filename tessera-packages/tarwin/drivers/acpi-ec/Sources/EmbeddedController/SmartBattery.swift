// Smart Battery alarm evidence carried by the SMBus host controller.
//
// ACPI section 10.1.1 defines three alarm sources and what each puts in the
// host's two alarm-data registers: a Smart Battery Charger reports its
// ChargerStatus word, a Smart Battery System Manager its BatterySystemState
// word (a Selector its SelectorState word), and a Smart Battery its
// BatteryStatus word. The host interface itself does not know that meaning;
// these types decode it without turning the evidence into policy.

/// The reserved seven-bit SMBus addresses of the smart-battery subsystem
/// (ACPI 6.4 section 10.1.1). A Smart Battery Selector is a subset of the
/// system manager and uses the manager's address.
public enum SmartBatteryAddress: UInt8, Equatable, Sendable {
  case charger = 0x09
  case systemManagerOrSelector = 0x0a
  case battery = 0x0b
}

/// A smart-battery word in the order SMBus carries it: the first data byte
/// is the low byte and the second the high byte.
public struct SmartBatteryWord: Equatable, Sendable {
  public let rawValue: UInt16

  public init(first: UInt8, second: UInt8) {
    rawValue = UInt16(first) | UInt16(second) << 8
  }

  public init(_ data: ECSMBusAlarmData) {
    self.init(first: data.first, second: data.second)
  }
}

/// The bits of a battery's `BatteryStatus()` word (Smart Battery Data
/// Specification, command 0x16). Bits zero through three are an error code,
/// not independent flags; bits four through seven are the battery's present
/// operating state and bits eight through fifteen its alarm and safety
/// state.
public struct SmartBatteryStatus: Equatable, Sendable {
  public enum ErrorCode: UInt8, Equatable, Sendable {
    case ok = 0
    case busy = 1
    case reserved = 2
    case unsupportedCommand = 3
    case accessDenied = 4
    case overflow = 5
    case badSize = 6
    case unknownError = 7
  }

  public let rawValue: UInt16
  /// The exact low-nibble error number. Values eight through fifteen are
  /// reserved and remain nil rather than becoming an invented error.
  public let error: ErrorCode?

  public init(rawValue: UInt16) {
    self.rawValue = rawValue
    error = ErrorCode(rawValue: UInt8(rawValue & 0x000f))
  }

  public init(first: UInt8, second: UInt8) {
    self.init(rawValue: SmartBatteryWord(first: first, second: second).rawValue)
  }

  public var fullyDischarged: Bool { rawValue & 0x0010 != 0 }
  public var fullyCharged: Bool { rawValue & 0x0020 != 0 }
  public var discharging: Bool { rawValue & 0x0040 != 0 }
  public var initialized: Bool { rawValue & 0x0080 != 0 }
  public var remainingTimeAlarm: Bool { rawValue & 0x0100 != 0 }
  public var remainingCapacityAlarm: Bool { rawValue & 0x0200 != 0 }
  public var terminateDischarge: Bool { rawValue & 0x0800 != 0 }
  public var overTemperature: Bool { rawValue & 0x1000 != 0 }
  public var terminateCharge: Bool { rawValue & 0x4000 != 0 }
  public var overCharged: Bool { rawValue & 0x8000 != 0 }

  /// Either capacity threshold alarm the battery can raise. Both mean its
  /// runtime state must be reread; neither says static battery identity or
  /// capacity evidence changed.
  public var capacityAlarm: Bool { remainingTimeAlarm || remainingCapacityAlarm }

  /// The battery is asking charging or discharging to stop, or reports a
  /// thermal or overcharge hazard. This is still dynamic battery status
  /// evidence, not a battery insertion or removal.
  public var safetyAlarm: Bool {
    terminateDischarge || overTemperature || terminateCharge || overCharged
  }
}

/// The bit positions of a Smart Battery System Manager's
/// `BatterySystemState()` word and of a Smart Battery Selector's
/// `SelectorState()` word. Both words are four slot-mask nibbles: presence,
/// charger connection, system-power connection and host-SMBus selection.
/// Their writability and a selector's inverted charging indications are
/// command-kind specific; this type preserves the exact raw positions rather
/// than hiding that distinction.
public struct SmartBatterySystemState: Equatable, Sendable {
  public let rawValue: UInt16

  public init(rawValue: UInt16) { self.rawValue = rawValue }

  public init(first: UInt8, second: UInt8) {
    self.init(rawValue: SmartBatteryWord(first: first, second: second).rawValue)
  }

  /// Bit zero is slot one through bit three slot four.
  public var batteryPresenceMask: UInt8 { UInt8(rawValue & 0x000f) }

  /// The CHARGE nibble in the same slot-bit numbering: bit zero is slot one
  /// through bit three slot four. In a manager this is exact charging
  /// connection state. In a selector the raw nibble may be inverted when AC
  /// is present, as SelectorState defines.
  public var chargingBatteryMask: UInt8 { UInt8((rawValue & 0x00f0) >> 4) }

  /// The POWER_BY nibble in the same slot-bit numbering. Zero is AC power
  /// in a selector. In a manager the nibble can be multi-bit when batteries
  /// power the system simultaneously; a manager's all-ones SMB nibble means
  /// composite reporting of exactly these batteries.
  public var poweringBatteryMask: UInt8 { UInt8((rawValue & 0x0f00) >> 8) }

  /// The SMB selection nibble in the same slot-bit numbering as
  /// `batteryPresenceMask`; zero when no battery is selected. In a manager
  /// the value fifteen is not a slot: it selects composite reporting of the
  /// powering batteries.
  public var selectedBatteryMask: UInt8 { UInt8((rawValue & 0xf000) >> 12) }

  /// Whether a manager's SMB nibble requests composite reporting. Selector
  /// state has no composite encoding; there fifteen is invalid rather than
  /// composite evidence.
  public var compositeBatterySelected: Bool { selectedBatteryMask == 0x0f }

  /// State bits outside the architecturally common presence and selector
  /// fields. A transition here is real evidence that the subsystem changed,
  /// but does not by itself identify which battery's static information did.
  public var controlStateBits: UInt16 { rawValue & 0x0ff0 }
}

/// The bits of a Smart Battery Charger's `ChargerStatus()` word (Smart
/// Battery Charger Specification, command 0x13).
public struct SmartBatteryChargerStatus: Equatable, Sendable {
  public let rawValue: UInt16

  public init(rawValue: UInt16) { self.rawValue = rawValue }

  public init(first: UInt8, second: UInt8) {
    self.init(rawValue: SmartBatteryWord(first: first, second: second).rawValue)
  }

  public var chargeInhibited: Bool { rawValue & 0x0001 != 0 }
  public var pollingEnabled: Bool { rawValue & 0x0002 != 0 }
  public var voltageNotRegulated: Bool { rawValue & 0x0004 != 0 }
  public var currentNotRegulated: Bool { rawValue & 0x0008 != 0 }
  /// The charger is operating to the specification's level-two or
  /// level-three charge algorithm.
  public var level2Charging: Bool { rawValue & 0x0010 != 0 }
  public var level3Charging: Bool { rawValue & 0x0020 != 0 }
  public var currentOverregulated: Bool { rawValue & 0x0040 != 0 }
  public var voltageOverregulated: Bool { rawValue & 0x0080 != 0 }
  public var resistanceOverrange: Bool { rawValue & 0x0100 != 0 }
  public var resistanceCold: Bool { rawValue & 0x0200 != 0 }
  public var resistanceHot: Bool { rawValue & 0x0400 != 0 }
  public var resistanceUnderrange: Bool { rawValue & 0x0800 != 0 }
  public var alarmInhibited: Bool { rawValue & 0x1000 != 0 }
  public var powerFail: Bool { rawValue & 0x2000 != 0 }
  /// A battery is present to the charger. A transition of this bit is exact
  /// insertion or removal evidence; unlike a manager's state it does not
  /// number more than one battery slot.
  public var batteryPresent: Bool { rawValue & 0x4000 != 0 }
  public var acPowerPresent: Bool { rawValue & 0x8000 != 0 }

  /// Every charger-status bit other than battery presence and AC presence.
  /// Bit thirteen is power-fail evidence and bits zero through twelve are
  /// charging-operation state; none of these is static battery identity.
  public var chargeStateBits: UInt16 { rawValue & 0x3fff }
}

/// One decoded SMBus alarm from a smart-battery subsystem device. Exactly
/// one of the source-specific words is meaningful, selected by the alarming
/// slave address. Alarms from any other address are not smart-battery
/// evidence and do not construct this type.
public struct SmartBatteryAlarmEvidence: Equatable, Sendable {
  public enum Source: Equatable, Sendable {
    case charger(SmartBatteryChargerStatus)
    case systemManagerOrSelector(SmartBatterySystemState)
    case battery(SmartBatteryStatus)
  }

  /// The namespace path of the SMBus host controller that received the
  /// alarm. Paths distinguish the same seven-bit address on separate
  /// segments.
  public let hostPath: String
  public let address: SmartBatteryAddress
  public let source: Source
  /// The two bytes exactly as the host reported them.
  public let data: ECSMBusAlarmData
  /// The word formed with the first byte low and the second byte high, the
  /// byte order the smart-battery command specifications define.
  public let word: UInt16

  public init?(_ alarm: ECSMBusAlarm) {
    guard let address = SmartBatteryAddress(rawValue: alarm.address) else { return nil }
    let value = SmartBatteryWord(alarm.data).rawValue
    hostPath = alarm.path
    self.address = address
    data = alarm.data
    word = value
    switch address {
    case .charger:
      source = .charger(SmartBatteryChargerStatus(rawValue: value))
    case .systemManagerOrSelector:
      source = .systemManagerOrSelector(SmartBatterySystemState(rawValue: value))
    case .battery:
      source = .battery(SmartBatteryStatus(rawValue: value))
    }
  }
}
