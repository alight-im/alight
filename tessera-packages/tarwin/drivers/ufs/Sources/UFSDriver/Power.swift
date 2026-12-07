/// UFS device power modes selected by START STOP UNIT on the device
/// well-known logical unit. The values are the UFS power-condition values,
/// not a driver-local sleep scale.
public enum UFSDevicePowerMode: UInt8, Equatable {
  case active = 1
  case sleep = 2
  case powerDown = 3
  case deepSleep = 4
}

/// One direction's UniPro PA power mode. Automatic modes let the M-PHY
/// choose inside the configured family; they are still exact negotiated link
/// evidence because both endpoints carry the same encoded value.
public enum UFSLinkLanePower: UInt8, Equatable {
  case fast = 1
  case slow = 2
  case fastAuto = 4
  case slowAuto = 5

  var highSpeed: Bool { self == .fast || self == .fastAuto }
}

/// The M-PHY high-speed series used when either direction is configured for
/// high speed.
public enum UFSHighSpeedSeries: UInt8, Equatable {
  case a = 1
  case b = 2
}

/// A complete, symmetrically validated UniPro power-mode reconfiguration.
///
/// The driver never infers a partial mode from another lane or direction.
/// Gear numbers are the UniPro encodings: one is gear one. PWM gears may use
/// one through seven; high-speed gears may use one through six. Lane counts
/// are the connected-lane encoding, one or two for UFS. `highSpeedSeries` is
/// required exactly when at least one direction uses a high-speed mode and is
/// meaningless, therefore invalid, for an all-PWM configuration.
public struct UFSLinkPowerMode: Equatable {
  public let receiveGear: UInt8
  public let transmitGear: UInt8
  public let receiveLanes: UInt8
  public let transmitLanes: UInt8
  public let receivePower: UFSLinkLanePower
  public let transmitPower: UFSLinkLanePower
  public let highSpeedSeries: UFSHighSpeedSeries?

  public init?(
    receiveGear: UInt8, transmitGear: UInt8, receiveLanes: UInt8,
    transmitLanes: UInt8, receivePower: UFSLinkLanePower,
    transmitPower: UFSLinkLanePower, highSpeedSeries: UFSHighSpeedSeries?
  ) {
    func validGear(_ gear: UInt8, power: UFSLinkLanePower) -> Bool {
      power.highSpeed ? (1...6).contains(gear) : (1...7).contains(gear)
    }
    guard validGear(receiveGear, power: receivePower),
      validGear(transmitGear, power: transmitPower),
      (1...2).contains(receiveLanes), (1...2).contains(transmitLanes)
    else { return nil }
    let highSpeed = receivePower.highSpeed || transmitPower.highSpeed
    guard highSpeed == (highSpeedSeries != nil) else { return nil }
    self.receiveGear = receiveGear
    self.transmitGear = transmitGear
    self.receiveLanes = receiveLanes
    self.transmitLanes = transmitLanes
    self.receivePower = receivePower
    self.transmitPower = transmitPower
    self.highSpeedSeries = highSpeedSeries
  }

  /// The exact PA_PWRMODE value: receive mode in the high nibble and
  /// transmit mode in the low nibble.
  var paPowerModeValue: UInt32 {
    UInt32(receivePower.rawValue) << 4 | UInt32(transmitPower.rawValue)
  }
}

/// MIB attributes used by the link power-control sequence. These values are
/// part of the UniPro wire contract, not tunable driver policy.
public enum UFSMibAttribute {
  public static let activeTxDataLanes: UInt32 = 0x1560
  public static let connectedTxDataLanes: UInt32 = 0x1561
  public static let txGear: UInt32 = 0x1568
  public static let txTermination: UInt32 = 0x1569
  public static let hsSeries: UInt32 = 0x156a
  public static let paPowerMode: UInt32 = 0x1571
  public static let activeRxDataLanes: UInt32 = 0x1580
  public static let connectedRxDataLanes: UInt32 = 0x1581
  public static let rxGear: UInt32 = 0x1583
  public static let rxTermination: UInt32 = 0x1584
  public static let maxRxPwmGear: UInt32 = 0x1586
  public static let maxRxHsGear: UInt32 = 0x1587
  public static let powerModeUserData0: UInt32 = 0x15b0
  public static let powerModeUserData1: UInt32 = 0x15b1
  public static let powerModeUserData2: UInt32 = 0x15b2
  public static let powerModeUserData3: UInt32 = 0x15b3
  public static let powerModeUserData4: UInt32 = 0x15b4
  public static let powerModeUserData5: UInt32 = 0x15b5
  public static let localFC0ProtectionTimeout: UInt32 = 0xd041
  public static let localTC0ReplayTimeout: UInt32 = 0xd042
  public static let localAFC0RequestTimeout: UInt32 = 0xd043
}

/// Auto-Hibern8 idle-timer programming for the AHIT register.
///
/// The hardware encoding is a ten-bit count and a decimal scale. A count of
/// zero disables automatic entry and is canonical only with scale zero. The
/// valid nonzero scales are zero through five, giving one microsecond through
/// 100 milliseconds as the unit. `init(microseconds:)` chooses the smallest
/// representable delay that is not shorter than the requested delay; this
/// never makes the controller power down earlier than the caller asked.
public struct UFSAutoHibern8: Equatable, Sendable {
  public static let disabled = UFSAutoHibern8(uncheckedTimer: 0, scale: 0)

  public let timer: UInt16
  public let scale: UInt8

  private init(uncheckedTimer timer: UInt16, scale: UInt8) {
    self.timer = timer
    self.scale = scale
  }

  public init?(timer: UInt16, scale: UInt8) {
    guard timer <= 1023, scale <= 5, timer == 0 ? scale == 0 : true else { return nil }
    self.timer = timer
    self.scale = scale
  }

  private static func roundedEncoding(_ microseconds: UInt64) -> (UInt16, UInt8)? {
    var unit: UInt64 = 1
    for candidateScale in UInt8(0)...UInt8(5) {
      let count = microseconds / unit + (microseconds % unit == 0 ? 0 : 1)
      if count <= 1023 { return (UInt16(count), candidateScale) }
      unit *= 10
    }
    return nil
  }

  public init?(microseconds: UInt64) {
    guard microseconds != 0 else {
      timer = 0
      scale = 0
      return
    }
    guard let encoded = Self.roundedEncoding(microseconds) else { return nil }
    timer = encoded.0
    scale = encoded.1
  }

  public var microseconds: UInt64 {
    var unit: UInt64 = 1
    for _ in 0..<scale { unit *= 10 }
    return UInt64(timer) * unit
  }

  var registerValue: UInt32 {
    UInt32(timer) | UInt32(scale) << 10
  }
}
