// §23.3 dirty-ring alternative to the bitmap. Storage and the dirty lock are
// owned by the kernel side of the VM. Entries are (GPA page, sequence); the
// producer never overwrites an unconsumed entry. If the ring is full the write
// stays trapped and the VM owner must drain or keep the vCPU stopped: dropping
// dirty information would silently corrupt snapshot or migration state.
public struct DirtyRing {
  public let pages: UInt64
  public let capacity: Int
  private let words: UnsafeMutableBufferPointer<UInt64>
  public private(set) var head: UInt64 = 0
  public private(set) var tail: UInt64 = 0
  public private(set) var valid = true

  // Two words per entry. The capacity follows Tarwin's shared-ring limit,
  // including the 64-entry minimum, so one ring shape serves every consumer.
  @unsafe public init?(storage: UnsafeMutableBufferPointer<UInt64>, pages: UInt64) {
    guard storage.baseAddress != nil, pages != 0, storage.count % 2 == 0 else { return nil }
    let entries = storage.count / 2
    guard entries >= 64, entries <= 65536, entries & (entries - 1) == 0 else { return nil }
    self.pages = pages
    capacity = entries
    words = storage
    for index in storage.indices { words[index] = 0 }
  }

  public var used: UInt64 { head - tail }
  public var empty: Bool { head == tail }

  private func rangeContains(_ firstPage: UInt64, _ count: UInt64) -> Bool {
    count != 0 && firstPage < pages && count <= pages - firstPage
  }

  /// Publish a contiguous write interval. The entire interval is preflighted
  /// before the first store, so failure cannot leave half of it logged. The
  /// caller executes the required release fence before making a consumer or
  /// vCPU runnable; this type owns ordering-independent index and entry data.
  public mutating func publish(firstPage: UInt64, count: UInt64) -> Bool {
    guard valid, rangeContains(firstPage, count), count <= UInt64(capacity),
      head <= UInt64.max - count, count <= UInt64(capacity) - used
    else { return false }
    let end = head + count
    var sequence = head
    var page = firstPage
    while sequence < end {
      let slot = Int(sequence & UInt64(capacity - 1)) * 2
      words[slot] = page
      words[slot + 1] = sequence + 1
      sequence += 1
      page += 1
    }
    head = end
    return true
  }

  private func front() -> (page: UInt64, sequence: UInt64, intact: Bool)? {
    if empty { return nil }
    let slot = Int(tail & UInt64(capacity - 1)) * 2
    let page = words[slot]
    let sequence = words[slot + 1]
    return (page, sequence, sequence == tail + 1 && page < pages)
  }

  /// Publish a classified stage-2 write fault before releasing its write
  /// trap. When the ring is full the write remains trapped, preserving dirty
  /// state through backpressure rather than dropping it. If the stage-2 update
  /// then fails, the conservatively published entry is harmless because a
  /// snapshot copies one page again.
  public mutating func retryWrite(
    ipa: UInt64, pageSize: UInt64, extent: inout GuestExtent,
    detach: (UInt64, UInt64) -> Bool, invalidate: (UInt64, UInt64) -> Bool,
    install: (UInt64, UInt64, UInt64, UInt64) -> Bool
  ) -> Bool {
    guard pageSize == 4096 || pageSize == 16384, extent.size == pageSize,
      extent.phase == .mapped, extent.writeTrapped, extent.guestPermissions == 3,
      ipa >= extent.start, ipa - extent.start < pageSize,
      publish(firstPage: extent.start / pageSize, count: 1)
    else { return false }
    return extent.trapWrites(false, detach: detach, invalidate: invalidate, install: install)
  }

  /// Consume one classified write fault through a sparse multi-page address
  /// space. A full ring returns `.dirtyLogRefused` before the architecture is
  /// touched; a sealed ring is `.failed`. Successful publication precedes the
  /// exact translation transition, so hardware failure only causes an extra
  /// copied page rather than lost dirty evidence.
  public mutating func retryWrite(
    ipa: UInt64, space: inout GuestAddressSpace,
    change: (UInt64, UInt64, UInt64, UInt64) -> Bool
  ) -> GuestAddressSpaceWriteRetryOutcome {
    guard valid else { return .failed }
    return space.retryWriteForPage(
      at: ipa,
      mark: { page in publish(firstPage: page, count: 1) },
      change: change)
  }

  /// Emit at most `limit` entries in sequence order. An entry is consumed
  /// only after `emit` accepts it, so a failed copy cannot lose it. Entry
  /// corruption seals the ring: continuing could skip or reorder dirty pages.
  public mutating func drain(limit: UInt64, emit: (UInt64, UInt64) -> Bool) -> Bool {
    guard valid else { return false }
    var emitted: UInt64 = 0
    while emitted < limit, let entry = front() {
      guard entry.intact else {
        valid = false
        return false
      }
      guard emit(entry.page, entry.sequence) else { return false }
      tail += 1
      emitted += 1
    }
    return true
  }

  /// One consumer may discard entries only after it has copied them elsewhere.
  /// `copiedFrontier` is the monotonic count of leading entries copied, not the
  /// sequence number of the last entry. This is not a reset-to-clean operation
  /// and never alters producer state.
  public mutating func acknowledge(copiedFrontier: UInt64) -> Bool {
    guard valid, copiedFrontier >= tail, copiedFrontier <= head else { return false }
    tail = copiedFrontier
    return true
  }
}
