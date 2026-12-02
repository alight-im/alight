/// Type that can be represented as structured log data.
///
/// Custom domain types conform to this protocol when their stable log
/// representation is richer than a debug string. Conformance keeps the value's
/// static type visible at the call site while ``LogField`` stores the resulting
/// machine-readable value.
public protocol LogValueConvertible {
  /// Stable structured representation of this value.
  var logValue: LogValue { get }
}
