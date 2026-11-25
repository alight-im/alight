// The `Printer` family (DeviceKit.md section 15): IPP over USB, for the
// print service. A printer offers several channels, each an interface that
// carries one HTTP connection's bytes; a driver registers an endpoint on a
// channel's node. Bytes travel the channel's stream (`Wire.swift`), never
// through the endpoint.

import TarwinDeviceKit

/// What a printer says it is: its IEEE 1284 device ID, a list of
/// `KEY:value;` fields (IEEE 1284-2000, section 7.6).
public struct PrinterIdentity: Equatable, Sendable {
  /// The fields in the printer's order, keys as sent. Empty when the
  /// printer gave no device ID.
  public let fields: [(key: String, value: String)]

  public static func == (left: PrinterIdentity, right: PrinterIdentity) -> Bool {
    left.fields.count == right.fields.count
      && zip(left.fields, right.fields).allSatisfy { $0.key == $1.key && $0.value == $1.value }
  }

  /// Reads a device ID's text. Fields end at `;`, a key ends at the first
  /// `:`, and blanks around either are not part of them; what has no key
  /// is no field.
  public init(deviceID: some Sequence<UInt8>) {
    var fields: [(key: String, value: String)] = []
    var key: [UInt8]?
    var current: [UInt8] = []
    func trimmed(_ bytes: [UInt8]) -> String {
      var slice = bytes[...]
      func blank(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0d).contains(byte) }
      while let first = slice.first, blank(first) { slice = slice.dropFirst() }
      while let last = slice.last, blank(last) { slice = slice.dropLast() }
      return String(decoding: slice, as: UTF8.self)
    }
    func close() {
      if let name = key {
        let name = trimmed(name)
        if !name.isEmpty { fields.append((name, trimmed(current))) }
      }
      key = nil
      current = []
    }
    for byte in deviceID {
      // A NUL ends the text whatever the length said.
      if byte == 0 { break }
      if byte == UInt8(ascii: ";") {
        close()
      } else if byte == UInt8(ascii: ":"), key == nil {
        key = current
        current = []
      } else {
        current.append(byte)
      }
    }
    close()
    self.fields = fields
  }

  /// The value of the first field with one of `keys`, whatever its case.
  public func value(_ keys: String...) -> String? {
    let wanted = keys.map { $0.uppercased() }
    for field in fields where wanted.contains(field.key.uppercased()) { return field.value }
    return nil
  }

  public var manufacturer: String? { value("MFG", "MANUFACTURER") }
  public var model: String? { value("MDL", "MODEL") }
  public var serialNumber: String? { value("SN", "SERN", "SERIALNUMBER") }
  /// The languages the printer takes, as it names them.
  public var commandSets: [String] {
    guard let list = value("CMD", "COMMAND SET") else { return [] }
    return list.split(separator: ",").compactMap { part in
      var name = part.drop { $0 == " " }
      while name.last == " " { name = name.dropLast() }
      return name.isEmpty ? nil : String(name)
    }
  }
}

/// What a channel is, fixed from the moment it is registered.
public struct PrinterChannelDescription: Equatable, Sendable {
  public var identity: PrinterIdentity
  /// Which of the printer's channels this is: channels of one printer
  /// (nodes under one device) have different numbers.
  public var channel: UInt8
  public init(identity: PrinterIdentity, channel: UInt8) {
    self.identity = identity
    self.channel = channel
  }
}

/// Counts since the channel was registered.
public struct PrinterChannelCounters: Equatable, Sendable {
  /// Bytes the printer took.
  public var bytesSent: UInt64 = 0
  /// Bytes delivered to the client.
  public var bytesReceived: UInt64 = 0
  /// Bytes taken from the client that the printer did not take: lost to a
  /// failure, or discarded by an abort.
  public var bytesDiscarded: UInt64 = 0
  /// Transfers from the printer that failed.
  public var receiveErrors: UInt64 = 0
  /// Records from the client that were no request.
  public var recordsRefused: UInt64 = 0
  /// Exchanges the client aborted.
  public var aborts: UInt64 = 0
  public init() {}
}

/// The channel as it stands.
public struct PrinterChannelState: Equatable, Sendable {
  /// The port status last read; nil when none was.
  public var status: PrinterPortStatus?
  public var counters: PrinterChannelCounters
  public init(status: PrinterPortStatus?, counters: PrinterChannelCounters) {
    self.status = status
    self.counters = counters
  }
}

/// One registered channel as its client holds it.
public protocol PrinterChannelEndpoint: Sendable {
  var description: PrinterChannelDescription { get }
  func state() -> Result<PrinterChannelState, DriverError>
  /// The client put records on the stream, or took events from it, and the
  /// driver had declared itself idle there.
  func streamWaiting() -> Result<Void, DriverError>
  /// Asks the printer for its port status. The answer is a `status` event
  /// on the stream; requests made before it are answered by the one event.
  /// This does not wait behind bytes the printer is not taking.
  func requestStatus() -> Result<Void, DriverError>
  /// Gives up the exchange under way: bytes not yet with the printer and
  /// bytes not yet with the client are discarded, the printer is told to
  /// reset the channel, and a `restarted` event marks where what follows
  /// begins. Records the client puts on the stream before the driver has
  /// put `restarted` there are discarded too: a client sends again once
  /// it has read the event.
  func abort() -> Result<Void, DriverError>
}

public enum PrinterFamily: DeviceKitFamilyType {
  public static let familyName = "Printer"
  public typealias Implementation = any PrinterChannelEndpoint
  public typealias Client = any PrinterChannelEndpoint
}
