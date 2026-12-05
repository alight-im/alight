// The `Bluetooth` family (DeviceKit.md section 15): HCI transports over
// UART, USB, SDIO and PCIe, for the Bluetooth service, which runs the host
// stack. A transport driver registers an endpoint on the controller's
// node; HCI packets travel the transport's stream (`Wire.swift`), never
// through the endpoint.

import TarwinDeviceKit

/// How a transport carries synchronous voice (SCO and eSCO), fixed from
/// the moment it is registered. HCI carries nothing that says how much
/// bandwidth a controller's isochronous endpoints reserve, so the service
/// chooses: it knows the air modes of its synchronous connections. The
/// settings are those of the controller's voice interface, in the order
/// of their bandwidth.
public struct BluetoothVoiceDescription: Equatable, Sendable {
  /// The bytes one packet of either direction's isochronous endpoint
  /// carries in one service interval, by setting, smallest first. Voice
  /// is off at `selectVoice(setting:)` zero; an empty list is a transport
  /// without voice, to which every selection is invalid.
  public var settings: [Int]
  /// The largest synchronous packet, header included, the transport
  /// takes from the service.
  public var packetBytes: Int
  public init(settings: [Int], packetBytes: Int) {
    self.settings = settings
    self.packetBytes = packetBytes
  }
}

/// What a transport is, fixed from the moment it is registered.
public struct BluetoothTransportDescription: Equatable, Sendable {
  /// The largest data packet, header included, the transport takes from
  /// the service. The service keeps what it sends within the smaller of
  /// this and what the controller says of its buffers.
  public var dataPacketBytes: Int
  /// How synchronous voice is carried; nil on a transport without it.
  public var voice: BluetoothVoiceDescription?
  public init(dataPacketBytes: Int, voice: BluetoothVoiceDescription? = nil) {
    self.dataPacketBytes = dataPacketBytes
    self.voice = voice
  }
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
  /// Synchronous packets the controller took.
  public var synchronousPacketsSent: UInt64 = 0
  /// Synchronous packets delivered to the service.
  public var synchronousPacketsReceived: UInt64 = 0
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
  /// Chooses how much bandwidth the controller's voice pipe reserves:
  /// `setting` indexes `description.voice`'s settings, zero being none.
  /// Synchronous packets the service sends before the pipe carries them
  /// wait in their order, as every packet does when its pipe is not
  /// ready; one the controller cannot take is reported lost. A setting
  /// the description does not name is refused, as is any setting on a
  /// transport without voice.
  func selectVoice(setting: Int) -> Result<Void, DriverError>
}

public enum BluetoothFamily: DeviceKitFamilyType {
  public static let familyName = "Bluetooth"
  public typealias Implementation = any BluetoothTransportEndpoint
  public typealias Client = any BluetoothTransportEndpoint
}
