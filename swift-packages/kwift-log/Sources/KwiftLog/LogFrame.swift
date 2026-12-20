import CKwiftLogCrash
import Foundation
import Kten

/// One frame of a spool segment or a Kten log stream.
///
/// A frame is four bytes of payload length and four bytes of CRC-32C of the
/// kind and payload, both little-endian, then one byte of kind and the
/// payload. Source frames hold a Kten ``LogSource``; record frames hold the
/// record's sequence (eight bytes, little-endian) and its Kten ``LogEvent``;
/// crash frames hold the crash handler's fixed layout (``CrashFrame``).
public enum LogFrame {
  /// The frame kind byte that marks a source frame. Record frames use their
  /// ``LogRecordKind`` raw value.
  public static let sourceKind: UInt8 = 0
  /// Bytes before a frame's payload.
  public static let headerBytes = 9
  /// The largest payload a reader accepts; anything larger is corruption.
  public static let payloadLimit = 1 << 20

  /// A parsed frame: its kind, payload, and the offset after it.
  public struct Parsed: Sendable {
    public var kind: UInt8
    public var payload: Data
    public var end: Int
  }

  /// What parsing at an offset found.
  public enum Outcome: Sendable {
    /// A whole frame whose checksum matches.
    case frame(Parsed)
    /// The bytes end before the frame does.
    case incomplete
    /// A frame whose length or checksum is wrong.
    case corrupt
  }

  /// Frames `payload` as `kind`.
  public static func encode(kind: UInt8, payload: Data) -> Data {
    var frame = Data(capacity: headerBytes + payload.count)
    var kindByte = kind
    var checksum = kwiftlog_crc32c(0, &kindByte, 1)
    checksum = payload.withUnsafeBytes { kwiftlog_crc32c(checksum, $0.baseAddress, $0.count) }
    appendLittleEndian(UInt32(payload.count), to: &frame)
    appendLittleEndian(checksum, to: &frame)
    frame.append(kind)
    frame.append(payload)
    return frame
  }

  /// A record frame: the sequence, then the event in Kten.
  public static func record(kind: LogRecordKind, sequence: UInt64, event: Data) -> Data {
    var payload = Data(capacity: 8 + event.count)
    appendLittleEndian(sequence, to: &payload)
    payload.append(event)
    return encode(kind: kind.rawValue, payload: payload)
  }

  /// The source frame that heads a segment.
  public static func source(_ source: LogSource) throws -> Data {
    encode(kind: sourceKind, payload: try KtenEncoder().encode(source))
  }

  /// Parses the frame starting at `offset` in `bytes`.
  public static func parse(_ bytes: Data, at offset: Int) -> Outcome {
    let start = bytes.startIndex + offset
    guard bytes.endIndex - start >= headerBytes else { return .incomplete }
    let length = Int(readLittleEndian(UInt32.self, bytes, at: start))
    let expected = readLittleEndian(UInt32.self, bytes, at: start + 4)
    guard length <= payloadLimit else { return .corrupt }
    guard bytes.endIndex - start - headerBytes >= length else { return .incomplete }
    let body = bytes[(start + 8)..<(start + headerBytes + length)]
    let checksum = body.withUnsafeBytes { kwiftlog_crc32c(0, $0.baseAddress, $0.count) }
    guard checksum == expected else { return .corrupt }
    return .frame(Parsed(kind: bytes[start + 8], payload: Data(body.dropFirst()), end: offset + headerBytes + length))
  }

  /// Decodes a record frame's payload into a record of `incarnation`.
  public static func decodeRecord(kind: LogRecordKind, payload: Data, incarnation: UInt64) throws -> LogRecord {
    guard payload.count >= 8 else { throw LogSpoolError.malformedFrame("a record frame is shorter than its sequence") }
    let sequence = readLittleEndian(UInt64.self, payload, at: payload.startIndex)
    let event = try KtenDecoder().decode(LogEvent.self, from: Data(payload.dropFirst(8)))
    return LogRecord(kind: kind, incarnation: incarnation, sequence: sequence, event: event)
  }

  static func appendLittleEndian<Integer: FixedWidthInteger>(_ value: Integer, to data: inout Data) {
    withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
  }

  static func readLittleEndian<Integer: FixedWidthInteger>(_: Integer.Type, _ bytes: Data, at index: Int) -> Integer {
    var value: Integer = 0
    for offset in 0..<MemoryLayout<Integer>.size {
      value |= Integer(bytes[index + offset]) << (8 * offset)
    }
    return value
  }
}
