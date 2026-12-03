// The `Audio` family's stream (DeviceKit.md section 13.1): requests and
// their replies travel one A.4 ring pair of 64-byte records between the
// audio service and the endpoint's driver. Samples do not; they are in the
// endpoint's buffer (`Buffer.swift`).
//
// Request record (client to driver), 32-bit little-endian words:
//   0     kind
//   1     tag, returned in the reply
//   configure: 2 sample format | channels << 8, 3 frames a second,
//              4 frames in a period
//   volume:    2 the volume, a signed 16-bit number of 1/256 dB
//   mute:      2 one when muted
//
// Event record (driver to client):
//   0     kind | status << 8
//   1     tag (replies)
//   2     reply to volume: the volume now in effect
//         stopped: the reason
//         controls: the volume | muted << 16
//         connection: one when something is plugged in

import TarwinIPC

private enum Kind: UInt32 {
  case configure = 1, start, stop, close, volume, mute
  case reply = 16, stopped, controls, connection
}

private func restIsZero(_ record: borrowing RingRecord, from: Int) -> Bool {
  for index in from..<16 where record.words[index] != 0 { return false }
  return true
}

/// What the audio service puts on the stream. Each is answered by one
/// reply with its tag.
public enum AudioRequest: Equatable, Sendable {
  /// Sets the stream's format and how often the driver reports its
  /// position: at least once every `periodFrames` frames. Only while the
  /// stream does not run.
  case configure(AudioStreamFormat, periodFrames: UInt32, tag: UInt32)
  /// Samples begin to move, from position zero.
  case start(tag: UInt32)
  case stop(tag: UInt32)
  /// Stops the stream and forgets its format.
  case close(tag: UInt32)
  /// In 1/256 dB. A value outside the control's range is taken to its
  /// nearest end.
  case setVolume(Int16, tag: UInt32)
  case setMute(Bool, tag: UInt32)

  public var tag: UInt32 {
    switch self {
    case .configure(_, _, let tag), .start(let tag), .stop(let tag), .close(let tag),
      .setVolume(_, let tag), .setMute(_, let tag):
      return tag
    }
  }

  public func record() -> RingRecord {
    var record = RingRecord()
    record.words[1] = tag
    switch self {
    case .configure(let format, let period, _):
      record.words[0] = Kind.configure.rawValue
      record.words[2] = UInt32(format.sample.rawValue) | UInt32(format.channels) << 8
      record.words[3] = format.rate
      record.words[4] = period
    case .start: record.words[0] = Kind.start.rawValue
    case .stop: record.words[0] = Kind.stop.rawValue
    case .close: record.words[0] = Kind.close.rawValue
    case .setVolume(let volume, _):
      record.words[0] = Kind.volume.rawValue
      record.words[2] = UInt32(UInt16(bitPattern: volume))
    case .setMute(let muted, _):
      record.words[0] = Kind.mute.rawValue
      record.words[2] = muted ? 1 : 0
    }
    return record
  }

  /// Nil for a record that is none of the requests exactly. A format no
  /// endpoint has is still a request; the driver answers it `invalid`.
  public init?(record: borrowing RingRecord) {
    guard let kind = Kind(rawValue: record.words[0]) else { return nil }
    let tag = record.words[1]
    switch kind {
    case .configure:
      guard record.words[2] >> 16 == 0,
        let sample = AudioSampleFormat(rawValue: UInt8(record.words[2] & 0xff)),
        restIsZero(record, from: 5)
      else { return nil }
      self = .configure(
        AudioStreamFormat(
          sample: sample, channels: UInt8(record.words[2] >> 8), rate: record.words[3]),
        periodFrames: record.words[4], tag: tag)
    case .start:
      guard restIsZero(record, from: 2) else { return nil }
      self = .start(tag: tag)
    case .stop:
      guard restIsZero(record, from: 2) else { return nil }
      self = .stop(tag: tag)
    case .close:
      guard restIsZero(record, from: 2) else { return nil }
      self = .close(tag: tag)
    case .volume:
      guard record.words[2] <= 0xffff, restIsZero(record, from: 3) else { return nil }
      self = .setVolume(Int16(bitPattern: UInt16(record.words[2])), tag: tag)
    case .mute:
      guard record.words[2] <= 1, restIsZero(record, from: 3) else { return nil }
      self = .setMute(record.words[2] == 1, tag: tag)
    case .reply, .stopped, .controls, .connection: return nil
    }
  }
}

/// How a request ended.
public enum AudioStatus: UInt8, Sendable {
  case done = 0
  /// The endpoint does not have what was asked for.
  case unsupported = 1
  /// The request names something the endpoint cannot be, or comes in a
  /// state that has no place for it.
  case invalid = 2
  /// The device did not carry the request out.
  case failed = 3
  /// What was asked for is in use: another stream holds the clock at a
  /// different rate.
  case busy = 4
}

/// Why a stream stopped without being asked to.
public enum AudioStopReason: UInt32, Sendable {
  /// The device stopped taking or giving samples.
  case deviceFailed = 1
  case deviceRemoved = 2
}

/// What the driver puts on the stream.
public enum AudioEvent: Equatable, Sendable {
  /// `value` is the volume in effect after a volume request, else zero.
  case reply(tag: UInt32, AudioStatus, value: Int16)
  case stopped(AudioStopReason)
  /// The hardware's own controls moved the volume or the mute; the volume
  /// is zero for an endpoint without one.
  case controls(volume: Int16, muted: Bool)
  /// Something was plugged into the endpoint's jack, or taken out.
  case connection(Bool)

  public func record() -> RingRecord {
    var record = RingRecord()
    switch self {
    case .reply(let tag, let status, let value):
      record.words[0] = Kind.reply.rawValue | UInt32(status.rawValue) << 8
      record.words[1] = tag
      record.words[2] = UInt32(UInt16(bitPattern: value))
    case .stopped(let reason):
      record.words[0] = Kind.stopped.rawValue
      record.words[2] = reason.rawValue
    case .controls(let volume, let muted):
      record.words[0] = Kind.controls.rawValue
      record.words[2] = UInt32(UInt16(bitPattern: volume)) | (muted ? 1 << 16 : 0)
    case .connection(let connected):
      record.words[0] = Kind.connection.rawValue
      record.words[2] = connected ? 1 : 0
    }
    return record
  }

  public init?(record: borrowing RingRecord) {
    guard record.words[0] >> 16 == 0, let kind = Kind(rawValue: record.words[0] & 0xff) else {
      return nil
    }
    let status = UInt8(record.words[0] >> 8)
    switch kind {
    case .reply:
      guard let status = AudioStatus(rawValue: status), record.words[2] <= 0xffff,
        restIsZero(record, from: 3)
      else { return nil }
      self = .reply(
        tag: record.words[1], status, value: Int16(bitPattern: UInt16(record.words[2])))
    case .stopped:
      guard status == 0, record.words[1] == 0, let reason = AudioStopReason(rawValue: record.words[2]),
        restIsZero(record, from: 3)
      else { return nil }
      self = .stopped(reason)
    case .controls:
      guard status == 0, record.words[1] == 0, record.words[2] >> 17 == 0,
        restIsZero(record, from: 3)
      else { return nil }
      self = .controls(
        volume: Int16(bitPattern: UInt16(record.words[2] & 0xffff)),
        muted: record.words[2] >> 16 == 1)
    case .connection:
      guard status == 0, record.words[1] == 0, record.words[2] <= 1, restIsZero(record, from: 3)
      else { return nil }
      self = .connection(record.words[2] == 1)
    case .configure, .start, .stop, .close, .volume, .mute: return nil
    }
  }
}
