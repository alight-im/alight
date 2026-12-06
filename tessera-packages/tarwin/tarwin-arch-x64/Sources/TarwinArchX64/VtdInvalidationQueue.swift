/// Fixed-storage producer/consumer state of one VT-d queued-invalidation
/// ring. The type owns indexes and occupancy only; descriptor memory, MMIO
/// publication of IQT, interruption policy and waiting for the status write
/// belong to the serialized unit composition.
///
/// VT-d reports head and tail as byte offsets in a circular descriptor ring.
/// Hardware treats head equal to tail as empty, so a producer may have at
/// most `capacity - 1` uncompleted descriptors in flight. This cursor makes
/// that rule exact: reserving the final nominal slot is refused even though
/// the index itself exists. Descriptors may be written in several batches
/// before one tail commit; every reserved position is then published together
/// because VT-d consumes every descriptor before the tail value.

/// Positions of one reserved batch in the circular ring. A batch that reaches
/// the end is split into two contiguous runs; `secondCount` is zero when the
/// batch does not wrap. Indexes are descriptor positions, never byte offsets.
public struct X64VtdInvalidationBatchPositions: Equatable, Sendable {
  public let firstIndex: UInt32
  public let firstCount: UInt32
  public let secondIndex: UInt32
  public let secondCount: UInt32

  @_semantics("tarwin.context.any")
  public var count: UInt32 { firstCount + secondCount }

  @_semantics("tarwin.context.any")
  public var wraps: Bool { secondCount != 0 }


}

/// Exact producer/consumer state of one invalidation queue. The initial
/// hardware head and tail are both zero, the architectural state after the
/// queue address has been programmed and before queued invalidation starts.
/// A unit resumed from firmware state is not adopted through this type: its
/// queue ownership cannot be proved, so Tarwin cold-starts a fresh quiescent
/// ring instead.
public struct X64VtdInvalidationQueueCursor: Equatable, Sendable {
  public let capacity: UInt32
  public let wideDescriptors: Bool
  /// Hardware-reported consumer position, in descriptors.
  public private(set) var hardwareHead: UInt32
  /// Last committed producer position, in descriptors.
  public private(set) var committedTail: UInt32
  /// Descriptors hardware may still consume.
  public private(set) var outstanding: UInt32
  /// Descriptors reserved in memory but not yet visible to hardware.
  public private(set) var reserved: UInt32
  private var writeTail: UInt32

  /// Nil unless `capacity` is one of the architectural power-of-two ring
  /// capacities for this descriptor width. A legacy 128-bit queue holds
  /// 256...32768 positions; a wide 256-bit queue holds 128...16384.
  @_semantics("tarwin.context.any")
  public init?(capacity: UInt32, wideDescriptors: Bool) {
    let minimum: UInt32 = wideDescriptors ? 128 : 256
    let maximum: UInt32 = wideDescriptors ? 16_384 : 32_768
    guard capacity >= minimum, capacity <= maximum,
      capacity & (capacity - 1) == 0
    else { return nil }
    self.capacity = capacity
    self.wideDescriptors = wideDescriptors
    hardwareHead = 0
    committedTail = 0
    outstanding = 0
    reserved = 0
    writeTail = 0
  }

  /// Free positions that can still be reserved without making a full ring
  /// indistinguishable from empty.
  @_semantics("tarwin.context.any")
  public var freeEntries: UInt32 {
    capacity - 1 - outstanding - reserved
  }

  @_semantics("tarwin.context.any")
  public var isEmpty: Bool { outstanding == 0 && reserved == 0 }

  /// The index at which the next descriptor would be written. This is
  /// composition evidence for choosing ring storage, not permission to write
  /// without a successful reservation.
  @_semantics("tarwin.context.any")
  public var nextWriteIndex: UInt32 { writeTail }

  /// Reserve `count` descriptor positions. The memory they name remains
  /// invisible to hardware until a successful `commit`. Repeated reservations
  /// before one commit are valid and preserve ring order. A refusal changes
  /// no cursor state.
  @_semantics("tarwin.context.any")
  public mutating func reserve(_ count: UInt32) -> X64VtdInvalidationBatchPositions? {
    guard count != 0, count <= freeEntries else { return nil }
    let firstCount = min(count, capacity - writeTail)
    let secondCount = count - firstCount
    let positions = X64VtdInvalidationBatchPositions(
      firstIndex: writeTail,
      firstCount: firstCount,
      secondIndex: 0,
      secondCount: secondCount)
    writeTail = (writeTail + count) & (capacity - 1)
    reserved += count
    return positions
  }

  /// Publish every reserved descriptor by producing the exact byte-offset
  /// value composition writes to IQT. Nil means there is nothing new to
  /// publish and no register write is needed. The cursor's committed state
  /// changes only when this value is produced; composition must treat a
  /// failed MMIO publication as machine evidence failure rather than
  /// continuing as though the descriptors were visible.
  @_semantics("tarwin.context.any")
  public mutating func commit() -> UInt64? {
    guard reserved != 0 else { return nil }
    committedTail = writeTail
    outstanding += reserved
    reserved = 0
    return x64VtdInvalidationQueueTail(
      index: committedTail, capacity: capacity, wideDescriptors: wideDescriptors)
  }

  /// Abandon uncommitted reservations. This is valid only before `commit`:
  /// hardware has no tail evidence of the positions, so their contents are
  /// irrelevant. Committed descriptors can never be withdrawn this way.
  @_semantics("tarwin.context.any")
  public mutating func discardReserved() {
    reserved = 0
    writeTail = committedTail
  }

  /// Consume one raw IQH register value. The answer is how many previously
  /// committed descriptors hardware completed. Nil means malformed byte
  /// alignment/capacity evidence or a head that claims to have passed the
  /// committed tail; in both cases the cursor is unchanged so the machine
  /// inconsistency cannot be laundered into progress.
  @_semantics("tarwin.context.any")
  public mutating func consumeHead(_ registerValue: UInt64) -> UInt32? {
    guard let newHead = x64VtdInvalidationQueueIndex(
      registerValue, capacity: capacity, wideDescriptors: wideDescriptors)
    else { return nil }
    let distance = (newHead + capacity - hardwareHead) & (capacity - 1)
    guard distance <= outstanding else { return nil }
    hardwareHead = newHead
    outstanding -= distance
    return distance
  }

  /// Whether all committed descriptors have been consumed. Uncommitted
  /// reservations do not make the hardware busy.
  @_semantics("tarwin.context.any")
  public var hardwareDrained: Bool { outstanding == 0 }

  /// Total number of positions currently unavailable to a producer, both
  /// committed and reserved.
  @_semantics("tarwin.context.any")
  public var occupiedEntries: UInt32 { outstanding + reserved }
}
