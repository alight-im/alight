/// One exact CPU operating point used by process-energy accounting. Power is
/// total CPU power at this frequency in microwatts. Unlike the scheduler's
/// normalized least-energy placement cost, this is the measured/calibrated
/// rate needed to answer joules consumed over time.
public struct CPUEnergyPoint: Equatable, Sendable {
  public let frequencyHz: UInt64
  public let powerMicrowatts: UInt32

  public init?(frequencyHz: UInt64, powerMicrowatts: UInt32) {
    guard frequencyHz != 0, powerMicrowatts != 0 else { return nil }
    self.frequencyHz = frequencyHz
    self.powerMicrowatts = powerMicrowatts
  }
}

/// The half-open slice `start ..< start + count` of a flat energy-point table
/// belonging to one CPU. Separate CPUs may share one slice when they have the
/// same certified operating points; the table is immutable after validation.
public struct CPUEnergyRange: Equatable, Sendable {
  public let start: Int
  public let count: Int

  public init?(start: Int, count: Int) {
    guard start >= 0, count >= 0 else { return nil }
    self.start = start
    self.count = count
  }
}

/// Sort one caller-pinned energy-point slice by frequency at boot or firmware
/// discovery time. The operation is in-place, allocating nothing; dispatch and
/// frequency-change paths never sort. Ties in frequency are ordered by power
/// only to make duplicate detection deterministic after sorting.
public func sortCPUEnergyPoints(_ points: UnsafeMutableBufferPointer<CPUEnergyPoint>) {
  func before(_ lhs: CPUEnergyPoint, _ rhs: CPUEnergyPoint) -> Bool {
    lhs.frequencyHz == rhs.frequencyHz
      ? lhs.powerMicrowatts < rhs.powerMicrowatts
      : lhs.frequencyHz < rhs.frequencyHz
  }
  func siftDown(_ rootStart: Int, heapCount: Int) {
    var root = rootStart
    while true {
      var largest = root
      let left = root * 2 + 1
      let right = left + 1
      if left < heapCount, before(points[largest], points[left]) { largest = left }
      if right < heapCount, before(points[largest], points[right]) { largest = right }
      guard largest != root else { return }
      let temporary = points[root]
      points[root] = points[largest]
      points[largest] = temporary
      root = largest
    }
  }

  let count = points.count
  guard count > 1 else { return }
  if count >= 2 {
    var parent = (count - 2) / 2
    while true {
      siftDown(parent, heapCount: count)
      if parent == 0 { break }
      parent -= 1
    }
  }
  var heapCount = count
  while heapCount > 1 {
    heapCount -= 1
    let temporary = points[0]
    points[0] = points[heapCount]
    points[heapCount] = temporary
    siftDown(0, heapCount: heapCount)
  }
}

/// Validated per-CPU energy-model lookup over caller-pinned fixed tables.
/// Each CPU's range is sorted ascending by frequency and contains no duplicate
/// operating frequency. A zero-count range means the platform supplied no
/// certified model for that CPU; time on it is accounted as unmodelled rather
/// than being attributed to an invented rate. Ranges may overlap to share one
/// cluster's certified table, and no lookup allocates or scans other CPUs.
public struct CPUEnergyModelSet: ~Copyable {
  private let points: UnsafeBufferPointer<CPUEnergyPoint>
  private let ranges: UnsafeBufferPointer<CPUEnergyRange>
  public var cpuCount: Int { ranges.count }

  /// `points` and `ranges` must be initialized, pinned and immutable for the
  /// model set's lifetime. Validation is a boot/composition-time operation;
  /// use `sortCPUEnergyPoints` before this if firmware supplied unordered
  /// operating points. Disjoint ranges may be sorted independently and an
  /// exactly shared range is sorted once. A partially overlapping range must
  /// already satisfy the same ascending-frequency order as its overlap:
  /// independently reordering overlapping slices would be ambiguous.
  public init?(
    points: UnsafeBufferPointer<CPUEnergyPoint>, ranges: UnsafeBufferPointer<CPUEnergyRange>
  ) {
    guard !ranges.isEmpty else { return nil }
    for range in ranges {
      guard range.start <= points.count, range.count <= points.count - range.start
      else { return nil }
      guard range.count != 0 else { continue }
      var previous = points[range.start].frequencyHz
      guard previous != 0, points[range.start].powerMicrowatts != 0 else { return nil }
      for index in 1..<range.count {
        let point = points[range.start + index]
        guard point.frequencyHz > previous, point.powerMicrowatts != 0 else { return nil }
        previous = point.frequencyHz
      }
    }
    self.points = points
    self.ranges = ranges
  }

  /// Exact calibrated power for one observed CPU frequency. Frequency-change
  /// accounting must not interpolate or reuse a neighbor: if the platform
  /// reports a frequency absent from the certified model, the ledger records
  /// the interval as unmodelled CPU time. Binary search keeps the lookup
  /// logarithmic in that CPU's static operating-point count and independent
  /// of every other CPU and of accounting history.
  public func powerMicrowatts(cpu: Int, frequencyHz: UInt64) -> UInt32? {
    guard cpu >= 0, cpu < ranges.count, frequencyHz != 0 else { return nil }
    let range = ranges[cpu]
    var low = range.start
    var high = range.start + range.count
    while low < high {
      let middle = low + (high - low) / 2
      let point = points[middle]
      if point.frequencyHz == frequencyHz { return point.powerMicrowatts }
      if point.frequencyHz < frequencyHz {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return nil
  }
}

extension EnergyLedger {
  /// Dispatch/frequency hook using the validated static CPU energy model.
  /// This is the normal kernel composition path; the closure form remains for
  /// conformance doubles and platform bring-up before the certified model is
  /// decoded. Unknown CPUs or frequencies remain unmodelled exactly as with an
  /// explicit model closure.
  public mutating func switchCPU(
    _ cpu: Int, at now: UInt64, to next: EnergyAccount?,
    frequencyHz: UInt64, energyModels: borrowing CPUEnergyModelSet
  ) -> Bool {
    switchCPU(cpu, at: now, to: next, frequencyHz: frequencyHz) { index, hz in
      energyModels.powerMicrowatts(cpu: index, frequencyHz: hz)
    }
  }
}

extension EnergyRunBook {
  /// `switchCPU` with the validated firmware model.
  public func switchCPU(
    _ cpu: Int, at now: UInt64, to next: EnergyAccount?, frequencyHz: UInt64,
    energyModels: borrowing CPUEnergyModelSet
  ) -> Bool {
    switchCPU(cpu, at: now, to: next, frequencyHz: frequencyHz) { index, hz in
      energyModels.powerMicrowatts(cpu: index, frequencyHz: hz)
    }
  }
}
