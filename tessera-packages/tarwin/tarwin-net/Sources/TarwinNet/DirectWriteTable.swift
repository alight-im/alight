import TarwinNetIPv6

/// Fixed token-keyed storage of direct datagram destination writes. The
/// core direct-receive list remains the authority for bounded metadata,
/// capacity and one-shot completion; this table is only the composition
/// callback reference a scalar list cannot hold, in exactly the same
/// geometry. Writers consume checked packet memory rather than array
/// slices, so the fixed mechanism itself enters the kernel
/// profile while hosted array callers adapt at their own boundary. No
/// direct-write storage grows behind kernel composition.
///
/// Copies of this value name the same storage. Every operation is
/// serialized by the mailbox owner.
struct DirectWriteTable {
  typealias Write = (PacketBytes) -> Bool

  private let objects: UnsafeMutableRawBufferPointer
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let tokens: WordMap

  private static let header = 2

  private static var objectStride: Int {
    let stride = MemoryLayout<Write>.stride
    let alignment = MemoryLayout<Write>.alignment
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
      capacity <= (Int.max - header) / 2
    else { return nil }
    let fixed = header + capacity * 2
    guard tokenWords <= Int.max - fixed else { return nil }
    return fixed + tokenWords
  }

  private static func freeIndex(_ index: Int) -> Int { header + index }
  private static func ownerIndex(capacity: Int, slot: Int) -> Int { header + capacity + slot }
  private static func tokenStorageOffset(capacity: Int) -> Int { header + capacity * 2 }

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
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<Write>.alignment) == 0,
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
      words[Self.ownerIndex(capacity: capacity, slot: index)] = 0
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
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<Write>.alignment) == 0,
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

  private func object(_ slot: Int) -> UnsafeMutablePointer<Write> {
    precondition(slot >= 0 && slot < capacity)
    return objects.baseAddress.unsafelyUnwrapped.advanced(by: slot * Self.objectStride)
      .assumingMemoryBound(to: Write.self)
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

  private func owner(ofSlot slot: Int) -> UInt64 {
    words[Self.ownerIndex(capacity: capacity, slot: slot)]
  }

  func contains(_ token: UInt64) -> Bool { tokens.position(of: token) != nil }

  /// Insert one nonzero token's write. False, changing nothing, for zero,
  /// duplicate or full storage.
  @discardableResult
  func insert(_ token: UInt64, write: @escaping Write) -> Bool {
    guard token != 0, !contains(token), let slot = popFreeSlot() else { return false }
    guard let position = tokens.insert(token) else {
      pushFreeSlot(slot)
      return false
    }
    tokens[position, 0] = UInt64(slot + 1)
    words[Self.ownerIndex(capacity: capacity, slot: slot)] = token
    object(slot).initialize(to: write)
    return true
  }

  /// Remove one token's write, moving the closure out. Nil means the token
  /// was absent.
  func remove(_ token: UInt64) -> Write? {
    guard let position = tokens.position(of: token) else { return nil }
    let slot = Int(tokens[position, 0]) - 1
    guard slot >= 0, tokens.remove(token) else { return nil }
    words[Self.ownerIndex(capacity: capacity, slot: slot)] = 0
    pushFreeSlot(slot)
    return object(slot).move()
  }

  /// Move every write out, leaving the table empty. Owners use this
  /// before releasing object storage so closure captures end exactly once.
  func removeAll() {
    for slot in 0..<capacity {
      let token = owner(ofSlot: slot)
      if token != 0 { _ = remove(token) }
    }
  }

  /// Visit every live token and write. The closure runs synchronously and
  /// must not mutate the table.
  func forEach(_ body: (UInt64, borrowing Write) -> Void) {
    for slot in 0..<capacity {
      let token = owner(ofSlot: slot)
      if token != 0 { body(token, object(slot).pointee) }
    }
  }
}
