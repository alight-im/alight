/// Mutable runtime configuration held by ``LogRuntime``.
///
/// `defaultMinimumLevel` applies unless a subsystem has its own entry. A
/// subsystem entry can either raise or lower its threshold; the most precise
/// subsystem-specific entry wins.
public struct LogConfiguration: Sendable {
  /// Minimum level for subsystems without an explicit override.
  public var defaultMinimumLevel: LogLevel

  /// Per-subsystem minimum levels keyed by exact subsystem identifier.
  public var subsystemMinimumLevels: [LogSubsystem: LogLevel]

  /// Backends that receive events passing runtime filtering.
  public var backends: [any LogBackend]

  /// Creates the default configuration: `.info` and a human-readable stderr backend.
  public init() {
    self.defaultMinimumLevel = .info
    self.subsystemMinimumLevels = [:]
    self.backends = [TextLogBackend()]
  }

  /// Effective minimum level for a subsystem.
  public func minimumLevel(for subsystem: LogSubsystem) -> LogLevel {
    subsystemMinimumLevels[subsystem] ?? defaultMinimumLevel
  }
}
