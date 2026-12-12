import Foundation

/// When ``ClientApi`` asks again after a failure that cannot have changed
/// the server: it waits `firstPause`, doubles the wait after each try up to
/// 30 seconds, and stops asking once the next try would start after
/// `window`.
///
/// The window is deliberately shorter than an operation such as `cairn
/// status` may appear to hang for. While it runs, lightweight health probes
/// look for recovery; after it ends the caller hears that the server is
/// unavailable instead of occupying a terminal (or a daemon workspace scan)
/// for many minutes.
struct TransientRetry: Sendable {
  /// The wait before the second try.
  var firstPause: Duration = .seconds(1)
  /// How long after the first try a request may still be asked again.
  var window: Duration = .seconds(60)
  /// How long one lightweight `/health` probe may take. Probe timing is
  /// separate from bulk reads: a blackholed connection must be recognised in
  /// seconds, while a large answer may legitimately stream for many minutes.
  var probeTimeout: Duration = .seconds(4)

  /// The duration as a `URLRequest` timeout.
  var probeTimeoutInterval: TimeInterval {
    let components = probeTimeout.components
    return TimeInterval(components.seconds)
      + TimeInterval(components.attoseconds) / 1_000_000_000_000_000_000
  }
}
