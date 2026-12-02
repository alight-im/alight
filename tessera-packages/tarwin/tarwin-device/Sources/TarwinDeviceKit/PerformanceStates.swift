// Performance states (DeviceKit.md section 16.5). Pure decision logic: the
// driver publishes the hardware's operating points, the power service sets
// policy, Tarwin sets thermal caps, and the driver performs the register
// writes. This file decides which operating point a selection request
// resolves to.

/// One operating point a device published. `level` orders points by
/// performance: a higher level is more performance at more power. The scale
/// is the device's own (frequency steps, NVMe power states, interconnect
/// widths); only the ordering matters to the selection rule. Levels of one
/// device must be distinct — a publication that cannot order two of its own
/// points cannot be evaluated against a cap.
public struct OperatingPoint: Equatable, Sendable {
  public let level: UInt32

  public init(level: UInt32) {
    self.level = level
  }
}

public enum OperatingPointSelection: Equatable, Sendable {
  /// The highest published point admissible under both ceilings.
  case select(OperatingPoint)
  /// The device published no operating points. Section 16.5 applies only to
  /// devices with performance states, so there is nothing to select; the
  /// driver runs at its boot operating point.
  case noPublishedPoints
  /// The publication cannot be ordered (duplicate levels). A cap cannot be
  /// evaluated against an ambiguous ordering, so no selection is made; the
  /// publication itself is a driver error.
  case ambiguousPublication
}

/// Select the operating point for one device. Both caps are levels on the
/// device's own scale: the power service's policy ceiling and Tarwin's
/// thermal cap. The admissible ceiling is the lower of the two — neither
/// authority can be overridden by the other, because policy expresses power
/// budget and the thermal cap expresses a hardware-safety constraint
/// (Tarwin.md section 26). The selection is the highest published point at
/// or below that ceiling; when even the lowest published point exceeds it,
/// the lowest point is selected, because a device cannot be asked to
/// operate below its own slowest operating point and a running device below
/// the thermal cap is still safer than an undefined one (DV-027).
public func selectOperatingPoint(
  published: [OperatingPoint], policyCeiling: UInt32, thermalCap: UInt32
) -> OperatingPointSelection {
  guard !published.isEmpty else { return .noPublishedPoints }
  var levels = Set<UInt32>()
  for point in published where !levels.insert(point.level).inserted {
    return .ambiguousPublication
  }
  let ceiling = min(policyCeiling, thermalCap)
  let sorted = published.sorted { $0.level < $1.level }
  if let admissible = sorted.last(where: { $0.level <= ceiling }) {
    return .select(admissible)
  }
  return .select(sorted[0])
}
