// The `Bluetooth` family (DeviceKit.md section 15): HCI transports over
// UART, USB, SDIO and PCIe, for the Bluetooth service, which runs the host
// stack. A transport driver registers an endpoint on the controller's
// node; HCI packets travel the transport's stream (`Wire.swift`), never
// through the endpoint.

import TarwinDeviceKit

/// What a transport is, fixed from the moment it is registered.
public struct BluetoothTransportDescription: Equatable, Sendable {
  /// The largest data packet, header included, the transport takes from
  /// the service. The service keeps what it sends within the smaller of
  /// this and what the controller says of its buffers.
  public var dataPacketBytes: Int
  public init(dataPacketBytes: Int) { self.dataPacketBytes = dataPacketBytes }
}

/// Counts since the transport was registered.
public struct BluetoothTransportCounters: Equatable, Sendable {
  /// Commands the controller took.
  public var commandsSent: UInt64 = 0
  /// Data packets the controller took.
  public var dataPacketsSent: UInt64 = 0
  /// Events delivered to the service.
  public var eventsReceived: UInt64 = 0
  /// Data packets delivered to the service.
  public var dataPacketsReceived: UInt64 = 0
  /// Packets taken from the service that the controller did not take.
  public var packetsLost: UInt64 = 0
  /// Transfers from the controller that failed.
  public var receiveErrors: UInt64 = 0
  /// Bytes from the controller that were part of no packet.
  public var bytesDiscarded: UInt64 = 0
  /// Records from the service that were part of no packet.
  public var recordsRefused: UInt64 = 0
  public init() {}
}

/// One registered transport as the Bluetooth service holds it.
public protocol BluetoothTransportEndpoint: Sendable {
  var description: BluetoothTransportDescription { get }
  func counters() -> Result<BluetoothTransportCounters, DriverError>
  /// The service put records on the stream, or took records from it, and
  /// the driver had declared itself idle there.
  func streamWaiting() -> Result<Void, DriverError>
}

public enum BluetoothFamily: DeviceKitFamilyType {
  public static let familyName = "Bluetooth"
  public typealias Implementation = any BluetoothTransportEndpoint
  public typealias Client = any BluetoothTransportEndpoint
}
