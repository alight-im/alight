/// When ``ClientApi`` asks again after a read failed transiently: it
/// waits `firstPause`, doubles the wait after each try up to 30 seconds,
/// and stops asking once the next try would start after `window`.
struct TransientRetry: Sendable {
  /// The wait before the second try.
  var firstPause: Duration = .seconds(1)
  /// How long after the first try a read may still be asked again.
  var window: Duration = .seconds(300)
}
