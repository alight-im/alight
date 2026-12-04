// The USB Type-C Connector System Software Interface (UCSI 1.2 and 2.0): the
// mailbox an operating system shares with the platform's policy manager,
// the commands written to it and the structures read back.

import TarwinDeviceKit

/// The mailbox of one controller, however the platform carries it (ACPI
/// `PNP0CA0`: shared memory and a `_DSM`). The driver's process implements
/// it over the device's slot. Implementations do not call the driver back.
public protocol UCSIMailbox: Sendable {
  /// Has the policy manager bring the mailbox up to date.
  func refresh() -> Result<Void, DriverError>
  /// `count` bytes of the mailbox at `offset`, as last brought up to date.
  func load(offset: Int, count: Int) -> Result<[UInt8], DriverError>
  /// Writes `bytes` at `offset`.
  func store(offset: Int, _ bytes: [UInt8]) -> Result<Void, DriverError>
  /// Tells the policy manager that a command was written.
  func commit() -> Result<Void, DriverError>
}

/// The mailbox's layout (UCSI 1.2 section 3) and the bits of its fields.
public enum UCSI {
  public static let versionOffset = 0
  public static let cciOffset = 4
  public static let controlOffset = 8
  public static let messageInOffset = 16
  /// What the driver reads each time: version, CCI, control and the first
  /// sixteen bytes of the message, which is all any command it sends
  /// returns.
  public static let snapshotBytes = 32

  /// The notification firmware issues on the device when CCI changed.
  public static let notification: UInt64 = 0x80

  public enum CCI {
    public static let notSupported: UInt32 = 1 << 25
    public static let cancelCompleted: UInt32 = 1 << 26
    public static let resetCompleted: UInt32 = 1 << 27
    public static let busy: UInt32 = 1 << 28
    public static let acknowledged: UInt32 = 1 << 29
    public static let error: UInt32 = 1 << 30
    public static let commandCompleted: UInt32 = 1 << 31
    public static func connector(_ cci: UInt32) -> Int { Int((cci >> 1) & 0x7f) }
    public static func dataLength(_ cci: UInt32) -> Int { Int((cci >> 8) & 0xff) }
  }

  public enum Command: UInt8, Sendable {
    case reset = 0x01
    case cancel = 0x02
    case connectorReset = 0x03
    case acknowledge = 0x04
    case setNotificationEnable = 0x05
    case getCapability = 0x06
    case getConnectorCapability = 0x07
    case setDataRole = 0x09
    case setPowerRole = 0x0b
    case getAlternateModes = 0x0c
    case getCurrentMode = 0x0e
    case setNewMode = 0x0f
    case getPowerObjects = 0x10
    case getCableProperty = 0x11
    case getConnectorStatus = 0x12
    case getErrorStatus = 0x13
  }

  /// The notifications a controller can be asked for, and the changes a
  /// connector's status reports, which share their bits.
  public enum Change {
    public static let commandCompleted: UInt16 = 1 << 0
    public static let externalSupply: UInt16 = 1 << 1
    public static let powerMode: UInt16 = 1 << 2
    public static let providerCapabilities: UInt16 = 1 << 5
    public static let negotiatedPower: UInt16 = 1 << 6
    public static let resetCompleted: UInt16 = 1 << 7
    public static let alternateModes: UInt16 = 1 << 8
    public static let charging: UInt16 = 1 << 9
    public static let partner: UInt16 = 1 << 11
    public static let powerDirection: UInt16 = 1 << 12
    public static let connection: UInt16 = 1 << 14
    public static let error: UInt16 = 1 << 15
    public static let all: UInt16 = 0xdbe7
  }

  /// The optional features of GET_CAPABILITY.
  public struct Features: OptionSet, Equatable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let alternateModeDetails = Features(rawValue: 1 << 2)
    public static let alternateModeOverride = Features(rawValue: 1 << 3)
    public static let powerObjectDetails = Features(rawValue: 1 << 4)
    public static let cableDetails = Features(rawValue: 1 << 5)
  }

  public enum Recipient: UInt64, Sendable { case connector = 0, partner = 1 }

  static func command(_ command: Command, _ parameters: UInt64 = 0) -> UInt64 {
    UInt64(command.rawValue) | parameters
  }
  static func acknowledge(command: Bool, connectorChange: Bool) -> UInt64 {
    self.command(.acknowledge, (connectorChange ? 1 << 16 : 0) | (command ? 1 << 17 : 0))
  }
  static func enable(_ notifications: UInt16) -> UInt64 {
    command(.setNotificationEnable, UInt64(notifications) << 16)
  }
  static func connector(_ command: Command, _ connector: Int, _ parameters: UInt64 = 0) -> UInt64 {
    self.command(command, UInt64(connector & 0x7f) << 16 | parameters)
  }
  static func dataRole(_ connector: Int, _ role: UsbTypeCDataRole) -> UInt64 {
    // The role, and that a swap the partner asks for is accepted.
    self.connector(.setDataRole, connector, UInt64((role == .host ? 1 : 2) | 4) << 23)
  }
  static func powerRole(_ connector: Int, _ role: UsbTypeCPowerRole) -> UInt64 {
    self.connector(.setPowerRole, connector, UInt64((role == .source ? 1 : 2) | 4) << 23)
  }
  static func alternateModes(_ connector: Int, _ recipient: Recipient, offset: Int) -> UInt64 {
    // Two modes at a time: what sixteen bytes hold.
    command(
      .getAlternateModes,
      recipient.rawValue << 16 | UInt64(connector & 0x7f) << 24 | UInt64(offset & 0xff) << 32
        | 1 << 40)
  }
  static func newMode(_ connector: Int, enter: Bool, index: Int, configuration: UInt32) -> UInt64 {
    self.connector(
      .setNewMode, connector,
      (enter ? 1 << 23 : 0) | UInt64(index & 0xff) << 24 | UInt64(configuration) << 32)
  }
  static func powerObjects(_ connector: Int, partner: Bool, offset: Int) -> UInt64 {
    // Four source objects at a time.
    self.connector(
      .getPowerObjects, connector,
      (partner ? 1 << 23 : 0) | UInt64(offset & 0xff) << 24 | 3 << 32 | 1 << 34)
  }
  static func connectorReset(_ connector: Int, hard: Bool) -> UInt64 {
    self.connector(.connectorReset, connector, hard ? 1 << 23 : 0)
  }
}

func littleEndian16(_ bytes: [UInt8], _ at: Int) -> UInt16 {
  UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
}
func littleEndian32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  UInt32(littleEndian16(bytes, at)) | UInt32(littleEndian16(bytes, at + 2)) << 16
}

/// What GET_CAPABILITY answered. Nil when the answer is too short or names
/// no connector.
struct UCSICapability {
  var connectors: Int
  var features: UCSI.Features
  init?(_ data: [UInt8]) {
    guard data.count >= 8 else { return nil }
    connectors = Int(data[4] & 0x7f)
    guard connectors >= 1 else { return nil }
    features = UCSI.Features(
      rawValue: UInt32(data[5]) | UInt32(data[6]) << 8 | UInt32(data[7]) << 16)
  }
}

extension UsbTypeCPortCapabilities {
  /// GET_CONNECTOR_CAPABILITY's two bytes.
  init?(ucsi data: [UInt8]) {
    guard data.count >= 2 else { return nil }
    let mode = data[0]
    self.init(
      host: mode & 0x05 != 0, device: mode & 0x06 != 0, dualRole: mode & 0x04 != 0,
      providesPower: data[1] & 0x01 != 0, consumesPower: data[1] & 0x02 != 0,
      usb2: mode & 0x20 != 0, usb3: mode & 0x40 != 0, alternateModes: mode & 0x80 != 0,
      audioAccessory: mode & 0x08 != 0, debugAccessory: mode & 0x10 != 0)
  }
}

/// GET_CONNECTOR_STATUS's nine bytes.
struct UCSIConnectorStatus {
  var changes: UInt16
  var connection = UsbTypeCConnection()
  var request: UInt32

  init?(_ data: [UInt8]) {
    guard data.count >= 9 else { return nil }
    changes = littleEndian16(data, 0)
    let flags = littleEndian16(data, 2)
    request = littleEndian32(data, 4)
    connection.connected = flags & 0x08 != 0
    guard connection.connected else { return }
    switch flags & 0x07 {
    case 1: connection.powerMode = .usbDefault
    case 2: connection.powerMode = .batteryCharging
    case 3: connection.powerMode = .powerDelivery
    case 4: connection.powerMode = .typeC1500
    case 5: connection.powerMode = .typeC3000
    default: connection.powerMode = .none
    }
    connection.powerRole = flags & 0x10 != 0 ? .source : .sink
    connection.partnerUsb = flags & 0x20 != 0
    connection.partnerAlternateModes = flags & 0x40 != 0
    switch (flags >> 13) & 0x07 {
    case 1:
      connection.partner = .host
      connection.dataRole = .device
    case 2:
      connection.partner = .device
      connection.dataRole = .host
    case 3:
      connection.partner = .poweredCable
      connection.dataRole = .host
    case 4:
      connection.partner = .poweredCableAndDevice
      connection.dataRole = .host
    case 5: connection.partner = .debugAccessory
    case 6: connection.partner = .audioAccessory
    default: connection.partner = .none
    }
    switch data[8] & 0x03 {
    case 1: connection.charging = .nominal
    case 2: connection.charging = .slow
    case 3: connection.charging = .trickle
    default: connection.charging = .notCharging
    }
  }
}

extension UsbTypeCCable {
  /// GET_CABLE_PROPERTY's five bytes.
  init?(ucsi data: [UInt8]) {
    guard data.count >= 4 else { return nil }
    let speed = littleEndian16(data, 0)
    let mantissa = UInt64(speed >> 2)
    var rate: UInt64? = mantissa
    for _ in 0..<(speed & 0x03) { rate = rate.map { $0 * 1000 } }
    let plug: Plug
    switch (data[3] >> 3) & 0x03 {
    case 0: plug = .typeA
    case 1: plug = .typeB
    case 2: plug = .typeC
    default: plug = .other
    }
    self.init(
      bitsPerSecond: mantissa == 0 ? nil : rate, milliamperes: UInt32(data[2]) * 50,
      active: data[3] & 0x02 != 0, carriesPower: data[3] & 0x01 != 0, plug: plug,
      alternateModes: data[3] & 0x20 != 0)
  }
}

/// The alternate modes of one GET_ALTERNATE_MODES answer: six bytes each,
/// ending at the first without an ID.
func ucsiAlternateModes(_ data: [UInt8]) -> [UsbTypeCAlternateMode] {
  var modes: [UsbTypeCAlternateMode] = []
  var at = 0
  while at + 6 <= data.count {
    let svid = littleEndian16(data, at)
    guard svid != 0 else { break }
    modes.append(UsbTypeCAlternateMode(svid: svid, description: littleEndian32(data, at + 2)))
    at += 6
  }
  return modes
}
