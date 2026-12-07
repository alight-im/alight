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

/// A hosted boot-owned copy of the scheduler's exact CPU-energy accounting
/// model, pinned in the shape `HostedKernelSchedulerOwner.energyModels`
/// requires.
///
/// Target kernels normally pin their boot tables in the kernel image or boot
/// allocator. The hosted kernel may allocate, but the owner boundary still
/// needs one stable object graph: the flattened point storage, per-CPU range
/// storage and the validated `CPUEnergyModelSet` record must all remain at
/// one address for the scheduler's lifetime. This object is that graph. It
/// sizes its copy exactly from the source before copying, so an undersized
/// publication buffer is impossible; failure means only that the already
/// validated scheduler input cannot be represented by the power model.
///
/// The copy owns its storage. Owners must keep this object for as long as
/// `models` is installed in the scheduler composition; releasing it while a
/// CPU may still dispatch is a composition lifetime violation.
public final class HostedKernelCPUEnergyModelCopy: @unchecked Sendable {
  /// CPUs described by the copied model.
  public let cpuCount: Int
  /// Flattened certified points copied. This excludes empty per-CPU tables,
  /// which remain explicit unmodelled evidence.
  public let pointCount: Int

  private let pointStorage: UnsafeMutableBufferPointer<CPUEnergyPoint>
  private let rangeStorage: UnsafeMutableBufferPointer<CPUEnergyRange>
  private let modelStorage: UnsafeMutablePointer<CPUEnergyModelSet>

  private init(
    cpuCount: Int, pointCount: Int,
    pointStorage: UnsafeMutableBufferPointer<CPUEnergyPoint>,
    rangeStorage: UnsafeMutableBufferPointer<CPUEnergyRange>,
    modelStorage: UnsafeMutablePointer<CPUEnergyModelSet>
  ) {
    self.cpuCount = cpuCount
    self.pointCount = pointCount
    self.pointStorage = pointStorage
    self.rangeStorage = rangeStorage
    self.modelStorage = modelStorage
  }

  /// Pin one exact copy of `source`, or nil when its certified records cannot
  /// form a power-package model. The operation is boot-time work linear in
  /// the flattened point count; no lookup or dispatch path repeats it.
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

    let pointStorage = UnsafeMutableBufferPointer<CPUEnergyPoint>.allocate(
      capacity: requiredPoints)
    if requiredPoints != 0,
      let point = CPUEnergyPoint(frequencyHz: 1, powerMicrowatts: 1)
    {
      pointStorage.initialize(repeating: point)
    }
    let rangeStorage = UnsafeMutableBufferPointer<CPUEnergyRange>.allocate(
      capacity: source.cpuCount)
    if let empty = CPUEnergyRange(start: 0, count: 0) {
      rangeStorage.initialize(repeating: empty)
    }
    let modelStorage = UnsafeMutablePointer<CPUEnergyModelSet>.allocate(capacity: 1)

    func releaseStorage(modelInitialized: Bool) {
      if modelInitialized { modelStorage.deinitialize(count: 1) }
      modelStorage.deallocate()
      rangeStorage.deinitialize()
      rangeStorage.deallocate()
      pointStorage.deinitialize()
      pointStorage.deallocate()
    }

    guard let model = unsafe copySchedulerCPUEnergyAccountingModel(
      source, points: pointStorage, ranges: rangeStorage)
    else {
      releaseStorage(modelInitialized: false)
      return nil
    }
    modelStorage.initialize(to: model)
    return HostedKernelCPUEnergyModelCopy(
      cpuCount: source.cpuCount, pointCount: requiredPoints,
      pointStorage: pointStorage, rangeStorage: rangeStorage,
      modelStorage: modelStorage)
  }

  /// The pinned model pointer an owner returns from `energyModels()`. The
  /// pointer is stable because the model record is separately pinned; it is
  /// never the address of a Swift class property whose storage ownership is
  /// less explicit.
  public var models: UnsafePointer<CPUEnergyModelSet> {
    UnsafePointer(modelStorage)
  }

  deinit {
    modelStorage.deinitialize(count: 1)
    modelStorage.deallocate()
    rangeStorage.deinitialize()
    rangeStorage.deallocate()
    pointStorage.deinitialize()
    pointStorage.deallocate()
  }
}
