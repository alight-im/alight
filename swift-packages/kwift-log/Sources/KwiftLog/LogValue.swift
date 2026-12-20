/// Structured value stored in a log field.
///
/// Values preserve machine-readable primitive types instead of flattening
/// every field to a string. Arrays and objects are recursive so callers can
/// model nested structured data.
public indirect enum LogValue: Equatable, Codable, Sendable {
  /// An absent optional value.
  case null
  /// A Boolean value.
  case bool(Bool)
  /// A signed integer value.
  case int(Int64)
  /// An unsigned integer beyond `Int64.max`; smaller unsigned values are
  /// `int` (``integer(_:)``), so a value reads back from Kten as it was.
  case unsigned(UInt64)
  /// A floating-point value widened to double precision.
  case double(Double)
  /// A Unicode string.
  case string(String)
  /// An ordered list of structured values.
  case array([LogValue])
  /// A string-keyed object of structured values.
  case object([String: LogValue])
}

extension LogValue {
  /// Human-readable representation used by the text backend.
  public var textDescription: String {
    switch self {
    case .null:
      "null"
    case .bool(let value):
      value ? "true" : "false"
    case .int(let value):
      String(value)
    case .unsigned(let value):
      String(value)
    case .double(let value):
      String(value)
    case .string(let value):
      Self.quoted(value)
    case .array(let values):
      "[" + values.map(\.textDescription).joined(separator: ", ") + "]"
    case .object(let object):
      "{" + object.keys.sorted().map { key in
        "\(key): \(object[key]?.textDescription ?? "null")"
      }.joined(separator: ", ") + "}"
    }
  }
}

extension LogValue {
  /// `text` in double quotes, with quotes, backslashes and line breaks
  /// escaped, so a value never spans lines.
  static func quoted(_ text: String) -> String {
    var quoted = "\""
    for character in text {
      switch character {
      case "\"": quoted += "\\\""
      case "\\": quoted += "\\\\"
      case "\n": quoted += "\\n"
      case "\r": quoted += "\\r"
      case "\t": quoted += "\\t"
      default: quoted.append(character)
      }
    }
    return quoted + "\""
  }
}

extension LogValue {
  /// An unsigned number in its canonical case: `int` when it fits,
  /// `unsigned` beyond `Int64.max`.
  public static func integer(_ value: UInt64) -> LogValue {
    Int64(exactly: value).map(LogValue.int) ?? .unsigned(value)
  }
}
