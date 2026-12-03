// The `Serial` family (DeviceKit.md section 15): USB CDC-ACM and other
// serial devices, for applications with the serial entitlement. A driver
// registers an endpoint on the port's node; bytes and line requests travel
// the port's stream (`Wire.swift`), never through the endpoint.

import TarwinDeviceKit

/// What a port is, fixed from the moment it is registered.
public struct SerialPortDescription: Equatable, Sendable {
  /// Whether the port can hold the line in the break state.
  public var sendsBreak: Bool
  /// Whether the port says when its lines change. One that does not never
  /// reports signals.
  public var reportsSignals: Bool
  public init(sendsBreak: Bool, reportsSignals: Bool) {
    self.sendsBreak = sendsBreak
    self.reportsSignals = reportsSignals
  }
}

/// Counts since the port was registered.
public struct SerialPortCounters: Equatable, Sendable {
  /// Bytes the device took.
  public var bytesSent: UInt64 = 0
  /// Bytes delivered to the client.
  public var bytesReceived: UInt64 = 0
  /// Bytes taken from the client that the device did not take.
  public var bytesLost: UInt64 = 0
  /// Transfers from the device that failed.
  public var receiveErrors: UInt64 = 0
  /// Records from the client that were no request.
  public var recordsRefused: UInt64 = 0
  public init() {}
}

/// The port as it stands.
public struct SerialPortState: Equatable, Sendable {
  /// The line coding in effect; nil when the device has not told and
  /// none was set.
  public var lineCoding: SerialLineCoding?
  public var controlLines: SerialControlLines
  /// The levels last reported.
  public var signals: SerialSignals
  public var counters: SerialPortCounters
  public init(
    lineCoding: SerialLineCoding?, controlLines: SerialControlLines, signals: SerialSignals,
    counters: SerialPortCounters
  ) {
    self.lineCoding = lineCoding
    self.controlLines = controlLines
    self.signals = signals
    self.counters = counters
  }
}

/// One registered port as its client holds it.
public protocol SerialPortEndpoint: Sendable {
  var description: SerialPortDescription { get }
  func state() -> Result<SerialPortState, DriverError>
  /// The client put records on the stream, or took events from it, and the
  /// driver had declared itself idle there.
  func streamWaiting() -> Result<Void, DriverError>
}

public enum SerialFamily: DeviceKitFamilyType {
  public static let familyName = "Serial"
  public typealias Implementation = any SerialPortEndpoint
  public typealias Client = any SerialPortEndpoint
}
