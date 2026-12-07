/// Software producer state for one AMD-Vi command ring (Tarwin §18.1). The
/// type owns no MMIO and no command memory. It makes the architectural
/// head/tail ownership boundary exact: software owns tail and may write only
/// free slots inferred from the most recently accepted hardware head, while
/// hardware owns head and consumes complete sixteen-byte descriptors.

/// Exact software-producer state of one AMD-Vi command ring. AMD-Vi rings
/// always keep one nominal position empty so head equal to tail remains the
/// unambiguous empty state. This cursor therefore exposes at most
/// `capacityEntries - 1` writable records. Register images that are not
/// aligned in-range byte offsets are rejected without changing state.
public struct X64AmdViCommandRingCursor: Equatable, Sendable {
  public let capacityEntries: UInt32
  public let byteCapacity: UInt64
  /// Current software-owned tail byte offset. It is the next writable record
  /// while `freeRecords` is nonzero.
  public private(set) var softwareTailOffset: UInt64
  private var hardwareHeadOffset: UInt64
  private var observedFree: UInt32

  /// Construct the initial architectural state after the ring base and zero
  /// head/tail registers have been programmed. Firmware command state is not
  /// adopted: ownership and completion of commands already in a firmware ring
  /// cannot be proved.
  @_semantics("tarwin.context.any")
  public init(ring: X64AmdViRingBase) {
    capacityEntries = ring.entries
    byteCapacity = UInt64(ring.entries) * 16
    softwareTailOffset = 0
    hardwareHeadOffset = 0
    observedFree = ring.entries - 1
  }

  /// Number of descriptor slots that may be written before another hardware
  /// head observation is required. The count deliberately excludes the one
  /// slot that must remain empty to distinguish full from empty.
  @_semantics("tarwin.context.any")
  public var freeRecords: UInt32 { observedFree }

  @_semantics("tarwin.context.any")
  public var isFull: Bool { observedFree == 0 }

  /// Offset at which composition may write the next complete command
  /// descriptor, or nil when the ring is full according to the most recent
  /// valid hardware-head observation.
  @_semantics("tarwin.context.any")
  public var nextWritableRecordOffset: UInt64? {
    observedFree == 0 ? nil : softwareTailOffset
  }

  /// Validate and adopt one hardware head-register image. The answer is the
  /// exact number of writable slots behind the software tail. Nil means
  /// malformed alignment, an offset outside this ring or low reserved bits in
  /// the register; every cursor field is then unchanged so machine corruption
  /// cannot manufacture space and overwrite unconsumed commands.
  @_semantics("tarwin.context.any")
  public mutating func observeHead(_ registerValue: UInt64) -> UInt32? {
    guard registerValue & 15 == 0, registerValue < byteCapacity else { return nil }
    hardwareHeadOffset = registerValue
    let byteDistance = (softwareTailOffset + byteCapacity - registerValue) % byteCapacity
    let used = UInt32(byteDistance / 16)
    // The modulo distance is at most capacityEntries - 1. Subtracting one
    // keeps the architectural full/empty sentinel slot unavailable even when
    // the ring is empty.
    observedFree = capacityEntries - used - 1
    return observedFree
  }

  /// Publish one record after composition has written its complete sixteen
  /// byte image at `nextWritableRecordOffset`. The answer is the value to
  /// write to the hardware tail register. Several records may be written and
  /// published before one final MMIO tail write; intermediate answers are
  /// then superseded by the last answer. If that MMIO publication fails the
  /// cursor has already advanced exactly and cannot reconstruct which prefix
  /// hardware saw, so composition must treat execution as uncertain and use
  /// its recovery protocol rather than silently rewinding the ring.
  @_semantics("tarwin.context.any")
  public mutating func publishWrittenRecord() -> UInt64? {
    guard observedFree != 0 else { return nil }
    softwareTailOffset = (softwareTailOffset + 16) % byteCapacity
    observedFree -= 1
    return softwareTailOffset
  }

  /// Hardware head offset accepted by the most recent successful observation.
  /// It is diagnostic machine evidence, never a software-owned write position.
  @_semantics("tarwin.context.any")
  public var observedHeadOffset: UInt64 { hardwareHeadOffset }
}
