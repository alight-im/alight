import TarwinMM

// Swap-file ownership in depth. `SwapFileGeometry` states where bytes lie
// and `SwapLedger` states which fixed publication slots are live; neither is
// sufficient ownership by itself. This governor is the serialized join the
// memory composition uses before write-out: it proves that the ledger was
// provisioned for the file ceiling, reads file occupancy without scanning
// slot history, requests growth before the write batch is sized, and exposes
// only slots inside the currently published file window. The TRFS pager still
// owns the durable file operation; encryption, metadata and ownership remain
// tarwin-mm's.

/// Result of preparing a swap file for one write-out pass.
public enum SwapFileWritePreparation: Equatable, Sendable {
  /// The existing file had enough slack; occupancy is its post-check state.
  case ready(SwapOccupancy)
  /// The backing owner completed the requested extension and the geometry
  /// adopted it before any publication was attempted. Occupancy is measured
  /// in the enlarged file.
  case grew(SwapOccupancy, from: UInt64, to: UInt64)
  /// The ledger capacity is not exactly the file ceiling, or active
  /// ciphertext cannot fit in the published window. This is composition
  /// corruption, never memory pressure; write-out must not proceed.
  case inconsistentGeometry
  /// Growth was required and the backing owner did not complete it. The file
  /// is unchanged and the write batch receives only the slots already free.
  case growthRefused(targetSlots: UInt64)
}

/// The memory owner's constant-time gate over one fixed-stride swap file.
///
/// The ledger is provisioned once for the ceiling because kernel metadata
/// never grows after boot. The file itself starts smaller and grows by
/// publishing more of that fixed slot capacity. Correct composition uses the
/// governor's windows for every write: ledger slot allocation order then
/// stays inside the file, while clone reference retention and restoration
/// never change slot cardinality. No operation here scans slots or file
/// bytes; occupancy and sizing are exact stored counts.
public struct SwapFileGovernor: Equatable, Sendable {
  public let device: SwapDeviceClass
  public private(set) var geometry: SwapFileGeometry

  /// A governor over an already validated geometry. Devices section 13.7
  /// forbids to swap have no governor at all, so a later configuration or
  /// programming mistake cannot accidentally enable write-out on one.
  public init?(device: SwapDeviceClass, geometry: SwapFileGeometry) {
    guard swapConfigured(device: device, geometry: geometry) else { return nil }
    self.device = device
    self.geometry = geometry
  }

  /// Boot construction from total RAM, using decision RC-009's initial size
  /// and ceiling. `stride` is decision RC-008's logical-frame stride for the
  /// machine's page size and tag configuration.
  public init?(device: SwapDeviceClass, stride: UInt64, totalPages: UInt64) {
    let sizing = swapFileSizing(totalPages: totalPages)
    guard let geometry = SwapFileGeometry(
      stride: stride, slots: sizing.initialSlots, ceiling: sizing.ceilingSlots)
    else { return nil }
    self.init(device: device, geometry: geometry)
  }

  /// Exact occupancy of the published file. Nil means the composition's two
  /// fixed capacities do not agree: the ledger must have one record for each
  /// ceiling slot and its allocation window must be exactly this geometry's
  /// published prefix. `usedSlots` counts slots, not object references, so
  /// clone sharing cannot inflate file use.
  public func occupancy(ledger: borrowing SwapLedger) -> SwapOccupancy? {
    guard UInt64(ledger.slotCapacity()) == geometry.ceiling,
      UInt64(ledger.publishedSlotCount()) == geometry.slots
    else { return nil }
    let used = UInt64(ledger.activeSlotCount())
    guard used <= geometry.slots else { return nil }
    return SwapOccupancy(usedSlots: used, freeSlots: geometry.slots - used)
  }

  /// Prepare the file before sizing or executing one write-out batch.
  ///
  /// `extendFile` is the TRFS owner's synchronous durable growth operation.
  /// It receives the target slot count and target byte count, returns true
  /// only after the file backing covers the whole target, and must not
  /// relocate existing ciphertext. The geometry is adopted only after that
  /// success, so a refused or torn extension never makes unbacked slots
  /// writable. The operation is deliberately outside this package: TRFS owns
  /// file extent and durability semantics, while this governor owns when and
  /// how far growth may occur.
  public mutating func prepareWrite(
    ledger: inout SwapLedger,
    extendFile: (UInt64, UInt64) -> Bool
  ) -> SwapFileWritePreparation {
    guard let before = occupancy(ledger: ledger) else { return .inconsistentGeometry }
    let target = swapGrowthTarget(geometry: geometry, freeSlots: before.freeSlots)
    guard target != geometry.slots else { return .ready(before) }
    let (bytes, overflow) = target.multipliedReportingOverflow(by: geometry.stride)
    guard !overflow, extendFile(target, bytes) else { return .growthRefused(targetSlots: target) }
    guard geometry.adoptGrowth(to: target),
      ledger.growPublishedSlots(to: Int(target)), let grown = occupancy(ledger: ledger)
    else { return .inconsistentGeometry }
    return .grew(grown, from: before.freeSlots + before.usedSlots, to: target)
  }

  /// Slots the next write batch may use after preparation. Nil means the
  /// composition is inconsistent; zero means no file slot is currently free.
  public func writeBatchSize(
    owedPages: UInt64, segmentPages: UInt64, ledger: borrowing SwapLedger
  ) -> UInt64? {
    guard let occupancy = occupancy(ledger: ledger) else { return nil }
    return swapBatchSize(
      owedPages: owedPages, freeSlots: occupancy.freeSlots, segmentPages: segmentPages)
  }

  /// Whether a ledger slot is inside the currently published file window.
  /// Restoration does not use this predicate: an active slot inside the
  /// window at publication remains readable even if a later composition
  /// error narrows the window, because shrinking beneath live ciphertext is
  /// forbidden.
  public func publishes(slot: Int) -> Bool {
    slot >= 0 && UInt64(slot) < geometry.slots
  }

  /// The writable fixed-stride window of one slot, or nil when the slot is
  /// outside the published file or the backing image does not cover it. Use
  /// this as the memory provider's `SwapFrameSink`; unpublished ceiling
  /// capacity is never writable merely because ledger metadata exists.
  // Invariant: backing is the caller's swap-file image for this call. The
  // returned window is inside it because geometry arithmetic is checked
  // against its count before a pointer is formed.
  public func writeWindow(
    backing: UnsafeMutableBufferPointer<UInt8>, slot: Int
  ) -> UnsafeMutableBufferPointer<UInt8>? {
    guard publishes(slot: slot) else { return nil }
    return unsafe swapSlotWriteWindow(backing: backing, geometry: geometry, slot: UInt64(slot))
  }

  /// The exact ciphertext input window of one active slot. The byte count is
  /// the publication's compressed length, never the whole stride tail.
  // Invariant: backing is the caller's swap-file image for this call. The
  // returned window is inside it because geometry arithmetic is checked
  // against its count before a pointer is formed.
  public func readWindow(
    backing: UnsafeRawBufferPointer, slot: Int, compressedBytes: Int
  ) -> UnsafeRawBufferPointer? {
    guard slot >= 0 else { return nil }
    return unsafe swapSlotReadWindow(
      backing: backing, geometry: geometry, slot: UInt64(slot),
      compressedBytes: compressedBytes)
  }
}

/// Result of a swap victim rung whose assignment was first passed through
/// swap-file growth and occupancy policy.
public struct GovernedSwapVictimRungReport {
  /// The exact preparation outcome. Growth refusal does not by itself stop
  /// write-out: existing file space remains usable, while the refusal is
  /// preserved as evidence for backing-capacity pressure.
  public var preparation: SwapFileWritePreparation
  /// Published free slots after preparation and before conversion.
  public var freeSlots: UInt64
  /// True when ledger/file geometry disagreement prevented the rung. This is
  /// composition corruption evidence; it is deliberately distinct from the
  /// mechanism's ordinary zero-production exhaustion.
  public var geometryBlocked: Bool
  /// The victim-rung execution report. `rung.assigned` remains the ladder's
  /// original page assignment even when the file cap supplied fewer slots,
  /// so `complete` is false exactly when capacity caused underproduction.
  public var rung: SwapVictimRungReport

  public init(
    preparation: SwapFileWritePreparation, freeSlots: UInt64, geometryBlocked: Bool,
    rung: SwapVictimRungReport
  ) {
    self.preparation = preparation
    self.freeSlots = freeSlots
    self.geometryBlocked = geometryBlocked
    self.rung = rung
  }
}

/// The committed write-out capacity edge of one governed swap rung. This is
/// separate from victim execution because owner-aware conversion needs the
/// same swap ledger inside its batch step: holding the ledger as an inout
/// argument for the whole victim runner would make that correct composition
/// overlapping access. A caller may therefore prepare first, close that
/// ledger access, then execute the victim rung with `fileLimitedPages` while
/// its batch step uses the ledger it owns. `assignedPages` remains the ladder
/// assignment even when file capacity limits the work attempted.
public struct GovernedSwapVictimWritePlan: Equatable, Sendable {
  public var preparation: SwapFileWritePreparation
  public var freeSlots: UInt64
  public var geometryBlocked: Bool
  public var assignedPages: UInt64
  public var fileLimitedPages: UInt64

  public init(
    preparation: SwapFileWritePreparation, freeSlots: UInt64, geometryBlocked: Bool,
    assignedPages: UInt64, fileLimitedPages: UInt64
  ) {
    self.preparation = preparation
    self.freeSlots = freeSlots
    self.geometryBlocked = geometryBlocked
    self.assignedPages = assignedPages
    self.fileLimitedPages = fileLimitedPages
  }
}

/// Measure, grow and cap swap write-out before victim conversion. The result
/// is a plan only: it performs no victim scan and keeps no access to the
/// ledger after returning, so owner-aware batch steps can use that same
/// ledger inside the subsequent victim runner without overlapping access.
public func planGovernedSwapVictimWrite(
  governor: inout SwapFileGovernor,
  ledger: inout SwapLedger,
  pages: UInt64,
  extendFile: (UInt64, UInt64) -> Bool
) -> GovernedSwapVictimWritePlan {
  let preparation = governor.prepareWrite(ledger: &ledger, extendFile: extendFile)
  guard preparation != .inconsistentGeometry,
    let occupancy = governor.occupancy(ledger: ledger)
  else {
    return GovernedSwapVictimWritePlan(
      preparation: preparation, freeSlots: 0, geometryBlocked: true,
      assignedPages: pages, fileLimitedPages: 0)
  }
  let fileLimitedPages = pages < occupancy.freeSlots ? pages : occupancy.freeSlots
  return GovernedSwapVictimWritePlan(
    preparation: preparation, freeSlots: occupancy.freeSlots, geometryBlocked: false,
    assignedPages: pages, fileLimitedPages: fileLimitedPages)
}

/// Execute the victim-ordered swap rung through swap-file ownership policy.
/// This is the production ordering for section 13.7 capacity management:
///
/// 1. read exact ledger/file occupancy without scanning slot history;
/// 2. request and adopt file growth before batch space is committed;
/// 3. cap the ladder assignment to currently published free slots;
/// 4. execute only bounded victim passes through the caller's owner-aware
///    batch step.
///
/// A growth refusal is capacity evidence, not corruption. The rung may use
/// slots that were already published, but it cannot borrow future growth. An
/// inconsistent ledger ceiling blocks conversion entirely because writing
/// beside mismatched ownership geometry could put ciphertext outside the
/// file. Actual conversion, revocation and backing-transfer evidence remain
/// in `rung`; this wrapper adds no extra scan, retry loop or hidden quantum.
/// Owner-aware compositions whose batch step itself needs the swap ledger use
/// `planGovernedSwapVictimWrite` first and then run the victim step after that
/// ledger access has closed, avoiding overlapping inout access.
public func executeGovernedSwapVictimRung(
  governor: inout SwapFileGovernor,
  ledger: inout SwapLedger,
  directory: inout CompressedPoolDirectory,
  thresholds: ColdnessThresholds,
  pages: UInt64,
  extendFile: (UInt64, UInt64) -> Bool,
  step: SwapVictimBatchStep
) -> GovernedSwapVictimRungReport {
  let plan = planGovernedSwapVictimWrite(
    governor: &governor, ledger: &ledger, pages: pages, extendFile: extendFile)
  var empty = SwapVictimRungReport()
  empty.assigned = pages
  guard !plan.geometryBlocked, plan.fileLimitedPages != 0 else {
    return GovernedSwapVictimRungReport(
      preparation: plan.preparation, freeSlots: plan.freeSlots,
      geometryBlocked: plan.geometryBlocked, rung: empty)
  }
  var rung = executeSwapVictimRung(
    directory: &directory, thresholds: thresholds, pages: plan.fileLimitedPages,
    step: step)
  rung.assigned = pages
  return GovernedSwapVictimRungReport(
    preparation: plan.preparation, freeSlots: plan.freeSlots,
    geometryBlocked: false, rung: rung)
}
