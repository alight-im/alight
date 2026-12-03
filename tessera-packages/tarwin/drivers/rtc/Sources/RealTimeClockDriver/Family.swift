// The RealTimeClock family (DeviceKit.md section 14.3): wall-clock
// persistence for the time service. A driver of this family owns exactly one
// battery- or always-on-domain clock; it never disciplines the kernel's
// clocks (Tarwin.md section 17.1) itself. The time service reads the device
// once at start, writes it back when its own estimate changes, and arms the
// alarm as a wake source (DeviceKit.md section 16.4).

import TarwinDeviceKit

/// A UTC instant as a clock device reports it.
public struct WallClockTime: Equatable, Sendable {
  /// Seconds since 1970-01-01T00:00:00Z.
  public let seconds: Int64
  /// Sub-second part, always below one second.
  public let nanoseconds: UInt32

  public init?(seconds: Int64, nanoseconds: UInt32 = 0) {
    guard nanoseconds < 1_000_000_000 else { return nil }
    self.seconds = seconds
    self.nanoseconds = nanoseconds
  }
}

/// What one clock device can represent. The time service uses these to decide
/// whether a value it wants to persist fits, and how far ahead a wake alarm
/// may be armed in one request.
public struct RealTimeClockLimits: Equatable, Sendable {
  /// The granularity of `now()`, in nanoseconds.
  public let resolutionNanoseconds: UInt64
  /// The inclusive range of Unix seconds the device can hold.
  public let earliestSeconds: Int64
  public let latestSeconds: Int64
  /// How far past the device's current time an alarm may be set, in seconds,
  /// exclusive. `nil` means any representable instant.
  public let alarmHorizonSeconds: Int64?

  public init(
    resolutionNanoseconds: UInt64, earliestSeconds: Int64, latestSeconds: Int64,
    alarmHorizonSeconds: Int64?
  ) {
    self.resolutionNanoseconds = resolutionNanoseconds
    self.earliestSeconds = earliestSeconds
    self.latestSeconds = latestSeconds
    self.alarmHorizonSeconds = alarmHorizonSeconds
  }
}

/// The operations of the `RealTimeClock` family. All of them are cold paths
/// on one serialized driver thread; none blocks longer than the device's
/// documented update window.
///
/// The alarm is one-shot. `serviceInterrupt()` is called from the driver's
/// interrupt delivery: it acknowledges the device, disarms the alarm when it
/// was the cause, and reports whether it was. An alarm that is not strictly
/// in the device's future is refused rather than fired immediately, so a
/// caller can never mistake a late request for a wake.
public protocol RealTimeClock: Sendable {
  var limits: RealTimeClockLimits { get }
  mutating func now() -> Result<WallClockTime, DriverError>
  mutating func set(_ time: WallClockTime) -> Result<Void, DriverError>
  mutating func setAlarm(atSeconds seconds: Int64) -> Result<Void, DriverError>
  mutating func cancelAlarm() -> Result<Void, DriverError>
  mutating func serviceInterrupt() -> Result<Bool, DriverError>
}

/// Runs a typed-throwing body as a `Result`, the shape every DeviceKit
/// driver operation returns.
@inline(__always)
func attempt<T>(_ body: () throws(DriverError) -> T) -> Result<T, DriverError> {
  do { return .success(try body()) } catch { return .failure(error) }
}

enum ClockRefusal {
  static let notFuture = DriverError.invalidRequest("alarm is not in the clock's future")
  static let outOfRange = DriverError.invalidRequest("time is outside the clock's range")
  static let beyondHorizon = DriverError.unsupported("alarm is beyond the clock's alarm horizon")
}
