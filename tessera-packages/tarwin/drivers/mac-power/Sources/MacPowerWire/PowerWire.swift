import HostedDeviceWire
import TarwinArchHosted

public enum PowerSourceKind: UInt32, Sendable { case battery = 1, mains = 2, ups = 3 }
public struct PowerSourceSample: Equatable, Sendable {
  public let id: UInt32
  public let kind: PowerSourceKind
  public let percent: UInt32
  public let isPresent: Bool
  public let online: Bool
  public let charging: Bool
  public let full: Bool
  public let timeToEmpty: UInt64
  public let timeToFull: UInt64
  /// Instantaneous magnitude of power through this source in milliwatts,
  /// measured from the host's current and voltage; zero when unmeasured.
  public let drawMilliwatts: UInt32
  /// One encoded source record on the wire.
  public static let recordSize = 40
  public init?(id: UInt32, kind: PowerSourceKind, percent: UInt32 = .max, isPresent: Bool = true,
    online: Bool, charging: Bool = false, full: Bool = false, timeToEmpty: UInt64 = 0, timeToFull: UInt64 = 0,
    drawMilliwatts: UInt32 = 0) {
    guard percent <= 100 || percent == .max else { return nil }
    self.id = id; self.kind = kind; self.percent = percent; self.isPresent = isPresent
    self.online = online; self.charging = charging; self.full = full
    self.timeToEmpty = timeToEmpty; self.timeToFull = timeToFull
    self.drawMilliwatts = drawMilliwatts
  }
  public static let mains = PowerSourceSample(id: 0, kind: .mains, online: true)!
  public init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count == Self.recordSize,
      let kind = PowerSourceKind(rawValue: UInt32(Wire.read(bytes,4,4))) else { return nil }
    let flags = Wire.read(bytes,12,4)
    guard flags & ~UInt64(15) == 0, Wire.read(bytes,36,4) == 0 else { return nil }
    self.init(id: UInt32(Wire.read(bytes,0,4)), kind: kind, percent: UInt32(Wire.read(bytes,8,4)),
      isPresent: flags & 1 != 0, online: flags & 2 != 0, charging: flags & 4 != 0,
      full: flags & 8 != 0, timeToEmpty: Wire.read(bytes,16,8), timeToFull: Wire.read(bytes,24,8),
      drawMilliwatts: UInt32(Wire.read(bytes,32,4)))
  }
  public func encode(into bytes: UnsafeMutableRawBufferPointer) {
    precondition(bytes.count >= Self.recordSize)
    Wire.write(UInt64(id), to: bytes, at: 0, width: 4)
    Wire.write(UInt64(kind.rawValue), to: bytes, at: 4, width: 4)
    Wire.write(UInt64(percent), to: bytes, at: 8, width: 4)
    let flags: UInt64 = (isPresent ? 1 : 0) | (online ? 2 : 0) | (charging ? 4 : 0) | (full ? 8 : 0)
    Wire.write(flags, to: bytes, at: 12, width: 4)
    Wire.write(timeToEmpty, to: bytes, at: 16, width: 8)
    Wire.write(timeToFull, to: bytes, at: 24, width: 8)
    Wire.write(UInt64(drawMilliwatts), to: bytes, at: 32, width: 4)
    Wire.write(0, to: bytes, at: 36, width: 4)
  }
}
public enum PowerKind {
  public static let sources: UInt16 = 1, environment: UInt16 = 2, sleep: UInt16 = 3, wake: UInt16 = 4
  public static let sleepCancelled: UInt16 = 5, willPowerOn: UInt16 = 6
}
public enum PowerSystemEvent: Equatable, Sendable {
  case sleep, wake, sleepCancelled, willPowerOn

  public var kind: UInt16 {
    switch self {
    case .sleep: PowerKind.sleep
    case .wake: PowerKind.wake
    case .sleepCancelled: PowerKind.sleepCancelled
    case .willPowerOn: PowerKind.willPowerOn
    }
  }

  public init?(kind: UInt16) {
    switch kind {
    case PowerKind.sleep: self = .sleep
    case PowerKind.wake: self = .wake
    case PowerKind.sleepCancelled: self = .sleepCancelled
    case PowerKind.willPowerOn: self = .willPowerOn
    default: return nil
    }
  }
}
public enum PowerWire {
  public static let clock = HostClock()
  /// Largest payload a power frame can carry: a full 32-source snapshot.
  public static let maximumPayload = 4 + 32 * PowerSourceSample.recordSize
  public static func send(_ channel: any HostedDeviceChannel, kind: UInt16, sequence: UInt64 = 0,
    timestampNs: UInt64? = nil, payload: UnsafeRawBufferPointer) {
    guard payload.count <= maximumPayload else { return }
    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 32 + maximumPayload) { storage in
      let bytes = UnsafeMutableRawBufferPointer(storage)
      if let count = FrameView.encode(family: 3, kind: kind, sequence: sequence,
        timestampNs: timestampNs ?? clock.monotonicNanos(), payload: payload, into: bytes) {
        channel.send(frame: UnsafeRawBufferPointer(rebasing: bytes[..<count]))
      }
    }
  }
}
