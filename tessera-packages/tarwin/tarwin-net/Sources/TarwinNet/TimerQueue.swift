/// Deadline registry for the network runtime (COMPOSITION.md §4): one per
/// serialized interface generation feeding connection, listener and
/// neighbor deadlines into the pump loop. The owner supplies ids; nothing
/// here knows what they mean.
///
/// Allocation-free (decision NET-036). All state lives in words the owner
/// supplies, sized by `storageWords(capacity:)`: a binary min-heap of
/// armings and an open-addressed index from id to heap position, kept at
/// most half full with backward-shift deletion. Each id holds exactly one
/// heap entry, so re-arming and disarming remove the old deadline in place
/// and the registry never holds more than its live armings. A full registry
/// refuses a new id; the owner moves it into larger storage with
/// `move(into:)`.
///
/// Storage layout, in 64-bit words:
///   0 live count, 1 serial, 2 capacity, 3 index slot count,
///   then `capacity` heap entries of four words (deadline, serial, id,
///   index slot), then the index: one word per slot holding heap position
///   plus one, zero when empty.
public struct TimerHeap {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 4
  private static let entryWords = 4

  private static func slots(for capacity: Int) -> Int {
    var slots = 4
    while slots < capacity * 2 { slots <<= 1 }
    return slots
  }

  /// The largest capacity one registry can be formatted with.
  public static var capacityLimit: Int { 1 << 40 }

  /// Words of storage a registry of `capacity` armings needs; nil for a
  /// capacity outside 1...capacityLimit.
  public static func storageWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit else { return nil }
    return header + capacity * entryWords + slots(for: capacity)
  }

  /// Format `storage` as an empty registry of `capacity` armings. Nil when
  /// the storage is shorter than `storageWords(capacity:)`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed else {
      return nil
    }
    words = storage
    // Invariant: `needed <= storage.count`, so every word written is inside
    // the owner's storage.
    for i in 0..<needed { words[i] = 0 }
    words[2] = UInt64(capacity)
    words[3] = UInt64(Self.slots(for: capacity))
  }

  /// Use `storage` a registry was formatted in. Nil when its header does
  /// not describe a registry that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[2] <= UInt64(Self.capacityLimit) else {
      return nil
    }
    let capacity = Int(storage[2])
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      storage[3] == UInt64(Self.slots(for: capacity)), storage[0] <= storage[2]
    else { return nil }
    words = storage
  }

  public var count: Int { Int(words[0]) }
  public var capacity: Int { Int(words[2]) }
  private var slotCount: Int { Int(words[3]) }

  // Invariant for every accessor below: heap positions are below `capacity`
  // and slots below `slotCount`, and both initializers proved the storage
  // holds `capacity` entries and `slotCount` slots after the header.
  private func entry(_ position: Int) -> Int { Self.header + position * Self.entryWords }
  private func slotWord(_ slot: Int) -> Int { Self.header + capacity * Self.entryWords + slot }

  private func home(_ id: UInt64) -> Int {
    var x = id &+ 0x9e37_79b9_7f4a_7c15
    x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
    x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
    return Int((x ^ (x >> 31)) & UInt64(slotCount - 1))
  }

  /// The heap position of `id`, or nil when it is not armed. The index is
  /// at most half full, so the probe ends at an empty slot.
  private func position(of id: UInt64) -> Int? {
    var slot = home(id)
    while true {
      let held = words[slotWord(slot)]
      if held == 0 { return nil }
      if words[entry(Int(held) - 1) + 2] == id { return Int(held) - 1 }
      slot = (slot + 1) & (slotCount - 1)
    }
  }

  private func before(_ a: Int, _ b: Int) -> Bool {
    let ea = entry(a)
    let eb = entry(b)
    return words[ea] != words[eb] ? words[ea] < words[eb] : words[ea + 1] < words[eb + 1]
  }

  /// Exchange two heap entries and repoint their index slots.
  private func swap(_ a: Int, _ b: Int) {
    let ea = entry(a)
    let eb = entry(b)
    for i in 0..<Self.entryWords {
      let held = words[ea + i]
      words[ea + i] = words[eb + i]
      words[eb + i] = held
    }
    words[slotWord(Int(words[ea + 3]))] = UInt64(a + 1)
    words[slotWord(Int(words[eb + 3]))] = UInt64(b + 1)
  }

  private func siftUp(_ start: Int) {
    var i = start
    while i > 0 {
      let parent = (i - 1) / 2
      guard before(i, parent) else { return }
      swap(i, parent)
      i = parent
    }
  }

  private func siftDown(_ start: Int) {
    var i = start
    let count = self.count
    while true {
      var smallest = i
      let left = 2 * i + 1
      if left < count, before(left, smallest) { smallest = left }
      if left + 1 < count, before(left + 1, smallest) { smallest = left + 1 }
      guard smallest != i else { return }
      swap(i, smallest)
      i = smallest
    }
  }

  /// Add an arming the index does not hold. The caller proved room.
  private func insert(_ id: UInt64, deadline: UInt64, serial: UInt64) {
    var slot = home(id)
    while words[slotWord(slot)] != 0 { slot = (slot + 1) & (slotCount - 1) }
    let position = count
    let e = entry(position)
    words[e] = deadline
    words[e + 1] = serial
    words[e + 2] = id
    words[e + 3] = UInt64(slot)
    words[slotWord(slot)] = UInt64(position + 1)
    words[0] += 1
    siftUp(position)
  }

  /// Remove the arming at heap `position`.
  private func remove(at position: Int) {
    // Empty the index slot, then close the gap: every later entry of the
    // same probe run moves back when its home lies at or before the gap,
    // so no probe ever meets an empty slot before its entry.
    var gap = Int(words[entry(position) + 3])
    var slot = (gap + 1) & (slotCount - 1)
    while true {
      let held = words[slotWord(slot)]
      if held == 0 { break }
      let e = entry(Int(held) - 1)
      let distance = (slot &- home(words[e + 2])) & (slotCount - 1)
      if distance >= ((slot &- gap) & (slotCount - 1)) {
        words[slotWord(gap)] = held
        words[e + 3] = UInt64(gap)
        gap = slot
      }
      slot = (slot + 1) & (slotCount - 1)
    }
    words[slotWord(gap)] = 0

    let last = count - 1
    if position != last {
      let e = entry(position)
      let l = entry(last)
      for i in 0..<Self.entryWords { words[e + i] = words[l + i] }
      words[slotWord(Int(words[e + 3]))] = UInt64(position + 1)
    }
    words[0] -= 1
    if position != last {
      siftUp(position)
      siftDown(position)
    }
  }

  /// Arm `id`, or move its deadline when it is armed. Among equal deadlines
  /// the earliest arming fires first. False, changing nothing, when `id` is
  /// new and the registry is full.
  public func arm(_ id: UInt64, at deadline: UInt64) -> Bool {
    if let position = position(of: id) {
      words[1] &+= 1
      let e = entry(position)
      words[e] = deadline
      words[e + 1] = words[1]
      siftUp(position)
      siftDown(position)
      return true
    }
    guard count < capacity else { return false }
    words[1] &+= 1
    insert(id, deadline: deadline, serial: words[1])
    return true
  }

  public func disarm(_ id: UInt64) {
    if let position = position(of: id) { remove(at: position) }
  }

  /// The earliest deadline, or nil when nothing is armed.
  public func nextDeadline() -> UInt64? { count == 0 ? nil : words[entry(0)] }

  /// The next id due at `now`, disarmed as returned; nil when none is due.
  /// Successive calls yield due ids in deadline order.
  public func popDue(now: UInt64) -> UInt64? {
    guard count > 0, words[entry(0)] <= now else { return nil }
    let id = words[entry(0) + 2]
    remove(at: 0)
    return id
  }

  /// Move every arming into `other`, which must be empty and hold at least
  /// `count`; the firing order is unchanged. False, changing nothing,
  /// otherwise. This registry is empty afterwards.
  public func move(into other: TimerHeap) -> Bool {
    guard other.count == 0, other.capacity >= count, other.words.baseAddress != words.baseAddress
    else { return false }
    for position in 0..<count {
      let e = entry(position)
      other.insert(words[e + 2], deadline: words[e], serial: words[e + 1])
    }
    other.words[1] = words[1]
    let slots = slotCount
    for slot in 0..<slots { words[slotWord(slot)] = 0 }
    words[0] = 0
    return true
  }
}
