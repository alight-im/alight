/// One named structured field attached to an event.
///
/// The generic initializer preserves the value's static type at the call site:
/// only values conforming to ``LogValueConvertible`` can become fields. The
/// stored value is type-erased into ``LogValue`` so heterogeneous fields can be
/// emitted together and consumed by any backend.
public struct LogField: Equatable, Codable, Sendable {
  /// Stable field name.
  public var name: String

  /// Machine-readable structured value.
  public var value: LogValue

  /// Creates a field from a statically typed structured value.
  public init<Value: LogValueConvertible>(_ name: String, _ value: Value) {
    self.name = name
    self.value = value.logValue
  }
}

/// Names a metadata capture in a capture closure.
///
/// `=>` has lower precedence than arithmetic and comparison operators but
/// higher precedence than assignment-like composition, so `"count" => count + 1`
/// captures the arithmetic result without parentheses.
infix operator =>: LogCapturePrecedence

/// Makes a typed structured field in a capture closure.
public func => <Value: LogValueConvertible>(name: String, value: Value) -> LogField {
  LogField(name, value)
}
