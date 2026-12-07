// The `NetworkInterface` family (DeviceKit.md section 11.2): what a network
// driver registers on its node so the network stack can take the interface
// in. Frames travel the interface's network rings (Tarwin.md section 21.4);
// this is everything else the section lists: hardware address, MTU range,
// queues, offloads, link state and speed, statistics, receive filtering and
// wake-on-pattern support.

import TarwinDeviceKit

/// Why an interface description is not admissible as family registration
/// evidence.
public enum NetworkInterfaceDescriptionRefusal: Error, Equatable, Sendable {
  /// The station address is zero or has the group bit set.
  case nonStationHardwareAddress(NetworkHardwareAddress)
  /// The smallest payload is below the least MTU IPv4 requires a link to
  /// carry without further fragmentation.
  case transmissionUnitBelowMinimum(Int)
  /// The range's ends are inverted.
  case transmissionUnitRangeInverted(minimum: Int, maximum: Int)
  /// The largest payload exceeds the non-jumbogram packet representation
  /// the network stack implements.
  case transmissionUnitAboveWireLimit(Int)
  /// A hardware interface has no network ring pair.
  case noQueues
  /// The offload word carries bits outside the wire contract.
  case unknownOffloadBits(UInt32)
  /// More than one queue needs the driver's programmed RSS evidence.
  case missingReceiveScaling
  /// RSS evidence describes a different number of hardware queues.
  case receiveScalingQueueMismatch(described: Int, scaling: Int)
}

/// What an interface is, fixed from the moment it is registered.
///
/// A value of this type is proof of the family shape, not merely a bag of
/// fields: construction refuses a group or zero station address, an MTU
/// outside Tarwin's 68...65,535 non-jumbogram payload range, no queues,
/// unknown offload bits and multi-queue evidence without the receive-side
/// scaling shape the hardware programmed. The network stack never repairs
/// or guesses those facts later.
public struct NetworkInterfaceDescription: Equatable, Sendable {
  /// The smallest payload Tarwin carries on an Ethernet-format interface:
  /// the least MTU IPv4 requires a link to carry without further
  /// fragmentation.
  public static let minimumPayloadTransmissionUnit = 68
  /// The largest non-jumbogram IP payload the network representation
  /// carries. Larger link MTUs are outside the current family contract
  /// rather than silently truncated.
  public static let maximumPayloadTransmissionUnit = 65_535

  /// The station address, exactly six bytes by type.
  public let hardwareAddress: NetworkHardwareAddress
  /// The payload sizes of an Ethernet frame the interface carries.
  public let minimumTransmissionUnit: Int
  public let maximumTransmissionUnit: Int
  /// Hardware queues: one network ring pair each.
  public let queues: Int
  /// The offloads the hardware has, in the bits of a frame record's
  /// offload word.
  public let offloads: NetworkInterfaceOffloads
  /// The receive-side scaling key and indirection shape programmed into
  /// the hardware. Required when `queues` is greater than one.
  public let receiveScaling: NetworkReceiveScaling?
  /// Whether the device says when its link changes. One that does not is
  /// reported connected for as long as it is there.
  public let reportsLink: Bool
  /// Whether input arriving while the machine sleeps can be used as a
  /// registered wake pattern source. The match may be hardware exact or
  /// performed by the kernel on the receive path; a driver sets this only
  /// when the device can actually present input from the sleep state.
  public let wakeOnPattern: Bool

  /// Validates one description without constructing it.
  public static func validate(
    hardwareAddress: NetworkHardwareAddress, minimumTransmissionUnit: Int,
    maximumTransmissionUnit: Int, queues: Int, offloads: NetworkInterfaceOffloads,
    receiveScaling: NetworkReceiveScaling? = nil
  ) -> Result<Void, NetworkInterfaceDescriptionRefusal> {
    guard hardwareAddress.isStation else {
      return .failure(.nonStationHardwareAddress(hardwareAddress))
    }
    guard minimumTransmissionUnit >= minimumPayloadTransmissionUnit else {
      return .failure(.transmissionUnitBelowMinimum(minimumTransmissionUnit))
    }
    guard minimumTransmissionUnit <= maximumTransmissionUnit else {
      return .failure(
        .transmissionUnitRangeInverted(
          minimum: minimumTransmissionUnit, maximum: maximumTransmissionUnit))
    }
    guard maximumTransmissionUnit <= maximumPayloadTransmissionUnit else {
      return .failure(.transmissionUnitAboveWireLimit(maximumTransmissionUnit))
    }
    guard queues > 0 else { return .failure(.noQueues) }
    guard offloads.hasOnlyWireBits else {
      return .failure(.unknownOffloadBits(offloads.rawValue & ~NetworkInterfaceOffloads.wireMask))
    }
    if queues > 1 {
      guard let receiveScaling else { return .failure(.missingReceiveScaling) }
      guard receiveScaling.queueCount == queues else {
        return .failure(.receiveScalingQueueMismatch(described: queues, scaling: receiveScaling.queueCount))
      }
    }
    if let receiveScaling, receiveScaling.queueCount != queues {
      return .failure(.receiveScalingQueueMismatch(described: queues, scaling: receiveScaling.queueCount))
    }
    return .success(())
  }

  /// Copies immutable registration evidence. Nil exactly when `validate`
  /// would fail; use that operation when the reason is needed in driver
  /// diagnostics.
  public init?(
    hardwareAddress: NetworkHardwareAddress, minimumTransmissionUnit: Int,
    maximumTransmissionUnit: Int, queues: Int, offloads: NetworkInterfaceOffloads,
    reportsLink: Bool, wakeOnPattern: Bool, receiveScaling: NetworkReceiveScaling? = nil
  ) {
    guard
      case .success = Self.validate(
        hardwareAddress: hardwareAddress, minimumTransmissionUnit: minimumTransmissionUnit,
        maximumTransmissionUnit: maximumTransmissionUnit, queues: queues, offloads: offloads,
        receiveScaling: receiveScaling)
    else { return nil }
    self.hardwareAddress = hardwareAddress
    self.minimumTransmissionUnit = minimumTransmissionUnit
    self.maximumTransmissionUnit = maximumTransmissionUnit
    self.queues = queues
    self.offloads = offloads
    self.receiveScaling = receiveScaling
    self.reportsLink = reportsLink
    self.wakeOnPattern = wakeOnPattern
  }
}

/// The link as the device last reported it. A speed of zero is one the
/// device has not told.
public struct NetworkLink: Equatable, Sendable {
  public var connected: Bool
  public var receiveBitsPerSecond: UInt64
  public var transmitBitsPerSecond: UInt64
  public init(connected: Bool, receiveBitsPerSecond: UInt64 = 0, transmitBitsPerSecond: UInt64 = 0)
  {
    self.connected = connected
    self.receiveBitsPerSecond = receiveBitsPerSecond
    self.transmitBitsPerSecond = transmitBitsPerSecond
  }
}

/// Counts since the interface was registered.
public struct NetworkInterfaceCounters: Equatable, Sendable {
  public var framesSent: UInt64 = 0
  public var bytesSent: UInt64 = 0
  public var framesReceived: UInt64 = 0
  public var bytesReceived: UInt64 = 0
  public var transmitErrors: UInt64 = 0
  public var receiveErrors: UInt64 = 0
  public init() {}
}

/// One registered interface as the network stack holds it.
public protocol NetworkInterfaceEndpoint: Sendable {
  var description: NetworkInterfaceDescription { get }
  func link() -> Result<NetworkLink, DriverError>
  func counters() -> Result<NetworkInterfaceCounters, DriverError>
  func setReceiveFilter(_ filter: NetworkReceiveFilter) -> Result<Void, DriverError>
  /// The stack put records on the ring of `queue` and the driver had
  /// declared itself idle there.
  func framesWaiting(queue: Int) -> Result<Void, DriverError>
}

public enum NetworkInterfaceFamily: DeviceKitFamilyType {
  public static let familyName = "NetworkInterface"
  public typealias Implementation = any NetworkInterfaceEndpoint
  public typealias Client = any NetworkInterfaceEndpoint

  /// Whether `queue` names one of the interface's hardware queues. Drivers
  /// use this exact boundary rather than each hard-coding today's queue
  /// count; ring records outside it are malformed evidence.
  public static func validQueue(_ queue: Int, in description: NetworkInterfaceDescription) -> Bool {
    queue >= 0 && queue < description.queues
  }
}
