import TarwinSchedEnergy

/// Copy the scheduler's validated section 26.5 CPU-energy evidence into
/// caller-pinned scheduler-native storage.
///
/// Firmware decode and normalized boot tables may be transient even though
/// dispatch-time energy accounting needs one immutable model for the kernel's
/// lifetime. This is the composition edge that pins exactly the certified
/// facts already validated in `source`: exact frequency and sustained-power
/// operating points, per CPU. No frequency is interpolated, merged, reordered
/// or borrowed from a neighboring CPU.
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
  points: UnsafeMutableBufferPointer<SchedulerCPUEnergyPoint>,
  ranges: UnsafeMutableBufferPointer<SchedulerCPUEnergyRange>
) -> SchedulerCPUEnergyAccountingModel? {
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
      unsafe points[outputOffset + index] = unsafe table[index]
    }
    unsafe ranges[cpu] = SchedulerCPUEnergyRange(offset: outputOffset, count: table.count)
    outputOffset += table.count
  }

  let pointPrefix = unsafe UnsafeBufferPointer(
    start: points.baseAddress, count: requiredPoints)
  let rangePrefix = unsafe UnsafeBufferPointer(
    start: ranges.baseAddress, count: source.cpuCount)
  return unsafe SchedulerCPUEnergyAccountingModel(points: pointPrefix, ranges: rangePrefix)
}

/// A hosted boot-owned copy of the scheduler's exact CPU-energy accounting
/// model, pinned in scheduler-native storage.
///
/// The flattened point storage and per-CPU range storage must remain at one
/// address for as long as any CPU's dispatch or frequency boundary can read
/// the model. This object owns that storage. It sizes its copy exactly from
/// the source before copying, so an undersized publication buffer is
/// impossible; failure means only that the already validated scheduler input
/// cannot be represented again in the pinned output.
///
/// `model` is a small copyable handle into the owned tables. Owners must keep
/// this object for as long as `model` is installed in the scheduler
/// composition; releasing it while energy accounting may still read the
/// tables is a composition lifetime violation.
public final class HostedKernelCPUEnergyModelCopy: @unchecked Sendable {
  /// CPUs described by the copied model.
  public let cpuCount: Int
  /// Flattened certified points copied. This excludes empty per-CPU tables,
  /// which remain explicit unmodelled evidence.
  public let pointCount: Int

  private let pointStorage: UnsafeMutableBufferPointer<SchedulerCPUEnergyPoint>
  private let rangeStorage: UnsafeMutableBufferPointer<SchedulerCPUEnergyRange>
  private let modelValue: SchedulerCPUEnergyAccountingModel

  private init(
    cpuCount: Int, pointCount: Int,
    pointStorage: UnsafeMutableBufferPointer<SchedulerCPUEnergyPoint>,
    rangeStorage: UnsafeMutableBufferPointer<SchedulerCPUEnergyRange>,
    modelValue: SchedulerCPUEnergyAccountingModel
  ) {
    self.cpuCount = cpuCount
    self.pointCount = pointCount
    self.pointStorage = pointStorage
    self.rangeStorage = rangeStorage
    self.modelValue = modelValue
  }

  /// Pin one exact copy of `source`, or nil when its certified records cannot
  /// form a validated scheduler-native model in owned storage. The operation
  /// is boot-time work linear in the flattened point count; no lookup or
  /// dispatch path repeats it.
  public static func pinCopy(
    of source: borrowing SchedulerCPUEnergyAccountingModel
  ) -> HostedKernelCPUEnergyModelCopy? {
    guard source.cpuCount > 0 else { return nil }
    var requiredPoints = 0
    for cpu in 0..<source.cpuCount {
      guard let table = unsafe source.frequencyPoints(cpu: cpu) else { return nil }
      guard table.count <= Int.max - requiredPoints else { return nil }
      requiredPoints += table.count
    }

    let pointStorage = UnsafeMutableBufferPointer<SchedulerCPUEnergyPoint>.allocate(
      capacity: requiredPoints)
    if requiredPoints != 0,
      let point = SchedulerCPUEnergyPoint(frequencyHz: 1, powerMicrowatts: 1)
    {
      pointStorage.initialize(repeating: point)
    }
    let rangeStorage = UnsafeMutableBufferPointer<SchedulerCPUEnergyRange>.allocate(
      capacity: source.cpuCount)
    rangeStorage.initialize(repeating: SchedulerCPUEnergyRange(offset: 0, count: 0))

    guard let model = unsafe copySchedulerCPUEnergyAccountingModel(
      source, points: pointStorage, ranges: rangeStorage)
    else {
      rangeStorage.deinitialize()
      rangeStorage.deallocate()
      pointStorage.deinitialize()
      pointStorage.deallocate()
      return nil
    }
    return HostedKernelCPUEnergyModelCopy(
      cpuCount: source.cpuCount, pointCount: requiredPoints,
      pointStorage: pointStorage, rangeStorage: rangeStorage,
      modelValue: model)
  }

  /// The validated scheduler-native model handle an owner returns from
  /// `energyModels()`. Copying the handle copies no table storage; the
  /// flattened points and ranges remain owned by this object.
  public var model: SchedulerCPUEnergyAccountingModel { modelValue }

  deinit {
    rangeStorage.deinitialize()
    rangeStorage.deallocate()
    pointStorage.deinitialize()
    pointStorage.deallocate()
  }
}
