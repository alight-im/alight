/// Fixed first-in-first-out storage of the transport object ids one pump
/// pass snapshots before servicing them (decision NET-175). Timer expiry,
/// egress retry and multipath subflow service all mutate the indexed state
/// being walked: a timer service can arm the same instant's next deadline,
/// retry service changes retry membership, and rearming a subflow can
/// inspect or detach its session. The pass therefore walks fixed owner
/// memory rather than allocating a snapshot array. Capacity is the exact
/// geometry of the index being snapshotted, so a correct pump never grows
/// it behind kernel composition.
///
/// Copies of this value name the same storage. Every operation is
/// serialized by the pump that owns the list.
///
/// Storage layout: word 0 capacity, word 1 live count, word 2 head slot,
/// then one word per slot. Live object ids occupy slots head onward in
/// circular order; dead slots are not semantic state and need no clearing.
struct PumpObjectList {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 3

  static func storageWords(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= Int.max - header else { return nil }
    return header + capacity
  }

  init?(formatting words: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let count = Self.storageWords(capacity: capacity), words.count >= count else { return nil }
    self.words = words
    words[0] = UInt64(capacity)
    words[1] = 0
    words[2] = 0
  }

  init?(attaching words: UnsafeMutableBufferPointer<UInt64>) {
    guard words.count >= Self.header, words[0] >= 1, words[0] <= UInt64(Int.max) else { return nil }
    let capacity = Int(words[0])
    guard let count = Self.storageWords(capacity: capacity), words.count >= count,
      words[1] <= words[0], words[2] < words[0]
    else { return nil }
    self.words = words
  }

  var capacity: Int { Int(words[0]) }
  var count: Int { Int(words[1]) }
  var isEmpty: Bool { count == 0 }
  private var head: Int { Int(words[2]) }

  private func slot(_ index: Int) -> Int { Self.header + index }

  /// Circular position `count` live entries after head, without relying on
  /// their sum fitting Int when a composition asks for extreme geometry.
  private func appendPosition() -> Int {
    let tail = capacity - head
    return count < tail ? head + count : count - tail
  }

  /// Append `id` after every live id, or false when every fixed slot is
  /// occupied. Zero is a valid object id of its namespace and is preserved
  /// exactly like every other value.
  @discardableResult
  func append(_ id: UInt64) -> Bool {
    guard count < capacity else { return false }
    words[slot(appendPosition())] = id
    words[1] += 1
    return true
  }

  /// Remove and return the oldest live id, nil when empty.
  func popFirst() -> UInt64? {
    guard count != 0 else { return nil }
    let result = words[slot(head)]
    words[2] = UInt64((head + 1) % capacity)
    words[1] -= 1
    return result
  }

  /// Forget every live id. Object ids are scalar values, so no per-entry
  /// destruction walk is needed before owner memory is released.
  func removeAll() {
    words[1] = 0
    words[2] = 0
  }
}
