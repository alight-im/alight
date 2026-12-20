/// Mutable runtime configuration held by ``LogRuntime``.
///
/// `defaultMinimumLevel` applies unless a subsystem or one of its ancestors
/// has an entry. A subsystem entry can either raise or lower its threshold;
/// the most precise subsystem-specific entry wins.
public struct LogConfiguration: Sendable {
  /// Minimum level for subsystems without an explicit override.
  public var defaultMinimumLevel: LogLevel

  /// Minimum levels keyed by subsystem identifier. An entry applies to that
  /// exact subsystem and, unless a longer entry intervenes, to identifiers
  /// below it in the dot hierarchy.
  public var subsystemMinimumLevels: [LogSubsystem: LogLevel]

  /// Backends that receive events passing runtime filtering.
  public var backends: [any LogBackend]

  /// One in this many `debug` and `trace` events that pass filtering is
  /// kept (`KWIFTLOG_SAMPLE`); 1 keeps every one.
  public var debugSampleRate: Int

  /// Creates the default configuration: `.info` and a human-readable stderr backend.
  public init() {
    self.defaultMinimumLevel = .info
    self.subsystemMinimumLevels = [:]
    self.backends = [TextLogBackend()]
    self.debugSampleRate = 1
  }

  /// Effective minimum level for a subsystem.
  ///
  /// Subsystem identifiers are dot-separated reverse-DNS hierarchies: an
  /// entry for `tessera.net` applies to `tessera.net.transport`, and the
  /// longest matching prefix wins. The dot boundary is significant, so
  /// `tessera` does not configure `tesseraflux`. Exact lookup stays the
  /// allocation-free fast path; inheritance walks only the identifier's own
  /// dot boundaries, never the whole override table.
  public func minimumLevel(for subsystem: LogSubsystem) -> LogLevel {
    if let exact = subsystemMinimumLevels[subsystem] { return exact }
    var prefixEnd = subsystem.identifier.endIndex
    while let dot = subsystem.identifier[..<prefixEnd].lastIndex(of: ".") {
      let prefix = subsystem.identifier[..<dot]
      if !prefix.isEmpty, let inherited = subsystemMinimumLevels[LogSubsystem(String(prefix))] {
        return inherited
      }
      prefixEnd = dot
    }
    return defaultMinimumLevel
  }
}
