import Foundation

extension URL: LogValueConvertible {
  public var logValue: LogValue { .string(absoluteString) }
}

extension UUID: LogValueConvertible {
  public var logValue: LogValue { .string(uuidString) }
}

extension Date: LogValueConvertible {
  /// The instant in ISO 8601, to the millisecond, in UTC.
  public var logValue: LogValue {
    .string(formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)) + "Z")
  }
}

extension Duration: LogValueConvertible {
  /// The duration in seconds.
  public var logValue: LogValue {
    let (seconds, attoseconds) = components
    return .double(Double(seconds) + Double(attoseconds) / 1e18)
  }
}
