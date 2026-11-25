// The `UsbTypeC` family (DeviceKit.md section 14.1): what a USB Type-C port
// controller tells the power service about each of its ports, and what the
// service may ask of them.

import ACPIPowerDevices
import TarwinDeviceKit

/// Which end of the USB data connection the port is.
public enum UsbTypeCDataRole: Equatable, Sendable {
  /// The downstream-facing port: this machine is the USB host.
  case host
  /// The upstream-facing port: this machine is the USB device.
  case device
}

public enum UsbTypeCPowerRole: Equatable, Sendable {
  case source, sink
}

/// What is plugged in.
public enum UsbTypeCPartner: Equatable, Sendable {
  case none
  /// A host or charger: the partner faces downstream.
  case host
  /// A device: the partner faces upstream.
  case device
  /// A powered cable with nothing at its far end.
  case poweredCable
  case poweredCableAndDevice
  case debugAccessory
  case audioAccessory
}

/// How power on the port was agreed.
public enum UsbTypeCPowerMode: Equatable, Sendable {
  case none
  /// What USB 2 and USB 3 give every device.
  case usbDefault
  case batteryCharging
  case powerDelivery
  /// Type-C current advertised by the source's pull-up.
  case typeC1500
  case typeC3000
}

public enum UsbTypeCCharging: Equatable, Sendable {
  case notCharging, nominal, slow, trickle
}

/// The power drawn or given under the port's present agreement.
public struct PowerContract: Equatable, Sendable {
  public var millivolts: UInt32
  public var milliamperes: UInt32
  /// The sink asked for more than the source offers.
  public var mismatch: Bool
  public var milliwatts: UInt32 {
    UInt32(clamping: UInt64(millivolts) * UInt64(milliamperes) / 1000)
  }
  public init(millivolts: UInt32, milliamperes: UInt32, mismatch: Bool = false) {
    self.millivolts = millivolts
    self.milliamperes = milliamperes
    self.mismatch = mismatch
  }
}

/// An alternate mode a port, partner or cable supports: the standard or
/// vendor ID that defines it and the mode's own description.
public struct UsbTypeCAlternateMode: Equatable, Sendable {
  public static let displayPort: UInt16 = 0xff01
  public static let thunderbolt: UInt16 = 0x8087
  public var svid: UInt16
  public var description: UInt32
  public init(svid: UInt16, description: UInt32) {
    self.svid = svid
    self.description = description
  }
}

public struct UsbTypeCCable: Equatable, Sendable {
  public enum Plug: Equatable, Sendable { case typeA, typeB, typeC, other }
  /// The fastest signalling the cable carries; nil when it does not say.
  public var bitsPerSecond: UInt64?
  public var milliamperes: UInt32
  public var active: Bool
  public var carriesPower: Bool
  public var plug: Plug
  public var alternateModes: Bool
}

/// What a port can be, which never changes while the controller runs.
public struct UsbTypeCPortCapabilities: Equatable, Sendable {
  public var host: Bool
  public var device: Bool
  /// The port can be either end and swap.
  public var dualRole: Bool
  public var providesPower: Bool
  public var consumesPower: Bool
  public var usb2: Bool
  public var usb3: Bool
  public var alternateModes: Bool
  public var audioAccessory: Bool
  public var debugAccessory: Bool
}

/// What is on a port now.
public struct UsbTypeCConnection: Equatable, Sendable {
  public var connected = false
  public var partner = UsbTypeCPartner.none
  /// Nil when the partner is an accessory or there is none.
  public var dataRole: UsbTypeCDataRole?
  public var powerRole = UsbTypeCPowerRole.sink
  public var powerMode = UsbTypeCPowerMode.none
  public var partnerUsb = false
  public var partnerAlternateModes = false
  public var charging = UsbTypeCCharging.notCharging
  /// What the source of the connection offers: the partner's capabilities
  /// when the port is the sink, the port's own when it is the source.
  public var sourceCapabilities: [PowerDataObject] = []
  public var contract: PowerContract?
  public var cable: UsbTypeCCable?
  public var partnerModes: [UsbTypeCAlternateMode] = []
  /// The alternate mode the port is in, one of the port's own.
  public var activeMode: UsbTypeCAlternateMode?
  public init() {}
}

/// Something the power service asks of a port.
public enum UsbTypeCRequest: Equatable, Sendable {
  case dataRole(UsbTypeCDataRole)
  case powerRole(UsbTypeCPowerRole)
  /// Enters the port's alternate mode `index` (of `UsbTypeCPort.modes`)
  /// with the mode's own configuration word.
  case enterMode(index: Int, configuration: UInt32)
  case exitMode(index: Int)
  /// Resets the connection; a hard reset also drops power.
  case reset(hard: Bool)
}

/// Why the controller or the partner did not do what was asked: the error
/// information of the controller interface, bit for bit.
public struct UsbTypeCRefusal: OptionSet, Equatable, Sendable {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }
  public static let unrecognizedCommand = UsbTypeCRefusal(rawValue: 1 << 0)
  public static let noSuchConnector = UsbTypeCRefusal(rawValue: 1 << 1)
  public static let invalidParameters = UsbTypeCRefusal(rawValue: 1 << 2)
  public static let incompatiblePartner = UsbTypeCRefusal(rawValue: 1 << 3)
  public static let communication = UsbTypeCRefusal(rawValue: 1 << 4)
  public static let deadBattery = UsbTypeCRefusal(rawValue: 1 << 5)
  public static let negotiationFailed = UsbTypeCRefusal(rawValue: 1 << 6)
  public static let overcurrent = UsbTypeCRefusal(rawValue: 1 << 7)
  public static let partnerRejectedSwap = UsbTypeCRefusal(rawValue: 1 << 9)
  public static let hardReset = UsbTypeCRefusal(rawValue: 1 << 10)
  public static let policyConflict = UsbTypeCRefusal(rawValue: 1 << 11)
  public static let swapRejected = UsbTypeCRefusal(rawValue: 1 << 12)
}

public enum UsbTypeCOutcome: Equatable, Sendable {
  case pending
  /// The controller did it. What changed on the port follows as a change
  /// of the port's connection.
  case completed
  case refused(UsbTypeCRefusal)
  case unsupported
  case timedOut
  /// The controller was reset, suspended or removed first.
  case cancelled
}

public struct UsbTypeCRequestRecord: Equatable, Sendable {
  public var id: UInt64
  public var request: UsbTypeCRequest
  public var outcome: UsbTypeCOutcome

  public init(id: UInt64, request: UsbTypeCRequest, outcome: UsbTypeCOutcome) {
    self.id = id
    self.request = request
    self.outcome = outcome
  }
}

/// One port as the power service reads it.
public struct UsbTypeCPort: Equatable, Sendable {
  /// Nil until the controller has said.
  public var capabilities: UsbTypeCPortCapabilities?
  /// The alternate modes the port itself supports.
  public var modes: [UsbTypeCAlternateMode] = []
  /// Nil while the controller has not said or does not answer: never what
  /// it last was.
  public var connection: UsbTypeCConnection?
  /// The last request made of the port and how it ended.
  public var lastRequest: UsbTypeCRequestRecord?
  public init() {}
}

/// The `UsbTypeC` family as the power service holds one controller. Ports
/// are numbered from zero.
public protocol UsbTypeCEndpoint: Sendable {
  /// How many ports the controller has; zero until it has said.
  func portCount() -> Result<Int, DriverError>
  /// The port as last read, without asking the controller.
  func reading(port: Int) -> Result<Sampled<UsbTypeCPort>, DriverError>
  /// Asks the controller for the port's status now. The answer arrives as a
  /// change of the reading, if it differs.
  func refresh(port: Int) -> Result<Void, DriverError>
  /// Queues `request`; the answer is the request's number, and how it ends
  /// arrives in the port's `lastRequest`. One request per port at a time.
  func request(_ request: UsbTypeCRequest, port: Int) -> Result<UInt64, DriverError>
}

public enum UsbTypeCFamily: DeviceKitFamilyType {
  public static let familyName = "UsbTypeC"
  public typealias Implementation = any UsbTypeCEndpoint
  public typealias Client = any UsbTypeCEndpoint
}
