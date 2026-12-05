// The `Audio` family (DeviceKit.md section 13.1): endpoints for playback
// and capture with the formats, sample rates and channel layouts they
// take, and the volume and mute controls the hardware has. The audio
// service is the family's only client. Samples travel a buffer the driver
// and the service share (`Buffer.swift`); requests and their replies travel
// the endpoint's stream (`Wire.swift`).

import TarwinDeviceKit

public enum AudioDirection: UInt8, Sendable {
  /// From the audio service to the device.
  case playback = 0
  /// From the device to the audio service.
  case capture = 1
}

/// How one sample is stored: linear PCM, little-endian, a signed or
/// unsigned integer left-justified in its bytes, or an IEEE float.
public enum AudioSampleFormat: UInt8, Sendable {
  case signed16 = 1
  /// Three bytes a sample.
  case signed24 = 2
  case signed32 = 3
  case float32 = 4
  case signed8 = 5
  /// The unsigned 8-bit PCM of the class's PCM8 format.
  case unsigned8 = 6

  public var bytes: Int {
    switch self {
    case .signed8, .unsigned8: return 1
    case .signed16: return 2
    case .signed24: return 3
    case .signed32, .float32: return 4
    }
  }
}

/// Where the channels of a frame are, in frame order from the lowest bit.
public struct AudioChannelLayout: OptionSet, Hashable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let frontLeft = AudioChannelLayout(rawValue: 1 << 0)
  public static let frontRight = AudioChannelLayout(rawValue: 1 << 1)
  public static let frontCenter = AudioChannelLayout(rawValue: 1 << 2)
  public static let lowFrequency = AudioChannelLayout(rawValue: 1 << 3)
  public static let backLeft = AudioChannelLayout(rawValue: 1 << 4)
  public static let backRight = AudioChannelLayout(rawValue: 1 << 5)
  public static let frontLeftOfCenter = AudioChannelLayout(rawValue: 1 << 6)
  public static let frontRightOfCenter = AudioChannelLayout(rawValue: 1 << 7)
  public static let backCenter = AudioChannelLayout(rawValue: 1 << 8)
  public static let sideLeft = AudioChannelLayout(rawValue: 1 << 9)
  public static let sideRight = AudioChannelLayout(rawValue: 1 << 10)
  public static let topCenter = AudioChannelLayout(rawValue: 1 << 11)
  public static let stereo: AudioChannelLayout = [.frontLeft, .frontRight]
}

/// Sample rates in frames a second, both ends included; one rate when
/// they are equal.
public struct AudioRateRange: Equatable, Sendable {
  public var minimum: UInt32
  public var maximum: UInt32
  public init(_ minimum: UInt32, _ maximum: UInt32) {
    self.minimum = minimum
    self.maximum = maximum
  }
  public func contains(_ rate: UInt32) -> Bool { rate >= minimum && rate <= maximum }
}

/// One shape of stream an endpoint takes.
public struct AudioFormatDescription: Equatable, Sendable {
  public var sample: AudioSampleFormat
  /// How many bits of a sample the hardware resolves.
  public var validBits: UInt8
  public var channels: UInt8
  /// Empty when the device does not say where its channels are.
  public var layout: AudioChannelLayout
  public var rates: [AudioRateRange]
  public init(
    sample: AudioSampleFormat, validBits: UInt8, channels: UInt8, layout: AudioChannelLayout,
    rates: [AudioRateRange]
  ) {
    self.sample = sample
    self.validBits = validBits
    self.channels = channels
    self.layout = layout
    self.rates = rates
  }
  public var frameBytes: Int { sample.bytes * Int(channels) }
}

/// What the endpoint is to the person using it.
public enum AudioEndpointKind: UInt8, Sendable {
  case other = 0
  case speaker, headphones, headset, microphone, line, digital, handset
}

/// A volume control's reach, in 1/256 dB.
public struct AudioVolumeRange: Equatable, Sendable {
  public var minimum: Int16
  public var maximum: Int16
  /// The distance between settings; zero when the device does not say.
  public var step: UInt16
  public init(minimum: Int16, maximum: Int16, step: UInt16) {
    self.minimum = minimum
    self.maximum = maximum
    self.step = step
  }
}

/// What an endpoint is, fixed from the moment it is registered.
public struct AudioEndpointDescription: Equatable, Sendable {
  public var direction: AudioDirection
  public var kind: AudioEndpointKind
  public var formats: [AudioFormatDescription]
  /// Nil when the hardware has no volume control.
  public var volume: AudioVolumeRange?
  public var hasMute: Bool
  /// Whether the hardware tells when something is plugged in. An endpoint
  /// that does not is connected for as long as it is registered.
  public var reportsConnection: Bool
  public init(
    direction: AudioDirection, kind: AudioEndpointKind, formats: [AudioFormatDescription],
    volume: AudioVolumeRange?, hasMute: Bool, reportsConnection: Bool
  ) {
    self.reportsConnection = reportsConnection
    self.direction = direction
    self.kind = kind
    self.formats = formats
    self.volume = volume
    self.hasMute = hasMute
  }
}

/// The stream a client asks for.
public struct AudioStreamFormat: Equatable, Sendable {
  public var sample: AudioSampleFormat
  public var channels: UInt8
  public var rate: UInt32
  public init(sample: AudioSampleFormat, channels: UInt8, rate: UInt32) {
    self.sample = sample
    self.channels = channels
    self.rate = rate
  }
  public var frameBytes: Int { sample.bytes * Int(channels) }
}

public enum AudioStreamState: UInt32, Sendable {
  /// No format is set.
  case closed = 0
  /// A format is set and no samples move.
  case stopped = 1
  case running = 2
}

/// Counts since the endpoint was registered.
public struct AudioEndpointCounters: Equatable, Sendable {
  /// Frames that moved between the buffer and the device.
  public var frames: UInt64 = 0
  /// Playback: frames of silence sent because the client had written
  /// nothing to send.
  public var silentFrames: UInt64 = 0
  /// Service intervals in which the bus moved nothing, or moved it wrongly.
  public var packetErrors: UInt64 = 0
  /// Records from the client that were no request.
  public var recordsRefused: UInt64 = 0
  public init() {}
}

/// The endpoint as it stands.
public struct AudioEndpointState: Equatable, Sendable {
  public var stream: AudioStreamState
  /// The format in effect; nil while closed.
  public var format: AudioStreamFormat?
  /// In 1/256 dB; nil without a volume control.
  public var volume: Int16?
  public var muted: Bool
  public var connected: Bool
  public var counters: AudioEndpointCounters
  public init(
    stream: AudioStreamState, format: AudioStreamFormat?, volume: Int16?, muted: Bool,
    connected: Bool, counters: AudioEndpointCounters
  ) {
    self.connected = connected
    self.stream = stream
    self.format = format
    self.volume = volume
    self.muted = muted
    self.counters = counters
  }
}

/// One registered endpoint as the audio service holds it.
public protocol AudioEndpoint: Sendable {
  var description: AudioEndpointDescription { get }
  func state() -> Result<AudioEndpointState, DriverError>
  /// The client put requests on the stream, or took events from it, and
  /// the driver had declared itself idle there.
  func streamWaiting() -> Result<Void, DriverError>
}

public enum AudioFamily: DeviceKitFamilyType {
  public static let familyName = "Audio"
  public typealias Implementation = any AudioEndpoint
  public typealias Client = any AudioEndpoint
}
