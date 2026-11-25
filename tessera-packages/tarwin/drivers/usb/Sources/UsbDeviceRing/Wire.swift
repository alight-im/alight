import TarwinIPC
import UsbHost

// The `UsbDevice` family over a ring (DeviceKit.md section 10.2): a class
// driver in another process submits control, bulk, interrupt and
// isochronous transfers as records on an A.4 ring pair and reads their
// completions from it. Transfer data does not travel in the records; it
// lives in a transfer region both sides map, and a record names a range
// of it.
//
// Request record (32-bit little-endian words):
//   0     operation | endpoint << 8      (set-interface: interface << 8)
//   1-2   tag, returned in the completion
//   3     data offset in the transfer region
//   4     data length in bytes
//   5-6   control: the eight setup bytes
//   7     isochronous: packet count; set-interface: alternate setting;
//         transfer: the bulk stream, zero on an endpoint without streams;
//         enable-streams: how many streams are wanted
//   8     isochronous: offset of the packet table in the transfer region
//
// The packet table has one word per packet. The client writes each
// packet's length; the host overwrites it with status << 24 | bytes moved
// before the completion is published. Packet data is contiguous from the
// data offset, in table order.
//
// Completion record:
//   0     status | endpoint << 8 | operation << 16
//   1-2   tag
//   3     bytes moved
//   4-5   controller microframe (zero when the request never reached the bus)
//   6     detail: the controller's code for `controller`, a `UsbRingRefusal`
//         for `rejected`

public enum UsbRingOperation: UInt8, Sendable {
  case control = 1
  case transfer = 2
  case isochronous = 3
  /// Cancels everything queued on the endpoint. This request completes once
  /// the endpoint is idle; each cancelled transfer then completes on its own.
  case cancel = 4
  case clearHalt = 5
  case setInterface = 6
  /// Suspends the device, cancelling what is queued on it. Word 7 non-zero
  /// asks that the device be armed to wake itself; the completion's
  /// byte count is 1 when it was. Only the device's own session may.
  case suspend = 7
  /// Resumes the device. Only the device's own session may.
  case resume = 8
  /// Never a request: the completion the host publishes, with tag zero,
  /// when the suspended device woke itself.
  case wokeUp = 9
  /// Switches a bulk endpoint to streams; word 7 says how many are wanted
  /// and the completion's byte count how many there are (streams 1 to that
  /// number). What was queued on the endpoint is cancelled.
  case enableStreams = 10
  /// Switches the endpoint back to one transfer at a time.
  case disableStreams = 11
  /// Resets the device's port and enumerates what answers there anew. The
  /// request completes when the host has taken it; the reset follows at
  /// once. The device then leaves the bus as if unplugged (every session
  /// on it ends, its nodes go) and what answers after the reset arrives as
  /// a new device, with whatever descriptors it now has. The device's own
  /// session may, and the session of a device firmware upgrade interface,
  /// whose class has the host reset the device to change its mode.
  case reset = 12
}

public enum UsbRingStatus: UInt8, Sendable {
  case completed = 0
  case stalled = 1
  case transactionError = 2
  case babble = 3
  case cancelled = 4
  case timedOut = 5
  case deviceRemoved = 6
  case controller = 7
  case missed = 8
  /// The host refused the request before the bus; detail says why.
  case rejected = 9
  /// The controller or device failed the request; nothing was transferred.
  case failed = 10

  init(_ status: UsbTransferStatus) {
    switch status {
    case .completed: self = .completed
    case .stalled: self = .stalled
    case .transactionError: self = .transactionError
    case .babble: self = .babble
    case .cancelled: self = .cancelled
    case .timedOut: self = .timedOut
    case .deviceRemoved: self = .deviceRemoved
    case .missed: self = .missed
    case .controller: self = .controller
    }
  }
}

public enum UsbRingRefusal: UInt32, Sendable {
  case none = 0
  /// Not an operation, or a record whose fields contradict each other.
  case malformed = 1
  /// The data or packet table lies outside the transfer region.
  case outOfRegion = 2
  /// The session's authority does not cover the endpoint, interface or request.
  case notPermitted = 3
  /// The controller refused: no such endpoint, wrong direction, halted, too large.
  case invalid = 4
  /// The endpoint's ring or the host's memory is full; retry after completions.
  case busy = 5
}

public struct UsbRingCompletion: Equatable, Sendable {
  public let status: UsbRingStatus
  public let operation: UInt8
  public let endpoint: UInt8
  public let tag: UInt64
  public let transferred: UInt32
  public let microframe: UInt64
  public let detail: UInt32

  var record: RingRecord {
    var record = RingRecord()
    record.words[0] = UInt32(status.rawValue) | UInt32(endpoint) << 8 | UInt32(operation) << 16
    record.words[1] = UInt32(truncatingIfNeeded: tag)
    record.words[2] = UInt32(truncatingIfNeeded: tag >> 32)
    record.words[3] = transferred
    record.words[4] = UInt32(truncatingIfNeeded: microframe)
    record.words[5] = UInt32(truncatingIfNeeded: microframe >> 32)
    record.words[6] = detail
    return record
  }

  init(
    status: UsbRingStatus, operation: UInt8, endpoint: UInt8, tag: UInt64, transferred: UInt32 = 0,
    microframe: UInt64 = 0, detail: UInt32 = 0
  ) {
    self.status = status
    self.operation = operation
    self.endpoint = endpoint
    self.tag = tag
    self.transferred = transferred
    self.microframe = microframe
    self.detail = detail
  }

  /// A record whose status the reader does not know is not a completion.
  init?(_ record: borrowing RingRecord) {
    guard let status = UsbRingStatus(rawValue: UInt8(truncatingIfNeeded: record.words[0])) else {
      return nil
    }
    self.status = status
    endpoint = UInt8(truncatingIfNeeded: record.words[0] >> 8)
    operation = UInt8(truncatingIfNeeded: record.words[0] >> 16)
    tag = UInt64(record.words[1]) | UInt64(record.words[2]) << 32
    transferred = record.words[3]
    microframe = UInt64(record.words[4]) | UInt64(record.words[5]) << 32
    detail = record.words[6]
  }
}

/// One isochronous packet's outcome, as the host leaves it in the packet table.
public struct UsbRingPacket: Equatable, Sendable {
  public let status: UsbRingStatus
  public let transferred: Int
  public init?(word: UInt32) {
    guard let status = UsbRingStatus(rawValue: UInt8(word >> 24)) else { return nil }
    self.status = status
    transferred = Int(word & 0xff_ffff)
  }
  static func word(_ status: UsbRingStatus, _ transferred: Int) -> UInt32 {
    UInt32(status.rawValue) << 24 | UInt32(truncatingIfNeeded: transferred) & 0xff_ffff
  }
}

/// The memory a session's transfers read and write: a region the class
/// driver shares with the host. Every access is checked against the
/// region; the peer may change its contents at any time, so the host reads
/// what it needs once and never reads back what it wrote.
public struct UsbTransferRegion: @unchecked Sendable {
  private let bytes: UnsafeMutableRawBufferPointer
  /// The caller keeps the mapping alive for as long as the region is used.
  public init(_ bytes: UnsafeMutableRawBufferPointer) { self.bytes = bytes }
  public var count: Int { bytes.count }

  public func contains(offset: UInt32, count: Int) -> Bool {
    count >= 0 && Int(offset) <= bytes.count && count <= bytes.count - Int(offset)
  }
  public func read(offset: UInt32, count: Int) -> [UInt8]? {
    guard contains(offset: offset, count: count) else { return nil }
    guard count > 0 else { return [] }
    return [UInt8](UnsafeRawBufferPointer(rebasing: bytes[Int(offset)..<Int(offset) + count]))
  }
  @discardableResult
  public func write(offset: UInt32, _ data: [UInt8]) -> Bool {
    guard contains(offset: offset, count: data.count) else { return false }
    guard !data.isEmpty else { return true }
    data.withUnsafeBytes { source in
      UnsafeMutableRawBufferPointer(rebasing: bytes[Int(offset)..<Int(offset) + data.count])
        .copyMemory(from: source)
    }
    return true
  }
  public func word(at offset: UInt32) -> UInt32? {
    guard contains(offset: offset, count: 4) else { return nil }
    return UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: Int(offset), as: UInt32.self))
  }
  @discardableResult
  public func setWord(_ value: UInt32, at offset: UInt32) -> Bool {
    guard contains(offset: offset, count: 4) else { return false }
    bytes.storeBytes(of: value.littleEndian, toByteOffset: Int(offset), as: UInt32.self)
    return true
  }
}
