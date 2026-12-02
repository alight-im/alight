/// Namespace that identifies the subsystem responsible for an event.
///
/// Subsystems are deliberately lightweight string-backed values so hosts can
/// use reverse-DNS identifiers without central registration. Runtime levels
/// are configured per subsystem without recompiling.
public struct LogSubsystem: Hashable, Codable, Sendable {
  /// Reverse-DNS or host-local subsystem identifier.
  public var identifier: String

  /// Creates a subsystem identifier.
  public init(_ identifier: String) {
    self.identifier = identifier
  }

  /// Subsystem used when the call site does not provide one.
  public static let `default` = LogSubsystem("default")
}

extension LogSubsystem: ExpressibleByStringLiteral {
  public init(stringLiteral value: String) {
    self.init(value)
  }
}

extension LogSubsystem: CustomStringConvertible {
  public var description: String { identifier }
}
