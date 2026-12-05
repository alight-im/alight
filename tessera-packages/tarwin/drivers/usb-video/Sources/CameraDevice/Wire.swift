// The `Camera` family's stream (DeviceKit.md section 12.5): requests and
// their replies travel one A.4 ring pair of 64-byte records between the
// camera service and the camera's driver. Frames do not; they are in the
// camera's buffer (`Buffer.swift`).
//
// Request record (client to driver), 32-bit little-endian words:
//   0     kind
//   1     tag, returned in the reply
//   configure: 2 pixel format, 3 width | height << 16,
//              4 time between frames in units of 100 ns
//   control:   2 the control, 3 its value, a signed 32-bit number
//   configure, start, stop, close and captureStill carry nothing more.
//
// Event record (driver to client):
//   0     kind | status << 8
//   1     tag (replies)
//   2     reply to configure: the time between frames in effect
//         reply to control: the value in effect
//         stopped: the reason
//         control: the control            button: one when pressed
//   3     control: its value
//   2-3   still: the still frame's number in the buffer when the capture
//         succeeded, zero when it did not
//
import TarwinIPC

private enum Kind: UInt32 {
  case configure = 1, start, stop, close, control, captureStill
  case reply = 16, stopped, controlChanged, button, still
}

private func restIsZero(_ record: borrowing RingRecord, from: Int) -> Bool {
  for index in from..<16 where record.words[index] != 0 { return false }
  return true
}

/// What the camera service puts on the stream. Each is answered by one
/// reply with its tag.
public enum CameraRequest: Equatable, Sendable {
  /// Sets the stream's format. Only while the stream does not run.
  case configure(CameraStreamFormat, tag: UInt32)
  /// Frames begin to arrive, numbered from one.
  case start(tag: UInt32)
  case stop(tag: UInt32)
  /// Stops the stream and forgets its format.
  case close(tag: UInt32)
  /// A value outside the control's range is taken to its nearest end.
  case setControl(CameraControl, Int32, tag: UInt32)
  /// One still image, taken while the stream runs and delivered in the
  /// buffer as a frame of it. Answered by a `still` event, not a `reply`.
  case captureStill(tag: UInt32)

  public var tag: UInt32 {
    switch self {
    case .configure(_, let tag), .start(let tag), .stop(let tag), .close(let tag),
      .setControl(_, _, let tag), .captureStill(let tag):
      return tag
    }
  }

  public func record() -> RingRecord {
    var record = RingRecord()
    record.words[1] = tag
    switch self {
    case .configure(let format, _):
      record.words[0] = Kind.configure.rawValue
      record.words[2] = UInt32(format.pixel.rawValue)
      record.words[3] = UInt32(format.width) | UInt32(format.height) << 16
      record.words[4] = format.interval
    case .start: record.words[0] = Kind.start.rawValue
    case .stop: record.words[0] = Kind.stop.rawValue
    case .close: record.words[0] = Kind.close.rawValue
    case .setControl(let control, let value, _):
      record.words[0] = Kind.control.rawValue
      record.words[2] = UInt32(control.rawValue)
      record.words[3] = UInt32(bitPattern: value)
    case .captureStill: record.words[0] = Kind.captureStill.rawValue
    }
    return record
  }

  /// Nil for a record that is none of the requests exactly. A mode no
  /// camera has is still a request; the driver answers it `unsupported`.
  public init?(record: borrowing RingRecord) {
    guard let kind = Kind(rawValue: record.words[0]) else { return nil }
    let tag = record.words[1]
    switch kind {
    case .configure:
      guard record.words[2] <= 0xff,
        let pixel = CameraPixelFormat(rawValue: UInt8(record.words[2])), restIsZero(record, from: 5)
      else { return nil }
      self = .configure(
        CameraStreamFormat(
          pixel: pixel, width: UInt16(record.words[3] & 0xffff),
          height: UInt16(record.words[3] >> 16), interval: record.words[4]), tag: tag)
    case .start:
      guard restIsZero(record, from: 2) else { return nil }
      self = .start(tag: tag)
    case .stop:
      guard restIsZero(record, from: 2) else { return nil }
      self = .stop(tag: tag)
    case .close:
      guard restIsZero(record, from: 2) else { return nil }
      self = .close(tag: tag)
    case .control:
      guard record.words[2] <= 0xff,
        let control = CameraControl(rawValue: UInt8(record.words[2])), restIsZero(record, from: 4)
      else { return nil }
      self = .setControl(control, Int32(bitPattern: record.words[3]), tag: tag)
    case .captureStill:
      guard restIsZero(record, from: 2) else { return nil }
      self = .captureStill(tag: tag)
    case .reply, .stopped, .controlChanged, .button, .still: return nil
    }
  }
}

/// How a request ended.
public enum CameraStatus: UInt8, Sendable {
  case done = 0
  /// The camera does not have what was asked for.
  case unsupported = 1
  /// The request names something the camera cannot be, or comes in a
  /// state that has no place for it.
  case invalid = 2
  /// The device did not carry the request out.
  case failed = 3
}

/// Why a stream stopped without being asked to.
public enum CameraStopReason: UInt32, Sendable {
  /// The device stopped giving frames.
  case deviceFailed = 1
  case deviceRemoved = 2
}

/// What the driver puts on the stream.
public enum CameraEvent: Equatable, Sendable {
  /// `value` is the time between frames in effect after a configure, the
  /// control's value after a control request, else zero.
  case reply(tag: UInt32, CameraStatus, value: Int32)
  case stopped(CameraStopReason)
  /// The camera itself changed a control: an automatic mode moved it, or
  /// the person closed the shutter.
  case control(CameraControl, Int32)
  /// The camera's button went down or came up.
  case button(Bool)
  /// The answer to a capture: `frame` is the still's number in the
  /// buffer, zero when the capture did not succeed.
  case still(tag: UInt32, CameraStatus, frame: UInt64)

  public func record() -> RingRecord {
    var record = RingRecord()
    switch self {
    case .reply(let tag, let status, let value):
      record.words[0] = Kind.reply.rawValue | UInt32(status.rawValue) << 8
      record.words[1] = tag
      record.words[2] = UInt32(bitPattern: value)
    case .stopped(let reason):
      record.words[0] = Kind.stopped.rawValue
      record.words[2] = reason.rawValue
    case .control(let control, let value):
      record.words[0] = Kind.controlChanged.rawValue
      record.words[2] = UInt32(control.rawValue)
      record.words[3] = UInt32(bitPattern: value)
    case .button(let pressed):
      record.words[0] = Kind.button.rawValue
      record.words[2] = pressed ? 1 : 0
    case .still(let tag, let status, let frame):
      record.words[0] = Kind.still.rawValue | UInt32(status.rawValue) << 8
      record.words[1] = tag
      record.words[2] = UInt32(truncatingIfNeeded: frame)
      record.words[3] = UInt32(truncatingIfNeeded: frame >> 32)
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
      guard let status = CameraStatus(rawValue: status), restIsZero(record, from: 3) else {
        return nil
      }
      self = .reply(tag: record.words[1], status, value: Int32(bitPattern: record.words[2]))
    case .stopped:
      guard status == 0, record.words[1] == 0,
        let reason = CameraStopReason(rawValue: record.words[2]), restIsZero(record, from: 3)
      else { return nil }
      self = .stopped(reason)
    case .controlChanged:
      guard status == 0, record.words[1] == 0, record.words[2] <= 0xff,
        let control = CameraControl(rawValue: UInt8(record.words[2])), restIsZero(record, from: 4)
      else { return nil }
      self = .control(control, Int32(bitPattern: record.words[3]))
    case .button:
      guard status == 0, record.words[1] == 0, record.words[2] <= 1, restIsZero(record, from: 3)
      else { return nil }
      self = .button(record.words[2] == 1)
    case .still:
      guard let status = CameraStatus(rawValue: status), restIsZero(record, from: 4) else {
        return nil
      }
      self = .still(
        tag: record.words[1], status,
        frame: UInt64(record.words[2]) | UInt64(record.words[3]) << 32)
    case .configure, .start, .stop, .close, .control, .captureStill: return nil
    }
  }
}
