public enum TRFSJournalCommitFailure: Equatable {
  case invalidInput
  case noRecoveredAnchor
  case transactionInactive
  case volumeFull
  case generationExhausted
  case media
  case fenced
}

/// Ordered publication of one append-only transaction. The caller serializes
/// this value and supplies one private 4 KiB scratch page. Its ordering is the
/// TRFS publication rule exactly: append, flush, write the other anchor
/// durably, then acknowledge. A failed or uncertain flush or anchor write
/// fences the writer until fresh recovery.
@safe
public struct TRFSJournalCommitter<M: TRFSJournalMedia> {
  public let media: M
  public let mount: UInt64
  let scratch: UnsafeMutableRawBufferPointer
  public private(set) var anchor: TRFSJournalAnchor?
  public private(set) var sectors: TRFSJournalCommittedSectors
  public private(set) var fenced = false
  public private(set) var lastFailure: TRFSJournalCommitFailure?

  // Invariant: `scratch` addresses one private writable 4 KiB page for the
  // committer's whole life; media never retains it after a synchronous call.
  @unsafe public init?(media: M, scratch: UnsafeMutableRawBufferPointer, mount: UInt64) {
    guard media.sectors >= 4, scratch.count == TRFSJournalAnchors.sectorBytes,
      unsafe scratch.baseAddress != nil,
      let sectors = TRFSJournalCommittedSectors(volumeSectors: media.sectors, highWater: 2)
    else { return nil }
    self.media = media
    self.mount = mount
    unsafe self.scratch = scratch
    self.sectors = sectors
  }

  private mutating func fail(_ failure: TRFSJournalCommitFailure) -> Bool {
    lastFailure = failure
    return false
  }

  /// Recover both anchors and install the selected high-water mark. Recovery
  /// never formats a blank device.
  @discardableResult
  // Invariant: as the initializer's scratch contract.
  @unsafe public mutating func recover(
    verifyHead: (TRFSJournalReference) -> Bool = { _ in true }
  ) -> TRFSJournalRecovery {
    let recovered = unsafe TRFSJournalAnchors.recover(
      media: media, scratch: scratch, verifyHead: verifyHead)
    guard case .selected(let selected) = recovered else { return recovered }
    guard sectors.installRecoveredHighWater(selected.firstUnused) else { return .malformed }
    anchor = selected
    return recovered
  }

  /// Format only a device whose two anchor sectors read as zeros. The body
  /// discard is advisory and precedes the first anchor, so a power cut in
  /// between leaves a blank volume rather than a partial one.
  @discardableResult
  // Invariant: as the initializer's scratch contract.
  @unsafe public mutating func formatBlank() -> Bool {
    guard !fenced, anchor == nil else { return fail(.invalidInput) }
    for slot in UInt64(0)...1 {
      guard unsafe media.readSector(slot, into: scratch) else { return fail(.media) }
      guard unsafe TRFSJournalAnchors.zeros(UnsafeRawBufferPointer(scratch), from: 0, before: 4096)
      else { return fail(.invalidInput) }
    }
    if sectors.admitsDiscard(first: 2, count: media.sectors - 2) {
      media.discard(2, count: media.sectors - 2)
    }
    let first = TRFSJournalAnchor(
      generation: 1, firstUnused: 2, volumeSectors: media.sectors, head: .empty)
    guard unsafe TRFSJournalAnchors.encode(first, into: scratch) else { return fail(.invalidInput) }
    guard unsafe media.writeSectorDurable(1, from: UnsafeRawBufferPointer(scratch)) else {
      fenced = true
      return fail(.media)
    }
    anchor = first
    return true
  }

  @discardableResult
  public mutating func beginTransaction() -> Bool {
    guard !fenced else { return fail(.fenced) }
    guard anchor != nil else { return fail(.noRecoveredAnchor) }
    // Capacity is an allocation failure, not a reason to forbid opening the
    // transaction state itself. A fork or other zero-append publication keeps
    // the high-water mark and remains legal even when no data sector is free;
    // append and reservation allocation are where NoSpace is diagnosed.
    guard sectors.beginTransaction() else { return fail(.transactionInactive) }
    return true
  }

  /// Append one exact 4096-byte sector and return its partition-relative
  /// index. A write failure fails the whole transaction; abandoning rewinds
  /// the tail because nothing written here is reachable from a stable anchor.
  // Invariant: `bytes` addresses readable memory for its whole count and is
  // private to this call while media uses it.
  @unsafe public mutating func appendSector(_ bytes: UnsafeRawBufferPointer) -> UInt64? {
    guard !fenced else {
      _ = fail(.fenced)
      return nil
    }
    guard bytes.count == TRFSJournalAnchors.sectorBytes, unsafe bytes.baseAddress != nil else {
      _ = fail(.invalidInput)
      return nil
    }
    guard let sector = sectors.allocateAppend() else {
      _ = fail(sectors.transactionActive ? .volumeFull : .transactionInactive)
      return nil
    }
    guard sectors.admitsTransactionWrite(sector), unsafe media.writeSector(sector, from: bytes) else {
      // A write whose answer is failure may nevertheless have reached the
      // device. It is still unreachable from every stable anchor, so the safe
      // and sufficient recovery is to rewind this transaction as a whole. The
      // caller may start again from the same committed tail, but it must never
      // publish a transaction that contains a sector with an uncertain write.
      sectors.abandonTransaction()
      _ = fail(.media)
      return nil
    }
    return sector
  }

  /// Rewrite one sector that this same open transaction has already appended.
  /// This exists for copy-on-write index nodes: a node written by the active
  /// transaction is in no snapshot, so the transaction may revise it in place
  /// before the publication flush. The admission proof is narrower than a
  /// generic write — the sector must already be inside this transaction's
  /// contiguous append run — which keeps committed sectors and holes outside
  /// the rule. As with append, an uncertain write abandons the whole
  /// transaction rather than letting a later anchor name doubtful bytes.
  @discardableResult
  // Invariant: as `appendSector`.
  @unsafe public mutating func rewriteTransactionSector(
    _ sector: UInt64, from bytes: UnsafeRawBufferPointer
  ) -> Bool {
    guard !fenced else { return fail(.fenced) }
    guard bytes.count == TRFSJournalAnchors.sectorBytes, unsafe bytes.baseAddress != nil else {
      return fail(.invalidInput)
    }
    guard sectors.transactionActive else { return fail(.transactionInactive) }
    guard sectors.admitsTransactionWrite(sector) else { return fail(.invalidInput) }
    guard unsafe media.writeSector(sector, from: bytes) else {
      sectors.abandonTransaction()
      return fail(.media)
    }
    return true
  }

  /// Reserve mutable extent sectors in the open transaction's append run. The
  /// sectors themselves are not written as contents; the metadata that names
  /// this lease is what makes them committed allocation.
  public mutating func reserveExtent(sectors count: UInt64) -> TRFSJournalExtentLease? {
    guard !fenced else {
      _ = fail(.fenced)
      return nil
    }
    guard sectors.transactionActive else {
      _ = fail(.transactionInactive)
      return nil
    }
    guard let lease = sectors.allocateExtent(sectors: count, mount: mount) else {
      _ = fail(count == 0 || count > media.sectors ? .invalidInput : .volumeFull)
      return nil
    }
    return lease
  }

  /// Open a committed reserved extent recorded by the current head and bind
  /// it to this mount incarnation. `recordedInHead` is the record layer's
  /// exact proof that the selected committed head names `first` and `count`
  /// as one extent; the journal checks only the storage-ordering facts it
  /// owns. This is how a later boot uses a previous boot's swap extent without
  /// inheriting the dead mount's lease or opening uncommitted tail space. A
  /// forked head that does not record the extent leaves it closed while its
  /// sectors remain permanently outside ordinary allocation.
  public func openReservedExtent(
    first: UInt64,
    sectors count: UInt64,
    recordedInHead: (UInt64, UInt64) -> Bool
  ) -> TRFSJournalExtentLease? {
    sectors.openReservedExtent(
      first: first, sectors: count, mount: mount, recordedInHead: recordedInHead)
  }

  /// Read one sector of a committed reserved extent for this mount
  /// incarnation. Extent contents are outside every snapshot, so this read is
  /// intentionally outside the transaction protocol; the caller is responsible
  /// for authenticating whatever boot-scoped bytes it stored there.
  @discardableResult
  // Invariant: `bytes` addresses writable memory for its whole count and is
  // private to this call while media uses it.
  @unsafe public func readReservedSector(
    _ sector: UInt64, lease: TRFSJournalExtentLease,
    into bytes: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard sectors.admitsReservedAccess(sector, lease: lease, mount: mount),
      bytes.count == TRFSJournalAnchors.sectorBytes,
      unsafe bytes.baseAddress != nil
    else { return false }
    return unsafe media.readSector(sector, into: bytes)
  }

  /// Rewrite one sector of a committed reserved extent in place. This is the
  /// single in-place data write TRFS v1 admits. A writer fenced by a failed
  /// publication deliberately keeps this access: no anchor it can leave behind
  /// makes the extent's sectors available to another allocation.
  @discardableResult
  // Invariant: as `appendSector`.
  @unsafe public func writeReservedSector(
    _ sector: UInt64, lease: TRFSJournalExtentLease,
    from bytes: UnsafeRawBufferPointer
  ) -> Bool {
    guard sectors.admitsReservedWrite(sector, lease: lease, mount: mount),
      bytes.count == TRFSJournalAnchors.sectorBytes,
      unsafe bytes.baseAddress != nil
    else { return false }
    return unsafe media.writeSector(sector, from: bytes)
  }

  /// Tell the device that one committed reserved extent holds nothing this
  /// mount still needs. This is the boot-scoped discard a swap extent uses
  /// before its first frame: exact whole extent bounds, the active mount's
  /// lease and advisory media semantics. Like reserved-sector mutation it is
  /// deliberately still available to a fenced writer, because the lease stays
  /// committed allocation and no later writer can receive those sectors. A
  /// false answer is either admission failure or the media declining the
  /// advisory command; neither changes the extent's logical reservation.
  @discardableResult
  public func discardReservedExtent(_ lease: TRFSJournalExtentLease) -> Bool {
    guard sectors.admitsReservedDiscard(lease, mount: mount) else { return false }
    return media.discard(lease.first, count: lease.sectors)
  }

  /// Rewind an unpublished transaction. This is not deallocation of committed
  /// storage: the transaction's sectors were never named by a stable anchor.
  public mutating func abandonTransaction() {
    sectors.abandonTransaction()
  }

  /// Publish `head` with every sector appended since `beginTransaction`.
  /// `head` may be an older immutable root when branching; the high-water
  /// mark still moves only forward.
  @discardableResult
  // Invariant: as the initializer's scratch contract.
  @unsafe public mutating func commit(head: TRFSJournalReference) -> Bool {
    guard !fenced else { return fail(.fenced) }
    guard let base = anchor else { return fail(.noRecoveredAnchor) }
    guard base.generation < UInt64.max else { return fail(.generationExhausted) }
    guard let firstUnused = sectors.proposedFirstUnused else {
      return fail(.transactionInactive)
    }
    guard head.valid(before: firstUnused) else { return fail(.invalidInput) }

    // From the flush onward a lost answer is uncertain. Do not reuse the
    // in-memory tail: the device may nevertheless hold the new anchor.
    guard media.flush() else {
      sectors.abandonTransaction()
      fenced = true
      return fail(.media)
    }
    let next = TRFSJournalAnchor(
      generation: base.generation + 1,
      firstUnused: firstUnused,
      volumeSectors: media.sectors,
      head: head)
    guard unsafe TRFSJournalAnchors.encode(next, into: scratch) else {
      sectors.abandonTransaction()
      return fail(.invalidInput)
    }
    guard unsafe media.writeSectorDurable(next.slot, from: UnsafeRawBufferPointer(scratch)) else {
      sectors.abandonTransaction()
      fenced = true
      return fail(.media)
    }
    guard sectors.commitTransaction() else {
      // Same serialized state machine; reaching this is a composition bug,
      // not a media state that can be retried safely.
      fenced = true
      return fail(.media)
    }
    anchor = next
    return true
  }
}
