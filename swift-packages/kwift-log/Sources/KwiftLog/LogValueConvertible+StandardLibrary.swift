extension Bool: LogValueConvertible {
  public var logValue: LogValue { .bool(self) }
}

extension String: LogValueConvertible {
  public var logValue: LogValue { .string(self) }
}

extension Substring: LogValueConvertible {
  public var logValue: LogValue { .string(String(self)) }
}

extension Character: LogValueConvertible {
  public var logValue: LogValue { .string(String(self)) }
}

extension Int: LogValueConvertible {
  public var logValue: LogValue { .int(Int64(self)) }
}

extension Int8: LogValueConvertible {
  public var logValue: LogValue { .int(Int64(self)) }
}

extension Int16: LogValueConvertible {
  public var logValue: LogValue { .int(Int64(self)) }
}

extension Int32: LogValueConvertible {
  public var logValue: LogValue { .int(Int64(self)) }
}

extension Int64: LogValueConvertible {
  public var logValue: LogValue { .int(self) }
}

extension UInt: LogValueConvertible {
  public var logValue: LogValue { .unsigned(UInt64(self)) }
}

extension UInt8: LogValueConvertible {
  public var logValue: LogValue { .unsigned(UInt64(self)) }
}

extension UInt16: LogValueConvertible {
  public var logValue: LogValue { .unsigned(UInt64(self)) }
}

extension UInt32: LogValueConvertible {
  public var logValue: LogValue { .unsigned(UInt64(self)) }
}

extension UInt64: LogValueConvertible {
  public var logValue: LogValue { .unsigned(self) }
}

extension Float: LogValueConvertible {
  public var logValue: LogValue { .double(Double(self)) }
}

extension Double: LogValueConvertible {
  public var logValue: LogValue { .double(self) }
}

extension Optional: LogValueConvertible where Wrapped: LogValueConvertible {
  public var logValue: LogValue {
    self?.logValue ?? .null
  }
}

extension Array: LogValueConvertible where Element: LogValueConvertible {
  public var logValue: LogValue {
    .array(map(\.logValue))
  }
}

extension Dictionary: LogValueConvertible where Key == String, Value: LogValueConvertible {
  public var logValue: LogValue {
    .object(mapValues(\.logValue))
  }
}
