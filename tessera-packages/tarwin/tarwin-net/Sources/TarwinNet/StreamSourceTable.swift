import TarwinNetIPv6

/// Fixed token-keyed storage of pinned stream-send sources. A live source
/// occupies one inline closure-record slot and exact token lookup probes
/// owner memory; no source registry grows behind kernel composition. The
/// memory a source pins remains caller memory by the zero-copy contract —
/// this table owns only the token, owning connection and closures.
///
/// Copies of this value name the same storage. Every operation is
/// serialized by the worker that owns the table.
struct StreamSourceTable {
  private let objects: UnsafeMutableRawBufferPointer
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let tokens: WordMap

  private static let header = 2

  private static var objectStride: Int {
    let stride = MemoryLayout<StreamSendSource>.stride
    let alignment = MemoryLayout<StreamSendSource>.alignment
    return (stride + alignment - 1) / alignment * alignment
  }

  static func objectBytes(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= WordMap.capacityLimit,
      capacity <= Int.max / objectStride
    else { return nil }
    return capacity * objectStride
  }

  static func storageWords(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= WordMap.capacityLimit,
      let tokenWords = WordMap.storageWords(capacity: capacity, valueWords: 1),
      capacity <= (Int.max - header) / 3
    else { return nil }
    let fixed = header + capacity * 3
    guard tokenWords <= Int.max - fixed else { return nil }
    return fixed + tokenWords
  }

  private static func freeIndex(_ index: Int) -> Int { header + index }
  private static func tokenIndex(capacity: Int, slot: Int) -> Int { header + capacity + slot }
  private static func connectionIndex(capacity: Int, slot: Int) -> Int { header + capacity * 2 + slot }
  private static func tokenStorageOffset(capacity: Int) -> Int { header + capacity * 3 }

  private static func tokenStorage(
    _ words: UnsafeMutableBufferPointer<UInt64>, capacity: Int
  ) -> UnsafeMutableBufferPointer<UInt64>? {
    guard let count = WordMap.storageWords(capacity: capacity, valueWords: 1),
      let base = words.baseAddress,
      words.count >= tokenStorageOffset(capacity: capacity) + count
    else { return nil }
    return UnsafeMutableBufferPointer(
      start: base.advanced(by: tokenStorageOffset(capacity: capacity)), count: count)
  }

  init?(
    formatting objects: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>, capacity: Int
  ) {
    guard let objectBytes = Self.objectBytes(capacity: capacity),
      let wordCount = Self.storageWords(capacity: capacity),
      objects.count >= objectBytes, words.count >= wordCount,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<StreamSendSource>.alignment) == 0,
      let tokenStorage = Self.tokenStorage(words, capacity: capacity),
      let tokens = WordMap(formatting: tokenStorage, capacity: capacity, valueWords: 1)
    else { return nil }
    self.objects = objects
    self.words = words
    self.tokens = tokens
    words[0] = UInt64(capacity)
    words[1] = UInt64(capacity)
    for index in 0..<capacity {
      words[Self.freeIndex(index)] = UInt64(capacity - index)
      words[Self.tokenIndex(capacity: capacity, slot: index)] = 0
      words[Self.connectionIndex(capacity: capacity, slot: index)] = 0
    }
  }

  init?(attaching objects: UnsafeMutableRawBufferPointer, words: UnsafeMutableBufferPointer<UInt64>) {
    guard words.count >= Self.header, words[0] >= 1, words[0] <= UInt64(WordMap.capacityLimit),
      words[1] <= words[0]
    else { return nil }
    let capacity = Int(words[0])
    guard let objectBytes = Self.objectBytes(capacity: capacity),
      let wordCount = Self.storageWords(capacity: capacity),
      objects.count >= objectBytes, words.count >= wordCount,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<StreamSendSource>.alignment) == 0,
      let tokenStorage = Self.tokenStorage(words, capacity: capacity),
      let tokens = WordMap(attaching: tokenStorage),
      tokens.capacity == capacity, tokens.valueWords == 1
    else { return nil }
    self.objects = objects
    self.words = words
    self.tokens = tokens
  }

  var capacity: Int { Int(words[0]) }
  var count: Int { tokens.count }
  private var freeCount: Int { Int(words[1]) }

  private func object(_ slot: Int) -> UnsafeMutablePointer<StreamSendSource> {
    precondition(slot >= 0 && slot < capacity)
    return objects.baseAddress.unsafelyUnwrapped.advanced(by: slot * Self.objectStride)
      .assumingMemoryBound(to: StreamSendSource.self)
  }

  private func popFreeSlot() -> Int? {
    guard freeCount > 0 else { return nil }
    words[1] -= 1
    return Int(words[Self.freeIndex(freeCount)]) - 1
  }

  private func pushFreeSlot(_ slot: Int) {
    precondition(slot >= 0 && slot < capacity && freeCount < capacity)
    words[Self.freeIndex(freeCount)] = UInt64(slot + 1)
    words[1] += 1
  }

  private func token(ofSlot slot: Int) -> UInt64 {
    words[Self.tokenIndex(capacity: capacity, slot: slot)]
  }

  private func connection(ofSlot slot: Int) -> UInt64 {
    words[Self.connectionIndex(capacity: capacity, slot: slot)]
  }

  func contains(_ token: UInt64) -> Bool { tokens.position(of: token) != nil }

  /// Insert one nonzero token's source and owning connection. False,
  /// changing nothing, for zero, duplicate or full storage.
  @discardableResult
  func insert(token: UInt64, connection: UInt64, source: StreamSendSource) -> Bool {
    guard token != 0, connection != 0, !contains(token), let slot = popFreeSlot() else {
      return false
    }
    guard let position = tokens.insert(token) else {
      pushFreeSlot(slot)
      return false
    }
    tokens[position, 0] = UInt64(slot + 1)
    words[Self.tokenIndex(capacity: capacity, slot: slot)] = token
    words[Self.connectionIndex(capacity: capacity, slot: slot)] = connection
    object(slot).initialize(to: source)
    return true
  }

  private func slot(of token: UInt64) -> Int? {
    guard let position = tokens.position(of: token) else { return nil }
    let slot = Int(tokens[position, 0]) - 1
    return slot >= 0 && slot < capacity ? slot : nil
  }

  /// The source registered for `token`, copied from its inline record.
  func source(_ token: UInt64) -> StreamSendSource? {
    guard let slot = slot(of: token) else { return nil }
    return object(slot).pointee
  }

  /// The connection that owns `token`, or nil when the token is absent.
  func connection(_ token: UInt64) -> UInt64? {
    guard let slot = slot(of: token) else { return nil }
    return connection(ofSlot: slot)
  }

  /// Remove one token, moving its source out with its owning connection.
  func remove(_ token: UInt64) -> (source: StreamSendSource, connection: UInt64)? {
    guard let slot = slot(of: token), tokens.remove(token) else { return nil }
    let connection = connection(ofSlot: slot)
    words[Self.tokenIndex(capacity: capacity, slot: slot)] = 0
    words[Self.connectionIndex(capacity: capacity, slot: slot)] = 0
    let source = object(slot).move()
    pushFreeSlot(slot)
    return (source, connection)
  }

  /// Move every source out, leaving the storage empty before its memory is
  /// released. Registration teardown is serialized and bounded by capacity.
  func removeAll() {
    for slot in 0..<capacity {
      let token = token(ofSlot: slot)
      if token != 0 { _ = remove(token) }
    }
  }
}
