// §28.4 rule 3 memory selection for a kernel dump. `writeKernelDump` stores
// exactly the physical extents it is handed; this plan is the canonical
// transformation from the boot memory map into those extents. Memory the
// panic writer itself owns is outside the kernel's memory and is subtracted
// before the dump starts: queues, transfer buffers and checksum tables would
// otherwise be overwritten by the act of taking the dump and then read back
// as evidence they never were.

/// Whether one sorted span list is usable evidence: every span is nonempty,
/// does not wrap the physical address space, and starts no earlier than the
/// end of the span before it. Adjacent spans are distinct and valid.
func validDumpSpanList(
  _ count: UInt64,
  _ span: (UInt64) -> DumpExtent?
) -> Bool {
  var previousEnd: UInt64 = 0
  var index: UInt64 = 0
  while index < count {
    guard let item = span(index), item.bytes != 0,
      item.base <= UInt64.max - item.bytes,
      index == 0 || item.base >= previousEnd
    else { return false }
    previousEnd = item.base + item.bytes
    index += 1
  }
  return true
}

/// Whether every reserved span lies whole inside one memory span. Both lists
/// are already sorted, so this is one merge pass; a reservation spanning a
/// hole or memory end is not evidence the plan may silently drop.
func dumpReservationsLieInMemory(
  memoryCount: UInt64,
  memoryRegion: (UInt64) -> DumpExtent?,
  reservedCount: UInt64,
  reservedRegion: (UInt64) -> DumpExtent?
) -> Bool {
  var memoryIndex: UInt64 = 0
  var reservedIndex: UInt64 = 0
  while reservedIndex < reservedCount {
    guard let reserved = reservedRegion(reservedIndex) else { return false }
    let reservedEnd = reserved.base + reserved.bytes
    var memory: DumpExtent?
    var memoryEnd: UInt64 = 0
    while memoryIndex < memoryCount {
      memory = memoryRegion(memoryIndex)
      guard let item = memory else { return false }
      memoryEnd = item.base + item.bytes
      if memoryEnd > reserved.base { break }
      memoryIndex += 1
    }
    guard let item = memory, reserved.base >= item.base, reservedEnd <= memoryEnd
    else { return false }
    reservedIndex += 1
  }
  return true
}

/// Emit the pieces of memory left after the sorted reservations are cut out.
/// When `storage` is nil this only counts them; otherwise exact capacity has
/// already been proven and each piece is written as two native-endian words.
/// The count result is nil when an input accessor contradicts the validation
/// contract, which also means the composition's facts changed inside planning
/// and no plan may be trusted.
func dumpMemoryPieces(
  memoryCount: UInt64,
  memoryRegion: (UInt64) -> DumpExtent?,
  reservedCount: UInt64,
  reservedRegion: (UInt64) -> DumpExtent?,
  storage: UnsafeMutableRawBufferPointer?
) -> UInt64? {
  guard validDumpSpanList(memoryCount, memoryRegion),
    validDumpSpanList(reservedCount, reservedRegion),
    dumpReservationsLieInMemory(
      memoryCount: memoryCount, memoryRegion: memoryRegion,
      reservedCount: reservedCount, reservedRegion: reservedRegion)
  else { return nil }

  var produced: UInt64 = 0
  var overflowed = false
  let storageExtents = UInt64(storage?.count ?? 0) / 16
  func emit(_ base: UInt64, _ bytes: UInt64) {
    guard bytes != 0 else { return }
    if let storage, let pointer = storage.baseAddress {
      if produced >= storageExtents {
        overflowed = true
      } else {
        let at = pointer + Int(produced * 16)
        at.storeBytes(of: base, as: UInt64.self)
        (at + 8).storeBytes(of: bytes, as: UInt64.self)
      }
    }
    produced += 1
  }

  var reservedIndex: UInt64 = 0
  var memoryIndex: UInt64 = 0
  while memoryIndex < memoryCount {
    guard let memory = memoryRegion(memoryIndex) else { return nil }
    let memoryEnd = memory.base + memory.bytes
    var cursor = memory.base
    while cursor < memoryEnd {
      while reservedIndex < reservedCount {
        guard let reserved = reservedRegion(reservedIndex) else { return nil }
        let reservedEnd = reserved.base + reserved.bytes
        if reservedEnd > cursor { break }
        reservedIndex += 1
      }
      if reservedIndex < reservedCount {
        guard let reserved = reservedRegion(reservedIndex) else { return nil }
        let reservedEnd = reserved.base + reserved.bytes
        if reserved.base < memoryEnd {
          emit(cursor, reserved.base - cursor)
          cursor = reservedEnd
          reservedIndex += 1
          continue
        }
      }
      emit(cursor, memoryEnd - cursor)
      cursor = memoryEnd
    }
    memoryIndex += 1
  }
  return overflowed ? nil : produced
}

/// A fixed-memory plan of the physical extents a kernel dump stores.
///
/// The boot composition passes the sorted machine memory it considers kernel
/// memory and the sorted physical ranges it reserved for the panic writer.
/// Both lists are validated whole and merged once at boot. The resulting
/// extent table lives in caller-owned fixed storage (16 bytes per extent),
/// so panic-time dumping does no allocation, scanning or mutation-policy
/// decision. Nil means the input facts are contradictory, reservations are
/// not inside the memory being dumped, no memory remains, the format's
/// extent bound is exceeded, or the storage cannot hold the exact result.
public struct KernelDumpMemoryPlan: ~Copyable, @unchecked Sendable {
  private let storage: UnsafeMutableRawBufferPointer
  public let extentCount: UInt64

  public init?(
    memoryCount: UInt64,
    memoryRegion: (UInt64) -> DumpExtent?,
    reservedCount: UInt64,
    reservedRegion: (UInt64) -> DumpExtent?,
    storage: UnsafeMutableRawBufferPointer
  ) {
    guard memoryCount != 0,
      let count = dumpMemoryPieces(
        memoryCount: memoryCount, memoryRegion: memoryRegion,
        reservedCount: reservedCount, reservedRegion: reservedRegion,
        storage: nil),
      count != 0, count <= KernelDumpLayout.maxExtents,
      count <= UInt64(Int.max) / 16,
      UInt64(storage.count) >= count * 16,
      dumpMemoryPieces(
        memoryCount: memoryCount, memoryRegion: memoryRegion,
        reservedCount: reservedCount, reservedRegion: reservedRegion,
        storage: storage) == count
    else { return nil }
    self.storage = storage
    extentCount = count
  }

  /// Extent `index`, or nil outside the plan. The table is immutable after
  /// initialization; the panic path uses this directly as `writeKernelDump`'s
  /// extent accessor.
  public func extent(_ index: UInt64) -> DumpExtent? {
    guard index < extentCount, let pointer = storage.baseAddress else { return nil }
    let at = pointer + Int(index * 16)
    return DumpExtent(
      base: at.loadUnaligned(as: UInt64.self),
      bytes: (at + 8).loadUnaligned(as: UInt64.self))
  }
}
