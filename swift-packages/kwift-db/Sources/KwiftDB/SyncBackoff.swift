/// How long a sync client waits before each redial after a session ends.
///
/// A link runs one session at a time (spec section 8.6), and the program
/// reconnects by running it again. ``next(using:)`` answers the wait before
/// the next attempt: the ceiling starts at ``first`` and doubles with every
/// attempt up to ``longest``, and each wait is half the ceiling plus a random
/// part of the other half. The random part keeps the clients a server just
/// dropped from all dialing back at the same moment; the fixed half keeps a
/// failing server from being dialed in a tight loop. After a session that
/// worked, ``reset()`` starts over, so the first redial after a drop is quick.
///
/// ```swift
/// var backoff = SyncBackoff()
/// while !Task.isCancelled {
///   await link.run(host: host, port: port, credentials: credentials, trust: trust)
///   if welcomed { backoff.reset() }
///   try await Task.sleep(for: backoff.next())
/// }
/// ```
public struct SyncBackoff: Sendable {
  /// The ceiling of the first wait.
  public let first: Duration
  /// The longest any wait gets.
  public let longest: Duration
  /// Attempts since the last ``reset()``.
  public private(set) var attempts = 0

  /// Creates a backoff whose ceiling starts at `first` and stops growing at
  /// `longest`.
  ///
  /// - Precondition: `first` is positive and `longest` is at least `first`.
  public init(first: Duration = .seconds(1), longest: Duration = .seconds(30)) {
    precondition(first > .zero && longest >= first, "a backoff needs 0 < first <= longest")
    self.first = first
    self.longest = longest
  }

  /// The ceiling of the wait before the next attempt.
  public var ceiling: Duration {
    var ceiling = first
    // Doubling reaches any `longest` long before 64 attempts.
    for _ in 0..<min(attempts, 64) where ceiling < longest { ceiling = min(ceiling * 2, longest) }
    return ceiling
  }

  /// The wait before the next attempt, between half the ceiling and the
  /// ceiling, drawing the random part from `generator`; counts the attempt.
  public mutating func next(using generator: inout some RandomNumberGenerator) -> Duration {
    let half = ceiling / 2
    attempts += 1
    return half + half * Double.random(in: 0...1, using: &generator)
  }

  /// The wait before the next attempt, with the system's random numbers.
  public mutating func next() -> Duration {
    var generator = SystemRandomNumberGenerator()
    return next(using: &generator)
  }

  /// Starts over after a session that worked.
  public mutating func reset() {
    attempts = 0
  }
}
