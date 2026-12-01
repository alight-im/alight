import Darwin
import HostedDeviceWire
import TarwinArchHosted

public enum AudioEndpoint: UInt32, CaseIterable, Sendable { case playback = 1, capture = 2 }
public enum AudioKind {
  public static let open: UInt16 = 1, configure: UInt16 = 2, start: UInt16 = 3
  public static let stop: UInt16 = 4, drain: UInt16 = 5, volume: UInt16 = 6, mute: UInt16 = 7
  public static let close: UInt16 = 8
  public static let position: UInt16 = 0x100, gap: UInt16 = 0x101, status: UInt16 = 0x102
}
public enum AudioError: Error, Equatable { case state, configuration, malformed, noDevice, coreAudio(Int32) }
public enum AudioStreamState: Sendable { case closed, open, configured, running, stopped, draining }

public enum AudioWire {
  private static let clock = HostClock()
  private static let timebase: (numerator: UInt64, denominator: UInt64) = {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return (UInt64(info.numer), UInt64(info.denom))
  }()
  public static func nowNs() -> UInt64 {
    clock.monotonicNanos()
  }
  /// Convert an `AudioTimeStamp` host time, which is mach_absolute_time
  /// ticks, into the wire's continuous-time nanosecond domain. Both counters
  /// share one rate and their offset changes only when the machine sleeps,
  /// so measuring it at use keeps a converted timestamp exact across sleep
  /// without a stored epoch.
  public static func hardwareNanos(hostTime ticks: UInt64) -> UInt64 {
    let offset = mach_continuous_time() &- mach_absolute_time()
    let continuous = ticks &+ offset
    return timebase.denominator.dividingFullWidth(
      continuous.multipliedFullWidth(by: timebase.numerator)).quotient
  }
  /// The wire timestamp paired with a position that counts a just-completed
  /// batch: the hardware timestamp names the first frame of the batch at the
  /// converter, so the position after the batch pairs with the batch end.
  /// Falls back to the reception clock when the hardware timestamp is
  /// invalid, matching the previous snapshot behavior for that case.
  public static func batchEndNanos(hostTime ticks: UInt64, valid: Bool, frames: UInt32,
    sampleRate: UInt32) -> UInt64 {
    guard valid, sampleRate > 0 else { return nowNs() }
    return hardwareNanos(hostTime: ticks)
      &+ UInt64(frames) &* 1_000_000_000 / UInt64(sampleRate)
  }
  public static func send(_ channel: any HostedDeviceChannel, kind: UInt16, sequence: UInt64 = 0,
    timestampNs: UInt64? = nil, payloadSize: Int, fill: (UnsafeMutableRawBufferPointer) -> Void) {
    guard (0...64).contains(payloadSize) else { return }
    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64) { storage in
      storage.initialize(repeating: 0)
      let payload = UnsafeMutableRawBufferPointer(rebasing: UnsafeMutableRawBufferPointer(storage)[..<payloadSize])
      fill(payload)
      withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 96) { output in
        let bytes = UnsafeMutableRawBufferPointer(output)
        if let count = FrameView.encode(family: 2, kind: kind, sequence: sequence,
          timestampNs: timestampNs ?? nowNs(), payload: UnsafeRawBufferPointer(payload), into: bytes) {
          channel.send(frame: UnsafeRawBufferPointer(rebasing: bytes[..<count]))
        }
      }
    }
  }
  public static func configuration(_ payload: UnsafeRawBufferPointer) -> AudioConfiguration? {
    guard payload.count == 20, let format = PCMFormat(rawValue: UInt32(Wire.read(payload, 12, 4))) else { return nil }
    return AudioConfiguration(sampleRate: UInt32(Wire.read(payload, 4, 4)),
      channels: UInt32(Wire.read(payload, 8, 4)), format: format)
  }
}
