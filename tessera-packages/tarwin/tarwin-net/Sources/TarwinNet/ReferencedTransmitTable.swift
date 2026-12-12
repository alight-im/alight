import TarwinNetIPv6
import TarwinNetWire

/// Logical scatter list and contiguous header of one referenced transmit.
/// The arrays are hosted memory snapshots of caller-pinned wire memory; the
/// fixed table bounds how many such registrations the worker can hold, not
/// the shape of one registration.
struct ReferencedTransmit {
  let vectors: [NetDmaVector]
  /// The contiguous transport-plus-IP header: the only part of a zero-copy
  /// packet the worker itself materialized. Link resolution reads its
  /// addresses from here while the DMA vectors carry the wire.
  let packet: [UInt8]
}

/// Fixed pin-keyed storage of referenced transmit metadata. A live pin
/// occupies one inline record slot and exact lookup probes owner memory;
/// no registry grows behind kernel composition. Payload memory remains
/// caller-pinned memory under the zero-copy contract.
///
/// Copies of this value name the same storage. Every operation is
/// serialized by the worker that owns the table.
struct ReferencedTransmitTable {
  private let objects: UnsafeMutableRawBufferPointer
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let pins: WordMap

  private static let header = 2

  private static var objectStride: Int {
    let stride = MemoryLayout<ReferencedTransmit>.stride
    let alignment = MemoryLayout<ReferencedTransmit>.alignment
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
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<ReferencedTransmit>.alignment) == 0,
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
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<ReferencedTransmit>.alignment) == 0,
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

  private func object(_ slot: Int) -> UnsafeMutablePointer<ReferencedTransmit> {
    precondition(slot >= 0 && slot < capacity)
    return objects.baseAddress.unsafelyUnwrapped.advanced(by: slot * Self.objectStride)
      .assumingMemoryBound(to: ReferencedTransmit.self)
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

  /// Insert one nonzero pin's metadata. False, changing nothing, for zero,
  /// duplicate or full storage.
  @discardableResult
  func insert(pin: UInt64, record: ReferencedTransmit) -> Bool {
    guard pin != 0, !contains(pin), let slot = popFreeSlot() else { return false }
    guard let position = pins.insert(pin) else {
      pushFreeSlot(slot)
      return false
    }
    pins[position, 0] = UInt64(slot + 1)
    words[Self.ownerIndex(capacity: capacity, slot: slot)] = pin
    object(slot).initialize(to: record)
    return true
  }

  private func slot(of pin: UInt64) -> Int? {
    guard let position = pins.position(of: pin) else { return nil }
    let slot = Int(pins[position, 0]) - 1
    return slot >= 0 && slot < capacity ? slot : nil
  }

  /// The metadata registered for `pin`, copied from its inline record.
  func record(_ pin: UInt64) -> ReferencedTransmit? {
    guard let slot = slot(of: pin) else { return nil }
    return object(slot).pointee
  }

  /// Remove one pin, moving its metadata out. Nil means the pin was absent.
  func remove(_ pin: UInt64) -> ReferencedTransmit? {
    guard let slot = slot(of: pin), pins.remove(pin) else { return nil }
    words[Self.ownerIndex(capacity: capacity, slot: slot)] = 0
    let record = object(slot).move()
    pushFreeSlot(slot)
    return record
  }

  /// Move every record out, leaving the storage empty before its memory is
  /// released. Registration teardown is serialized and bounded by capacity.
  func removeAll() {
    for slot in 0..<capacity {
      let pin = owner(ofSlot: slot)
      if pin != 0 { _ = remove(pin) }
    }
  }
}
