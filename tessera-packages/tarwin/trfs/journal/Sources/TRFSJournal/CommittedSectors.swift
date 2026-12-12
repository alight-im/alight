/// The binding of a reserved extent to one writable mount incarnation. TRFS
/// reserved extents are the single exception to copy-on-write sector use:
/// their bytes are outside every snapshot and may be rewritten in place, but
/// only inside the committed extent bounds and only by the mount that looked
/// the extent up.
public struct TRFSJournalExtentLease: Equatable {
  public let first: UInt64
  public let sectors: UInt64
  public let mount: UInt64

  public init(first: UInt64, sectors: UInt64, mount: UInt64) {
    self.first = first
    self.sectors = sectors
    self.mount = mount
  }

  public var end: UInt64 { first &+ sectors }

  public var wellFormed: Bool {
    first >= 2 && sectors != 0 && sectors <= UInt64.max - first
  }

  public func contains(_ sector: UInt64) -> Bool {
    wellFormed && sector >= first && sector < end
  }
}

/// Append-only committed-sector admission. This value is the allocator-side
/// proof of the v1 rule that committed sectors are never recycled: a normal
/// metadata, index or data write may occupy only the next sector of the open
/// transaction, and the committed high-water mark moves only when publication
/// succeeds. Sectors written by a transaction that never publishes remain
/// unreachable and the next transaction starts at the same committed tail, so
/// rewriting them cannot disturb any snapshot.
public struct TRFSJournalCommittedSectors {
  public let volumeSectors: UInt64
  public private(set) var highWater: UInt64
  public private(set) var transactionStart: UInt64?
  public private(set) var transactionNext: UInt64

  public init?(volumeSectors: UInt64, highWater: UInt64) {
    guard volumeSectors >= 4, highWater >= 2, highWater <= volumeSectors else { return nil }
    self.volumeSectors = volumeSectors
    self.highWater = highWater
    self.transactionNext = highWater
  }

  public var transactionActive: Bool { transactionStart != nil }
  public var full: Bool { highWater == volumeSectors }

  /// Start at the committed tail. Starting fresh there is what makes rewrite
  /// of sectors left by an interrupted transaction safe: no anchor names them.
  @discardableResult
  public mutating func beginTransaction() -> Bool {
    guard transactionStart == nil else { return false }
    transactionStart = highWater
    transactionNext = highWater
    return true
  }

  /// Allocate the next append sector. The caller writes it immediately; if
  /// that write fails the transaction is abandoned as a whole, so no hole in
  /// the append order can later become visible as partially written state.
  public mutating func allocateAppend() -> UInt64? {
    guard transactionStart != nil, transactionNext >= 2, transactionNext < volumeSectors else {
      return nil
    }
    let sector = transactionNext
    transactionNext += 1
    return sector
  }

  /// Allocate a mutable reserved extent in the same append order. It becomes
  /// committed allocation only when the transaction publishes; before then it
  /// is exactly as unreachable as the transaction's other sectors.
  public mutating func allocateExtent(sectors: UInt64, mount: UInt64) -> TRFSJournalExtentLease? {
    guard transactionStart != nil, sectors != 0, sectors <= volumeSectors,
      transactionNext >= 2, transactionNext <= volumeSectors - sectors
    else { return nil }
    let lease = TRFSJournalExtentLease(first: transactionNext, sectors: sectors, mount: mount)
    transactionNext += sectors
    return lease
  }

  /// Open a reserved extent recorded by the committed head for a fresh mount
  /// incarnation. The journal does not interpret namespace records: as with
  /// head verification in recovery, the record layer supplies the exact
  /// proof callback. This routine still contributes the storage-ordering
  /// half of admission — well-formed nonzero bounds wholly below the
  /// committed high-water mark — before binding those bounds to `mount`.
  /// That admission is constant-time; the cost of authenticating the record
  /// proof belongs to the record layer's index, not this arithmetic. A
  /// forked head that does not name the extent must therefore keep it
  /// closed even though its sectors remain committed allocation forever.
  public func openReservedExtent(
    first: UInt64,
    sectors count: UInt64,
    mount: UInt64,
    recordedInHead: (UInt64, UInt64) -> Bool
  ) -> TRFSJournalExtentLease? {
    let lease = TRFSJournalExtentLease(first: first, sectors: count, mount: mount)
    guard lease.wellFormed, lease.end <= highWater, recordedInHead(first, count)
    else { return nil }
    return lease
  }

  /// The proposed high-water mark of the open transaction. Publication uses
  /// this value in the anchor; nothing below the current committed highWater
  /// is ever part of the proposal.
  public var proposedFirstUnused: UInt64? {
    transactionStart == nil ? nil : transactionNext
  }

  /// Publication succeeded: everything in the transaction's append run is now
  /// committed allocation and can never be overwritten as metadata, index or
  /// file data. The media-ordering proof belongs to `TRFSJournalCommitter`.
  @discardableResult
  public mutating func commitTransaction() -> Bool {
    guard transactionStart != nil else { return false }
    highWater = transactionNext
    transactionStart = nil
    return true
  }

  /// Publication did not happen. The failed transaction's sectors are not in
  /// any anchor, so rewinding the tail is not reuse of committed storage.
  public mutating func abandonTransaction() {
    transactionStart = nil
    transactionNext = highWater
  }

  /// Recovery installs the high-water mark read from the selected anchor.
  /// Moving it backward is refused even in memory: an allocator that did so
  /// could overwrite a sector committed by the other valid anchor.
  @discardableResult
  public mutating func installRecoveredHighWater(_ recovered: UInt64) -> Bool {
    guard recovered >= 2, recovered <= volumeSectors, transactionStart == nil else { return false }
    // Recovery normally selects the newest anchor after the codec has compared
    // both marks. Refusing a backward move here is the allocator's independent
    // committed-sector fence against a caller that hands it an older snapshot.
    guard recovered >= highWater else { return false }
    highWater = recovered
    transactionNext = recovered
    return true
  }

  /// Anchor slots are the only committed sectors ever rewritten, and then only
  /// by the alternating publication protocol. Nothing else may use them.
  public func admitsAnchorWrite(_ sector: UInt64) -> Bool {
    sector <= 1 && volumeSectors >= 2
  }

  /// Whether `sector` belongs to the open transaction's append run and hence
  /// may be written before publication. Equality with `transactionNext` is not
  /// enough: allocation and write are one ordered step so a writer cannot skip
  /// a sector and leave a hole the anchor's high-water mark would cover.
  public func admitsTransactionWrite(_ sector: UInt64) -> Bool {
    guard let start = transactionStart else { return false }
    return sector >= start && sector < transactionNext && sector >= 2 && sector < volumeSectors
  }

  /// Reserved extent sectors are accessible only after the extent's
  /// transaction committed (its end is at or below highWater), only inside
  /// exact bounds, and only for the mount incarnation named by the lease.
  public func admitsReservedAccess(
    _ sector: UInt64, lease: TRFSJournalExtentLease, mount: UInt64
  ) -> Bool {
    lease.wellFormed && lease.mount == mount && lease.end <= highWater && lease.contains(sector)
  }

  /// The write form of reserved-extent admission. Reads and writes have the
  /// same mount, bounds and commit predicates; the spelling keeps media write
  /// call sites explicit about mutation.
  public func admitsReservedWrite(
    _ sector: UInt64, lease: TRFSJournalExtentLease, mount: UInt64
  ) -> Bool {
    admitsReservedAccess(sector, lease: lease, mount: mount)
  }

  /// Whether the whole committed reserved extent may be discarded for this
  /// mount. The range is below the committed high-water mark by construction,
  /// so the general discard rule cannot express it. Its sectors are outside
  /// every snapshot and the discard is only the boot-scoped statement that
  /// their previous contents mean nothing to this mount; the lease remains
  /// committed allocation either way. The lease is the caller's evidence of
  /// the extent's exact coordinates; whole-lease admission keeps an advisory
  /// device command confined to that evidence rather than widening it toward
  /// metadata, file data or the uncommitted tail.
  public func admitsReservedDiscard(_ lease: TRFSJournalExtentLease, mount: UInt64) -> Bool {
    lease.wellFormed && lease.mount == mount && lease.end <= highWater
  }

  /// The generic overwrite rule used by media composition before an in-place
  /// write. Metadata, index and file data are never overwritten in place in
  /// v1; reserved extents use `admitsReservedWrite` and anchors use
  /// `admitsAnchorWrite`. This predicate is intentionally conservative and
  /// false for every sector below the committed high-water mark.
  public func admitsUncommittedOverwrite(_ sector: UInt64) -> Bool {
    if admitsAnchorWrite(sector) { return false }
    if transactionActive { return admitsTransactionWrite(sector) }
    return sector >= highWater && sector < volumeSectors
  }

  /// Discarding is safe only wholly above the committed high-water mark and
  /// outside the open transaction. Formatting calls it before generation 1;
  /// after publication no snapshot sector is ever discarded. The check is
  /// constant-time regardless of the range's length.
  public func admitsDiscard(first: UInt64, count: UInt64) -> Bool {
    guard count != 0, first >= highWater, first >= 2, first <= volumeSectors,
      count <= volumeSectors - first, transactionStart == nil
    else { return false }
    return true
  }
}
