/// Fixed packet-filter attachment storage of one worker generation
/// (decision NET-171). A live attachment occupies one inline record; exact
/// hook-token lookup probes owner memory, and direction evaluation follows
/// one intrusive attachment-order chain. Neither hook population nor chain
/// memory grows behind kernel composition. The handler value is the probe
/// dispatcher's composition-owned closure: the table owns only the fixed
/// reference storage that reaches it.
///
/// Copies of this value name the same storage. Every operation is
/// serialized by the worker that owns the table.
struct PacketFilterAttachment {
  let token: UInt64
  let direction: PacketFilterDirection
  let handler: (PacketFilterContext) -> PacketFilterVerdict
}

struct PacketFilterAttachmentTable {
  private let objects: UnsafeMutableRawBufferPointer
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let tokens: WordMap

  private static let header = 5

  private static var objectStride: Int {
    let stride = MemoryLayout<PacketFilterAttachment>.stride
    let alignment = MemoryLayout<PacketFilterAttachment>.alignment
    return (stride + alignment - 1) / alignment * alignment
  }

  static func objectBytes(attachments: Int) -> Int? {
    guard attachments > 0, attachments <= WordMap.capacityLimit,
      attachments <= Int.max / objectStride
    else { return nil }
    return attachments * objectStride
  }

  static func storageWords(attachments: Int) -> Int? {
    guard attachments > 0, attachments <= WordMap.capacityLimit,
      let tokenWords = WordMap.storageWords(capacity: attachments, valueWords: 1),
      attachments <= (Int.max - header) / 3
    else { return nil }
    let fixed = header + attachments * 3
    guard tokenWords <= Int.max - fixed else { return nil }
    return fixed + tokenWords
  }

  private static func freeIndex(_ index: Int) -> Int { header + index }
  private static func ownerIndex(attachments: Int, slot: Int) -> Int { header + attachments + slot }
  private static func nextIndex(attachments: Int, slot: Int) -> Int {
    header + attachments * 2 + slot
  }
  private static func tokenStorageOffset(attachments: Int) -> Int { header + attachments * 3 }

  private static func tokenStorage(
    _ words: UnsafeMutableBufferPointer<UInt64>, attachments: Int
  ) -> UnsafeMutableBufferPointer<UInt64>? {
    guard let count = WordMap.storageWords(capacity: attachments, valueWords: 1),
      let base = words.baseAddress,
      words.count >= tokenStorageOffset(attachments: attachments) + count
    else { return nil }
    return UnsafeMutableBufferPointer(
      start: base.advanced(by: tokenStorageOffset(attachments: attachments)), count: count)
  }

  /// Format fixed storage for `attachments` simultaneous packet filters.
  init?(
    formatting objects: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>, attachments: Int
  ) {
    guard let objectBytes = Self.objectBytes(attachments: attachments),
      let wordCount = Self.storageWords(attachments: attachments),
      objects.count >= objectBytes, words.count >= wordCount,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<PacketFilterAttachment>.alignment) == 0,
      let tokenStorage = Self.tokenStorage(words, attachments: attachments),
      let tokens = WordMap(formatting: tokenStorage, capacity: attachments, valueWords: 1)
    else { return nil }
    self.objects = objects
    self.words = words
    self.tokens = tokens
    words[0] = UInt64(attachments)
    words[1] = 0
    words[2] = 0
    words[3] = 0
    words[4] = UInt64(attachments)
    for index in 0..<attachments {
      words[Self.freeIndex(index)] = UInt64(attachments - index)
      words[Self.ownerIndex(attachments: attachments, slot: index)] = 0
      words[Self.nextIndex(attachments: attachments, slot: index)] = 0
    }
  }

  /// Attach storage already formatted as a table.
  init?(attaching objects: UnsafeMutableRawBufferPointer, words: UnsafeMutableBufferPointer<UInt64>) {
    guard words.count >= Self.header, words[0] >= 1, words[0] <= UInt64(WordMap.capacityLimit),
      words[1] <= words[0], words[4] <= words[0]
    else { return nil }
    let attachments = Int(words[0])
    guard let objectBytes = Self.objectBytes(attachments: attachments),
      let wordCount = Self.storageWords(attachments: attachments),
      objects.count >= objectBytes, words.count >= wordCount,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<PacketFilterAttachment>.alignment) == 0,
      let tokenStorage = Self.tokenStorage(words, attachments: attachments),
      let tokens = WordMap(attaching: tokenStorage),
      tokens.capacity == attachments, tokens.valueWords == 1
    else { return nil }
    self.objects = objects
    self.words = words
    self.tokens = tokens
  }

  var capacity: Int { Int(words[0]) }
  var count: Int { tokens.count }
  var isEmpty: Bool { tokens.count == 0 }
  private var freeCount: Int { Int(words[4]) }

  private func object(_ slot: Int) -> UnsafeMutablePointer<PacketFilterAttachment> {
    precondition(slot >= 0 && slot < capacity)
    return objects.baseAddress.unsafelyUnwrapped.advanced(by: slot * Self.objectStride)
      .assumingMemoryBound(to: PacketFilterAttachment.self)
  }

  private func popFreeSlot() -> Int? {
    guard freeCount > 0 else { return nil }
    words[4] -= 1
    return Int(words[Self.freeIndex(freeCount)]) - 1
  }

  private func pushFreeSlot(_ slot: Int) {
    precondition(slot >= 0 && slot < capacity && freeCount < capacity)
    words[Self.freeIndex(freeCount)] = UInt64(slot + 1)
    words[4] += 1
  }

  private func owner(ofSlot slot: Int) -> UInt64 {
    words[Self.ownerIndex(attachments: capacity, slot: slot)]
  }

  private func next(ofSlot slot: Int) -> Int {
    Int(words[Self.nextIndex(attachments: capacity, slot: slot)])
  }

  private func setNext(ofSlot slot: Int, to next: Int) {
    words[Self.nextIndex(attachments: capacity, slot: slot)] = UInt64(next)
  }

  func contains(token: UInt64) -> Bool { tokens.position(of: token) != nil }

  /// Append one attachment. False, changing nothing, for a zero or
  /// duplicate token or a full table.
  @discardableResult
  func insert(
    token: UInt64, direction: PacketFilterDirection,
    handler: @escaping (PacketFilterContext) -> PacketFilterVerdict
  ) -> Bool {
    guard token != 0, !contains(token: token), let slot = popFreeSlot() else { return false }
    guard let tokenPosition = tokens.insert(token) else {
      pushFreeSlot(slot)
      return false
    }
    let storedSlot = UInt64(slot + 1)
    if words[1] == 0 {
      words[2] = storedSlot
    } else {
      setNext(ofSlot: Int(words[3]) - 1, to: slot + 1)
    }
    words[3] = storedSlot
    words[1] += 1
    tokens[tokenPosition, 0] = storedSlot
    words[Self.ownerIndex(attachments: capacity, slot: slot)] = token
    setNext(ofSlot: slot, to: 0)
    object(slot).initialize(to: PacketFilterAttachment(
      token: token, direction: direction, handler: handler))
    return true
  }

  /// Detach `token`, moving its handler record out. Nil means no live
  /// attachment has that token.
  func remove(token: UInt64) -> PacketFilterAttachment? {
    guard let tokenPosition = tokens.position(of: token) else { return nil }
    let slot = Int(tokens[tokenPosition, 0]) - 1
    guard slot >= 0 else { return nil }
    var previous = 0
    var at = Int(words[2])
    while at != 0 && at != slot + 1 {
      previous = at
      at = next(ofSlot: at - 1)
    }
    guard at == slot + 1 else { return nil }
    let following = next(ofSlot: slot)
    if previous == 0 {
      words[2] = UInt64(following)
    } else {
      setNext(ofSlot: previous - 1, to: following)
    }
    if words[3] == UInt64(slot + 1) { words[3] = UInt64(previous) }
    words[1] -= 1
    guard tokens.remove(token) else { preconditionFailure() }
    words[Self.ownerIndex(attachments: capacity, slot: slot)] = 0
    setNext(ofSlot: slot, to: 0)
    pushFreeSlot(slot)
    return object(slot).move()
  }

  /// Visit live attachments in attachment order. False from `body` ends
  /// the walk exactly where it is.
  func forEach(_ body: (borrowing PacketFilterAttachment) -> Bool) {
    var at = Int(words[2])
    while at != 0 {
      let slot = at - 1
      if !body(object(slot).pointee) { return }
      at = next(ofSlot: slot)
    }
  }

  /// Move every attachment record out, leaving the table empty. Owners use
  /// this before releasing object storage so closure captures end exactly
  /// once.
  func removeAll() {
    while words[2] != 0 {
      let slot = Int(words[2]) - 1
      let token = owner(ofSlot: slot)
      guard token != 0, remove(token: token) != nil else { break }
    }
  }
}
