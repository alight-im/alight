import TarwinSched

/// One exact operating point for process CPU-energy accounting. Unlike the
/// scheduler's normalized placement cost, `powerMicrowatts` is the total
/// sustained power of the CPU at `frequencyHz`; multiplying it by run time
/// yields energy. Frequencies outside the certified table are deliberately
/// not interpolated.
public struct SchedulerCPUEnergyPoint: Equatable, Sendable {
  public let frequencyHz: UInt64
  public let powerMicrowatts: UInt32

  @_semantics("tarwin.context.any")
  public init?(frequencyHz: UInt64, powerMicrowatts: UInt32) {
    guard frequencyHz != 0, powerMicrowatts != 0 else { return nil }
    self.frequencyHz = frequencyHz
    self.powerMicrowatts = powerMicrowatts
  }
}

/// The half-open slice of flattened point storage belonging to one CPU. A
/// zero-count slice is explicit absence of firmware energy evidence: time on
/// that CPU is accounted as unmodelled rather than charged at a guessed rate.
public struct SchedulerCPUEnergyRange: Equatable, Sendable {
  public let offset: Int
  public let count: Int

  @_semantics("tarwin.context.any")
  public init(offset: Int, count: Int) {
    self.offset = offset
    self.count = count
  }
}

public enum SchedulerEnergyAccountingFailure: Equatable, Sendable {
  case malformedStorage
  case tooManyCPUs
  case invalidStateRange(cpu: Int)
  case invalidStateModel(cpu: Int)
  case outputStorageTooSmall
}

public enum SchedulerEnergyAccountingBuild: Equatable, Sendable {
  case built(cpuCount: Int, pointCount: Int)
  case refused(SchedulerEnergyAccountingFailure)
}

// Invariant: `PerformanceStateRange` uses unsigned storage, so conversion to
// UInt64 cannot wrap; the sum is checked against the flattened input count
// before the caller uses either endpoint as an index.
@_semantics("tarwin.context.any")
private func validEnergyStateRange(_ range: PerformanceStateRange, count: Int) -> Bool {
  UInt64(range.offset) <= UInt64(count)
    && UInt64(range.count) <= UInt64(count)
    && UInt64(range.offset) + UInt64(range.count) <= UInt64(count)
}

/// Heap-sort one half-open slice of flattened point storage by frequency.
/// Frequency is the semantic ordering key; power breaks ties only so the sort
/// is total before duplicate-frequency validation rejects the table.
// Invariant: `offset` and `count` are validated against `points` by the
// caller. Every swap and read is therefore inside the buffer.
@_semantics("tarwin.context.any")
private func sortSchedulerCPUEnergyPoints(
  _ points: UnsafeMutableBufferPointer<SchedulerCPUEnergyPoint>, offset: Int, count: Int
) {
  func before(_ a: SchedulerCPUEnergyPoint, _ b: SchedulerCPUEnergyPoint) -> Bool {
    if a.frequencyHz != b.frequencyHz { return a.frequencyHz < b.frequencyHz }
    return a.powerMicrowatts < b.powerMicrowatts
  }
  func siftDown(rootStart: Int, heapCount: Int) {
    var root = rootStart
    while true {
      var largest = root
      let left = root * 2 + 1
      let right = left + 1
      if left < heapCount,
        unsafe before(points[offset + largest], points[offset + left])
      { largest = left }
      if right < heapCount,
        unsafe before(points[offset + largest], points[offset + right])
      { largest = right }
      if largest == root { return }
      unsafe points.swapAt(offset + root, offset + largest)
      root = largest
    }
  }
  guard count > 1 else { return }
  var start = count / 2
  while start != 0 {
    start -= 1
    siftDown(rootStart: start, heapCount: count)
  }
  var end = count
  while end > 1 {
    end -= 1
    unsafe points.swapAt(offset, offset + end)
    siftDown(rootStart: 0, heapCount: end)
  }
}

/// Build the per-CPU frequency/power tables needed by section 26.5 process
/// energy accounting from the normalized performance-state tables already
/// built for sections 12.6 and 12.7.
///
/// `cpus` and `normalizedStates` are the same boot inputs and pinned output
/// of `buildPerformanceStateCoordination`. Every CPU range is copied into
/// `points`, sorted once by frequency and described by the corresponding
/// element of `ranges`. The copy is deliberate: placement state records carry
/// capacity and efficiency fields, while accounting hot paths need a dense
/// frequency/power record and must never depend on the layout of the
/// placement model. Input tables shared by CPUs may be shared by the input
/// owner; this function's output is always one compact table per CPU so a
/// later CPU-specific firmware correction cannot retroactively rewrite
/// another CPU's certified evidence.
///
/// Empty input ranges produce empty output ranges. They are the explicit
/// unmodelled-CPU representation, not an error. Duplicate frequencies, zero
/// frequencies and zero power make the whole build fail closed because exact
/// accounting cannot choose between two rates at one observed frequency. If
/// the build refuses, every output byte written so far is scratch and the
/// caller must discard the model as a whole.
///
/// The work is linear in the flattened input plus `s log s` inside each CPU's
/// `s`-state table. It never grows quadratically with machine CPU count.
// Invariant: Every input range is validated against `normalizedStates` before
// reads. Output offsets are accumulated only after proving that the complete
// copied output fits in `points`; output writes are therefore inside `points`
// and every range write is inside `ranges`.
@_semantics("tarwin.context.any")
public func buildSchedulerCPUEnergyAccountingModel(
  cpus: UnsafeBufferPointer<PerformanceCPUInput>,
  normalizedStates: UnsafeBufferPointer<CPUPerformanceState>,
  points: UnsafeMutableBufferPointer<SchedulerCPUEnergyPoint>,
  ranges: UnsafeMutableBufferPointer<SchedulerCPUEnergyRange>
) -> SchedulerEnergyAccountingBuild {
  let cpuCount = cpus.count
  guard cpuCount != 0, ranges.count >= cpuCount else {
    return .refused(.malformedStorage)
  }
  guard cpuCount <= 4_096 else { return .refused(.tooManyCPUs) }

  var requiredPoints = UInt64(0)
  for cpu in cpus.indices {
    let input = unsafe cpus[cpu]
    guard validEnergyStateRange(input.states, count: normalizedStates.count) else {
      return .refused(.invalidStateRange(cpu: cpu))
    }
    requiredPoints += UInt64(input.states.count)
  }
  guard requiredPoints <= UInt64(points.count) else {
    return .refused(.outputStorageTooSmall)
  }

  var outputOffset = 0
  for cpu in cpus.indices {
    let input = unsafe cpus[cpu]
    let inputOffset = Int(input.states.offset)
    let count = Int(input.states.count)
    for index in 0..<count {
      let state = unsafe normalizedStates[inputOffset + index]
      guard let point = SchedulerCPUEnergyPoint(
        frequencyHz: state.frequencyHz, powerMicrowatts: state.powerMicrowatts)
      else { return .refused(.invalidStateModel(cpu: cpu)) }
      unsafe points[outputOffset + index] = point
    }
    unsafe sortSchedulerCPUEnergyPoints(points, offset: outputOffset, count: count)
    if count > 1 {
      for index in 1..<count {
        let previousFrequency = unsafe points[outputOffset + index - 1].frequencyHz
        let frequency = unsafe points[outputOffset + index].frequencyHz
        if previousFrequency == frequency {
          return .refused(.invalidStateModel(cpu: cpu))
        }
      }
    }
    unsafe ranges[cpu] = SchedulerCPUEnergyRange(offset: outputOffset, count: count)
    outputOffset += count
  }

  return .built(cpuCount: cpuCount, pointCount: outputOffset)
}

/// Validated machine-wide CPU energy model behind dispatch and frequency
/// accounting. Storage is caller-pinned and immutable for the machine's
/// lifetime; lookup is a binary search inside the one CPU's static table and
/// is independent of CPU count, process count and accounting history.
///
/// Exactness is the contract: a frequency that is not a certified operating
/// point has no power answer. Callers record that interval as unmodelled CPU
/// time. Interpolating between firmware points would manufacture a power
/// curve the platform never certified and could systematically hide energy
/// consumed at an intermediate or transitional frequency.
@safe
public struct SchedulerCPUEnergyAccountingModel: @unchecked Sendable {
  private let points: UnsafeBufferPointer<SchedulerCPUEnergyPoint>
  private let ranges: UnsafeBufferPointer<SchedulerCPUEnergyRange>
  /// The number of CPUs this model describes.
  public let cpuCount: Int

  /// Validate and pin flattened model storage. `points` is normally the
  /// prefix written by a successful
  /// `buildSchedulerCPUEnergyAccountingModel`; `ranges` is its corresponding
  /// CPU table. Composition may equally pin a model decoded and validated by
  /// platform firmware code, provided every range is sorted ascending by
  /// frequency and has no duplicate operating frequency.
  // Invariant: Validation checks all signed arithmetic before conversion and
  // every range against `points`. Only validated ranges are later rebound.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    points: UnsafeBufferPointer<SchedulerCPUEnergyPoint>,
    ranges: UnsafeBufferPointer<SchedulerCPUEnergyRange>
  ) {
    guard !ranges.isEmpty, ranges.count <= 4_096 else { return nil }
    for cpu in ranges.indices {
      let range = unsafe ranges[cpu]
      guard range.offset >= 0, range.count >= 0,
        range.offset <= points.count,
        range.count <= points.count - range.offset
      else { return nil }
      guard range.count != 0 else { continue }
      let first = range.offset
      guard unsafe points[first].frequencyHz != 0,
        unsafe points[first].powerMicrowatts != 0
      else { return nil }
      if range.count > 1 {
        for index in (first + 1)..<(first + range.count) {
          let previous = unsafe points[index - 1]
          let current = unsafe points[index]
          guard current.frequencyHz != 0, current.powerMicrowatts != 0,
            previous.frequencyHz < current.frequencyHz
          else { return nil }
        }
      }
    }
    unsafe self.points = unsafe points
    unsafe self.ranges = unsafe ranges
    cpuCount = ranges.count
  }

  /// The certified frequency/power table of one CPU, or nil outside the
  /// machine. An empty table is valid and means unmodelled.
  // Invariant: Initialization validated the range arithmetic. When `points`
  // is empty every valid range is empty at offset zero, so no element pointer
  // is formed.
  @_semantics("tarwin.context.any")
  public func frequencyPoints(cpu: Int) -> UnsafeBufferPointer<SchedulerCPUEnergyPoint>? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let range = unsafe ranges[cpu]
    guard let base = unsafe points.baseAddress else {
      guard range.offset == 0, range.count == 0 else { return nil }
      return unsafe UnsafeBufferPointer(start: nil, count: 0)
    }
    return unsafe UnsafeBufferPointer(
      start: base.advanced(by: range.offset), count: range.count)
  }

  /// Exact sustained power at an observed operating frequency. Nil means no
  /// such CPU, no model for it, or a frequency absent from the certified
  /// table; all three are unmodelled evidence rather than license to use a
  /// neighboring rate.
  // Invariant: The returned table was validated and is rebound by
  // `frequencyPoints(cpu:)`; binary search reads only its elements.
  @_semantics("tarwin.context.any")
  public func powerMicrowatts(cpu: Int, frequencyHz: UInt64) -> UInt32? {
    guard let table = unsafe frequencyPoints(cpu: cpu), !table.isEmpty else { return nil }
    var low = 0
    var high = table.count
    while low < high {
      let middle = low + (high - low) / 2
      let frequency = unsafe table[middle].frequencyHz
      if frequency == frequencyHz {
        return unsafe table[middle].powerMicrowatts
      }
      if frequency < frequencyHz {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return nil
  }
}
