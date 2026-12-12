import TarwinNetIPv6
/// A map from a 64-bit key to a fixed number of 64-bit value words, for the
/// indexes of the network runtime: which slot holds a connection, how many
/// owners reserved a token, where a listener's queue starts and ends.
///
/// Allocation-free (decision NET-036). All state lives in words the owner
/// supplies, sized by `storageWords(capacity:valueWords:)`: an
/// open-addressed table kept at most half full, closed by backward-shift
/// deletion, so a lookup probes a short run whatever the map has held
/// before. A full map refuses a new key; the owner moves it into larger
/// storage with `move(into:)`. Copies of this value name the same storage.
///
/// Storage layout, in 64-bit words:
///   0 live count, 1 capacity, 2 slot count, 3 value words per key,
///   then one record per slot: a word that is zero when the slot is empty,
///   the key, and the value words.
public struct WordMap {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 4

  /// The smallest power of two that keeps `capacity` keys at most half
  /// full, and at least four. `capacity` is within 1...capacityLimit.
  private static func slots(for capacity: Int) -> Int {
    let wanted = UInt64(max(capacity * 2, 4))
    return 1 << (64 - (wanted - 1).leadingZeroBitCount)
  }

  /// The largest capacity and value width one map can be formatted with.
  public static var capacityLimit: Int { 1 << 40 }
  public static var valueWordsLimit: Int { 64 }

  /// Words of storage a map of `capacity` keys needs; nil for a capacity
  /// outside 1...capacityLimit or a value width outside 0...valueWordsLimit.
  public static func storageWords(capacity: Int, valueWords: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit, valueWords >= 0, valueWords <= valueWordsLimit
    else { return nil }
    return header + slots(for: capacity) * (2 + valueWords)
  }

  /// Format `storage` as an empty map. Nil when the storage is shorter
  /// than `storageWords(capacity:valueWords:)`.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int, valueWords: Int
  ) {
    guard let needed = Self.storageWords(capacity: capacity, valueWords: valueWords),
      storage.count >= needed
    else { return nil }
    words = storage
    // Invariant: `needed <= storage.count`, so every word written is inside
    // the owner's storage.
    for i in 0..<needed { words[i] = 0 }
    words[1] = UInt64(capacity)
    words[2] = UInt64(Self.slots(for: capacity))
    words[3] = UInt64(valueWords)
  }

  /// Use `storage` a map was formatted in. Nil when its header does not
  /// describe a map that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[1] <= UInt64(Self.capacityLimit),
      storage[3] <= UInt64(Self.valueWordsLimit)
    else { return nil }
    let capacity = Int(storage[1])
    guard
      let needed = Self.storageWords(capacity: capacity, valueWords: Int(storage[3])),
      storage.count >= needed, storage[2] == UInt64(Self.slots(for: capacity)),
      storage[0] <= storage[1]
    else { return nil }
    words = storage
  }

  public var count: Int { Int(words[0]) }
  public var capacity: Int { Int(words[1]) }
  public var valueWords: Int { Int(words[3]) }
  private var slotCount: Int { Int(words[2]) }
  private var recordWords: Int { 2 + valueWords }

  // Invariant for every accessor below: slots are below `slotCount`, and
  // both initializers proved the storage holds `slotCount` records after
  // the header.
  private func record(_ slot: Int) -> Int { Self.header + slot * recordWords }

  private func home(_ key: UInt64) -> Int {
    var x = key &+ 0x9e37_79b9_7f4a_7c15
    x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
    x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
    return Int((x ^ (x >> 31)) & UInt64(slotCount - 1))
  }

  /// Where `key` is held, or nil when it is absent. A position names the
  /// key's values until the next insertion or removal. The table is at
  /// most half full, so the probe ends at an empty slot.
  public func position(of key: UInt64) -> Int? {
    var slot = home(key)
    while true {
      let r = record(slot)
      if words[r] == 0 { return nil }
      if words[r + 1] == key { return slot }
      slot = (slot + 1) & (slotCount - 1)
    }
  }

  public func contains(_ key: UInt64) -> Bool { position(of: key) != nil }

  /// Value word `word` of the key at `position`.
  public subscript(position: Int, word: Int) -> UInt64 {
    get {
      precondition(holds(position, word))
      return words[record(position) + 2 + word]
    }
    nonmutating set {
      precondition(holds(position, word))
      words[record(position) + 2 + word] = newValue
    }
  }

  private func holds(_ position: Int, _ word: Int) -> Bool {
    position >= 0 && position < slotCount && word >= 0 && word < valueWords
      && words[record(position)] != 0
  }

  /// The key held at `position`.
  public func key(at position: Int) -> UInt64 {
    precondition(position >= 0 && position < slotCount && words[record(position)] != 0)
    return words[record(position) + 1]
  }

  /// The position of `key`, added with zero values when it was absent. Nil,
  /// changing nothing, when `key` is new and the map is full.
  public func insert(_ key: UInt64) -> Int? {
    var slot = home(key)
    while true {
      let r = record(slot)
      if words[r] == 0 { break }
      if words[r + 1] == key { return slot }
      slot = (slot + 1) & (slotCount - 1)
    }
    guard count < capacity else { return nil }
    let r = record(slot)
    words[r] = 1
    words[r + 1] = key
    for i in 0..<valueWords { words[r + 2 + i] = 0 }
    words[0] += 1
    return slot
  }

  /// Remove `key`. False when it was absent.
  public func remove(_ key: UInt64) -> Bool {
    guard var gap = position(of: key) else { return false }
    // Close the gap: every later record of the same probe run moves back
    // when its home lies at or before the gap, so no probe ever meets an
    // empty slot before its key.
    var slot = (gap + 1) & (slotCount - 1)
    while true {
      let r = record(slot)
      if words[r] == 0 { break }
      let distance = (slot &- home(words[r + 1])) & (slotCount - 1)
      if distance >= ((slot &- gap) & (slotCount - 1)) {
        let g = record(gap)
        for i in 0..<recordWords { words[g + i] = words[r + i] }
        gap = slot
      }
      slot = (slot + 1) & (slotCount - 1)
    }
    words[record(gap)] = 0
    words[0] -= 1
    return true
  }

  /// Drop every key. The table keeps its capacity and storage; removal is
  /// one bounded pass over the slots rather than per-key probing.
  public func removeAll() {
    for slot in 0..<slotCount { words[record(slot)] = 0 }
    words[0] = 0
  }

  /// Visit every occupied position exactly once. Positions are probe-table
  /// slots, not insertion or key order; callers that need a semantic order
  /// must keep it separately. The closure runs synchronously and must not
  /// mutate the map it is visiting.
  public func forEachPosition(_ body: (Int) -> Void) {
    for slot in 0..<slotCount where words[record(slot)] != 0 { body(slot) }
  }

  /// Move every key and its values into `other`, which must be empty, hold
  /// at least `count` keys and have the same value width. False, changing
  /// nothing, otherwise. This map is empty afterwards.
  public func move(into other: WordMap) -> Bool {
    guard other.count == 0, other.capacity >= count, other.valueWords == valueWords,
      other.words.baseAddress != words.baseAddress
    else { return false }
    for slot in 0..<slotCount {
      let r = record(slot)
      if words[r] == 0 { continue }
      // `other` has room for every key (checked above).
      if let position = other.insert(words[r + 1]) {
        for i in 0..<valueWords { other[position, i] = words[r + 2 + i] }
      }
      words[r] = 0
    }
    words[0] = 0
    return true
  }
}
