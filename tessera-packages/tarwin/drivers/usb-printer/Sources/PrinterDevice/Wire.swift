// The `Printer` family's stream (DeviceKit.md section 15): the bytes of a
// channel travel one A.4 ring pair of 64-byte records between the print
// service and the channel's driver, in order, carried in the records
// themselves.
//
// Request record (client to driver), 32-bit little-endian words:
//   0     kind | count << 8        (count: data bytes, at most 56)
//   1     tag, returned in the reply (zero for data, which has no reply)
//   2-15  data: the bytes, in memory order
//
// Event record (driver to client):
//   0     kind | count << 8 | status << 16
//   1     tag (replies)
//   2-15  data: the bytes; port status: 2 the status; lost: 2 the bytes

import TarwinIPC

/// What a printer reports of itself outside the protocol it speaks (USB
/// printer class 1.1, section 4.2.2).
public struct PrinterPortStatus: OptionSet, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let paperEmpty = PrinterPortStatus(rawValue: 1 << 0)
  /// The printer is on line.
  public static let selected = PrinterPortStatus(rawValue: 1 << 1)
  /// The printer reports an error.
  public static let fault = PrinterPortStatus(rawValue: 1 << 2)
  static let all: PrinterPortStatus = [.paperEmpty, .selected, .fault]
}

public enum PrinterStreamLimits {
  /// Most bytes one record carries.
  public static let recordBytes = 56
}

private enum Kind: UInt32 {
  case data = 1, drain
  case reply = 16, portStatus, lost, restarted
}

/// The `count` bytes of a data record; nil when anything follows them.
private func bytes(of record: borrowing RingRecord, count: Int) -> [UInt8]? {
  var bytes = [UInt8](repeating: 0, count: count)
  for index in 0..<4 * 14 {
    let byte = UInt8(truncatingIfNeeded: record.words[2 + index / 4] >> UInt32(8 * (index % 4)))
    if index < count { bytes[index] = byte } else if byte != 0 { return nil }
  }
  return bytes
}

private func makeDataRecord(_ bytes: ArraySlice<UInt8>) -> RingRecord {
  var record = RingRecord()
  record.words[0] = Kind.data.rawValue | UInt32(bytes.count) << 8
  var index = 0
  for byte in bytes {
    record.words[2 + index / 4] |= UInt32(byte) << UInt32(8 * (index % 4))
    index += 1
  }
  return record
}

private func restIsZero(_ record: borrowing RingRecord, from: Int) -> Bool {
  for index in from..<16 where record.words[index] != 0 { return false }
  return true
}

/// What a client puts on the stream.
public enum PrinterRequest: Equatable, Sendable {
  /// One to `PrinterStreamLimits.recordBytes` bytes to send. No reply.
  case data([UInt8])
  /// Replied to once every byte sent before it has left for the printer.
  case drain(tag: UInt32)

  /// Nil for data that is empty or longer than a record holds.
  public func record() -> RingRecord? {
    switch self {
    case .data(let bytes):
      guard !bytes.isEmpty, bytes.count <= PrinterStreamLimits.recordBytes else { return nil }
      return makeDataRecord(bytes[...])
    case .drain(let tag):
      var record = RingRecord()
      record.words[0] = Kind.drain.rawValue
      record.words[1] = tag
      return record
    }
  }

  /// The record of `bytes`, which the caller keeps to a record's size.
  public static func dataRecord(_ bytes: ArraySlice<UInt8>) -> RingRecord {
    makeDataRecord(bytes)
  }

  /// Nil for a record that is none of the requests exactly: an unknown
  /// kind, a count past the record or bits that should be zero.
  public init?(record: borrowing RingRecord) {
    let count = Int(record.words[0] >> 8 & 0xff)
    guard record.words[0] >> 16 == 0, let kind = Kind(rawValue: record.words[0] & 0xff) else {
      return nil
    }
    switch kind {
    case .data:
      guard count >= 1, count <= PrinterStreamLimits.recordBytes, record.words[1] == 0,
        let bytes = bytes(of: record, count: count)
      else { return nil }
      self = .data(bytes)
    case .drain:
      guard count == 0, restIsZero(record, from: 2) else { return nil }
      self = .drain(tag: record.words[1])
    case .reply, .portStatus, .lost, .restarted: return nil
    }
  }

  /// How many bytes a record carries when it is a data request, without
  /// reading them; nil for anything else.
  public static func dataBytes(of record: borrowing RingRecord) -> Int? {
    let count = Int(record.words[0] >> 8 & 0xff)
    guard record.words[0] >> 16 == 0, record.words[0] & 0xff == Kind.data.rawValue, count >= 1,
      count <= PrinterStreamLimits.recordBytes
    else { return nil }
    return count
  }
}

/// How something asked of the driver ended.
public enum PrinterStatus: UInt8, Sendable {
  case done = 0
  /// The printer does not have what was asked for.
  case unsupported = 1
  /// The printer did not carry the request out.
  case failed = 2
  /// An abort overtook the request.
  case aborted = 3
}

/// What the driver puts on the stream.
public enum PrinterEvent: Equatable, Sendable {
  /// Received bytes, in the order the printer delivered them.
  case data([UInt8])
  case reply(tag: UInt32, PrinterStatus)
  /// The answer to `requestStatus`: the status when it is `done`.
  case portStatus(PrinterPortStatus, PrinterStatus)
  /// So many bytes the client sent did not reach the printer, where the
  /// event stands among the replies.
  case lost(bytes: UInt32)
  /// An abort is over: every event before this one belongs to the exchange
  /// given up, and what the client sends from here on is a new one.
  case restarted

  public func record() -> RingRecord? {
    var record = RingRecord()
    switch self {
    case .data(let bytes):
      guard !bytes.isEmpty, bytes.count <= PrinterStreamLimits.recordBytes else { return nil }
      return makeDataRecord(bytes[...])
    case .reply(let tag, let status):
      record.words[0] = Kind.reply.rawValue | UInt32(status.rawValue) << 16
      record.words[1] = tag
    case .portStatus(let port, let status):
      guard status != .done || port.isSubset(of: .all), status == .done || port.isEmpty else {
        return nil
      }
      record.words[0] = Kind.portStatus.rawValue | UInt32(status.rawValue) << 16
      record.words[2] = port.rawValue
    case .lost(let bytes):
      guard bytes > 0 else { return nil }
      record.words[0] = Kind.lost.rawValue
      record.words[2] = bytes
    case .restarted:
      record.words[0] = Kind.restarted.rawValue
    }
    return record
  }

  /// The record of `bytes`, which the caller keeps to a record's size.
  public static func dataRecord(_ bytes: ArraySlice<UInt8>) -> RingRecord {
    makeDataRecord(bytes)
  }

  public init?(record: borrowing RingRecord) {
    let count = Int(record.words[0] >> 8 & 0xff)
    guard record.words[0] >> 24 == 0, let kind = Kind(rawValue: record.words[0] & 0xff) else {
      return nil
    }
    let code = UInt8(record.words[0] >> 16 & 0xff)
    switch kind {
    case .data:
      guard count >= 1, count <= PrinterStreamLimits.recordBytes, code == 0, record.words[1] == 0,
        let bytes = bytes(of: record, count: count)
      else { return nil }
      self = .data(bytes)
    case .reply:
      guard count == 0, let status = PrinterStatus(rawValue: code), restIsZero(record, from: 2)
      else { return nil }
      self = .reply(tag: record.words[1], status)
    case .portStatus:
      let port = record.words[2]
      guard count == 0, let status = PrinterStatus(rawValue: code), record.words[1] == 0,
        port & ~PrinterPortStatus.all.rawValue == 0, restIsZero(record, from: 3)
      else { return nil }
      guard status == .done || port == 0 else { return nil }
      self = .portStatus(PrinterPortStatus(rawValue: port), status)
    case .lost:
      guard count == 0, code == 0, record.words[1] == 0, record.words[2] > 0,
        restIsZero(record, from: 3)
      else { return nil }
      self = .lost(bytes: record.words[2])
    case .restarted:
      guard count == 0, code == 0, restIsZero(record, from: 1) else { return nil }
      self = .restarted
    case .drain: return nil
    }
  }
}
