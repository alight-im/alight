import TarwinPower
import TarwinSchedEnergy

/// Copy the scheduler's validated section 26.5 CPU-energy evidence into the
/// power package's process-accounting model type.
///
/// The two model types are deliberately separate across the scheduler/power
/// package boundary, but they are two representations of the same certified
/// firmware fact: exact frequency and sustained-power operating points. This
/// is the composition edge that keeps them from being independently invented.
/// It copies the exact per-CPU tables of an already validated
/// `SchedulerCPUEnergyAccountingModel` into caller-pinned power-model storage
/// and then validates that storage as a `CPUEnergyModelSet` before publishing
/// it. No frequency is interpolated, merged, reordered or borrowed from a
/// neighboring CPU.
///
/// Empty CPU tables remain empty and therefore unmodelled. Output storage
/// must hold every CPU range and every copied point; undersized, malformed or
/// invalid storage returns nil and every byte already written is composition
/// scratch. The copy is a boot-time operation linear in the number of
/// certified points. Runtime dispatch and frequency accounting use the
/// validated model's per-CPU binary search and never repeat this copy.
// Invariant: Output indexes are accumulated only after proving that all
// points and ranges fit. Every write is therefore inside the caller-provided
// buffers; inputs are read only through the validated scheduler model's own
// bounded table accessor.
@_semantics("tarwin.context.any")
@unsafe public func copySchedulerCPUEnergyAccountingModel(
  _ source: borrowing SchedulerCPUEnergyAccountingModel,
  points: UnsafeMutableBufferPointer<CPUEnergyPoint>,
  ranges: UnsafeMutableBufferPointer<CPUEnergyRange>
) -> CPUEnergyModelSet? {
  guard source.cpuCount > 0, ranges.count >= source.cpuCount else { return nil }
  var requiredPoints = 0
  for cpu in 0..<source.cpuCount {
    guard let table = unsafe source.frequencyPoints(cpu: cpu) else { return nil }
    guard table.count <= points.count - requiredPoints else { return nil }
    requiredPoints += table.count
  }

  var outputOffset = 0
  for cpu in 0..<source.cpuCount {
    guard let table = unsafe source.frequencyPoints(cpu: cpu) else { return nil }
    for index in 0..<table.count {
      let sourcePoint = unsafe table[index]
      guard let point = CPUEnergyPoint(
        frequencyHz: sourcePoint.frequencyHz,
        powerMicrowatts: sourcePoint.powerMicrowatts)
      else { return nil }
      unsafe points[outputOffset + index] = point
    }
    guard let range = CPUEnergyRange(start: outputOffset, count: table.count)
    else { return nil }
    unsafe ranges[cpu] = range
    outputOffset += table.count
  }

  let pointPrefix = unsafe UnsafeBufferPointer(
    start: points.baseAddress, count: requiredPoints)
  let rangePrefix = unsafe UnsafeBufferPointer(
    start: ranges.baseAddress, count: source.cpuCount)
  return unsafe CPUEnergyModelSet(points: pointPrefix, ranges: rangePrefix)
}
