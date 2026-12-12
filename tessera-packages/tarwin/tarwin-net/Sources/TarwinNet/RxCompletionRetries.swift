import TarwinNetIPv6
/// Validated receive completions whose DMA synchronization failed and which
/// the driver must retry without validating the same ring record twice.
///
/// Allocation-free (decisions NET-036, NET-091). Every fact lives in words
/// the owner supplies. A queue can hold several of these completions: ring
/// completions may arrive out of order, and every one continues to occupy
/// its posted slot while synchronization refuses it. The set is therefore
/// open-addressed over exact `(queue, completion)` pairs, bounded by the
/// total number of posted receive slots and kept at most half full, so
/// remembering, finding and forgetting one is a short probe whatever the
/// interface's queue count or the other retries held.
///
/// Storage layout, in 64-bit words:
///   0 queue count, 1 posted slots per queue, 2 total retry capacity,
///   3 index slot count, 4 live count, 5...7 unused; then one record per
///   index slot: occupied flag, queue + 1 and completion identifier.
/// Copies of this value name the same storage.
public struct RxCompletionRetries {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 8
  private static let recordWords = 3
  private static let occupied: UInt64 = 1

  /// The largest total number of receive slots whose retries one table
  /// tracks. This is far above the interfaces this stack drives and keeps
  /// the storage arithmetic exact.
  public static var completionLimit: Int { 1 << 20 }

  /// The smallest power of two that keeps `capacity` retries at most half
  /// full, and at least four. `capacity` is within 1...completionLimit.
  private static func indexSlots(for capacity: Int) -> Int {
    let wanted = UInt64(max(capacity * 2, 4))
    return 1 << (64 - (wanted - 1).leadingZeroBitCount)
  }

  private static func capacity(queues: Int, slotsPerQueue: Int) -> Int? {
    guard queues >= 1, slotsPerQueue >= 1, queues <= completionLimit,
      slotsPerQueue <= completionLimit / queues
    else { return nil }
    return queues * slotsPerQueue
  }

  /// Words of storage a table for `queues` hardware queues of
  /// `slotsPerQueue` posted buffers needs; nil when either is not positive
  /// or their product is outside 1...completionLimit.
  public static func storageWords(queues: Int, slotsPerQueue: Int) -> Int? {
    guard let capacity = capacity(queues: queues, slotsPerQueue: slotsPerQueue) else { return nil }
    return header + indexSlots(for: capacity) * recordWords
  }

  /// Format `storage` as a table with no retries. Nil when the geometry is
  /// out of range or the storage is short.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, queues: Int, slotsPerQueue: Int
  ) {
    guard let capacity = Self.capacity(queues: queues, slotsPerQueue: slotsPerQueue),
      let needed = Self.storageWords(queues: queues, slotsPerQueue: slotsPerQueue),
      storage.count >= needed
    else { return nil }
    // Invariant: `needed <= storage.count`, so every header and index word
    // written below lies inside the owner's storage.
    for i in 0..<needed { storage[i] = 0 }
    storage[0] = UInt64(queues)
    storage[1] = UInt64(slotsPerQueue)
    storage[2] = UInt64(capacity)
    storage[3] = UInt64(Self.indexSlots(for: capacity))
    words = storage
  }

  /// Use `storage` a table was formatted in. Nil when its header does not
  /// describe a table that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[0] >= 1, storage[1] >= 1,
      storage[0] <= UInt64(Self.completionLimit),
      storage[1] <= UInt64(Self.completionLimit) / storage[0]
    else { return nil }
    let queues = Int(storage[0])
    let slotsPerQueue = Int(storage[1])
    guard let capacity = Self.capacity(queues: queues, slotsPerQueue: slotsPerQueue),
      let needed = Self.storageWords(queues: queues, slotsPerQueue: slotsPerQueue),
      storage.count >= needed, storage[2] == UInt64(capacity),
      storage[3] == UInt64(Self.indexSlots(for: capacity)), storage[4] <= storage[2]
    else { return nil }
    words = storage
  }

  public var queues: Int { Int(words[0]) }
  public var slotsPerQueue: Int { Int(words[1]) }
  public var capacity: Int { Int(words[2]) }
  public var count: Int { Int(words[4]) }
  private var indexSlots: Int { Int(words[3]) }

  // Invariant for every accessor below: slots are below `indexSlots`; both
  // initializers proved the storage holds that many records after the
  // header.
  private func record(_ slot: Int) -> Int { Self.header + slot * Self.recordWords }

  private func home(queue: Int, id: UInt64) -> Int {
    var x = id ^ ((UInt64(queue) &+ 1) &* 0x9e37_79b9_7f4a_7c15)
    x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
    x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
    return Int((x ^ (x >> 31)) & UInt64(indexSlots - 1))
  }

  private func valid(_ queue: Int) -> Bool { queue >= 0 && queue < queues }

  /// Where `(queue, id)` is held, or nil when it is absent. The table is
  /// at most half full, so the probe ends at an empty slot.
  private func position(queue: Int, id: UInt64) -> Int? {
    var slot = home(queue: queue, id: id)
    while true {
      let r = record(slot)
      if words[r] == 0 { return nil }
      if words[r + 1] == UInt64(queue + 1), words[r + 2] == id { return slot }
      slot = (slot + 1) & (indexSlots - 1)
    }
  }

  /// Whether validated completion `id` of `queue` is waiting for a
  /// synchronization retry.
  public func contains(_ queue: Int, id: UInt64) -> Bool {
    valid(queue) && position(queue: queue, id: id) != nil
  }

  /// Remember that validated completion `id` is awaiting a synchronization
  /// retry on `queue`. Repeating the same completion is true and changes
  /// nothing. False, changing nothing, when the queue is outside the
  /// interface or every posted receive slot already holds a retry.
  @discardableResult
  public func insert(_ queue: Int, id: UInt64) -> Bool {
    guard valid(queue) else { return false }
    var slot = home(queue: queue, id: id)
    while true {
      let r = record(slot)
      if words[r] == 0 { break }
      if words[r + 1] == UInt64(queue + 1), words[r + 2] == id { return true }
      slot = (slot + 1) & (indexSlots - 1)
    }
    guard count < capacity else { return false }
    let r = record(slot)
    words[r] = Self.occupied
    words[r + 1] = UInt64(queue + 1)
    words[r + 2] = id
    words[4] += 1
    return true
  }

  /// Forget every retry. Driver epoch recovery uses this after reclaiming
  /// the old queues: their validated-but-unsynchronized completions can
  /// never be retried, and must neither occupy the table nor masquerade as
  /// completions of a later epoch.
  public func removeAll() {
    // Invariant: the initializer proved the index records fit the storage.
    for i in Self.header..<(Self.header + indexSlots * Self.recordWords) { words[i] = 0 }
    words[4] = 0
  }

  /// Forget the retry of completion `id` on `queue`, after it synchronizes
  /// or the completion is otherwise retired. False when it is not held.
  @discardableResult
  public func clear(_ queue: Int, id: UInt64) -> Bool {
    guard valid(queue), var gap = position(queue: queue, id: id) else { return false }
    // Close the gap: every later record of the same probe run moves back
    // when its home lies at or before the gap, so no probe ever meets an
    // empty slot before its key.
    var slot = (gap + 1) & (indexSlots - 1)
    while true {
      let r = record(slot)
      if words[r] == 0 { break }
      let queued = Int(words[r + 1] - 1)
      let distance = (slot &- home(queue: queued, id: words[r + 2])) & (indexSlots - 1)
      if distance >= ((slot &- gap) & (indexSlots - 1)) {
        let g = record(gap)
        for i in 0..<Self.recordWords { words[g + i] = words[r + i] }
        gap = slot
      }
      slot = (slot + 1) & (indexSlots - 1)
    }
    words[record(gap)] = 0
    words[4] -= 1
    return true
  }
}
