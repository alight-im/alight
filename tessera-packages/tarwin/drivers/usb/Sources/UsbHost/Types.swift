import TarwinDeviceKit

// The `UsbDevice` family as class drivers see it (DeviceKit.md section 10.2):
// control, bulk, interrupt and isochronous transfers on a device's endpoints, completed
// with the controller's frame counter as the timestamp.

public enum UsbTransferStatus: Equatable, Sendable {
  case completed
  /// The endpoint answered STALL; it is halted until `clearHalt`.
  case stalled
  case transactionError
  case babble
  case cancelled
  case timedOut
  case deviceRemoved
  /// An isochronous packet whose service interval passed before the
  /// controller could move it. Nothing was transferred.
  case missed
  /// A completion code the driver gives no other meaning to.
  case controller(UInt32)
}

public struct UsbCompletion: Equatable, Sendable {
  /// The caller's tag from `submit`.
  public let tag: UInt64
  public let slot: UInt8
  /// Endpoint address, with bit 7 set for IN.
  public let endpoint: UInt8
  public let status: UsbTransferStatus
  /// Bytes received (IN); empty for OUT.
  public let data: [UInt8]
  /// Bytes moved in either direction, also when `status` is not `completed`.
  public let transferred: Int
  /// Microframes (125 µs) since the controller started, from its frame
  /// counter at the time the completion was taken.
  public let microframe: UInt64
  /// Isochronous transfers: the outcome of each packet, in the order
  /// submitted. Empty for every other transfer.
  public let packets: [UsbPacketResult]
}

/// One packet of an isochronous transfer. Isochronous data is never
/// retried: each packet has its own outcome and the transfer goes on.
public struct UsbPacketResult: Equatable, Sendable {
  public let status: UsbTransferStatus
  /// Where the packet begins in the transfer's data.
  public let offset: Int
  /// Bytes moved; for IN, the packet's bytes are `data[offset..<offset + transferred]`.
  public let transferred: Int
}

public enum UsbTransferData: Sendable {
  case input(length: Int)
  case output([UInt8])
}

public struct UsbSetup: Equatable, Sendable {
  public let requestType: UInt8
  public let request: UInt8
  public let value: UInt16
  public let index: UInt16
  public init(requestType: UInt8, request: UInt8, value: UInt16, index: UInt16) {
    self.requestType = requestType
    self.request = request
    self.value = value
    self.index = index
  }
}

/// One enumerated, configured device, as the USB core publishes it.
public struct UsbDeviceInfo: Sendable {
  public let slot: UInt8
  public let portPath: UsbPortPath
  public let speed: UsbSpeed
  public let descriptor: UsbDeviceDescriptor
  public let configuration: UsbConfigurationDescription
  /// The selected configuration's descriptor bytes as the device sent them,
  /// for class drivers that read class-specific descriptors.
  public let configurationBytes: [UInt8]
  public let isHub: Bool
  /// The link power management switched on for the device at enumeration.
  public let linkPower: UsbLinkPower
  /// The device node and one node per interface (DeviceKit.md 10.2).
  public let node: NodeDescriptionInput
  public let interfaces: [NodeDescriptionInput]
}

public enum UsbBusEvent: Sendable {
  case attached(UsbDeviceInfo)
  case detached(slot: UInt8)
  /// A suspended device resumed itself by remote wakeup; it is running
  /// again and its transfers have to be submitted afresh.
  case wokeUp(slot: UInt8)
  /// Something is connected at this path that could not be brought up. An
  /// enumeration refusal stays unpublished until the device is unplugged;
  /// a port condition with its own recovery report, such as over-current,
  /// is retried when that report arrives.
  case refused(path: [UInt8], DriverError)
}

public enum UsbHostLimits {
  /// Largest single transfer, in bytes.
  public static let transferBytes = 1 << 20
  /// Most packets in one isochronous transfer.
  public static let isochronousPackets = 128
  /// Most bulk streams on one endpoint: with the reserved stream zero they
  /// fill a one-page stream array.
  public static let streams = 255
  /// Longest wait for a command or a synchronous transfer.
  public static let timeoutMicroseconds: UInt64 = 5_000_000
  /// Root hub current per port, in milliamps (USB 2.0 and USB 3.x).
  public static let usb2PortMilliamps: UInt32 = 500
  public static let usb3PortMilliamps: UInt32 = 900
  /// Current a bus-powered USB 2 hub can give each downstream port.
  public static let busPoweredHubPortMilliamps: UInt32 = 100
  /// Current a bus-powered USB 3 hub can give each downstream port.
  public static let usb3BusPoweredHubPortMilliamps: UInt32 = 150
}
