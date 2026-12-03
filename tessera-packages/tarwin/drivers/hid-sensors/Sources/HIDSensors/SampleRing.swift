import TarwinIPC

// The `Sensors` family's ring records (DeviceKit.md section 13.3 item 2):
// the sensor service receives timestamped samples through a ring. One
// sample is one record, eight little-endian words:
//
//   word 0-1  timestamp, nanoseconds on the monotonic clock
//   word 2    sequence number of the sample on this hub's stream; a sample
//             that found no room still takes a number
//   word 3    bits 0-11 hub index on this ring, 12-19 sensor index in the
//             hub, 20-24 sensor kind, 25-27 number of values, 28 samples
//             were dropped before this one, 29-31 zero
//   word 4-7  the values, IEEE 754 single precision, unused ones zero
//
// A sample fits the smallest record a ring has (64 bytes); the words after
// the eighth are zero.
//
// The consumer is the sensor service, a different trust domain: the
// decoder below checks every field.

public enum SensorRingFormat {
  public static let recordWords = 8
  public static let hubLimit = 1 << 12
  static let dropped: UInt32 = 1 << 28
}

public enum SensorDelivery: Equatable, Sendable {
  /// The sample is on the ring; `notifyPeer` asks the caller to signal the
  /// consumer's event.
  case delivered(notifyPeer: Bool)
  /// The ring had no room. The next delivered sample carries the mark.
  case dropped
  /// The consumer corrupted the ring; the stream is dead.
  case failed
}

/// The producer side of one hub's stream on a Sensors ring.
///
/// Samples are real-time data: when the service is not keeping up, the
/// newest sample is dropped and the loss is marked on the next one, rather
/// than blocking the interrupt path.
public struct SensorSampleWriter: ~Copyable {
  private var ring: RingEndpoint
  private let hub: UInt32
  private var sequence: UInt32 = 0
  private var lost = false
  private var failed = false

  /// `ring` must be the producer endpoint of the request direction of a ring.
  public init(ring: consuming RingEndpoint, hub: UInt16) {
    self.ring = ring
    self.hub = UInt32(hub) % UInt32(SensorRingFormat.hubLimit)
  }

  /// `values` holds `kind.format.valueCount` values.
  public mutating func deliver(
    sensor: UInt8, kind: SensorKind, values: InlineArray<4, Float>, timestampNanoseconds: UInt64
  ) -> SensorDelivery {
    if failed { return .failed }
    let count = kind.format.valueCount
    var record = RingRecord()
    record.words[0] = UInt32(truncatingIfNeeded: timestampNanoseconds)
    record.words[1] = UInt32(truncatingIfNeeded: timestampNanoseconds >> 32)
    record.words[2] = sequence
    record.words[3] =
      hub | UInt32(sensor) << 12 | kind.rawValue << 20 | UInt32(count) << 25
      | (lost ? SensorRingFormat.dropped : 0)
    for index in 0..<count { record.words[4 + index] = values[index].bitPattern }
    sequence &+= 1
    switch ring.push(record) {
    case .transferred(let notifyPeer):
      lost = false
      return .delivered(notifyPeer: notifyPeer)
    case .wait:
      lost = true
      return .dropped
    case .exhausted, .invalidPeer, .wrongSide:
      failed = true
      return .failed
    }
  }
}

/// One sample taken off a Sensors ring.
public struct SensorSample: Equatable, Sendable {
  public let hub: UInt16
  public let sensor: UInt8
  public let kind: SensorKind
  public let sequence: UInt32
  public let timestampNanoseconds: UInt64
  public let values: [Float]
  /// At least one sample of this hub was dropped before this one.
  public let followsLoss: Bool

  /// Reads a record written by the driver's process. Nil for anything that
  /// is not a sample: an unknown kind, a value count that is not the
  /// kind's, a value that is not a finite number, a bit that has to be
  /// zero.
  public init?(_ record: borrowing RingRecord) {
    let word = record.words[3]
    guard word >> 29 == 0, let kind = SensorKind(rawValue: word >> 20 & 0x1f),
      Int(word >> 25 & 0x7) == kind.format.valueCount
    else { return nil }
    var values: [Float] = []
    values.reserveCapacity(4)
    for index in 0..<4 {
      let value = Float(bitPattern: record.words[4 + index])
      if index < kind.format.valueCount {
        guard value.isFinite else { return nil }
        values.append(value)
      } else if record.words[4 + index] != 0 {
        return nil
      }
    }
    hub = UInt16(word & 0xfff)
    sensor = UInt8(word >> 12 & 0xff)
    self.kind = kind
    sequence = record.words[2]
    timestampNanoseconds = UInt64(record.words[0]) | UInt64(record.words[1]) << 32
    self.values = values
    followsLoss = word & SensorRingFormat.dropped != 0
  }
}
