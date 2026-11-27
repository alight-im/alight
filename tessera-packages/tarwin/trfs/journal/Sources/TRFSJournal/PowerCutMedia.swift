/// Deterministic power-cut fault injection around any journal medium. The
/// wrapper is synchronous and allocation-free; persistence semantics (which
/// writes survive when power disappears) belong to the wrapped medium, exactly
/// as they belong to a device model or hardware. This wrapper supplies the
/// missing half of the experiment: power can disappear immediately before or
/// immediately after a numbered write, flush or durable write, after which no
/// further operation on this machine incarnation succeeds.
///
/// Counts are one-based operation ordinals. A failure returned before the
/// operation means the operation did not complete; a cut after it means the
/// operation's own result remains truthful and later acknowledgements can
/// still be lost with the machine.
public final class TRFSJournalPowerCutMedia<M: TRFSJournalMedia>: TRFSJournalMedia {
  public private(set) var base: M
  public private(set) var writeCount: UInt64 = 0
  public private(set) var flushCount: UInt64 = 0
  public private(set) var durableWriteCount: UInt64 = 0
  public private(set) var readCount: UInt64 = 0
  public private(set) var powerIsCut = false

  public var cutBeforeWrite: UInt64?
  public var cutAfterWrite: UInt64?
  public var cutBeforeFlush: UInt64?
  public var cutAfterFlush: UInt64?
  public var cutBeforeDurableWrite: UInt64?
  public var cutAfterDurableWrite: UInt64?
  /// Uncertain completions: the operation is delivered to the device, but its
  /// answer is reported as failure. These ordinals model a lost completion,
  /// which is exactly why publication failure must fence the writer.
  public var failAfterWrite: UInt64?
  public var failAfterFlush: UInt64?
  public var failAfterDurableWrite: UInt64?
  public var failReadsAfterCut = true

  public init(base: M) {
    self.base = base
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

  public func readSector(_ sector: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    readCount += 1
    guard !unavailable() || !failReadsAfterCut else { return false }
    return base.readSector(sector, into: bytes)
  }

  public func writeSector(_ sector: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    let ordinal = writeCount + 1
    if ordinal == cutBeforeWrite { powerCut() }
    guard !unavailable() else { return false }
    writeCount = ordinal
    var result = base.writeSector(sector, from: bytes)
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

  public func writeSectorDurable(_ sector: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    let ordinal = durableWriteCount + 1
    if ordinal == cutBeforeDurableWrite { powerCut() }
    guard !unavailable() else { return false }
    durableWriteCount = ordinal
    var result = base.writeSectorDurable(sector, from: bytes)
    if ordinal == failAfterDurableWrite { result = false }
    if ordinal == cutAfterDurableWrite { powerCut() }
    return result
  }

  @discardableResult
  public func discard(_ first: UInt64, count: UInt64) -> Bool {
    guard !unavailable() else { return false }
    return base.discard(first, count: count)
  }
}
