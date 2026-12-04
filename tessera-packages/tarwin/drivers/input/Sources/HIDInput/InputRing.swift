import TarwinIPC

// The `Input` family's ring records (DeviceKit.md section 13.2): reports are
// delivered to the input service unchanged, each stamped with the time the
// hardware or the interrupt handler observed it.
//
// A report rarely fits one fixed-size ring record together with its header on
// a 64-byte ring, and a digitizer report may not on a 128-byte one, so a
// report is a run of fragments. Layout of a record, little-endian words:
//
//   word 0-1  timestamp, nanoseconds on the monotonic clock
//   word 2    sequence number of the report on this device
//   word 3    bits 0-15 report length in bytes, 16-23 report kind,
//             24 first fragment, 25 last fragment, 26 reports were dropped
//             before this one
//   word 4    bits 0-15 byte offset of this fragment in the report,
//             16-31 device index on this ring
//   word 5... report bytes
//
// The consumer is the input service, a different trust domain: the
// reassembler below validates every field and never trusts the peer.

public enum InputRingFormat {
  public static let headerWords = 5
  static let first: UInt32 = 1 << 24
  static let last: UInt32 = 1 << 25
  static let dropped: UInt32 = 1 << 26

  /// Report bytes one record of `stride` bytes carries.
  public static func payloadBytes(stride: Int) -> Int { stride - headerWords * 4 }
  /// Records a report of `length` bytes occupies.
  public static func records(forReportBytes length: Int, stride: Int) -> Int {
    max(1, (length + payloadBytes(stride: stride) - 1) / payloadBytes(stride: stride))
  }
}

public enum InputDelivery: Equatable, Sendable {
  /// Every fragment is on the ring; `notifyPeer` asks the caller to signal
  /// the consumer's event.
  case delivered(notifyPeer: Bool)
  /// The ring had no room for the whole report. Nothing was written; the
  /// next delivered report carries the dropped mark.
  case dropped
  /// The consumer corrupted the ring; the stream is dead.
  case failed
}

/// The producer side of one device's stream on an Input ring.
///
/// Input is real-time data: when the service is not keeping up, the newest
/// report is dropped whole and the loss is marked on the next one, rather
/// than blocking the interrupt path. A report whose later fragments found no
/// room is abandoned; the reader discards the unfinished run.
public struct InputReportWriter: ~Copyable {
  private var ring: RingEndpoint
  private let stride: Int
  private let capacity: UInt32
  private let device: UInt16
  private var sequence: UInt32 = 0
  private var lost = false
  private var failed = false

  /// `ring` must be the producer endpoint of the request direction of a ring
  /// with `count` records of `stride` bytes.
  public init(ring: consuming RingEndpoint, count: UInt32, stride: Int, device: UInt16) {
    self.ring = ring
    self.stride = stride
    self.capacity = count
    self.device = device
  }

  public mutating func deliver(
    _ report: borrowing [UInt8], kind: HIDReportKind, timestampNanoseconds: UInt64
  ) -> InputDelivery {
    if failed { return .failed }
    let payload = InputRingFormat.payloadBytes(stride: stride)
    let needed = InputRingFormat.records(forReportBytes: report.count, stride: stride)
    guard report.count <= Int(UInt16.max), needed <= Int(capacity) else {
      lost = true
      return .dropped
    }
    var notify = false
    var offset = 0
    var written = 0
    repeat {
      var record = RingRecord()
      record.words[0] = UInt32(truncatingIfNeeded: timestampNanoseconds)
      record.words[1] = UInt32(truncatingIfNeeded: timestampNanoseconds >> 32)
      record.words[2] = sequence
      var flags = UInt32(report.count) | UInt32(kind.rawValue) << 16
      if offset == 0 { flags |= InputRingFormat.first }
      if offset + payload >= report.count { flags |= InputRingFormat.last }
      if lost { flags |= InputRingFormat.dropped }
      record.words[3] = flags
      record.words[4] = UInt32(offset) | UInt32(device) << 16
      let end = min(report.count, offset + payload)
      for index in offset..<end {
        let position = index - offset
        record.words[InputRingFormat.headerWords + position / 4] |=
          UInt32(report[index]) << UInt32(8 * (position % 4))
      }
      switch ring.push(record) {
      case .transferred(let notifyPeer):
        notify = notify || notifyPeer
        written += 1
      case .wait:
        if written == 0 {
          lost = true
          return .dropped
        }
        // Part of a report is on the ring and the rest does not fit. The
        // consumer discards a run that a new first fragment interrupts, so
        // the report is lost whole.
        lost = true
        sequence &+= 1
        return .dropped
      case .invalidPeer, .wrongSide:
        failed = true
        return .failed
      default:
        // Rings have no terminal state (A.4); treat any future terminal
        // step as fatal to this stream rather than inventing a recovery.
        failed = true
        return .failed
      }
      offset = end
    } while offset < report.count
    lost = false
    sequence &+= 1
    return .delivered(notifyPeer: notify)
  }
}

/// One whole report taken off an Input ring.
public struct InputEvent: Equatable, Sendable {
  public let device: UInt16
  public let kind: HIDReportKind
  public let sequence: UInt32
  public let timestampNanoseconds: UInt64
  public let report: [UInt8]
  /// At least one report of this device was dropped before this one.
  public let followsLoss: Bool
}

/// The consumer side: reassembles fragments into reports. Records come from
/// the driver's process, so every field is checked and a run that does not
/// add up is discarded, never completed with guessed bytes.
public struct InputReportReader: Sendable {
  private struct Partial {
    var sequence: UInt32
    var timestamp: UInt64
    var kind: HIDReportKind
    var length: Int
    var bytes: [UInt8]
    var followsLoss: Bool
    var marked: Bool
  }
  private var partial: [UInt16: Partial] = [:]
  private let stride: Int
  /// Devices that may have a report in flight at once; fragments of further
  /// devices are discarded so a hostile producer cannot grow this state.
  private let deviceLimit: Int

  public init(stride: Int, deviceLimit: Int = 256) {
    self.stride = stride
    self.deviceLimit = deviceLimit
  }

  /// Feeds one record; returns a report when the record completes one.
  public mutating func accept(_ record: borrowing RingRecord) -> InputEvent? {
    let flags = record.words[3]
    let length = Int(flags & 0xffff)
    let offset = Int(record.words[4] & 0xffff)
    let device = UInt16(record.words[4] >> 16)
    let payload = InputRingFormat.payloadBytes(stride: stride)
    guard let kind = HIDReportKind(rawValue: UInt8(truncatingIfNeeded: flags >> 16)),
      flags >> 27 == 0, offset <= length
    else {
      partial[device] = nil
      return nil
    }
    let isFirst = flags & InputRingFormat.first != 0
    let isLast = flags & InputRingFormat.last != 0
    let timestamp = UInt64(record.words[0]) | UInt64(record.words[1]) << 32
    var current: Partial
    if isFirst {
      guard offset == 0, partial[device] != nil || partial.count < deviceLimit else {
        partial[device] = nil
        return nil
      }
      current = Partial(
        sequence: record.words[2], timestamp: timestamp, kind: kind, length: length, bytes: [],
        followsLoss: flags & InputRingFormat.dropped != 0 || partial[device] != nil,
        marked: flags & InputRingFormat.dropped != 0)
      current.bytes.reserveCapacity(length)
    } else {
      guard let open = partial[device], open.sequence == record.words[2], open.kind == kind,
        open.length == length, open.timestamp == timestamp, open.bytes.count == offset,
        open.marked == (flags & InputRingFormat.dropped != 0)
      else {
        partial[device] = nil
        return nil
      }
      current = open
    }
    let take = min(payload, length - offset)
    guard isLast == (offset + take == length) else {
      partial[device] = nil
      return nil
    }
    for position in 0..<take {
      let word = record.words[InputRingFormat.headerWords + position / 4]
      current.bytes.append(UInt8(truncatingIfNeeded: word >> UInt32(8 * (position % 4))))
    }
    guard isLast else {
      partial[device] = current
      return nil
    }
    partial[device] = nil
    return InputEvent(
      device: device, kind: current.kind, sequence: current.sequence,
      timestampNanoseconds: current.timestamp, report: current.bytes,
      followsLoss: current.followsLoss)
  }
}
