import Foundation

/// Immutable structured event delivered to backends.
public struct LogEvent: Equatable, Codable, Sendable {
  /// Wall-clock time at which the event was emitted.
  public var timestamp: Date

  /// Event severity.
  public var level: LogLevel

  /// Subsystem selected at the call site.
  public var subsystem: LogSubsystem

  /// Fully evaluated human-readable message.
  public var message: String

  /// Ordered typed metadata fields.
  public var fields: [LogField]

  /// Automatically captured source location.
  public var context: LogContext

  /// The trace and span the emitting task belonged to, if any.
  public var trace: LogTraceContext?

  /// Short member names keep a record small in Kten (CompactCoding.swift).
  enum CodingKeys: String, CodingKey {
    case timestamp = "t"
    case level = "l"
    case subsystem = "s"
    case message = "m"
    case fields = "f"
    case context = "c"
    case trace = "r"
  }

  /// Creates an event. Backends normally receive values rather than creating them.
  public init(
    timestamp: Date,
    level: LogLevel,
    subsystem: LogSubsystem,
    message: String,
    fields: [LogField],
    context: LogContext,
    trace: LogTraceContext? = nil
  ) {
    self.timestamp = timestamp
    self.level = level
    self.subsystem = subsystem
    self.message = message
    self.fields = fields
    self.context = context
    self.trace = trace
  }
}
