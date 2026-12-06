import TarwinTrace

// Shared ring-loss export state. Kernel, user and performance-sample rings
// count losses in their shared headers, but a count visible only to the
// service implementation would let a trace archive look cleaner than the
// machine's evidence stream. This state turns the first still-unreported
// increase into Perfetto's sequence-level data-loss marker and updates its
// high-water mark only after the output sink accepts that marker.

/// One ring's cumulative loss-count export cursor.
///
/// The cursor starts at zero so loss already counted when the service first
/// attaches is reported once in the output stream. A count increase of any
/// size produces one marker: Perfetto's `previous_packet_dropped` field is
/// presence evidence, not a quantitative counter. A regression is invalid
/// input rather than a new low watermark, because every canonical producer
/// count is monotonic.
struct PerfettoLossExportState {
  private var reported: UInt64 = 0

  /// The cumulative count whose loss evidence has entered output.
  var exportedCount: UInt64 { reported }

  /// Emit at most one loss marker for `current`. `.empty` means no new loss
  /// is visible; `.backpressure` means the sink accepted nothing and the same
  /// increase must be retried; `.progress` means the marker was accepted and
  /// the high-water mark moved; `.invalid` means the ring's monotonic count
  /// regressed.
  mutating func step(current: UInt64, sink: ([UInt8]) -> Bool) -> DrainResult {
    guard current >= reported else { return .invalid }
    guard current != reported else { return .empty }
    guard sink(perfettoLossMarker()) else { return .backpressure }
    reported = current
    return .progress
  }
}
