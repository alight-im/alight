import TarwinSchedEnergy

/// A hosted boot-owned section 26.5 process-energy composition.
///
/// The scheduler dispatch adapter needs three pieces of fixed storage with
/// exactly the same lifetime: the run book shared by CPUs, the serialized
/// object-owner tables, and the validated CPU-energy model. This object pins
/// all three as one hosted object graph. The model is derived from the
/// scheduler tables already built from hosted operating-point evidence, so
/// frequency selection, wake placement and process-energy accounting cannot
/// drift onto independently invented power numbers.
///
/// Construction is boot-time allocation and copying. Dispatch, frequency and
/// battery-reporting paths use the pinned handles and never repeat it. The
/// object must remain alive for as long as any scheduler CPU can use
/// `runBook` or `model`; releasing it while a CPU may still dispatch is a
/// composition lifetime violation.
public final class HostedKernelEnergyComposition: @unchecked Sendable {
  /// Process accounts the pinned owner table can hold.
  public let accountCapacity: Int
  /// Per-context driver counters the pinned owner table can hold.
  public let counterCapacity: Int
  /// CPUs described by the run book and energy model.
  public let cpuCount: Int
  /// Flattened certified frequency/power points in the pinned model. Empty
  /// per-CPU tables are excluded and remain explicit unmodelled evidence.
  public let pointCount: Int

  /// The machine-wide run book installed in each CPU's dispatch adapter.
  public let runBook: SchedulerEnergyRunBook

  private let modelCopy: HostedKernelCPUEnergyModelCopy
  private let runMemory: UnsafeMutableRawBufferPointer
  private let accountSlots: UnsafeMutableBufferPointer<SchedulerEnergyOwnerAccountSlot>
  private let counterSlots: UnsafeMutableBufferPointer<SchedulerEnergyCounterSlot>
  private let ownerStorage: UnsafeMutablePointer<SchedulerEnergyAccountOwner>

  private init(
    accountCapacity: Int, counterCapacity: Int, cpuCount: Int, pointCount: Int,
    runBook: SchedulerEnergyRunBook, modelCopy: HostedKernelCPUEnergyModelCopy,
    runMemory: UnsafeMutableRawBufferPointer,
    accountSlots: UnsafeMutableBufferPointer<SchedulerEnergyOwnerAccountSlot>,
    counterSlots: UnsafeMutableBufferPointer<SchedulerEnergyCounterSlot>,
    ownerStorage: UnsafeMutablePointer<SchedulerEnergyAccountOwner>
  ) {
    self.accountCapacity = accountCapacity
    self.counterCapacity = counterCapacity
    self.cpuCount = cpuCount
    self.pointCount = pointCount
    self.runBook = runBook
    self.modelCopy = modelCopy
    self.runMemory = runMemory
    self.accountSlots = accountSlots
    self.counterSlots = counterSlots
    self.ownerStorage = ownerStorage
  }

  /// Pin one complete process-energy composition over `tables`, or nil when
  /// the tables cannot form exact certified accounting evidence or the fixed
  /// owner/run-book geometry is malformed. `id` is the kernel-private object
  /// owner's namespace and must be nonzero. `counterCapacity` may be zero on
  /// a machine that has no trusted per-context driver-energy counters.
  ///
  /// The hosted operating-point tables are first converted with
  /// `buildEnergyAccountingModel` into scheduler-native exact frequency/power
  /// tables and then copied into `HostedKernelCPUEnergyModelCopy` storage.
  /// The temporary conversion arrays never escape; the published model reads
  /// only memory owned by this composition.
  public static func pin(
    id: UInt64, accountCapacity: Int, counterCapacity: Int,
    tables: HostedKernelSchedulerTables
  ) -> HostedKernelEnergyComposition? {
    let cpuCount = tables.cpuCount
    let expectedPoints = tables.energyAccountingPointCount
    guard id != 0, accountCapacity > 0, counterCapacity >= 0, cpuCount > 0,
      let fillPoint = SchedulerCPUEnergyPoint(frequencyHz: 1, powerMicrowatts: 1),
      let runBytes = SchedulerEnergyRunBook.byteCount(
        accountCount: accountCapacity, cpuCount: cpuCount)
    else { return nil }

    var convertedPoints = [SchedulerCPUEnergyPoint](repeating: fillPoint, count: expectedPoints)
    var convertedRanges = [SchedulerCPUEnergyRange](
      repeating: SchedulerCPUEnergyRange(offset: 0, count: 0), count: cpuCount)
    let build = convertedPoints.withUnsafeMutableBufferPointer { points in
      convertedRanges.withUnsafeMutableBufferPointer { ranges in
        tables.buildEnergyAccountingModel(points: points, ranges: ranges)
      }
    }
    guard case .built(let builtCPUs, let builtPoints) = build,
      builtCPUs == cpuCount, builtPoints == expectedPoints
    else { return nil }

    let copiedModel: HostedKernelCPUEnergyModelCopy? = convertedPoints.withUnsafeBufferPointer {
      points in
      convertedRanges.withUnsafeBufferPointer { ranges in
        guard let source = unsafe SchedulerCPUEnergyAccountingModel(
          points: points, ranges: ranges)
        else { return nil }
        return HostedKernelCPUEnergyModelCopy.pinCopy(of: source)
      }
    }
    guard let modelCopy = copiedModel else { return nil }

    let runMemory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: runBytes, alignment: 64)
    let accountSlots = UnsafeMutableBufferPointer<SchedulerEnergyOwnerAccountSlot>.allocate(
      capacity: accountCapacity)
    accountSlots.initialize(repeating: SchedulerEnergyOwnerAccountSlot())
    let counterSlots = UnsafeMutableBufferPointer<SchedulerEnergyCounterSlot>.allocate(
      capacity: counterCapacity)
    counterSlots.initialize(repeating: SchedulerEnergyCounterSlot())
    let ownerStorage = UnsafeMutablePointer<SchedulerEnergyAccountOwner>.allocate(capacity: 1)
    var ownerInitialized = false
    var complete = false
    defer {
      if !complete {
        if ownerInitialized { ownerStorage.deinitialize(count: 1) }
        ownerStorage.deallocate()
        counterSlots.deinitialize()
        counterSlots.deallocate()
        accountSlots.deinitialize()
        accountSlots.deallocate()
        runMemory.deallocate()
      }
    }

    guard let runBook = unsafe SchedulerEnergyRunBook(
      id: id, memory: runMemory, accountCount: accountCapacity, cpuCount: cpuCount),
      let owner = unsafe SchedulerEnergyAccountOwner(
        id: id, accounts: accountSlots, counters: counterSlots, runs: runBook)
    else { return nil }
    ownerStorage.initialize(to: owner)
    ownerInitialized = true

    complete = true
    return HostedKernelEnergyComposition(
      accountCapacity: accountCapacity, counterCapacity: counterCapacity,
      cpuCount: cpuCount, pointCount: expectedPoints,
      runBook: runBook, modelCopy: modelCopy,
      runMemory: runMemory, accountSlots: accountSlots,
      counterSlots: counterSlots, ownerStorage: ownerStorage)
  }

  /// The validated scheduler-native CPU-energy model installed in dispatch
  /// adapters. Copying this handle copies no table storage; the model tables
  /// remain owned by this composition.
  public var model: SchedulerCPUEnergyAccountingModel { modelCopy.model }

  /// The run book for one composed CPU, or nil outside the machine. The same
  /// machine-wide book is intentionally returned for every valid CPU: its
  /// storage is per-CPU internally, while the adapter receives the CPU index
  /// separately.
  @_semantics("tarwin.context.any")
  public func energyRunBook(on cpu: Int) -> SchedulerEnergyRunBook? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return runBook
  }

  /// Run one serialized object-owner operation against the pinned account
  /// owner. This method deliberately does not take a lock: process-object
  /// lifetime and battery-export serialization belong to the kernel object
  /// owner, and exact instant sampling additionally requires the scheduler
  /// serialization documented by `SchedulerEnergyAccountOwner` and
  /// `KernelScheduler.sampleEnergyAccount`.
  // Invariant: the owner value itself is noncopyable and remains pinned here;
  // only the duration of `body` receives mutable access to it.
  public func withAccountOwner<Result>(
    _ body: (inout SchedulerEnergyAccountOwner) throws -> Result
  ) rethrows -> Result {
    try body(&ownerStorage.pointee)
  }

  deinit {
    ownerStorage.deinitialize(count: 1)
    ownerStorage.deallocate()
    counterSlots.deinitialize()
    counterSlots.deallocate()
    accountSlots.deinitialize()
    accountSlots.deallocate()
    runMemory.deallocate()
  }
}

/// A hosted kernel owner that pins the section 26.5 process-energy
/// composition as part of boot. Supplying the composition installs the
/// scheduler platform's fixed run book and validated machine-wide energy
/// model without every owner copying the nil-invalidation and per-CPU range
/// rules. The owner still answers `energyAccount(thread:)`: the mapping from
/// a scheduling subject to its process object belongs to the kernel object
/// graph, never to this fixed storage composition.
public protocol HostedKernelEnergyOwner: HostedKernelSchedulerOwner {
  /// Boot-owned process-energy storage and model whose lifetime covers every
  /// scheduler CPU.
  static var energyComposition: HostedKernelEnergyComposition { get }
}

extension HostedKernelEnergyOwner {
  @_semantics("tarwin.context.any")
  public static func energyRunBook(on cpu: Int) -> SchedulerEnergyRunBook? {
    energyComposition.energyRunBook(on: cpu)
  }

  @_semantics("tarwin.context.any")
  public static func energyModels() -> SchedulerCPUEnergyAccountingModel? {
    energyComposition.model
  }
}
