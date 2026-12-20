import Foundation
import Kten

// The compact Codable forms of an event's parts, so a spooled or shipped
// record stays small in Kten (docs: Logging, Performance): short member
// names, arrays instead of objects where order says what each part is, and
// values as their native Kten types. The source location keeps `fileID`, not
// the build machine's `filePath`.

extension LogSubsystem {
  /// A subsystem is its identifier.
  public init(from decoder: any Decoder) throws {
    self.init(try decoder.singleValueContainer().decode(String.self))
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(identifier)
  }
}

extension LogField {
  /// A field is `[name, value]`.
  public init(from decoder: any Decoder) throws {
    var container = try decoder.unkeyedContainer()
    self.name = try container.decode(String.self)
    self.value = try container.decode(LogValue.self)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.unkeyedContainer()
    try container.encode(name)
    try container.encode(value)
  }
}

extension LogContext {
  /// A source location is `[fileID, line, function]`.
  public init(from decoder: any Decoder) throws {
    var container = try decoder.unkeyedContainer()
    let fileID = try container.decode(String.self)
    let line = try container.decode(Int.self)
    let function = try container.decode(String.self)
    self.init(fileID: fileID, filePath: fileID, line: line, function: function)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.unkeyedContainer()
    try container.encode(fileID)
    try container.encode(line)
    try container.encode(function)
  }
}

extension LogTraceContext {
  /// A trace context is `[trace high, trace low, span]` or, with a parent,
  /// `[trace high, trace low, span, parent]`.
  public init(from decoder: any Decoder) throws {
    var container = try decoder.unkeyedContainer()
    let high = try container.decode(UInt64.self)
    let low = try container.decode(UInt64.self)
    let span = try container.decode(UInt64.self)
    let parent = container.isAtEnd ? nil : try container.decode(UInt64.self)
    self.init(traceHigh: high, traceLow: low, span: span, parent: parent)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.unkeyedContainer()
    try container.encode(traceHigh)
    try container.encode(traceLow)
    try container.encode(span)
    if let parent { try container.encode(parent) }
  }
}

extension LogValue {
  /// A value is its native Kten value: Kten keeps signed, unsigned and
  /// floating-point numbers apart, so each comes back as what it was.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Int64.self) {
      self = .int(value)
    } else if let value = try? container.decode(UInt64.self) {
      self = .unsigned(value)
    } else if let value = try? container.decode(Double.self) {
      self = .double(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([LogValue].self) {
      self = .array(value)
    } else {
      self = .object(try container.decode([String: LogValue].self))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let value): try container.encode(value)
    case .int(let value): try container.encode(value)
    case .unsigned(let value): try container.encode(value)
    case .double(let value): try container.encode(value)
    case .string(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    }
  }
}

// The same forms built straight into a Kten value, for the spool's hot
// path: Kten's Codable encoder builds this tree too, through containers and
// boxes; building it directly costs a fraction of that and yields the same
// bytes, which `KtenDecoder` reads back through the Codable forms above.

extension LogEvent {
  /// The Kten bytes of the event, as `KtenEncoder` would write them.
  public func ktenEncoded() throws -> Data {
    try KtenBinaryCodec.encode(ktenValue)
  }

  var ktenValue: KtenValue {
    var members: [String: KtenValue] = [
      "t": .floating(timestamp.timeIntervalSinceReferenceDate),
      "l": .string(level.name),
      "s": .string(subsystem.identifier),
      "m": .string(message),
      "f": .array(fields.map { .array([.string($0.name), $0.value.ktenValue]) }),
      "c": .array([.string(context.fileID), .signed(Int64(context.line)), .string(context.function)]),
    ]
    if let trace {
      var parts: [KtenValue] = [.unsigned(trace.traceHigh), .unsigned(trace.traceLow), .unsigned(trace.span)]
      if let parent = trace.parent { parts.append(.unsigned(parent)) }
      members["r"] = .array(parts)
    }
    return .object(members)
  }
}

extension LogValue {
  var ktenValue: KtenValue {
    switch self {
    case .null: .null
    case .bool(let value): .bool(value)
    case .int(let value): .signed(value)
    case .unsigned(let value): .unsigned(value)
    case .double(let value): .floating(value)
    case .string(let value): .string(value)
    case .array(let values): .array(values.map(\.ktenValue))
    case .object(let members): .object(members.mapValues(\.ktenValue))
    }
  }
}
