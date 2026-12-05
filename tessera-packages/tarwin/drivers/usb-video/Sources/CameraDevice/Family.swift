// The `Camera` family (DeviceKit.md sections 12.5 and 18.4): a camera that
// delivers finished frames, as a USB video class camera does, whose sensor
// and image processor are inside the device. The camera service is the
// family's only client; applications reach cameras through it. Frames
// travel a buffer the driver and the service share (`Buffer.swift`);
// requests and their replies travel the endpoint's stream (`Wire.swift`).

import TarwinDeviceKit

/// How the bytes of a frame are laid out.
public enum CameraPixelFormat: UInt8, Sendable {
  /// Packed 4:2:2, two bytes a pixel: Y0 U Y1 V.
  case yuy2 = 1
  /// 4:2:0 in two planes, twelve bits a pixel: Y, then interleaved U and V.
  case nv12 = 2
  /// One JPEG image a frame.
  case mjpeg = 3
  /// One compressed video frame a frame, of the frame-based formats: the
  /// bitstream of one picture, length varying frame to frame.
  case h264 = 4
  case hevc = 5
  case vp8 = 6
  case vp9 = 7
  /// Packed 4:2:2, two bytes a pixel: U0 Y0 V0 Y1.
  case uyvy = 8
  /// Planar 4:2:0, twelve bits a pixel: Y, then the U plane, then V.
  case i420 = 9
  /// Planar 4:2:0, twelve bits a pixel: Y, then the V plane, then U.
  case yv12 = 10
  /// One byte of luma a pixel.
  case monochrome8 = 11

  /// Bytes in a frame of this size; nil for a format whose frames vary.
  public func frameBytes(width: UInt16, height: UInt16) -> Int? {
    switch self {
    case .yuy2, .uyvy: return Int(width) * Int(height) * 2
    case .nv12, .i420, .yv12: return Int(width) * Int(height) * 3 / 2
    case .monochrome8: return Int(width) * Int(height)
    case .mjpeg, .h264, .hevc, .vp8, .vp9: return nil
    }
  }
}

/// The times between frames a mode has, in units of 100 ns.
public enum CameraFrameIntervals: Equatable, Sendable {
  /// These and no other, shortest first.
  case discrete([UInt32])
  /// Every `minimum + n * step` up to `maximum`.
  case stepped(minimum: UInt32, maximum: UInt32, step: UInt32)

  public func contains(_ interval: UInt32) -> Bool {
    switch self {
    case .discrete(let list): return list.contains(interval)
    case .stepped(let minimum, let maximum, let step):
      guard interval >= minimum, interval <= maximum else { return false }
      return step == 0 ? interval == minimum : (interval - minimum) % step == 0
    }
  }
}

/// One shape of stream a camera gives.
public struct CameraModeDescription: Equatable, Sendable {
  public var pixel: CameraPixelFormat
  public var width: UInt16
  public var height: UInt16
  public var intervals: CameraFrameIntervals
  public init(
    pixel: CameraPixelFormat, width: UInt16, height: UInt16, intervals: CameraFrameIntervals
  ) {
    self.pixel = pixel
    self.width = width
    self.height = height
    self.intervals = intervals
  }
}

/// What the camera service may read or set on a camera. Values are in the
/// device's own units unless said otherwise.
public enum CameraControl: UInt8, Sendable, CaseIterable {
  case brightness = 1, contrast, hue, saturation, sharpness, gamma, gain
  case backlightCompensation
  /// 0 off, 1 for 50 Hz mains, 2 for 60 Hz, 3 automatic.
  case powerLineFrequency
  /// In kelvin.
  case whiteBalanceTemperature
  /// One when the camera sets the white balance itself.
  case whiteBalanceAutomatic
  /// One when the camera sets its exposure itself.
  case exposureAutomatic
  /// In units of 100 microseconds.
  case exposureTime
  case focus
  /// One when the camera focuses itself.
  case focusAutomatic
  case zoom
  /// One while the camera's shutter is closed. Never set by the host.
  case privacyShutter
  /// 0 interlaced, 1 progressive.
  case scanningMode
  /// The aperture, in the device's units.
  case iris
  /// Rotation around the lens's axis; negative the other way.
  case roll
  /// One when the camera sets the hue itself.
  case hueAutomatic
  /// The digital magnification the image processor applies, in the
  /// device's units.
  case digitalMultiplier
  /// Horizontal aim in arc seconds; positive is clockwise seen from above.
  case pan
  /// Vertical aim in arc seconds; positive is up.
  case tilt
}

public struct CameraControlDescription: Equatable, Sendable {
  public var control: CameraControl
  public var minimum: Int32
  public var maximum: Int32
  /// The distance between settings; zero when the device does not say.
  public var step: UInt32
  public var initial: Int32
  /// False for what the camera only reports.
  public var settable: Bool
  public init(
    control: CameraControl, minimum: Int32, maximum: Int32, step: UInt32, initial: Int32,
    settable: Bool
  ) {
    self.control = control
    self.minimum = minimum
    self.maximum = maximum
    self.step = step
    self.initial = initial
    self.settable = settable
  }
}

/// What a camera is, fixed from the moment it is registered.
public struct CameraDescription: Equatable, Sendable {
  public var modes: [CameraModeDescription]
  public var controls: [CameraControlDescription]
  /// Whether the camera has a button whose presses it reports.
  public var hasButton: Bool
  /// Whether the camera takes still images on request: one frame of the
  /// running stream, captured because the client asked (`captureStill`).
  public var hasStillCapture: Bool
  public init(
    modes: [CameraModeDescription], controls: [CameraControlDescription], hasButton: Bool,
    hasStillCapture: Bool = false
  ) {
    self.modes = modes
    self.controls = controls
    self.hasButton = hasButton
    self.hasStillCapture = hasStillCapture
  }
}

/// The stream a client asks for.
public struct CameraStreamFormat: Equatable, Sendable {
  public var pixel: CameraPixelFormat
  public var width: UInt16
  public var height: UInt16
  /// Time between frames, in units of 100 ns.
  public var interval: UInt32
  public init(pixel: CameraPixelFormat, width: UInt16, height: UInt16, interval: UInt32) {
    self.pixel = pixel
    self.width = width
    self.height = height
    self.interval = interval
  }
}

public enum CameraStreamState: UInt32, Sendable {
  /// No format is set.
  case closed = 0
  /// A format is set and no frames move.
  case stopped = 1
  case running = 2
}

/// Counts since the camera was registered.
public struct CameraCounters: Equatable, Sendable {
  /// Whole frames put in the buffer.
  public var frames: UInt64 = 0
  /// Frames that came incomplete, too long, marked bad by the device or
  /// not shaped as their format says, and were not delivered.
  public var framesDropped: UInt64 = 0
  /// Pieces of the stream the bus lost or the device shaped wrongly.
  public var payloadErrors: UInt64 = 0
  /// Records from the client that were no request.
  public var recordsRefused: UInt64 = 0
  public init() {}
}

/// The camera as it stands.
public struct CameraState: Equatable, Sendable {
  public var stream: CameraStreamState
  /// The format in effect; nil while closed.
  public var format: CameraStreamFormat?
  /// Where each control stands, for the controls the description lists.
  public var controls: [CameraControl: Int32]
  public var counters: CameraCounters
  public init(
    stream: CameraStreamState, format: CameraStreamFormat?, controls: [CameraControl: Int32],
    counters: CameraCounters
  ) {
    self.stream = stream
    self.format = format
    self.controls = controls
    self.counters = counters
  }
}

/// One registered camera as the camera service holds it.
public protocol CameraEndpoint: Sendable {
  var description: CameraDescription { get }
  func state() -> Result<CameraState, DriverError>
  /// The client put requests on the stream, or took events from it, and
  /// the driver had declared itself idle there.
  func streamWaiting() -> Result<Void, DriverError>
}

public enum CameraFamily: DeviceKitFamilyType {
  public static let familyName = "Camera"
  public typealias Implementation = any CameraEndpoint
  public typealias Client = any CameraEndpoint
}
