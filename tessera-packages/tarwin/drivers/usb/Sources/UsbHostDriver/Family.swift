// The two USB families (DeviceKit.md section 10.2) as the xHCI driver
// offers them: `UsbHost` on the controller's node and `UsbDevice` on each
// device and interface node.

import Synchronization
import TarwinDeviceKit
import UsbDeviceRing
import UsbHost

/// A fresh A.4 ring pair shared between a class driver and the host. The
/// caller keeps the mapping alive until the session is closed.
public struct UsbRingMapping: @unchecked Sendable {
  public let words: UnsafeBufferPointer<Atomic<UInt32>>
  public init(_ words: UnsafeBufferPointer<Atomic<UInt32>>) { self.words = words }
}

/// A device node or an interface node as a class driver holds it. Transfers
/// travel the ring of a session; this is how one is made and driven.
public protocol UsbDeviceEndpoint: Sendable {
  var device: UsbDeviceInfo { get }
  /// What a session opened here may reach: the device, or this interface.
  var scope: UsbRingScope { get }
  /// Opens a session over `ring` and `region`, both shared with the caller.
  func open(ring: UsbRingMapping, region: UsbTransferRegion) -> Result<UInt16, DriverError>
  /// The caller put requests on the ring of `session` and the host had
  /// declared itself idle there.
  func requestsWaiting(session: UInt16) -> Result<Void, DriverError>
  /// Ends `session`, cancelling what it had on the bus.
  func close(session: UInt16)
}

public enum UsbDeviceFamily: DeviceKitFamilyType {
  public static let familyName = "UsbDevice"
  public typealias Implementation = any UsbDeviceEndpoint
  public typealias Client = any UsbDeviceEndpoint
}

/// The controller as the power service and bus tools hold it.
public protocol UsbHostEndpoint: Sendable {
  /// Every device on the bus, in no particular order.
  func devices() -> Result<[UsbDeviceInfo], DriverError>
  /// Suspends one device (and, for a hub, what is below it). Returns
  /// whether the device was armed for remote wakeup.
  func suspend(slot: UInt8, remoteWakeup: Bool) -> Result<Bool, DriverError>
  func resume(slot: UInt8) -> Result<Void, DriverError>
}

public enum UsbHostFamily: DeviceKitFamilyType {
  public static let familyName = "UsbHost"
  public typealias Implementation = any UsbHostEndpoint
  public typealias Client = any UsbHostEndpoint
}
