/// Severity of a structured log event.
///
/// Levels are ordered. A subsystem whose minimum is `.info` emits `.info` and
/// every more severe level, while `.trace` and `.debug` are filtered out.
public enum LogLevel: Int, CaseIterable, Sendable {
  /// Fine-grained control-flow detail, normally compiled out of release builds.
  case trace
  /// Debugging detail, normally compiled out of release builds.
  case debug
  /// Ordinary progress information.
  case info
  /// Significant but successful behavior worthy of attention.
  case notice
  /// Recoverable behavior that may indicate a problem.
  case warning
  /// A failed operation.
  case error
  /// A failure that threatens the process or subsystem.
  case critical

  /// The lowercase stable spelling used by structured outputs.
  public var name: String {
    switch self {
    case .trace: "trace"
    case .debug: "debug"
    case .info: "info"
    case .notice: "notice"
    case .warning: "warning"
    case .error: "error"
    case .critical: "critical"
    }
  }
}

extension LogLevel: Comparable {
  public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

extension LogLevel: Codable {
  /// Decodes the stable lowercase level spelling used by structured outputs.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    let name = try container.decode(String.self)
    switch name {
    case "trace": self = .trace
    case "debug": self = .debug
    case "info": self = .info
    case "notice": self = .notice
    case "warning": self = .warning
    case "error": self = .error
    case "critical": self = .critical
    default:
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown log level '\(name)'")
    }
  }

  /// Encodes the stable lowercase level spelling rather than an implementation ordinal.
  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(name)
  }
}
