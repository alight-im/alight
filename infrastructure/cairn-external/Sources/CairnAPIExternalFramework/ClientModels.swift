import BLAKE3
import Foundation

// MARK: - lib.rs free functions

/// Lowercase hexadecimal text without per-byte formatting allocations.
public func hexString(_ bytes: [UInt8]) -> String {
  let digits = Array("0123456789abcdef".utf8)
  var encoded = [UInt8](repeating: 0, count: bytes.count * 2)
  for (index, byte) in bytes.enumerated() {
    encoded[index * 2] = digits[Int(byte >> 4)]
    encoded[index * 2 + 1] = digits[Int(byte & 0x0f)]
  }
  return String(decoding: encoded, as: UTF8.self)
}

/// Lowercase hexadecimal text of a contiguous byte buffer.
public func hexString(_ bytes: Data) -> String {
  let digits = Array("0123456789abcdef".utf8)
  var encoded = [UInt8](repeating: 0, count: bytes.count * 2)
  bytes.withUnsafeBytes { buffer in
    guard let base = buffer.baseAddress else { return }
    for index in 0..<buffer.count {
      let byte = base.load(fromByteOffset: index, as: UInt8.self)
      encoded[index * 2] = digits[Int(byte >> 4)]
      encoded[index * 2 + 1] = digits[Int(byte & 0x0f)]
    }
  }
  return String(decoding: encoded, as: UTF8.self)
}

/// The content address of `bytes`, as the server computes it — Rust
/// `crate::hash`.
public func hash(_ bytes: [UInt8]) -> String {
  let hasher = BLAKE3()
  hasher.update(buffer: bytes)
  return hexString(hasher.finalizeData())
}

/// The content address of `bytes`, as the server computes it — Rust
/// `crate::hash`.
public func hash(_ bytes: Data) -> String {
  let hasher = BLAKE3()
  hasher.update(data: bytes)
  return hexString(hasher.finalizeData())
}

/// `a/b` from a folder and a name; `""` is the root — Rust `crate::join`.
public func join(_ directory: String, _ name: String) -> String {
  directory.isEmpty ? name : "\(directory)/\(name)"
}

/// The folder part of a path; `""` for the root — Rust `crate::parent`.
public func parent(_ path: String) -> String {
  guard let slash = path.lastIndex(of: "/") else { return "" }
  return String(path[..<slash])
}

// MARK: - JSONValue

/// Arbitrary JSON: what every `ClientApi` method answers — Rust
/// `serde_json::Value`. The client works in untyped JSON on purpose: the
/// server's shapes evolve without a client release.
public enum JSONValue: Sendable, Equatable {
  /// An explicit absence of a value.
  case null
  /// A Boolean.
  case bool(Bool)
  /// A JSON number.
  case number(Double)
  /// UTF-8 text.
  case string(String)
  /// An ordered array.
  case array([JSONValue])
  /// An object.
  case object([String: JSONValue])

  /// The member `key`, when this is an object.
  public subscript(_ key: String) -> JSONValue? {
    guard case .object(let fields) = self else { return nil }
    return fields[key]
  }

  /// The string, when this is one — Rust `Value::as_str`.
  public var string: String? {
    guard case .string(let text) = self else { return nil }
    return text
  }

  /// The whole number, when this is a number — Rust `Value::as_i64`.
  public var integer: Int64? {
    guard case .number(let value) = self else { return nil }
    return Int64(value)
  }

  /// The unsigned whole number, when this is a number — Rust
  /// `Value::as_u64`.
  public var unsignedInteger: UInt64? {
    guard case .number(let value) = self, value >= 0 else { return nil }
    return UInt64(value)
  }

  /// The number, when this is one — Rust `Value::as_f64`.
  public var double: Double? {
    guard case .number(let value) = self else { return nil }
    return value
  }

  /// The Boolean, when this is one — Rust `Value::as_bool`.
  public var boolean: Bool? {
    guard case .bool(let flag) = self else { return nil }
    return flag
  }

  /// The elements, when this is an array — Rust `Value::as_array`.
  public var array: [JSONValue]? {
    guard case .array(let elements) = self else { return nil }
    return elements
  }

  /// Whether this is `.null` — Rust `Value::is_null`.
  public var isNull: Bool {
    if case .null = self { return true }
    return false
  }

  /// The member at a dotted path — `at(value, "commit.author.name")`.
  public func at(_ path: String) -> JSONValue? {
    var current = self
    for part in path.split(separator: ".") {
      guard let next = current[String(part)] else { return nil }
      current = next
    }
    return current
  }

  /// The text at a dotted path.
  public func text(_ path: String) -> String? {
    at(path)?.string
  }

  /// The whole number at a dotted path.
  public func number(_ path: String) -> Int64? {
    at(path)?.integer
  }

  /// The Boolean at a dotted path, defaulting to false.
  public func flag(_ path: String) -> Bool {
    at(path)?.boolean ?? false
  }

  /// JSON text of this value.
  public func encoded() throws -> Data {
    try JSONEncoder().encode(self)
  }

  /// Decodes this value as `type` through JSON — Rust
  /// `serde_json::from_value`.
  public func decoded<T: Decodable>(_ type: T.Type) throws -> T {
    try JSONDecoder().decode(T.self, from: encoded())
  }
}

extension JSONValue: Codable {
  /// A decode probe: a type mismatch is the normal "try the next case"
  /// answer, so the failure returns `nil` rather than a thrown error.
  private static func probe<T: Decodable>(
    _ type: T.Type, from container: SingleValueDecodingContainer
  ) -> T? {
    do {
      return try container.decode(T.self)
    } catch {
      return nil
    }
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
      return
    }
    if let flag = Self.probe(Bool.self, from: container) {
      self = .bool(flag)
      return
    }
    if let value = Self.probe(Double.self, from: container) {
      self = .number(value)
      return
    }
    if let text = Self.probe(String.self, from: container) {
      self = .string(text)
      return
    }
    if let elements = Self.probe([JSONValue].self, from: container) {
      self = .array(elements)
      return
    }
    if let fields = Self.probe([String: JSONValue].self, from: container) {
      self = .object(fields)
      return
    }
    throw DecodingError.dataCorrupted(
      .init(codingPath: decoder.codingPath, debugDescription: "not a JSON value"))
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let flag): try container.encode(flag)
    case .number(let value): try container.encode(value)
    case .string(let text): try container.encode(text)
    case .array(let elements): try container.encode(elements)
    case .object(let fields): try container.encode(fields)
    }
  }
}

/// A JSON object built field by field, Rust `json!({...})`.
public func json(_ fields: [String: JSONValue]) -> JSONValue {
  .object(fields)
}

/// `{:016x}`-style formatting — zero-padded lowercase hex, at full
/// width whatever the value. (`String(format: "%x")` reads only 32 bits
/// of a `UInt64`.)
public func paddedHex(_ value: UInt64, width: Int) -> String {
  let digits = String(value, radix: 16)
  return String(repeating: "0", count: max(0, width - digits.count)) + digits
}

/// `StatusCode`'s `Display`: the numeric code and its canonical reason —
/// `"404 Not Found"`, or `"599 <unknown status code>"` when the code has
/// none, exactly as the `http` crate prints it.
public func httpStatusText(_ code: Int) -> String {
  let reasons: [Int: String] = [
    100: "Continue", 101: "Switching Protocols", 102: "Processing",
    103: "Early Hints",
    200: "OK", 201: "Created", 202: "Accepted",
    203: "Non Authoritative Information", 204: "No Content",
    205: "Reset Content", 206: "Partial Content", 207: "Multi-Status",
    208: "Already Reported", 226: "IM Used",
    300: "Multiple Choices", 301: "Moved Permanently", 302: "Found",
    303: "See Other", 304: "Not Modified", 305: "Use Proxy",
    307: "Temporary Redirect", 308: "Permanent Redirect",
    400: "Bad Request", 401: "Unauthorized", 402: "Payment Required",
    403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
    406: "Not Acceptable", 407: "Proxy Authentication Required",
    408: "Request Timeout", 409: "Conflict", 410: "Gone",
    411: "Length Required", 412: "Precondition Failed",
    413: "Payload Too Large", 414: "URI Too Long",
    415: "Unsupported Media Type", 416: "Range Not Satisfiable",
    417: "Expectation Failed", 418: "I'm a teapot",
    421: "Misdirected Request", 422: "Unprocessable Entity",
    423: "Locked", 424: "Failed Dependency", 425: "Too Early",
    426: "Upgrade Required", 428: "Precondition Required",
    429: "Too Many Requests", 431: "Request Header Fields Too Large",
    451: "Unavailable For Legal Reasons",
    500: "Internal Server Error", 501: "Not Implemented",
    502: "Bad Gateway", 503: "Service Unavailable",
    504: "Gateway Timeout", 505: "HTTP Version Not Supported",
    506: "Variant Also Negotiates", 507: "Insufficient Storage",
    508: "Loop Detected", 510: "Not Extended",
    511: "Network Authentication Required",
  ]
  guard let reason = reasons[code] else {
    return "\(code) <unknown status code>"
  }
  return "\(code) \(reason)"
}
