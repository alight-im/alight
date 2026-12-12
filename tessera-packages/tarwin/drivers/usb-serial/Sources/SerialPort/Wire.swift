// The `Serial` family's stream (DeviceKit.md section 15): bytes and line
// requests travel one A.4 ring pair of 64-byte records between the port's
// client and its driver, in order. Bytes are carried in the records
// themselves; a serial line moves too little to need shared buffers.
//
// Request record (client to driver), 32-bit little-endian words:
//   0     kind | count << 8        (count: data bytes, at most 56)
//   1     tag, returned in the reply (zero for data, which has no reply)
//   2-15  data: the bytes, in memory order
//         line coding: 2 bits per second, 3 data bits | parity << 8 | stop bits << 16
//         control lines: 2 the lines
//         break: 2 milliseconds
//
// A request other than data takes effect after every byte sent before it
// has left for the device, and before any byte sent after it.
//
// Event record (driver to client):
//   0     kind | count << 8 | status << 16
//   1     tag (replies)
//   2-15  data: the bytes; signals: 2 the signals

import TarwinIPC

public enum SerialParity: UInt8, Sendable {
  case none = 0, odd, even, mark, space
}

public enum SerialStopBits: UInt8, Sendable {
  case one = 0, onePointFive, two
}

/// How the line is framed and clocked.
public struct SerialLineCoding: Equatable, Sendable {
  public var bitsPerSecond: UInt32
  /// Five to eight.
  public var dataBits: UInt8
  public var parity: SerialParity
  public var stopBits: SerialStopBits

  public init(
    bitsPerSecond: UInt32, dataBits: UInt8 = 8, parity: SerialParity = .none,
    stopBits: SerialStopBits = .one
  ) {
    self.bitsPerSecond = bitsPerSecond
    self.dataBits = dataBits
    self.parity = parity
    self.stopBits = stopBits
  }

  /// A rate and a character size a line can have. One and a half stop bits
  /// exist only with five data bits, two only with more.
  public var isValid: Bool {
    guard bitsPerSecond > 0, (5...8).contains(dataBits) else { return false }
    switch stopBits {
    case .one: return true
    case .onePointFive: return dataBits == 5
    case .two: return dataBits != 5
    }
  }
}

/// The lines the port drives.
public struct SerialControlLines: OptionSet, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let dataTerminalReady = SerialControlLines(rawValue: 1 << 0)
  public static let requestToSend = SerialControlLines(rawValue: 1 << 1)
  static let all: SerialControlLines = [.dataTerminalReady, .requestToSend]
}

/// What the port reports of the line: the levels of the lines the other
/// end drives, and what went wrong with received characters since the
/// last report.
public struct SerialSignals: OptionSet, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let carrierDetect = SerialSignals(rawValue: 1 << 0)
  public static let dataSetReady = SerialSignals(rawValue: 1 << 1)
  public static let breakReceived = SerialSignals(rawValue: 1 << 2)
  public static let ringIndicator = SerialSignals(rawValue: 1 << 3)
  public static let framingError = SerialSignals(rawValue: 1 << 4)
  public static let parityError = SerialSignals(rawValue: 1 << 5)
  public static let overrun = SerialSignals(rawValue: 1 << 6)

  /// The lines that hold a level until they change.
  public static let levels: SerialSignals = [.carrierDetect, .dataSetReady]
  /// What is reported once, when it happens.
  public static let occurrences: SerialSignals = [
    .breakReceived, .ringIndicator, .framingError, .parityError, .overrun,
  ]
  static let all: SerialSignals = [.levels, .occurrences]
}

public enum SerialStreamLimits {
  /// Most bytes one record carries.
  public static let recordBytes = 56
}

private enum Kind: UInt32 {
  case data = 1, lineCoding, controlLines, sendBreak, drain
  case reply = 16, signals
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
public enum SerialRequest: Equatable, Sendable {
  /// One to `SerialStreamLimits.recordBytes` bytes to send. No reply.
  case data([UInt8])
  case setLineCoding(SerialLineCoding, tag: UInt32)
  case setControlLines(SerialControlLines, tag: UInt32)
  /// Holds the line in the break state for so many milliseconds; 0xffff
  /// holds it until a break of zero. Where the device times the break
  /// itself the length is its own; where the driver times it, the hold
  /// is at least the milliseconds asked for and never less, since only
  /// the certified passing of the driver's own waits moves its clock.
  /// A client that needs the line back at a moment of its own choosing
  /// uses the indefinite form and ends it with a break of zero.
  case sendBreak(milliseconds: UInt16, tag: UInt32)
  /// Replied to once every byte sent before it has left for the device.
  case drain(tag: UInt32)

  /// Nil for data that is empty or longer than a record holds.
  public func record() -> RingRecord? {
    var record = RingRecord()
    switch self {
    case .data(let bytes):
      guard !bytes.isEmpty, bytes.count <= SerialStreamLimits.recordBytes else { return nil }
      return makeDataRecord(bytes[...])
    case .setLineCoding(let coding, let tag):
      record.words[0] = Kind.lineCoding.rawValue
      record.words[1] = tag
      record.words[2] = coding.bitsPerSecond
      record.words[3] =
        UInt32(coding.dataBits) | UInt32(coding.parity.rawValue) << 8
        | UInt32(coding.stopBits.rawValue) << 16
    case .setControlLines(let lines, let tag):
      record.words[0] = Kind.controlLines.rawValue
      record.words[1] = tag
      record.words[2] = lines.rawValue
    case .sendBreak(let milliseconds, let tag):
      record.words[0] = Kind.sendBreak.rawValue
      record.words[1] = tag
      record.words[2] = UInt32(milliseconds)
    case .drain(let tag):
      record.words[0] = Kind.drain.rawValue
      record.words[1] = tag
    }
    return record
  }

  /// Nil for a record that is none of the requests exactly: an unknown
  /// kind, a count past the record, a value out of range or bits that
  /// should be zero. A line coding no line can have is still a request;
  /// the driver answers it `invalid`.
  public init?(record: borrowing RingRecord) {
    let count = Int(record.words[0] >> 8 & 0xff)
    guard record.words[0] >> 16 == 0, let kind = Kind(rawValue: record.words[0] & 0xff) else {
      return nil
    }
    let tag = record.words[1]
    switch kind {
    case .data:
      guard count >= 1, count <= SerialStreamLimits.recordBytes, tag == 0,
        let bytes = bytes(of: record, count: count)
      else { return nil }
      self = .data(bytes)
    case .lineCoding:
      guard count == 0, record.words[3] >> 24 == 0,
        let parity = SerialParity(rawValue: UInt8(record.words[3] >> 8 & 0xff)),
        let stop = SerialStopBits(rawValue: UInt8(record.words[3] >> 16 & 0xff)),
        restIsZero(record, from: 4)
      else { return nil }
      self = .setLineCoding(
        SerialLineCoding(
          bitsPerSecond: record.words[2], dataBits: UInt8(record.words[3] & 0xff), parity: parity,
          stopBits: stop), tag: tag)
    case .controlLines:
      guard count == 0, record.words[2] & ~SerialControlLines.all.rawValue == 0,
        restIsZero(record, from: 3)
      else { return nil }
      self = .setControlLines(SerialControlLines(rawValue: record.words[2]), tag: tag)
    case .sendBreak:
      guard count == 0, record.words[2] <= 0xffff, restIsZero(record, from: 3) else { return nil }
      self = .sendBreak(milliseconds: UInt16(record.words[2]), tag: tag)
    case .drain:
      guard count == 0, restIsZero(record, from: 2) else { return nil }
      self = .drain(tag: tag)
    case .reply, .signals: return nil
    }
  }
}

/// How a request other than data ended.
public enum SerialStatus: UInt8, Sendable {
  case done = 0
  /// The device does not have what was asked for.
  case unsupported = 1
  /// The request names something no line can have.
  case invalid = 2
  /// The device did not carry the request out.
  case failed = 3
}

/// What the driver puts on the stream.
public enum SerialEvent: Equatable, Sendable {
  /// Received bytes, in the order the device delivered them.
  case data([UInt8])
  case reply(tag: UInt32, SerialStatus)
  /// The lines changed, or something happened to received characters.
  case signals(SerialSignals)

  public func record() -> RingRecord? {
    var record = RingRecord()
    switch self {
    case .data(let bytes):
      guard !bytes.isEmpty, bytes.count <= SerialStreamLimits.recordBytes else { return nil }
      return makeDataRecord(bytes[...])
    case .reply(let tag, let status):
      record.words[0] = Kind.reply.rawValue | UInt32(status.rawValue) << 16
      record.words[1] = tag
    case .signals(let signals):
      record.words[0] = Kind.signals.rawValue
      record.words[2] = signals.rawValue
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
    let status = UInt8(record.words[0] >> 16 & 0xff)
    switch kind {
    case .data:
      guard count >= 1, count <= SerialStreamLimits.recordBytes, status == 0, record.words[1] == 0,
        let bytes = bytes(of: record, count: count)
      else { return nil }
      self = .data(bytes)
    case .reply:
      guard count == 0, let status = SerialStatus(rawValue: status), restIsZero(record, from: 2)
      else { return nil }
      self = .reply(tag: record.words[1], status)
    case .signals:
      guard count == 0, status == 0, record.words[1] == 0,
        record.words[2] & ~SerialSignals.all.rawValue == 0, restIsZero(record, from: 3)
      else { return nil }
      self = .signals(SerialSignals(rawValue: record.words[2]))
    case .lineCoding, .controlLines, .sendBreak, .drain: return nil
    }
  }
}
