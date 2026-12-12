/// Deterministic power-cut fault injection around any journal medium. The
/// wrapper is synchronous and allocation-free; persistence semantics (which
/// writes survive when power disappears) belong to the wrapped medium, exactly
/// as they belong to a device model or hardware. This wrapper supplies the
/// missing half of the experiment: power can disappear immediately before or
/// immediately after a numbered write, flush, durable write or advisory
/// discard, after which no further operation on this machine incarnation
/// succeeds.
///
/// Counts are one-based operation ordinals. A failure returned before the
/// operation means the operation did not complete; a cut after it means the
/// operation's own result remains truthful and later acknowledgements can
/// still be lost with the machine.
@safe
public final class TRFSJournalPowerCutMedia<M: TRFSJournalMedia>: TRFSJournalMedia {
  public private(set) var base: M
  public private(set) var writeCount: UInt64 = 0
  public private(set) var flushCount: UInt64 = 0
  public private(set) var durableWriteCount: UInt64 = 0
  public private(set) var discardCount: UInt64 = 0
  public private(set) var readCount: UInt64 = 0
  public private(set) var powerIsCut = false

  public var cutBeforeWrite: UInt64?
  public var cutAfterWrite: UInt64?
  public var cutBeforeFlush: UInt64?
  public var cutAfterFlush: UInt64?
  public var cutBeforeDurableWrite: UInt64?
  public var cutAfterDurableWrite: UInt64?
  public var cutBeforeDiscard: UInt64?
  public var cutAfterDiscard: UInt64?
  /// Torn-write ordinals. A torn write models power disappearing while the
  /// device is changing the sector: the first `tornBytes` bytes of the new
  /// sector are combined with the sector's prior bytes, the composite is
  /// delivered to the wrapped medium, power is cut, and the caller receives
  /// failure because the completion was lost with the machine. A prefix of
  /// 4096 bytes is the complete-write edge case: the answer remains uncertain
  /// even though the whole new sector may be stable. Zero bytes is the
  /// no-write edge case.
  public var tearWrite: UInt64?
  public var tearDurableWrite: UInt64?
  public var tornBytes = 512
  /// Scratch used to compose a torn sector. It must be a separate 4096-byte
  /// caller-owned page: if it overlapped the write input, reading the old
  /// sector would destroy the very bytes being modelled. Without valid scratch
  /// a tear ordinal degrades to a power cut before any part of that write is
  /// delivered.
  // Invariant: a non-nil value addresses one private writable 4 KiB page for
  // this wrapper's whole life and never overlaps a write input.
  @unsafe public var tearScratch: UnsafeMutableRawBufferPointer?
  /// Uncertain completions: the operation is delivered to the device, but its
  /// answer is reported as failure. These ordinals model a lost completion,
  /// which is exactly why publication failure must fence the writer.
  public var failAfterWrite: UInt64?
  public var failAfterFlush: UInt64?
  public var failAfterDurableWrite: UInt64?
  /// A discard is advisory, but its answer can still be lost after the device
  /// accepted it. The journal must therefore treat false as ignorance about
  /// that device command, never as a logical change to the committed extent.
  public var failAfterDiscard: UInt64?
  public var failReadsAfterCut = true

  // Invariant: a non-nil `tearScratch` addresses one private writable 4 KiB
  // page for this wrapper's whole life and never overlaps a write input.
  @unsafe public init(base: M, tearScratch: UnsafeMutableRawBufferPointer? = nil) {
    self.base = base
    unsafe self.tearScratch = tearScratch
  }

  public var sectors: UInt64 { base.sectors }

  public func powerCut() {
    powerIsCut = true
  }

  /// Test harnesses use a fresh medium for a reboot. This spelling exists for
  /// models that explicitly keep their stable state in the same object.
  public func restorePower() {
    powerIsCut = false
  }

  private func unavailable() -> Bool { powerIsCut }

  // Invariant: both buffers address memory for their whole counts; their
  // addresses are only compared here, never followed.
  @unsafe private static func rangesOverlap(
    _ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer
  ) -> Bool {
    guard let ap = a.baseAddress, let bp = b.baseAddress else { return false }
    let a0 = UInt(bitPattern: ap)
    let b0 = UInt(bitPattern: bp)
    if a0 == b0 { return true }
    if a0 < b0 { return b0 - a0 < UInt(a.count) }
    return a0 - b0 < UInt(b.count)
  }

  /// Construct the stable or cache-visible result a torn sector write may
  /// leave. This does not rely on the medium's logical sector write being
  /// atomic: the composite sector is the post-cut device state chosen by the
  /// experiment, and the wrapped medium only stores that state.
  // Invariant: `bytes` is readable for its whole count and `tearScratch`,
  // when used, is private writable memory disjoint from it.
  @unsafe private func writeTorn(
    _ sector: UInt64, from bytes: UnsafeRawBufferPointer, durable: Bool
  ) {
    guard bytes.count == TRFSJournalAnchors.sectorBytes,
      let scratch = unsafe tearScratch,
      scratch.count == TRFSJournalAnchors.sectorBytes,
      unsafe scratch.baseAddress != nil
    else { return }
    let scratchOverlapsInput = unsafe Self.rangesOverlap(UnsafeRawBufferPointer(scratch), bytes)
    guard !scratchOverlapsInput else { return }
    guard unsafe base.readSector(sector, into: scratch) else { return }
    let prefix = min(max(tornBytes, 0), TRFSJournalAnchors.sectorBytes)
    // Invariant: `prefix` is capped at one exact sector and both buffers
    // are that size and disjoint as checked above.
    for i in 0..<prefix { unsafe scratch[i] = bytes[i] }
    if durable {
      _ = unsafe base.writeSectorDurable(sector, from: UnsafeRawBufferPointer(scratch))
    } else {
      _ = unsafe base.writeSector(sector, from: UnsafeRawBufferPointer(scratch))
    }
  }

  // Invariant: `bytes` addresses writable memory for its whole count and is
  // private to this call while media uses it.
  @unsafe public func readSector(_ sector: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    readCount += 1
    guard !unavailable() || !failReadsAfterCut else { return false }
    return unsafe base.readSector(sector, into: bytes)
  }

  // Invariant: `bytes` addresses readable memory for its whole count and is
  // private to this call while media uses it.
  @unsafe public func writeSector(_ sector: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    let ordinal = writeCount + 1
    if ordinal == cutBeforeWrite { powerCut() }
    guard !unavailable() else { return false }
    writeCount = ordinal
    if ordinal == tearWrite {
      unsafe writeTorn(sector, from: bytes, durable: false)
      powerCut()
      return false
    }
    var result = unsafe base.writeSector(sector, from: bytes)
    if ordinal == failAfterWrite { result = false }
    if ordinal == cutAfterWrite { powerCut() }
    return result
  }

  public func flush() -> Bool {
    let ordinal = flushCount + 1
    if ordinal == cutBeforeFlush { powerCut() }
    guard !unavailable() else { return false }
    flushCount = ordinal
    var result = base.flush()
    if ordinal == failAfterFlush { result = false }
    if ordinal == cutAfterFlush { powerCut() }
    return result
  }

  // Invariant: as `writeSector`.
  @unsafe public func writeSectorDurable(_ sector: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    let ordinal = durableWriteCount + 1
    if ordinal == cutBeforeDurableWrite { powerCut() }
    guard !unavailable() else { return false }
    durableWriteCount = ordinal
    if ordinal == tearDurableWrite {
      unsafe writeTorn(sector, from: bytes, durable: true)
      powerCut()
      return false
    }
    var result = unsafe base.writeSectorDurable(sector, from: bytes)
    if ordinal == failAfterDurableWrite { result = false }
    if ordinal == cutAfterDurableWrite { powerCut() }
    return result
  }

  @discardableResult
  public func discard(_ first: UInt64, count: UInt64) -> Bool {
    let ordinal = discardCount + 1
    if ordinal == cutBeforeDiscard { powerCut() }
    guard !unavailable() else { return false }
    discardCount = ordinal
    var result = base.discard(first, count: count)
    if ordinal == failAfterDiscard { result = false }
    if ordinal == cutAfterDiscard { powerCut() }
    return result
  }
}
