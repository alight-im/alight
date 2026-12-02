import Foundation

/// Structured newline-delimited JSON backend.
///
/// Every event is encoded as one self-contained JSON object followed by a
/// newline. Keys are sorted so output is stable enough for tests and log
/// pipelines. Hosts can feed the lines to journald, a file, a socket or their
/// own aggregation system through the injected write closure.
public struct JSONLogBackend: LogBackend {
  private let writeLine: @Sendable (String) -> Void

  /// Creates a JSON backend. The default writes newline-delimited objects to standard error.
  public init(writeLine: @escaping @Sendable (String) -> Void = TextLogBackend.writeStandardError) {
    self.writeLine = writeLine
  }

  public func write(_ event: LogEvent) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(event), let line = String(data: data, encoding: .utf8) else { return }
    writeLine(line)
  }
}
