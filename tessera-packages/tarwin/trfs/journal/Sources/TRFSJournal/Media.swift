/// The trusted sector contract beneath the journal. Implementations are the
/// kernel's ciphertext staging or inline-encryption boundary; this package
/// sees neither plaintext policy nor driver-owned DMA. Every operation is
/// synchronous and completion includes terminal DMA retirement.
public protocol TRFSJournalMedia {
  var sectors: UInt64 { get }
  // Invariant: `bytes` addresses writable memory for its whole count and the
  // callee does not retain it after returning.
  @unsafe func readSector(_ sector: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool
  // Invariant: `bytes` addresses readable memory for its whole count and the
  // callee does not retain it after returning.
  @unsafe func writeSector(_ sector: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool
  /// Push every previously accepted write to stable storage. False is a
  /// terminal publication failure for the current writer, not a retryable
  /// cache hint.
  func flush() -> Bool
  /// Write one sector so that this sector itself is stable before returning:
  /// one forced-unit-access write where the device has it, otherwise a write
  /// followed by a flush. The publication anchor uses this operation only
  /// after the data and metadata it names have already been flushed.
  // Invariant: as `writeSector`.
  @unsafe func writeSectorDurable(_ sector: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool
  /// Advisory. Snapshot and metadata sectors below the committed high-water
  /// mark are never discarded, and ordinary discard ranges remain wholly in
  /// the uncommitted tail; formatting uses this before the first anchor
  /// exists. The one below-high-water form is the exact whole committed
  /// reserved extent whose boot-scoped contents the owning mount has declared
  /// meaningless, because those sectors are outside every snapshot while
  /// remaining committed allocation.
  @discardableResult func discard(_ first: UInt64, count: UInt64) -> Bool
}

extension TRFSJournalMedia {
  // Invariant: as the `writeSector` requirement.
  @unsafe public func writeSectorDurable(_ sector: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    unsafe writeSector(sector, from: bytes) && flush()
  }

  @discardableResult
  public func discard(_ first: UInt64, count: UInt64) -> Bool { false }
}
