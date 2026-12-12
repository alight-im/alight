/// Fixed tunnel-endpoint object storage (decision NET-179). Every live
/// tunnel endpoint occupies one inline `TunnelRing` slot, and the ring's
/// word and byte storage comes from the fixed per-slot extents formatted
/// with the table. Activating, destroying or mutating a tunnel therefore
/// allocates no memory behind kernel composition: activation either formats a
/// ring inside storage the owner already supplied or refuses because that
/// explicit geometry is full or too small.
///
/// Copies of this value name the same storage. Every operation is
/// serialized by the worker that owns the table.
struct TunnelObjectTable {
  private let objects: UnsafeMutableRawBufferPointer
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let ringWords: UnsafeMutableBufferPointer<UInt64>
  private let ringBytes: UnsafeMutableRawBufferPointer
  private let ids: WordMap

  private static let header = 2

  private static var objectStride: Int {
    let stride = MemoryLayout<TunnelRing>.stride
    let alignment = MemoryLayout<TunnelRing>.alignment
    return (stride + alignment - 1) / alignment * alignment
  }

  static func objectBytes(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= WordMap.capacityLimit,
      capacity <= Int.max / objectStride
    else { return nil }
    return capacity * objectStride
  }

  private static func indexWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: 1)
  }

  static func storageWords(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= WordMap.capacityLimit,
      let ids = indexWords(capacity: capacity), capacity <= (Int.max - header) / 2
    else { return nil }
    let fixed = header + capacity * 2
    guard ids <= Int.max - fixed else { return nil }
    return fixed + ids
  }

  /// Ring words one slot needs when its largest packet count is
  /// `packetLimit`.
  static func ringWordsPerSlot(packetLimit: Int) -> Int? {
    TunnelRing.storageWords(packets: packetLimit)
  }

  /// Total ring-word storage of `capacity` slots.
  static func ringWordCount(capacity: Int, packetLimit: Int) -> Int? {
    guard capacity > 0, let perSlot = ringWordsPerSlot(packetLimit: packetLimit),
      capacity <= Int.max / perSlot
    else { return nil }
    return capacity * perSlot
  }

  /// Total byte storage of `capacity` slots. Every slot reserves the same
  /// maximum extent even when one activation chooses a smaller logical
  /// limit; that is what makes replacement after destruction exact rather
  /// than dependent on the previous tenant.
  static func ringByteCount(capacity: Int, byteLimit: Int) -> Int? {
    guard capacity > 0, byteLimit > 0, byteLimit <= TunnelRing.byteBound,
      capacity <= Int.max / byteLimit
    else { return nil }
    return capacity * byteLimit
  }

  let slotPacketLimit: Int
  let slotByteLimit: Int
  private let wordsPerSlot: Int

  init?(
    formatting objects: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>,
    ringWords: UnsafeMutableBufferPointer<UInt64>,
    ringBytes: UnsafeMutableRawBufferPointer,
    capacity: Int, packetLimit: Int, byteLimit: Int
  ) {
    guard capacity > 0, capacity <= WordMap.capacityLimit,
      packetLimit > 0, packetLimit <= TunnelRing.packetBound,
      byteLimit > 0, byteLimit <= TunnelRing.byteBound,
      let neededObjects = Self.objectBytes(capacity: capacity),
      let neededWords = Self.storageWords(capacity: capacity),
      let wordsPerSlot = Self.ringWordsPerSlot(packetLimit: packetLimit),
      let neededRingWords = Self.ringWordCount(capacity: capacity, packetLimit: packetLimit),
      let neededRingBytes = Self.ringByteCount(capacity: capacity, byteLimit: byteLimit),
      objects.count >= neededObjects, words.count >= neededWords,
      ringWords.count >= neededRingWords, ringBytes.count >= neededRingBytes,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<TunnelRing>.alignment) == 0,
      let idStorage = Self.idStorage(words, capacity: capacity),
      let ids = WordMap(formatting: idStorage, capacity: capacity, valueWords: 1)
    else { return nil }
    self.objects = objects
    self.words = words
    self.ringWords = ringWords
    self.ringBytes = ringBytes
    self.ids = ids
    slotPacketLimit = packetLimit
    slotByteLimit = byteLimit
    self.wordsPerSlot = wordsPerSlot
    words[0] = UInt64(capacity)
    words[1] = UInt64(capacity)
    for slot in 0..<capacity {
      words[Self.freeIndex(slot)] = UInt64(slot)
      words[Self.ownerIndex(capacity: capacity, slot: slot)] = 0
    }
  }

  private static func freeIndex(_ index: Int) -> Int { header + index }
  private static func ownerIndex(capacity: Int, slot: Int) -> Int { header + capacity + slot }
  private static func idStorageOffset(capacity: Int) -> Int { header + capacity * 2 }

  private static func idStorage(
    _ words: UnsafeMutableBufferPointer<UInt64>, capacity: Int
  ) -> UnsafeMutableBufferPointer<UInt64>? {
    guard let indexCount = indexWords(capacity: capacity), let base = words.baseAddress,
      words.count >= idStorageOffset(capacity: capacity) + indexCount
    else { return nil }
    return UnsafeMutableBufferPointer(
      start: base.advanced(by: idStorageOffset(capacity: capacity)), count: indexCount)
  }

  var capacity: Int { ids.capacity }
  var count: Int { ids.count }
  var isEmpty: Bool { count == 0 }
  private var freeCount: Int { Int(words[1]) }

  private func object(_ slot: Int) -> UnsafeMutablePointer<TunnelRing> {
    precondition(slot >= 0 && slot < capacity)
    return objects.baseAddress.unsafelyUnwrapped.advanced(by: slot * Self.objectStride)
      .assumingMemoryBound(to: TunnelRing.self)
  }

  private func ringWordStorage(_ slot: Int) -> UnsafeMutableBufferPointer<UInt64> {
    precondition(slot >= 0 && slot < capacity)
    let start = slot * wordsPerSlot
    return UnsafeMutableBufferPointer(rebasing: ringWords[start..<start + wordsPerSlot])
  }

  private func ringByteStorage(_ slot: Int, count: Int) -> UnsafeMutableRawBufferPointer {
    precondition(slot >= 0 && slot < capacity && count >= 0 && count <= slotByteLimit)
    let start = slot * slotByteLimit
    return UnsafeMutableRawBufferPointer(rebasing: ringBytes[start..<start + count])
  }

  private func popFreeSlot() -> Int? {
    guard freeCount > 0 else { return nil }
    words[1] -= 1
    return Int(words[Self.freeIndex(freeCount)])
  }

  private func pushFreeSlot(_ slot: Int) {
    precondition(slot >= 0 && slot < capacity && freeCount < capacity)
    words[Self.freeIndex(freeCount)] = UInt64(slot)
    words[1] += 1
  }

  private func slot(of id: UInt64) -> Int? {
    guard let position = ids.position(of: id) else { return nil }
    let held = ids[position, 0]
    guard held > 0 else { return nil }
    return Int(held - 1)
  }

  private func setOwner(_ id: UInt64, ofSlot slot: Int) {
    precondition(slot >= 0 && slot < capacity)
    words[Self.ownerIndex(capacity: capacity, slot: slot)] = id
  }

  func contains(_ id: UInt64) -> Bool { ids.contains(id) }

  /// Format a live empty tunnel ring for `id`. The requested limits may be
  /// smaller than the slot geometry but never larger; either way the memory
  /// extent occupied by the slot is exactly the table's fixed extent. False
  /// changes nothing for a zero or duplicate id, a full table, or logical
  /// limits outside the ring or slot geometry.
  @discardableResult
  func insert(_ id: UInt64, packetLimit: Int, byteLimit: Int) -> Bool {
    guard id != 0, !ids.contains(id), packetLimit > 0,
      packetLimit <= min(slotPacketLimit, TunnelRing.packetBound),
      byteLimit > 0, byteLimit <= min(slotByteLimit, TunnelRing.byteBound),
      let slot = popFreeSlot()
    else { return false }
    guard
      let ring = TunnelRing(
        formatting: ringWordStorage(slot), bytes: ringByteStorage(slot, count: byteLimit),
        packets: packetLimit, byteLimit: byteLimit)
    else {
      pushFreeSlot(slot)
      return false
    }
    guard let position = ids.insert(id) else {
      pushFreeSlot(slot)
      return false
    }
    ids[position, 0] = UInt64(slot + 1)
    setOwner(id, ofSlot: slot)
    object(slot).initialize(to: ring)
    return true
  }

  /// Remove one live tunnel ring. The fixed slot and its ring extents stay
  /// with the table and are formatted afresh by a later activation.
  @discardableResult
  func remove(_ id: UInt64) -> Bool {
    guard let slot = slot(of: id) else { return false }
    guard ids.remove(id) else { preconditionFailure() }
    setOwner(0, ofSlot: slot)
    _ = object(slot).move()
    pushFreeSlot(slot)
    return true
  }

  /// Mutate or inspect one live tunnel ring in its fixed slot.
  @discardableResult
  func withTunnel<T>(_ id: UInt64, _ body: (inout TunnelRing) -> T) -> T? {
    guard let slot = slot(of: id) else { return nil }
    return body(&object(slot).pointee)
  }

  func removeAll() {
    for slot in 0..<capacity {
      let owner = words[Self.ownerIndex(capacity: capacity, slot: slot)]
      if owner != 0 { _ = remove(owner) }
    }
  }
}
