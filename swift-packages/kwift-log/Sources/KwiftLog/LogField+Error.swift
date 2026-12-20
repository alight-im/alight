import Foundation

extension LogField {
  /// A field holding an error as an object of two parts: `kind`, the error's
  /// type and, for an enumeration, its case (``LogErrorKind``), which the log
  /// service indexes; and `description`, its full reflection, such as
  /// `URLError(_nsError: …)` or `ACSCore.APIError(status: 503, …)`, never a
  /// summary of it.
  public init(_ name: String, error: any Error) {
    self.name = name
    self.value = .object([
      "kind": .string(LogErrorKind.of(error)),
      "description": .string(String(reflecting: error)),
    ])
  }
}

/// Makes an error field in a capture closure: `"error" => error`.
public func => (name: String, error: any Error) -> LogField {
  LogField(name, error: error)
}

/// The kind of an error, as the log service indexes and counts it.
public enum LogErrorKind {
  /// The error's fully qualified type, then for an enumeration its case and
  /// for Foundation's coded errors their code: `ACSCore.APIError.notFound`,
  /// `Foundation.URLError.-1001`, `KwiftDB.KwiftDBError.corrupt`.
  public static func of(_ error: any Error) -> String {
    let type = String(reflecting: Swift.type(of: error))
    if let coded = error as? URLError { return "\(type).\(coded.code.rawValue)" }
    if let coded = error as? CocoaError { return "\(type).\(coded.code.rawValue)" }
    if let coded = error as? POSIXError { return "\(type).\(coded.code.rawValue)" }
    let mirror = Mirror(reflecting: error)
    guard mirror.displayStyle == .enum else { return type }
    if let label = mirror.children.first?.label { return "\(type).\(label)" }
    let described = String(describing: error)
    let name = described.prefix { $0 != "(" }
    return name.isEmpty ? type : "\(type).\(name)"
  }

  /// The kind recorded in an error field's value, or nil when the value is
  /// not an error object.
  public static func kind(in value: LogValue) -> String? {
    guard case .object(let parts) = value, case .string(let kind)? = parts["kind"] else { return nil }
    return kind
  }
}
