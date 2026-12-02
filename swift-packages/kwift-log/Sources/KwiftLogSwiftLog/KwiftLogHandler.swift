import KwiftLog
import Logging

/// A swift-log `LogHandler` that hands every message to KwiftLog.
///
/// Bootstrap it once (`LoggingSystem.bootstrap(KwiftLogHandler.init)`) and code
/// still written against swift-log's `Logger` reaches the same KwiftLog
/// backends, levels and subsystems as `#log`: the label becomes the
/// subsystem, and the handler's and the call's metadata become fields.
public struct KwiftLogHandler: LogHandler {
  public var metadata: Logger.Metadata = [:]
  /// Everything passes here; KwiftLog's configuration decides what is kept.
  public var logLevel: Logger.Level = .trace
  private let subsystem: LogSubsystem

  /// A handler whose events carry `label` as their subsystem.
  public init(label: String) {
    subsystem = LogSubsystem(label)
  }

  public subscript(metadataKey key: String) -> Logger.Metadata.Value? {
    get { metadata[key] }
    set { metadata[key] = newValue }
  }

  public func log(
    level: Logger.Level, message: Logger.Message, metadata explicit: Logger.Metadata?,
    source: String, file: String, function: String, line: UInt
  ) {
    let level = KwiftLog.LogLevel(level)
    guard LogRuntime.isEnabled(level, subsystem: subsystem) else { return }
    let merged = metadata.merging(explicit ?? [:]) { _, call in call }
    LogRuntime.emit(
      level: level, subsystem: subsystem,
      context: LogContext(fileID: file, filePath: file, line: Int(line), function: function),
      message: message.description,
      metadata: merged.sorted { $0.key < $1.key }.map { LogField($0.key, $0.value.description) })
  }
}

extension KwiftLog.LogLevel {
  /// The KwiftLog level for a swift-log level.
  public init(_ level: Logger.Level) {
    switch level {
    case .trace: self = .trace
    case .debug: self = .debug
    case .info: self = .info
    case .notice: self = .notice
    case .warning: self = .warning
    case .error: self = .error
    case .critical: self = .critical
    }
  }
}
