// The `NetworkInterface` family (DeviceKit.md section 11.2): what a network
// driver registers on its node so the network stack can take the interface
// in. Frames travel the interface's network rings (Tarwin.md section 21.4);
// this is everything else the section lists: hardware address, MTU range,
// queues, offloads, link state and speed, statistics and wake-on-pattern
// support.

import TarwinDeviceKit

/// What an interface is, fixed from the moment it is registered.
public struct NetworkInterfaceDescription: Equatable, Sendable {
  /// The station address, six bytes.
  public var hardwareAddress: [UInt8]
  /// The payload sizes of an Ethernet frame the interface carries.
  public var minimumTransmissionUnit: Int
  public var maximumTransmissionUnit: Int
  /// Hardware queues: one network ring pair each.
  public var queues: Int
  /// The offloads the hardware has, in the bits of a frame record's
  /// offload word.
  public var offloads: UInt32
  /// Whether the device says when its link changes. One that does not is
  /// reported connected for as long as it is there.
  public var reportsLink: Bool
  /// Whether the device can wake the system on a frame pattern.
  public var wakeOnPattern: Bool

  public init(
    hardwareAddress: [UInt8], minimumTransmissionUnit: Int, maximumTransmissionUnit: Int,
    queues: Int, offloads: UInt32, reportsLink: Bool, wakeOnPattern: Bool
  ) {
    self.hardwareAddress = hardwareAddress
    self.minimumTransmissionUnit = minimumTransmissionUnit
    self.maximumTransmissionUnit = maximumTransmissionUnit
    self.queues = queues
    self.offloads = offloads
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

/// Which frames the device passes up besides those to its own address and
/// broadcasts.
public struct NetworkReceiveFilter: Equatable, Sendable {
  public var promiscuous: Bool
  /// Group addresses to receive; nil for every group address.
  public var multicast: [[UInt8]]?
  public init(promiscuous: Bool = false, multicast: [[UInt8]]? = nil) {
    self.promiscuous = promiscuous
    self.multicast = multicast
  }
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
}
