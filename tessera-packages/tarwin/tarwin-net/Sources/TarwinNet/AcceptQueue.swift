/// Streams whose handshake completed and that no accept has taken yet, for
/// every listener of one worker. Each entry is linked into two orders, its
/// listener's and the worker's, so taking the oldest stream of one
/// listener, asking whether a listener has one, and finding the listener
/// of a stream are all constant work however many streams other listeners
/// are holding (decision NET-033).
///
/// Allocation-free (decision NET-036). All state lives in words the owner
/// supplies, sized by `storageWords(capacity:)`. A full list refuses a new
/// stream; the owner moves it into larger storage with `move(into:)`.
/// Copies of this value name the same storage.
///
/// Storage layout, in 64-bit words:
///   0 live count, 1 capacity, 2 oldest entry, 3 newest entry, 4 first
///   free entry, 5 where the stream index starts, 6 where the listener
///   index starts, 7 unused,
///   then `capacity` entries of six words (connection, listener, the
///   entries before and after it in arrival order, the entries before and
///   after it among its listener's; a free entry keeps the next free one
///   in its first word), then the stream index (`WordMap`: connection to
///   entry) and the listener index (`WordMap`: listener to its oldest
///   entry, newest entry and count). An entry is named by its number plus
///   one; zero names none.
public struct AcceptList {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let byConnection: WordMap
  private let byListener: WordMap

  private static let header = 8
  private static let entryWords = 6

  /// The largest capacity one list can be formatted with.
  public static var capacityLimit: Int { 1 << 32 }

  /// Words of storage a list of `capacity` waiting streams needs; nil for
  /// a capacity outside 1...capacityLimit.
  public static func storageWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit,
      let connections = WordMap.storageWords(capacity: capacity, valueWords: 1),
      let listeners = WordMap.storageWords(capacity: capacity, valueWords: 3)
    else { return nil }
    return header + capacity * entryWords + connections + listeners
  }

  /// Format `storage` as an empty list of `capacity` streams. Nil when the
  /// storage is shorter than `storageWords(capacity:)`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      let connectionWords = WordMap.storageWords(capacity: capacity, valueWords: 1)
    else { return nil }
    let connectionsAt = Self.header + capacity * Self.entryWords
    let listenersAt = connectionsAt + connectionWords
    // Invariant: both ranges lie inside `needed <= storage.count` words.
    guard
      let byConnection = WordMap(
        formatting: UnsafeMutableBufferPointer(rebasing: storage[connectionsAt..<listenersAt]),
        capacity: capacity, valueWords: 1),
      let byListener = WordMap(
        formatting: UnsafeMutableBufferPointer(rebasing: storage[listenersAt..<needed]),
        capacity: capacity, valueWords: 3)
    else { return nil }
    words = storage
    self.byConnection = byConnection
    self.byListener = byListener
    for i in 0..<Self.header { words[i] = 0 }
    words[1] = UInt64(capacity)
    words[5] = UInt64(connectionsAt)
    words[6] = UInt64(listenersAt)
    // Thread every entry onto the free list, lowest first.
    for index in 0..<capacity {
      let e = Self.header + index * Self.entryWords
      for i in 0..<Self.entryWords { words[e + i] = 0 }
      words[e] = index + 1 < capacity ? UInt64(index + 2) : 0
    }
    words[4] = 1
  }

  /// Use `storage` a list was formatted in. Nil when its header does not
  /// describe a list that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[1] <= UInt64(Self.capacityLimit) else {
      return nil
    }
    let capacity = Int(storage[1])
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      let connectionWords = WordMap.storageWords(capacity: capacity, valueWords: 1),
      storage[0] <= storage[1], storage[2] <= storage[1], storage[3] <= storage[1],
      storage[4] <= storage[1]
    else { return nil }
    let connectionsAt = Self.header + capacity * Self.entryWords
    let listenersAt = connectionsAt + connectionWords
    guard storage[5] == UInt64(connectionsAt), storage[6] == UInt64(listenersAt),
      let byConnection = WordMap(
        attaching: UnsafeMutableBufferPointer(rebasing: storage[connectionsAt..<listenersAt])),
      let byListener = WordMap(
        attaching: UnsafeMutableBufferPointer(rebasing: storage[listenersAt..<needed])),
      byConnection.valueWords == 1, byListener.valueWords == 3,
      byConnection.capacity == capacity, byListener.capacity == capacity
    else { return nil }
    words = storage
    self.byConnection = byConnection
    self.byListener = byListener
  }

  public var count: Int { Int(words[0]) }
  public var capacity: Int { Int(words[1]) }

  // Invariant for the accessors below: an entry name is 1...capacity, and
  // both initializers proved the storage holds `capacity` entries after
  // the header.
  private func entry(_ name: UInt64) -> Int {
    precondition(name >= 1 && name <= words[1], "accept entry out of range")
    return Self.header + (Int(name) - 1) * Self.entryWords
  }

  /// Streams waiting on one listener.
  public func count(listener: UInt64) -> Int {
    guard let position = byListener.position(of: listener) else { return 0 }
    return Int(byListener[position, 2])
  }

  /// The listener whose accept queue holds `connection`.
  public func listener(of connection: UInt64) -> UInt64? {
    guard let position = byConnection.position(of: connection) else { return nil }
    return words[entry(byConnection[position, 0]) + 1]
  }

  /// The oldest waiting stream of any listener; nil when none waits.
  public var oldest: (connection: UInt64, listener: UInt64)? {
    guard words[2] != 0 else { return nil }
    let e = entry(words[2])
    return (connection: words[e], listener: words[e + 1])
  }

  /// The stream that arrived next after `connection`; nil when
  /// `connection` is the newest or does not wait here.
  public func next(after connection: UInt64) -> (connection: UInt64, listener: UInt64)? {
    guard let position = byConnection.position(of: connection) else { return nil }
    let after = words[entry(byConnection[position, 0]) + 3]
    guard after != 0 else { return nil }
    let e = entry(after)
    return (connection: words[e], listener: words[e + 1])
  }

  /// Add a stream as the newest of its listener. Adding a stream that
  /// already waits changes nothing and succeeds. False, changing nothing,
  /// when the list is full.
  public func append(connection: UInt64, listener: UInt64) -> Bool {
    if byConnection.contains(connection) { return true }
    guard words[4] != 0 else { return false }
    let name = words[4]
    let e = entry(name)
    // The indexes hold as many keys as there are entries, and an entry was
    // free, so neither insertion can be refused.
    guard let stream = byConnection.insert(connection), let ends = byListener.insert(listener)
    else { preconditionFailure("accept indexes disagree with the entries") }
    words[4] = words[e]
    words[e] = connection
    words[e + 1] = listener
    words[e + 2] = words[3]
    words[e + 3] = 0
    if words[3] != 0 { words[entry(words[3]) + 3] = name } else { words[2] = name }
    words[3] = name
    let listenerTail = byListener[ends, 1]
    words[e + 4] = listenerTail
    words[e + 5] = 0
    if listenerTail != 0 { words[entry(listenerTail) + 5] = name } else { byListener[ends, 0] = name }
    byListener[ends, 1] = name
    byListener[ends, 2] += 1
    byConnection[stream, 0] = name
    words[0] += 1
    return true
  }

  /// Oldest stream of one listener.
  public func take(listener: UInt64) -> UInt64? {
    guard let position = byListener.position(of: listener) else { return nil }
    return unlink(byListener[position, 0]).connection
  }

  /// Oldest stream of any listener.
  public func take() -> (connection: UInt64, listener: UInt64)? {
    guard words[2] != 0 else { return nil }
    return unlink(words[2])
  }

  /// Remove one stream wherever it stands (it died before any accept).
  public func remove(connection: UInt64) -> Bool {
    guard let position = byConnection.position(of: connection) else { return false }
    _ = unlink(byConnection[position, 0])
    return true
  }

  private func unlink(_ name: UInt64) -> (connection: UInt64, listener: UInt64) {
    let e = entry(name)
    let connection = words[e]
    let listener = words[e + 1]
    let before = words[e + 2]
    let after = words[e + 3]
    let listenerBefore = words[e + 4]
    let listenerAfter = words[e + 5]
    if before != 0 { words[entry(before) + 3] = after } else { words[2] = after }
    if after != 0 { words[entry(after) + 2] = before } else { words[3] = before }
    if listenerBefore != 0 { words[entry(listenerBefore) + 5] = listenerAfter }
    if listenerAfter != 0 { words[entry(listenerAfter) + 4] = listenerBefore }
    guard let ends = byListener.position(of: listener) else {
      preconditionFailure("a waiting stream's listener has no queue")
    }
    if byListener[ends, 2] == 1 {
      _ = byListener.remove(listener)
    } else {
      byListener[ends, 2] -= 1
      if listenerBefore == 0 { byListener[ends, 0] = listenerAfter }
      if listenerAfter == 0 { byListener[ends, 1] = listenerBefore }
    }
    _ = byConnection.remove(connection)
    for i in 1..<Self.entryWords { words[e + i] = 0 }
    words[e] = words[4]
    words[4] = name
    words[0] -= 1
    return (connection: connection, listener: listener)
  }

  /// Move every waiting stream into `other`, which must be empty and hold
  /// at least `count`; both orders are unchanged. False, changing nothing,
  /// otherwise. This list is empty afterwards.
  public func move(into other: AcceptList) -> Bool {
    guard other.count == 0, other.capacity >= count, other.words.baseAddress != words.baseAddress
    else { return false }
    while let stream = take() {
      // `other` has room for every stream (checked above).
      _ = other.append(connection: stream.connection, listener: stream.listener)
    }
    return true
  }
}
