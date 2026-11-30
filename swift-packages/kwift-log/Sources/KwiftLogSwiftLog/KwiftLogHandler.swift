import KwiftLog
import Logging

/// A swift-log `LogHandler` that hands every message to KwiftLog.
///
/// Bootstrap it once (`LoggingSystem.bootstrap(KwiftLogHandler.init)`) and code
/// still written against swift-log's `Logger` reaches the same KwiftLog
/// backends, levels and subsystems as `#log`: the label becomes the
/// subsystem, and metadata becomes fields.
///
/// Metadata merges in swift-log's canonical order: the handler's own metadata
/// is the base, the ``metadataProvider``'s contribution overrides it, the log
/// statement's metadata overrides both, and an error attached to the event
/// contributes `error.message` and `error.type` fields.
public struct KwiftLogHandler: LogHandler {
  public var metadata: Logger.Metadata = [:]
  public var metadataProvider: Logger.MetadataProvider?
  /// Everything passes here; KwiftLog's configuration decides what is kept.
  public var logLevel: Logger.Level = .trace
  private let subsystem: LogSubsystem

  /// A handler whose events carry `label` as their subsystem.
  public init(label: String) {
    subsystem = LogSubsystem(label)
  }

  /// A handler whose events carry `label` as their subsystem, merging
  /// `metadataProvider`'s runtime metadata into every event.
  public init(label: String, metadataProvider: Logger.MetadataProvider?) {
    subsystem = LogSubsystem(label)
    self.metadataProvider = metadataProvider
  }

  public subscript(metadataKey key: String) -> Logger.Metadata.Value? {
    get { metadata[key] }
    set { metadata[key] = newValue }
  }

  public func log(event: Logging.LogEvent) {
    let level = KwiftLog.LogLevel(event.level)
    guard LogRuntime.isEnabled(level, subsystem: subsystem) else { return }
    var merged = metadata
    if let provided = metadataProvider?.get() {
      merged.merge(provided) { _, provider in provider }
    }
    if let explicit = event.metadata {
      merged.merge(explicit) { _, call in call }
    }
    if let error = event.error {
      merged["error.message"] = "\(error)"
      merged["error.type"] = .string(String(reflecting: type(of: error)))
    }
    LogRuntime.emit(
      level: level, subsystem: subsystem,
      context: LogContext(fileID: event.file, filePath: event.file, line: Int(event.line), function: event.function),
      message: event.message.description,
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
