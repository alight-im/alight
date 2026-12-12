/// Fixed release-callback storage of referenced transmit pins (decision
/// NET-172). A live pin occupies one inline closure record and exact pin
/// lookup probes owner memory. The transmit queue's pin table remains the
/// authority for ordering and completion identity; this table is only the
/// composition callback reference a scalar pin table cannot hold, sized by
/// the same outstanding-pin geometry. No callback storage grows behind
/// kernel composition.
///
/// Copies of this value name the same storage. Every operation is
/// serialized by the bridge owner.
struct TxPinReleaseTable {
  typealias Release = (UInt64, TxDisposition) -> Void

  private let objects: UnsafeMutableRawBufferPointer
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let pins: WordMap

  private static let header = 2

  private static var objectStride: Int {
    let stride = MemoryLayout<Release>.stride
    let alignment = MemoryLayout<Release>.alignment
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
      let pinWords = WordMap.storageWords(capacity: capacity, valueWords: 1),
      capacity <= (Int.max - header) / 2
    else { return nil }
    let fixed = header + capacity * 2
    guard pinWords <= Int.max - fixed else { return nil }
    return fixed + pinWords
  }

  private static func freeIndex(_ index: Int) -> Int { header + index }
  private static func ownerIndex(capacity: Int, slot: Int) -> Int { header + capacity + slot }
  private static func pinStorageOffset(capacity: Int) -> Int { header + capacity * 2 }

  private static func pinStorage(
    _ words: UnsafeMutableBufferPointer<UInt64>, capacity: Int
  ) -> UnsafeMutableBufferPointer<UInt64>? {
    guard let count = WordMap.storageWords(capacity: capacity, valueWords: 1),
      let base = words.baseAddress,
      words.count >= pinStorageOffset(capacity: capacity) + count
    else { return nil }
    return UnsafeMutableBufferPointer(
      start: base.advanced(by: pinStorageOffset(capacity: capacity)), count: count)
  }

  init?(
    formatting objects: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>, capacity: Int
  ) {
    guard let objectBytes = Self.objectBytes(capacity: capacity),
      let wordCount = Self.storageWords(capacity: capacity),
      objects.count >= objectBytes, words.count >= wordCount,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<Release>.alignment) == 0,
      let pinStorage = Self.pinStorage(words, capacity: capacity),
      let pins = WordMap(formatting: pinStorage, capacity: capacity, valueWords: 1)
    else { return nil }
    self.objects = objects
    self.words = words
    self.pins = pins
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
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<Release>.alignment) == 0,
      let pinStorage = Self.pinStorage(words, capacity: capacity),
      let pins = WordMap(attaching: pinStorage),
      pins.capacity == capacity, pins.valueWords == 1
    else { return nil }
    self.objects = objects
    self.words = words
    self.pins = pins
  }

  var capacity: Int { Int(words[0]) }
  var count: Int { pins.count }
  private var freeCount: Int { Int(words[1]) }

  private func object(_ slot: Int) -> UnsafeMutablePointer<Release> {
    precondition(slot >= 0 && slot < capacity)
    return objects.baseAddress.unsafelyUnwrapped.advanced(by: slot * Self.objectStride)
      .assumingMemoryBound(to: Release.self)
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

  func contains(_ pin: UInt64) -> Bool { pins.position(of: pin) != nil }

  /// Insert one nonzero pin's release. False, changing nothing, for zero,
  /// duplicate or full storage.
  @discardableResult
  func insert(_ pin: UInt64, release: @escaping Release) -> Bool {
    guard pin != 0, !contains(pin), let slot = popFreeSlot() else { return false }
    guard let position = pins.insert(pin) else {
      pushFreeSlot(slot)
      return false
    }
    pins[position, 0] = UInt64(slot + 1)
    words[Self.ownerIndex(capacity: capacity, slot: slot)] = pin
    object(slot).initialize(to: release)
    return true
  }

  /// Remove one pin's release, moving the closure out. Nil means the pin
  /// was absent.
  func remove(_ pin: UInt64) -> Release? {
    guard let position = pins.position(of: pin) else { return nil }
    let slot = Int(pins[position, 0]) - 1
    guard slot >= 0, pins.remove(pin) else { return nil }
    words[Self.ownerIndex(capacity: capacity, slot: slot)] = 0
    pushFreeSlot(slot)
    return object(slot).move()
  }

  /// Move every release out, leaving the table empty. Owners use this
  /// before releasing object storage so closure captures end exactly once.
  func removeAll() {
    for slot in 0..<capacity {
      let pin = owner(ofSlot: slot)
      if pin != 0 { _ = remove(pin) }
    }
  }

  /// Visit every live pin and release. The closure runs synchronously and
  /// must not mutate the table.
  func forEach(_ body: (UInt64, borrowing Release) -> Void) {
    for slot in 0..<capacity {
      let pin = owner(ofSlot: slot)
      if pin != 0 { body(pin, object(slot).pointee) }
    }
  }
}
