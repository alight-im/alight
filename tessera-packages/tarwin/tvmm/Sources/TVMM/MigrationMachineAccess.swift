// §24.4 live-migration machine access. The snapshot layer already defines
// the exact stopped-machine surface a host backend owns: page-granular RAM
// access plus opaque stopped CPU and device records. These adapters use that
// same surface for migration, so a machine composer does not grow a second,
// slightly different stopped-state contract. Storage-bearing shapes are
// admitted only with an exact MigrationStoragePlan; silently migrating only
// RAM while leaving a local disk or persistent-memory file behind would
// produce a different machine, not live migration.

/// Source-side access to one stopped or still-running machine through the
/// same memory and stopped-state closures used for snapshots. During precopy
/// the memory closure is the machine's copy-out path and does not require the
/// guest to be stopped; CPU/device closures are invoked only after the
/// caller's stop evidence has been supplied to `stopAndCapture`.
///
/// Revision-one memory/state streams carry RAM and device control state. A
/// shape with local disks or virtio-pmem is admitted only together with the
/// exact storage-transfer plan for those objects. The plan is evidence, not a
/// transfer by itself: the migration composition must run the storage stream
/// to completion before machine preparation may mean ownership of the stopped
/// machine. Storage sizes, backing provenance and shared/local placement are
/// machine identity facts and are carried in the offer's opaque configuration.
public struct MigrationSnapshotSourceAccess {
  public let shape: TvmmSnapshotShape
  public let source: TvmmSnapshotSource
  public let storagePlan: MigrationStoragePlan

  /// Storage-free access. This spelling intentionally remains fail-closed for
  /// disks and persistent memory so an older composer cannot silently migrate
  /// half a machine by omitting the storage argument.
  public init?(shape: TvmmSnapshotShape, source: TvmmSnapshotSource) {
    guard shape.pageShift == 12 || shape.pageShift == 14,
      shape.disks == 0,
      shape.requiredDevices & (UInt64(1) << UInt64(VirtioPmem.fixedPCISlot)) == 0
    else { return nil }
    self.shape = shape
    self.source = source
    storagePlan = .empty
  }

  /// Access for an explicitly storage-transferring machine. `storagePlan`
  /// must account for exactly the disk mask and persistent-memory bit in
  /// `shape`; partial object inventories are refused rather than transferred
  /// as best effort.
  public init?(
    shape: TvmmSnapshotShape, source: TvmmSnapshotSource,
    storagePlan plan: MigrationStoragePlan
  ) {
    guard shape.pageShift == 12 || shape.pageShift == 14,
      plan.matches(shape)
    else { return nil }
    self.shape = shape
    self.source = source
    storagePlan = plan
  }

  /// Read exactly one guest page for a migration frame. The snapshot memory
  /// closure may read runs, but migration's contract is deliberately narrower:
  /// a short or overlong answer is machine-backend failure and emits nothing.
  public func readMemory(_ page: UInt64) -> [UInt8]? {
    guard page < shape.pageCount else { return nil }
    guard let bytes = source.readMemory(page, 1), bytes.count == shape.pageBytes
    else { return nil }
    return bytes
  }

  /// Stopped architectural state of one required vCPU. The index is checked
  /// here as well as by the state emitter so a backend cannot be consulted
  /// for a CPU outside the admitted machine shape.
  public func cpuState(_ index: Int) -> [UInt8]? {
    guard index >= 0, index < shape.cpuCount else { return nil }
    return source.cpuState(index)
  }

  /// Stopped control state of one required machine device. Device indexes
  /// outside the required mask are never queried: querying them could let a
  /// backend invent unrequired state or hide a shape mismatch.
  public func deviceState(_ index: Int) -> [UInt8]? {
    guard index >= 0, index < 64,
      shape.requiredDevices & (UInt64(1) << UInt64(index)) != 0
    else { return nil }
    return source.deviceState(index)
  }

  /// Construct the source transfer for this exact machine shape.
  public func makeTransfer(epoch: UInt64) -> MigrationSourceTransfer? {
    MigrationSourceTransfer(
      epoch: epoch,
      memoryBytes: shape.memoryBytes,
      pageShift: shape.pageShift,
      cpuCount: shape.cpuCount,
      requiredDevices: shape.requiredDevices)
  }

  /// Construct the explicit source-side storage transfer for this machine.
  /// The caller composes it with the same migration epoch and authenticated
  /// storage stream; host backing closures remain outside this adapter because
  /// snapshot access deliberately exposes object capture rather than file I/O.
  public func makeStorageTransfer(epoch: UInt64) -> MigrationStorageSource? {
    MigrationStorageSource(epoch: epoch, plan: storagePlan)
  }
}

/// Destination-side installation access through the same operations a
/// snapshot restore uses. The migration receiver has already authenticated
/// the frame, validated its sequence and proved that its payload shape is
/// page-exact before these closures run; the adapter still validates memory
/// alignment and object indexes because installation is the point at which
/// bytes become machine state.
public struct MigrationSnapshotTargetAccess {
  public let shape: TvmmSnapshotShape
  public let target: TvmmSnapshotTarget
  public let storagePlan: MigrationStoragePlan

  public init?(shape: TvmmSnapshotShape, target: TvmmSnapshotTarget) {
    guard shape.pageShift == 12 || shape.pageShift == 14,
      shape.disks == 0,
      shape.requiredDevices & (UInt64(1) << UInt64(VirtioPmem.fixedPCISlot)) == 0
    else { return nil }
    self.shape = shape
    self.target = target
    storagePlan = .empty
  }

  /// Destination access for an explicitly storage-transferring machine. The
  /// destination object files must exist at the exact byte counts in the plan
  /// before stream installation; this adapter validates identity and shape,
  /// while the backing writer supplied to MigrationStorageReceiver performs
  /// atomic whole-frame writes.
  public init?(
    shape: TvmmSnapshotShape, target: TvmmSnapshotTarget,
    storagePlan plan: MigrationStoragePlan
  ) {
    guard shape.pageShift == 12 || shape.pageShift == 14,
      plan.matches(shape)
    else { return nil }
    self.shape = shape
    self.target = target
    storagePlan = plan
  }

  /// Write one complete contiguous memory run. Migration memory frames are
  /// always page-aligned runs, so a byte offset or byte count that is not
  /// page-exact is machine-shape corruption rather than a partial write.
  /// The snapshot target closure itself remains atomic for the whole array.
  public func writeMemory(_ offset: UInt64, _ bytes: [UInt8]) -> Bool {
    let pageSize = UInt64(shape.pageBytes)
    guard offset & (pageSize - 1) == 0,
      UInt64(bytes.count) & (pageSize - 1) == 0,
      offset < shape.memoryBytes,
      UInt64(bytes.count) <= shape.memoryBytes - offset
    else { return false }
    return target.writeMemory(offset >> UInt64(shape.pageShift), bytes)
  }

  /// Install one stopped CPU or device record in the destination machine.
  /// Finish carries no object and therefore has no installation effect; its
  /// ownership meaning has already been enforced by MigrationStateReceiver.
  public func applyState(_ content: MigrationStateFrameContent) -> Bool {
    switch content {
    case .cpu(let index, let payload):
      guard Int(index) < shape.cpuCount else { return false }
      return target.applyCpu(Int(index), payload)
    case .device(let index, let payload):
      guard index < 64,
        shape.requiredDevices & (UInt64(1) << UInt64(index)) != 0
      else { return false }
      return target.applyDevice(Int(index), payload)
    case .finish:
      return true
    }
  }

  /// Construct the destination transfer for this exact machine shape. A
  /// nonempty storage plan is part of that transfer, so preparation and
  /// positions evidence cannot be complete without its stream finish.
  public func makeTransfer(epoch: UInt64) -> MigrationDestinationTransfer? {
    MigrationDestinationTransfer(
      epoch: epoch,
      memoryBytes: shape.memoryBytes,
      pageShift: shape.pageShift,
      cpuCount: shape.cpuCount,
      requiredDevices: shape.requiredDevices,
      // The empty plan is the legacy storage-free transfer spelling. A
      // nonempty plan must live inside the destination transfer itself so
      // preparation and positions cannot omit its finish evidence.
      storagePlan: storagePlan.objects.isEmpty ? nil : storagePlan)
  }

  /// Construct the exact storage receiver for this destination machine shape.
  /// Machine preparation is incomplete while either this receiver or the
  /// RAM/state transfer is unfinished.
  public func makeStorageReceiver(epoch: UInt64) -> MigrationStorageReceiver? {
    MigrationStorageReceiver(epoch: epoch, plan: storagePlan)
  }
}

/// Validate that an admitted migration plan and the stopped-machine shape a
/// local composer supplied are the same data-plane shape before either
/// adapter is constructed. Architecture and topology are already bound by
/// the offer; this comparison covers the fields MigrationSourceTransfer and
/// MigrationDestinationTransfer actually consume. CPU feature equality is
/// part of the snapshot shape because §24.4 snapshots already carry it, and
/// a mismatched destination-created feature word is never compatible merely
/// because the host could have offered more.
public func migrationShapeMatchesPlan(
  _ shape: TvmmSnapshotShape, plan: MigrationMachinePlan,
  storagePlan: MigrationStoragePlan? = nil
) -> Bool {
  let base = shape.memoryBytes == plan.memoryBytes && shape.pageShift == plan.pageShift
    && shape.cpuCount == plan.presentCpus && shape.requiredDevices == plan.requiredDevices
    && shape.cpuFeatures == plan.featureMask
  guard base else { return false }
  if let storagePlan { return storagePlan.matches(shape) }
  return shape.disks == 0
    && shape.requiredDevices & (UInt64(1) << UInt64(VirtioPmem.fixedPCISlot)) == 0
}

/// Construct source access only when the local stopped-machine shape is the
/// admitted offer's shape. Nil is the fail-closed composition answer: the
/// monitor must not improvise a conversion between machine shapes during
/// migration.
public func migrationSnapshotSourceAccess(
  plan: MigrationMachinePlan,
  shape: TvmmSnapshotShape,
  source: TvmmSnapshotSource,
  storagePlan: MigrationStoragePlan? = nil
) -> MigrationSnapshotSourceAccess? {
  guard migrationShapeMatchesPlan(shape, plan: plan, storagePlan: storagePlan)
  else { return nil }
  if let storagePlan {
    return MigrationSnapshotSourceAccess(
      shape: shape, source: source, storagePlan: storagePlan)
  }
  return MigrationSnapshotSourceAccess(shape: shape, source: source)
}

/// Construct destination installation access only when the machine created
/// for migration exactly matches the admitted offer.
public func migrationSnapshotTargetAccess(
  plan: MigrationMachinePlan,
  shape: TvmmSnapshotShape,
  target: TvmmSnapshotTarget,
  storagePlan: MigrationStoragePlan? = nil
) -> MigrationSnapshotTargetAccess? {
  guard migrationShapeMatchesPlan(shape, plan: plan, storagePlan: storagePlan)
  else { return nil }
  if let storagePlan {
    return MigrationSnapshotTargetAccess(
      shape: shape, target: target, storagePlan: storagePlan)
  }
  return MigrationSnapshotTargetAccess(shape: shape, target: target)
}
