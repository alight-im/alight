import TarwinNetIPv6
/// Fixed listener-object storage of one network pump.
///
/// Allocation-free (decisions NET-036 and NET-144). A `TcpListener` is a
/// noncopyable value, so the hosted pump previously kept every listener in
/// a reference box reached through a dictionary. This table instead places the
/// listener object directly in one fixed object slot of owner memory. A
/// second owner-supplied word image holds a free-slot stack, the reverse
/// slot-owner facts and a `WordMap` from pump listener id to slot. Lookup,
/// insertion and removal therefore probe only the exact listener id; no
/// packet, timer or endpoint operation scans unrelated listeners.
///
/// Listener backlog storage remains the listener mechanism's own explicit
/// ownership boundary: kernel composition formats it in fixed memory before
/// constructing the listener, while the hosted compatibility constructor may
/// own one exact allocation. This table converts the object ownership and
/// pump registration index without erasing that distinction.
///
/// `objects` is `objectStride` bytes per slot, aligned for `TcpListener`.
/// Word storage layout is:
///   0 capacity, 1 number of free slots,
///   then `capacity` free-slot numbers, then `capacity` reverse owner ids,
///   then a one-value-word `WordMap` keyed by listener id. The map value is
///   slot+1 because zero is a valid slot and the empty reverse-owner fact.
/// Object memory starts uninitialized. Attachment trusts the table
/// invariant: every reverse owner id names an initialized object in its
/// slot and every free-slot number names an uninitialized slot.
public struct TcpListenerObjectTable {
  private let objects: UnsafeMutableRawBufferPointer
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let ids: WordMap

  private static let header = 2

  /// Byte stride of one object slot, aligned so every slot is a valid
  /// `TcpListener` address when the base is.
  public static var objectStride: Int {
    let stride = MemoryLayout<TcpListener>.stride
    let alignment = MemoryLayout<TcpListener>.alignment
    return (stride + alignment - 1) / alignment * alignment
  }

  /// Bytes of object storage for `capacity` simultaneous listeners; nil
  /// outside the explicit table bound or when the memory cannot be addressed.
  public static func objectBytes(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= WordMap.capacityLimit,
      capacity <= Int.max / objectStride
    else { return nil }
    return capacity * objectStride
  }

  private static func indexWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: 1)
  }

  /// Words of id, free-slot and reverse-owner storage for `capacity`
  /// simultaneous listeners.
  public static func storageWords(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= WordMap.capacityLimit,
      let ids = indexWords(capacity: capacity)
    else { return nil }
    guard capacity <= (Int.max - header) / 2 else { return nil }
    let fixed = header + capacity * 2
    guard ids <= Int.max - fixed else { return nil }
    return fixed + ids
  }

  private static func valid(
    objects: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>, capacity: Int
  ) -> Bool {
    guard let neededObjects = objectBytes(capacity: capacity),
      let neededWords = storageWords(capacity: capacity),
      objects.count >= neededObjects, words.count >= neededWords,
      let objectBase = objects.baseAddress
    else { return false }
    let alignment = MemoryLayout<TcpListener>.alignment
    return UInt(UInt(bitPattern: objectBase)) % UInt(alignment) == 0
  }

  private static func freeIndex(_ index: Int) -> Int { header + index }

  private static func ownerIndex(capacity: Int, slot: Int) -> Int {
    header + capacity + slot
  }

  private static func idStorageOffset(capacity: Int) -> Int {
    header + capacity * 2
  }

  private static func idStorage(
    _ words: UnsafeMutableBufferPointer<UInt64>, capacity: Int
  ) -> UnsafeMutableBufferPointer<UInt64>? {
    guard let indexCount = indexWords(capacity: capacity), let base = words.baseAddress,
      words.count >= idStorageOffset(capacity: capacity) + indexCount
    else { return nil }
    return UnsafeMutableBufferPointer(
      start: base.advanced(by: idStorageOffset(capacity: capacity)), count: indexCount)
  }

  /// Format empty listener-object storage. Nil when object memory is too
  /// short or misaligned, word memory cannot hold the measured image, or
  /// capacity is outside the table bound.
  public init?(
    formatting objects: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>, capacity: Int
  ) {
    guard Self.valid(objects: objects, words: words, capacity: capacity),
      let idStorage = Self.idStorage(words, capacity: capacity),
      let ids = WordMap(formatting: idStorage, capacity: capacity, valueWords: 1)
    else { return nil }
    self.objects = objects
    self.words = words
    self.ids = ids
    words[0] = UInt64(capacity)
    words[1] = UInt64(capacity)
    for slot in 0..<capacity {
      words[Self.freeIndex(slot)] = UInt64(slot)
      words[Self.ownerIndex(capacity: capacity, slot: slot)] = 0
    }
  }

  /// Attach storage this table formatted and has maintained since. Nil when
  /// its capacity header, free count, reverse-owner bounds or exact-key
  /// layout do not describe one coherent image.
  public init?(
    attaching objects: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard words.count > 0, words[0] > 0, words[0] <= UInt64(WordMap.capacityLimit)
    else { return nil }
    let capacity = Int(words[0])
    guard Self.valid(objects: objects, words: words, capacity: capacity),
      words[1] <= UInt64(capacity),
      let idStorage = Self.idStorage(words, capacity: capacity),
      let ids = WordMap(attaching: idStorage), ids.valueWords == 1,
      ids.capacity == capacity,
      ids.count + Int(words[1]) == capacity
    else { return nil }
    for index in 0..<Int(words[1]) {
      guard words[Self.freeIndex(index)] < UInt64(capacity) else { return nil }
    }
    for slot in 0..<capacity {
      let owner = words[Self.ownerIndex(capacity: capacity, slot: slot)]
      if owner == 0 { continue }
      guard let position = ids.position(of: owner), ids[position, 0] == UInt64(slot + 1)
      else { return nil }
    }
    self.objects = objects
    self.words = words
    self.ids = ids
  }

  /// Listener capacity this image was formatted for.
  public var capacity: Int { ids.capacity }
  /// Live listener objects in the table.
  public var count: Int { ids.count }
  public var isEmpty: Bool { count == 0 }
  private var freeCount: Int { Int(words[1]) }

  // Invariant: `slot` is below capacity, object storage holds `capacity`
  // aligned strides and both initializers proved those facts.
  private func object(_ slot: Int) -> UnsafeMutablePointer<TcpListener> {
    precondition(slot >= 0 && slot < capacity)
    return objects.baseAddress!.advanced(by: slot * Self.objectStride)
      .assumingMemoryBound(to: TcpListener.self)
  }

  private func owner(ofSlot slot: Int) -> UInt64 {
    precondition(slot >= 0 && slot < capacity)
    return words[Self.ownerIndex(capacity: capacity, slot: slot)]
  }

  private func setOwner(_ id: UInt64, ofSlot slot: Int) {
    precondition(slot >= 0 && slot < capacity)
    words[Self.ownerIndex(capacity: capacity, slot: slot)] = id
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

  /// Whether `id` currently names a live listener object.
  public func contains(_ id: UInt64) -> Bool { ids.contains(id) }

  /// Move `listener` into a free slot under `id`. False, touching neither
  /// the object nor index memory, when `id` is zero or already live or the
  /// fixed table is full. The consumed listener is destroyed unused on a
  /// refusal, exactly as the hosted registration contract already handled
  /// refused insertion.
  @discardableResult
  public func insert(_ id: UInt64, _ listener: consuming TcpListener) -> Bool {
    guard id != 0, !ids.contains(id), let slot = popFreeSlot() else { return false }
    guard let position = ids.insert(id) else {
      pushFreeSlot(slot)
      return false
    }
    ids[position, 0] = UInt64(slot + 1)
    setOwner(id, ofSlot: slot)
    object(slot).initialize(to: consume listener)
    return true
  }

  /// Move the listener `id` names out of its slot. Nil means the id is not
  /// live. The slot becomes free immediately; the returned value owns its
  /// ordinary destruction.
  public func remove(_ id: UInt64) -> TcpListener? {
    guard let slot = slot(of: id) else { return nil }
    guard ids.remove(id) else { preconditionFailure() }
    setOwner(0, ofSlot: slot)
    pushFreeSlot(slot)
    return object(slot).move()
  }

  /// Mutating access under the owner's serialization. The listener cannot
  /// escape the closure; removal remains an operation outside the borrow.
  @discardableResult
  public func withListener<T>(_ id: UInt64, _ body: (inout TcpListener) -> T) -> T? {
    guard let slot = slot(of: id) else { return nil }
    return body(&object(slot).pointee)
  }

  /// Destroy every live listener object and empty the exact-key index.
  /// Teardown scans slots once because object memory of this capacity is
  /// being torn down as well; packet operations never use this path.
  public func removeAll() {
    for slot in 0..<capacity {
      let id = owner(ofSlot: slot)
      guard id != 0 else { continue }
      guard ids.remove(id) else { preconditionFailure() }
      setOwner(0, ofSlot: slot)
      object(slot).deinitialize(count: 1)
      pushFreeSlot(slot)
    }
  }

  /// Move every live listener into empty compatible storage. False,
  /// changing nothing, when the destination cannot hold them or is not
  /// empty. Listener registration order is not object-table state: the
  /// pump's intrusive chains own that order independently.
  @discardableResult
  public func move(into other: TcpListenerObjectTable) -> Bool {
    guard other.count == 0, other.capacity >= count,
      other.objects.baseAddress != objects.baseAddress,
      other.words.baseAddress != words.baseAddress
    else { return false }
    let live = count
    var moved = 0
    for slot in 0..<capacity where moved < live {
      let id = owner(ofSlot: slot)
      guard id != 0 else { continue }
      guard let listener = remove(id) else { preconditionFailure() }
      guard other.insert(id, consume listener) else { preconditionFailure() }
      moved += 1
    }
    return true
  }
}
