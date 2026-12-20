import Foundation

/// Runtime filtering and delivery engine used by `#log` expansions.
///
/// The runtime performs two independent checks: the macro first checks the
/// compile-time gate, then this type checks per-subsystem runtime levels. The
/// expansion evaluates the message and capture closure only after both checks
/// pass. Configuration snapshots are copied under a lock, while backend writes
/// happen after the lock has been released.
public enum LogRuntime {
  private static let state = LockedLogRuntimeState()

  /// Returns whether an event would currently pass runtime filtering.
  public static func isEnabled(_ level: LogLevel, subsystem: LogSubsystem) -> Bool {
    let configuration = state.snapshot()
    return level >= configuration.minimumLevel(for: subsystem)
  }

  /// Atomically updates runtime filtering and backends.
  ///
  /// Do not emit a log event from inside the update closure; configuration is
  /// intentionally a short critical section and is not reentrant.
  public static func configure(_ update: (inout LogConfiguration) -> Void) {
    state.update(update)
  }

  /// Sets the default minimum level, or one subsystem's minimum level.
  public static func setMinimumLevel(_ level: LogLevel, for subsystem: LogSubsystem? = nil) {
    configure { configuration in
      if let subsystem {
        configuration.subsystemMinimumLevels[subsystem] = level
      } else {
        configuration.defaultMinimumLevel = level
      }
    }
  }

  /// Removes a subsystem-specific override so the default applies again.
  public static func clearMinimumLevel(for subsystem: LogSubsystem) {
    configure { configuration in
      configuration.subsystemMinimumLevels.removeValue(forKey: subsystem)
    }
  }

  /// Restores the `.info` default threshold and stderr text backend.
  public static func resetToDefaults() {
    configure { configuration in
      configuration = LogConfiguration()
    }
  }

  /// Re-establishes the capture closure's result-builder context in a macro expansion.
  ///
  /// Macro arguments are type-checked before expansion, but their syntax is
  /// type-checked again after expansion. This tiny inline helper gives the
  /// copied closure the same ``LogFieldsBuilder`` context while preserving the
  /// expansion's lazy call structure.
  @inlinable
  @inline(__always)
  public static func _evaluateCapture(@LogFieldsBuilder _ capture: () -> [LogField]) -> [LogField] {
    capture()
  }

  /// Delivers one already evaluated event.
  ///
  /// Macro expansions call this only after runtime filtering, but direct use is
  /// safe: the filtering decision is checked again so configuration changes
  /// cannot accidentally expose unevaluated call-site behavior. A copy of the
  /// backend array is used, and writes occur outside the configuration lock.
  public static func emit(
    level: LogLevel,
    subsystem: LogSubsystem,
    context: LogContext,
    message: String,
    metadata: [LogField]
  ) {
    let configuration = state.snapshot()
    guard level >= configuration.minimumLevel(for: subsystem) else { return }
    if level <= .debug, configuration.debugSampleRate > 1, !state.sampled(every: configuration.debugSampleRate) { return }

    let event = LogEvent(
      timestamp: Date(),
      level: level,
      subsystem: subsystem,
      message: message,
      fields: metadata,
      context: context,
      trace: LogTrace.current
    )
    for backend in configuration.backends {
      backend.write(event)
    }
  }
}
