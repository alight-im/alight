/// The trace and span an event belongs to, for correlating one piece of work
/// across tasks, processes and services.
///
/// A trace has a 128-bit id; each unit of work in it has a 64-bit span id and
/// its parent's. The context crosses HTTP as the W3C `traceparent` header
/// (``traceparent`` and ``init(traceparent:)``) and Kten protocols as a
/// field holding this value.
public struct LogTraceContext: Hashable, Codable, Sendable {
  /// The high 64 bits of the trace id.
  public var traceHigh: UInt64
  /// The low 64 bits of the trace id.
  public var traceLow: UInt64
  /// The span id of the work this context belongs to.
  public var span: UInt64
  /// The span id of the work that started this span, if any.
  public var parent: UInt64?

  /// Creates a context from its parts.
  public init(traceHigh: UInt64, traceLow: UInt64, span: UInt64, parent: UInt64? = nil) {
    self.traceHigh = traceHigh
    self.traceLow = traceLow
    self.span = span
    self.parent = parent
  }

  /// A new trace with a random id and a first span.
  public static func newTrace() -> LogTraceContext {
    LogTraceContext(traceHigh: .random(in: 1...UInt64.max), traceLow: .random(in: 1...UInt64.max), span: .random(in: 1...UInt64.max))
  }

  /// A span of this trace started by this context's span.
  public func child() -> LogTraceContext {
    LogTraceContext(traceHigh: traceHigh, traceLow: traceLow, span: .random(in: 1...UInt64.max), parent: span)
  }

  /// The trace id as 32 lowercase hexadecimal digits.
  public var traceID: String { Self.hex(traceHigh) + Self.hex(traceLow) }

  /// The span id as 16 lowercase hexadecimal digits.
  public var spanID: String { Self.hex(span) }

  /// The W3C `traceparent` header value: `00-<trace id>-<span id>-01`.
  public var traceparent: String { "00-\(traceID)-\(spanID)-01" }

  /// Parses a W3C `traceparent` header value; nil when it is malformed or
  /// names the all-zero trace or span. The parsed span becomes the parent
  /// of the context's own new span, so work continued from a caller is a
  /// child of the caller's span.
  public init?(traceparent: String) {
    let parts = traceparent.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count >= 4, parts[0].count == 2, parts[1].count == 32, parts[2].count == 16,
      let high = UInt64(parts[1].prefix(16), radix: 16), let low = UInt64(parts[1].suffix(16), radix: 16),
      let span = UInt64(parts[2], radix: 16), high != 0 || low != 0, span != 0
    else { return nil }
    self.init(traceHigh: high, traceLow: low, span: .random(in: 1...UInt64.max), parent: span)
  }

  /// Parses a trace id of 32 hexadecimal digits into its two halves.
  public static func traceHalves(_ id: String) -> (high: UInt64, low: UInt64)? {
    guard id.count == 32, let high = UInt64(id.prefix(16), radix: 16), let low = UInt64(id.suffix(16), radix: 16) else { return nil }
    return (high, low)
  }

  static func hex(_ value: UInt64) -> String {
    let digits = String(value, radix: 16)
    return String(repeating: "0", count: 16 - digits.count) + digits
  }
}
