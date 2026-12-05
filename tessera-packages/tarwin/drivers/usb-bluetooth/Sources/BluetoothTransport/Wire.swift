// The `Bluetooth` family's stream (DeviceKit.md section 15): HCI packets
// travel one A.4 ring pair of 64-byte records between the Bluetooth
// service and the transport driver. The service produces commands and
// data on the submission ring; the driver produces events, data and loss
// reports on the completion ring. A packet longer than a record is a run
// of records, each but the last marked as continued.
//
// Record (32-bit little-endian words):
//   0     kind | bytes in this record << 8 | flags << 16
//         flags bit 0: the packet continues in the next record
//         a loss report: kind | the lost packet's kind << 8
//   1     zero
//   2-15  bytes, in order, the first in the low byte of word 2; zero past
//         the count
//
// The packet kinds are the packet indicators of the UART transport
// (Bluetooth Core 5.4, Vol 4, Part A, section 2).

import TarwinIPC

public enum BluetoothPacketKind: UInt8, Sendable {
  /// Service to controller.
  case command = 1
  /// Either way: ACL data. Isochronous data, on transports that carry it
  /// in the same pipe, travels as data too; its header has the same
  /// length and the same place for the packet's length.
  case data = 2
  /// Either way: synchronous data (SCO and eSCO voice).
  case synchronous = 3
  /// Controller to service.
  case event = 4

  /// Bytes before the parameters or the payload.
  public var headerBytes: Int {
    switch self {
    case .command: return 3
    case .data: return 4
    case .synchronous: return 3
    case .event: return 2
    }
  }

  /// The length of the packet whose first bytes are `header`, the header
  /// included; nil while the header is incomplete.
  public func packetBytes(header: some RandomAccessCollection<UInt8>) -> Int? {
    guard header.count >= headerBytes else { return nil }
    let start = header.startIndex
    switch self {
    case .command: return 3 + Int(header[header.index(start, offsetBy: 2)])
    case .synchronous: return 3 + Int(header[header.index(start, offsetBy: 2)])
    case .event: return 2 + Int(header[header.index(start, offsetBy: 1)])
    case .data:
      return 4 + Int(header[header.index(start, offsetBy: 2)])
        + Int(header[header.index(start, offsetBy: 3)]) << 8
    }
  }

  /// The longest packet of the kind.
  public var largestPacketBytes: Int {
    switch self {
    case .command: return 3 + 255
    case .data: return 4 + 65535
    case .synchronous: return 3 + 255
    case .event: return 2 + 255
    }
  }
}

/// One whole HCI packet, header first.
public struct BluetoothPacket: Equatable, Sendable {
  public var kind: BluetoothPacketKind
  public var bytes: [UInt8]
  public init(kind: BluetoothPacketKind, bytes: [UInt8]) {
    self.kind = kind
    self.bytes = bytes
  }

  /// The header is whole and announces exactly the bytes that follow it.
  public var isWellFormed: Bool { kind.packetBytes(header: bytes) == bytes.count }

  /// The packet as the records of the stream, in order. None for a packet
  /// that is not well formed.
  public func records() -> [RingRecord] {
    guard isWellFormed else { return [] }
    var records: [RingRecord] = []
    records.reserveCapacity((bytes.count + BluetoothStreamLimits.recordBytes - 1) / BluetoothStreamLimits.recordBytes)
    var next = 0
    while next < bytes.count {
      let end = min(bytes.count, next + BluetoothStreamLimits.recordBytes)
      records.append(
        BluetoothFragment.record(kind: kind, bytes[next..<end], continues: end < bytes.count))
      next = end
    }
    return records
  }
}

public enum BluetoothStreamLimits {
  /// Most bytes one record carries.
  public static let recordBytes = 56
}

private let lossKind: UInt32 = 16

/// One record's part of a packet.
public struct BluetoothFragment: Equatable, Sendable {
  public var kind: BluetoothPacketKind
  /// One to `BluetoothStreamLimits.recordBytes` bytes.
  public var bytes: [UInt8]
  /// The packet goes on in the next record.
  public var continues: Bool
  public init(kind: BluetoothPacketKind, bytes: [UInt8], continues: Bool) {
    self.kind = kind
    self.bytes = bytes
    self.continues = continues
  }

  /// The record of `bytes`, which the caller keeps to a record's size and
  /// never empty.
  public static func record(
    kind: BluetoothPacketKind, _ bytes: ArraySlice<UInt8>, continues: Bool
  ) -> RingRecord {
    var record = RingRecord()
    record.words[0] =
      UInt32(kind.rawValue) | UInt32(bytes.count) << 8 | (continues ? 1 << 16 : 0)
    var index = 0
    for byte in bytes {
      record.words[2 + index / 4] |= UInt32(byte) << UInt32(8 * (index % 4))
      index += 1
    }
    return record
  }

  /// Nil for a fragment that is empty or longer than a record holds.
  public func record() -> RingRecord? {
    guard !bytes.isEmpty, bytes.count <= BluetoothStreamLimits.recordBytes else { return nil }
    return Self.record(kind: kind, bytes[...], continues: continues)
  }

  /// Nil for a record that is no fragment exactly: an unknown kind, a
  /// count of zero or past the record, or bits that should be zero.
  public init?(record: borrowing RingRecord) {
    let count = Int(record.words[0] >> 8 & 0xff)
    guard record.words[0] >> 17 == 0, record.words[1] == 0,
      let kind = BluetoothPacketKind(rawValue: UInt8(record.words[0] & 0xff)), count >= 1,
      count <= BluetoothStreamLimits.recordBytes
    else { return nil }
    var bytes = [UInt8](repeating: 0, count: count)
    for index in 0..<4 * 14 {
      let byte = UInt8(truncatingIfNeeded: record.words[2 + index / 4] >> UInt32(8 * (index % 4)))
      if index < count { bytes[index] = byte } else if byte != 0 { return nil }
    }
    self.kind = kind
    self.bytes = bytes
    continues = record.words[0] & 1 << 16 != 0
  }
}

/// What the driver puts on the stream.
public enum BluetoothTransportEvent: Equatable, Sendable {
  /// Part of an event or of a data packet.
  case fragment(BluetoothFragment)
  /// A packet of this kind that the service sent did not reach the
  /// controller. Reported in the order the packets were sent within a
  /// kind; the service decides what follows (a command it still waits on
  /// has no answer coming).
  case lost(BluetoothPacketKind)

  public func record() -> RingRecord? {
    switch self {
    case .fragment(let fragment):
      guard fragment.kind != .command else { return nil }
      return fragment.record()
    case .lost(let kind):
      guard kind != .event else { return nil }
      var record = RingRecord()
      record.words[0] = lossKind | UInt32(kind.rawValue) << 8
      return record
    }
  }

  public init?(record: borrowing RingRecord) {
    if record.words[0] & 0xff == lossKind {
      guard record.words[0] >> 16 == 0,
        let kind = BluetoothPacketKind(rawValue: UInt8(record.words[0] >> 8 & 0xff)), kind != .event
      else { return nil }
      for index in 1..<16 where record.words[index] != 0 { return nil }
      self = .lost(kind)
      return
    }
    guard let fragment = BluetoothFragment(record: record), fragment.kind != .command else {
      return nil
    }
    self = .fragment(fragment)
  }
}

/// Puts the fragments of one direction of the stream back together.
public struct BluetoothPacketAssembler: Sendable {
  public enum Step: Equatable, Sendable {
    /// The packet is not whole yet.
    case more
    case packet(BluetoothPacket)
    /// The fragment, and with it the packet it belonged to, is no part of
    /// a packet: it changes kind in the middle, runs past what its header
    /// announces or ends short of it. Fragments are dropped up to the
    /// next one that begins a packet.
    case refused
  }

  private var kind: BluetoothPacketKind?
  private var bytes: [UInt8] = []
  /// Dropping the rest of a refused packet.
  private var skipping = false

  public init() {}

  /// Whether a packet is partly assembled.
  public var isMidPacket: Bool { kind != nil || skipping }

  public mutating func add(_ fragment: BluetoothFragment) -> Step {
    if skipping {
      // The refused packet ends with its last fragment.
      skipping = fragment.continues
      return .refused
    }
    if let kind, kind != fragment.kind {
      // The packet under way never ended; this fragment begins another.
      self.kind = nil
      bytes.removeAll(keepingCapacity: true)
      skipping = fragment.continues
      return .refused
    }
    kind = fragment.kind
    bytes += fragment.bytes
    let announced = fragment.kind.packetBytes(header: bytes)
    let whole = announced == bytes.count
    let tooLong = announced.map { bytes.count > $0 } ?? false
    if tooLong || fragment.continues == whole {
      // Past its length, ended short, or going on after its last byte.
      kind = nil
      bytes.removeAll(keepingCapacity: true)
      skipping = fragment.continues
      return .refused
    }
    guard whole else { return .more }
    let packet = BluetoothPacket(kind: fragment.kind, bytes: bytes)
    kind = nil
    bytes = []
    return .packet(packet)
  }
}
