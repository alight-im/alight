import TarwinNetIPv6
import TarwinNetWire

/// Fixed pin-keyed storage of referenced transmit metadata (decision
/// NET-177). A live pin occupies one inline packet-header slot and a chain
/// of fixed vector slots drawn from one owner-supplied pool. Exact lookup
/// probes owner memory; registration memory never grows or reshapes behind
/// kernel composition. Payload memory remains caller-pinned memory under
/// the zero-copy contract — these vectors are only the logical DMA-shape
/// evidence the driver dispatch needs while the pin is outstanding.
///
/// Packet headers have a fixed 128-byte slot. That is exact for the wire
/// profile this registry serves: an IPv6 base header plus a maximally
/// optioned TCP header occupies 100 bytes, and UDP is smaller. A caller
/// presenting a larger contiguous header cannot be represented as this
/// profile's referenced transmit and is refused before publication. Vector
/// slots are shared across pins, so an unusually fragmented transmit is
/// honest registration backpressure rather than a hidden allocation.
///
/// Copies of this value name the same storage. Every operation is
/// serialized by the worker that owns the table.
///
/// Word storage layout: eight header words (pin capacity, free pin count,
/// vector capacity, free vector count, vector free-list head, packet slot
/// bytes and two zero reserved words), capacity encoded free-list entries,
/// then owner, vector-chain head, vector count and
/// packet-byte count arrays of one word per pin slot, one encoded next
/// link per vector slot, and finally the WordMap pin index. Object storage
/// holds one aligned 128-byte packet slot per pin followed by one
/// NetDmaVector per vector slot. Encoded list values are the slot number
/// plus one; zero ends a list.
struct ReferencedTransmitTable {
  private let objects: UnsafeMutableRawBufferPointer
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let pins: WordMap

  private static let header = 8
  /// Bytes reserved for each transport-plus-IP header. See the type comment
  /// for the exact wire-profile bound this carries.
  static var packetBytesPerTransmit: Int { 128 }
  /// Largest vector list the wire format itself can describe.
  private static var wireVectorLimit: Int { 65_536 }

  /// The default hosted geometry: four DMA vectors per simultaneous pin.
  /// Composition with denser page fragmentation chooses a larger fixed pool;
  /// exhaustion remains metadata backpressure, never allocation.
  static func defaultVectorCapacity(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= Int.max / 4 else { return nil }
    return capacity * 4
  }

  private static func normalizedVectorCapacity(capacity: Int, requested: Int?) -> Int? {
    guard capacity > 0, capacity <= WordMap.capacityLimit else { return nil }
    guard let vectorCapacity = requested ?? defaultVectorCapacity(capacity: capacity),
      vectorCapacity > 0
    else { return nil }
    return vectorCapacity
  }

  private static func aligned(_ value: Int, to alignment: Int) -> Int? {
    guard value >= 0, alignment > 0, alignment & (alignment - 1) == 0 else { return nil }
    let mask = alignment - 1
    guard value <= Int.max - mask else { return nil }
    return (value + mask) & ~mask
  }

  private static var vectorStride: Int { MemoryLayout<NetDmaVector>.stride }
  private static var vectorAlignment: Int { MemoryLayout<NetDmaVector>.alignment }

  private static func objectLayout(capacity: Int, vectorCapacity: Int) -> (
    recordStride: Int, vectorOffset: Int, bytes: Int
  )? {
    guard let recordStride = aligned(packetBytesPerTransmit, to: vectorAlignment) else {
      return nil
    }
    guard capacity <= Int.max / recordStride,
      vectorCapacity <= Int.max / vectorStride
    else { return nil }
    let recordBytes = capacity * recordStride
    let vectorBytes = vectorCapacity * vectorStride
    guard recordBytes <= Int.max - vectorBytes else { return nil }
    return (
      recordStride: recordStride, vectorOffset: recordBytes,
      bytes: recordBytes + vectorBytes
    )
  }

  static func objectBytes(capacity: Int, vectorCapacity requested: Int? = nil) -> Int? {
    guard let vectorCapacity = normalizedVectorCapacity(capacity: capacity, requested: requested),
      let layout = objectLayout(capacity: capacity, vectorCapacity: vectorCapacity)
    else { return nil }
    return layout.bytes
  }

  static func storageWords(capacity: Int, vectorCapacity requested: Int? = nil) -> Int? {
    guard let vectorCapacity = normalizedVectorCapacity(capacity: capacity, requested: requested),
      let pinWords = WordMap.storageWords(capacity: capacity, valueWords: 1),
      capacity <= (Int.max - header - vectorCapacity) / 5
    else { return nil }
    let fixed = header + capacity * 5 + vectorCapacity
    guard pinWords <= Int.max - fixed else { return nil }
    return fixed + pinWords
  }

  private static func freeIndex(_ index: Int) -> Int { header + index }
  private static func ownerIndex(capacity: Int, slot: Int) -> Int { header + capacity + slot }
  private static func headIndex(capacity: Int, slot: Int) -> Int { header + capacity * 2 + slot }
  private static func vectorCountIndex(capacity: Int, slot: Int) -> Int {
    header + capacity * 3 + slot
  }
  private static func packetCountIndex(capacity: Int, slot: Int) -> Int {
    header + capacity * 4 + slot
  }
  private static func vectorLinkIndex(capacity: Int, index: Int) -> Int {
    header + capacity * 5 + index
  }
  private static func pinStorageOffset(capacity: Int, vectorCapacity: Int) -> Int {
    header + capacity * 5 + vectorCapacity
  }

  private static func pinStorage(
    _ words: UnsafeMutableBufferPointer<UInt64>, capacity: Int, vectorCapacity: Int
  ) -> UnsafeMutableBufferPointer<UInt64>? {
    guard let count = WordMap.storageWords(capacity: capacity, valueWords: 1),
      let base = words.baseAddress,
      words.count >= pinStorageOffset(capacity: capacity, vectorCapacity: vectorCapacity) + count
    else { return nil }
    return UnsafeMutableBufferPointer(
      start: base.advanced(by: pinStorageOffset(capacity: capacity, vectorCapacity: vectorCapacity)),
      count: count)
  }

  init?(
    formatting objects: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>, capacity: Int,
    vectorCapacity requestedVectorCapacity: Int? = nil
  ) {
    guard let vectorCapacity = Self.normalizedVectorCapacity(capacity: capacity, requested: requestedVectorCapacity),
      let layout = Self.objectLayout(capacity: capacity, vectorCapacity: vectorCapacity),
      let objectBytes = Self.objectBytes(capacity: capacity, vectorCapacity: vectorCapacity),
      let wordCount = Self.storageWords(capacity: capacity, vectorCapacity: vectorCapacity),
      objects.count >= objectBytes, words.count >= wordCount,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(Self.vectorAlignment) == 0,
      let pinStorage = Self.pinStorage(words, capacity: capacity, vectorCapacity: vectorCapacity),
      let pins = WordMap(formatting: pinStorage, capacity: capacity, valueWords: 1)
    else { return nil }
    self.objects = objects
    self.words = words
    self.pins = pins
    words[0] = UInt64(capacity)
    words[1] = UInt64(capacity)
    words[2] = UInt64(vectorCapacity)
    words[3] = UInt64(vectorCapacity)
    words[4] = vectorCapacity == 0 ? 0 : 1
    words[5] = UInt64(Self.packetBytesPerTransmit)
    words[6] = 0
    words[7] = 0
    for index in 0..<capacity {
      words[Self.freeIndex(index)] = UInt64(capacity - index)
      words[Self.ownerIndex(capacity: capacity, slot: index)] = 0
      words[Self.headIndex(capacity: capacity, slot: index)] = 0
      words[Self.vectorCountIndex(capacity: capacity, slot: index)] = 0
      words[Self.packetCountIndex(capacity: capacity, slot: index)] = 0
    }
    for index in 0..<vectorCapacity {
      words[Self.vectorLinkIndex(capacity: capacity, index: index)] =
        index + 1 == vectorCapacity ? 0 : UInt64(index + 2)
    }
    // Invariant: the layout calculation above proves the vector object base
    // lies inside `objects`; formatting checked the aligned object base.
    _ = layout
  }

  init?(
    attaching objects: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard words.count >= Self.header, words[0] >= 1, words[0] <= UInt64(WordMap.capacityLimit),
      words[1] <= words[0], words[2] >= 1, words[3] <= words[2], words[4] <= words[2],
      words[5] == UInt64(Self.packetBytesPerTransmit)
    else { return nil }
    let capacity = Int(words[0])
    let vectorCapacity = Int(words[2])
    guard let objectBytes = Self.objectBytes(capacity: capacity, vectorCapacity: vectorCapacity),
      let wordCount = Self.storageWords(capacity: capacity, vectorCapacity: vectorCapacity),
      objects.count >= objectBytes, words.count >= wordCount,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(Self.vectorAlignment) == 0,
      let pinStorage = Self.pinStorage(words, capacity: capacity, vectorCapacity: vectorCapacity),
      let pins = WordMap(attaching: pinStorage),
      pins.capacity == capacity, pins.valueWords == 1
    else { return nil }
    self.objects = objects
    self.words = words
    self.pins = pins
  }

  var capacity: Int { Int(words[0]) }
  var vectorCapacity: Int { Int(words[2]) }
  var count: Int { pins.count }
  private var freeCount: Int { Int(words[1]) }
  private var freeVectorCount: Int { Int(words[3]) }

  private func recordOffset(_ slot: Int) -> Int {
    precondition(slot >= 0 && slot < capacity)
    // Invariant: formatting/attachment proved this multiplication fits.
    return slot * ((Self.packetBytesPerTransmit + Self.vectorAlignment - 1)
      / Self.vectorAlignment * Self.vectorAlignment)
  }

  private func vectorOffset(_ index: Int) -> Int {
    precondition(index >= 0 && index < vectorCapacity)
    // Invariant: formatting/attachment proved every vector offset fits.
    return capacity
      * ((Self.packetBytesPerTransmit + Self.vectorAlignment - 1)
        / Self.vectorAlignment * Self.vectorAlignment)
      + index * Self.vectorStride
  }

  private func vector(_ index: Int) -> UnsafeMutablePointer<NetDmaVector> {
    objects.baseAddress.unsafelyUnwrapped.advanced(by: vectorOffset(index))
      .assumingMemoryBound(to: NetDmaVector.self)
  }

  private func vectorLink(_ index: Int) -> Int {
    Self.vectorLinkIndex(capacity: capacity, index: index)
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

  private func popVectorSlot() -> Int? {
    guard freeVectorCount > 0, words[4] != 0 else { return nil }
    let slot = Int(words[4] - 1)
    precondition(slot >= 0 && slot < vectorCapacity)
    words[4] = words[vectorLink(slot)]
    words[3] -= 1
    words[vectorLink(slot)] = 0
    return slot
  }

  private func pushVectorSlot(_ slot: Int) {
    precondition(slot >= 0 && slot < vectorCapacity && freeVectorCount < vectorCapacity)
    words[vectorLink(slot)] = words[4]
    words[4] = UInt64(slot + 1)
    words[3] += 1
  }

  private func owner(ofSlot slot: Int) -> UInt64 {
    words[Self.ownerIndex(capacity: capacity, slot: slot)]
  }

  func contains(_ pin: UInt64) -> Bool { pins.position(of: pin) != nil }

  /// Insert one nonzero pin's metadata by copying it into fixed storage.
  /// False, changing nothing, for zero or duplicate pins, empty/oversized
  /// or wrongly headed wire shapes, a full pin table or insufficient shared
  /// vector slots.
  /// On false the caller retains the pin exactly as on publication refusal.
  @discardableResult
  func insert(
    pin: UInt64, vectors: UnsafeBufferPointer<NetDmaVector>, packet: PacketBytes
  ) -> Bool {
    guard pin != 0, !contains(pin), vectors.count > 0,
      vectors.count <= Self.wireVectorLimit, packet.count > 0,
      packet.count <= Self.packetBytesPerTransmit,
      vectors[0].bytes == UInt32(packet.count),
      freeVectorCount >= vectors.count
    else { return false }
    var validationIndex = 0
    while validationIndex < vectors.count {
      let dmaVector = vectors[validationIndex]
      guard dmaVector.bytes != 0,
        UInt64(dmaVector.bytes) - 1 <= UInt64.max - dmaVector.address
      else { return false }
      validationIndex += 1
    }
    guard let slot = popFreeSlot() else { return false }
    guard let position = pins.insert(pin) else {
      pushFreeSlot(slot)
      return false
    }

    var firstVector = 0
    var previousVector = 0
    var copied = 0
    var vectorIndex = 0
    while vectorIndex < vectors.count {
      // The free-count precheck above is exact, so this never fails unless
      // the owner corrupted the storage the table serializes.
      guard let vectorSlot = popVectorSlot() else { preconditionFailure() }
      vector(vectorSlot).initialize(to: vectors[vectorIndex])
      let encoded = vectorSlot + 1
      if previousVector == 0 {
        firstVector = encoded
      } else {
        words[vectorLink(previousVector - 1)] = UInt64(encoded)
      }
      previousVector = encoded
      copied += 1
      vectorIndex += 1
    }

    pins[position, 0] = UInt64(slot + 1)
    words[Self.ownerIndex(capacity: capacity, slot: slot)] = pin
    words[Self.headIndex(capacity: capacity, slot: slot)] = UInt64(firstVector)
    words[Self.vectorCountIndex(capacity: capacity, slot: slot)] = UInt64(copied)
    words[Self.packetCountIndex(capacity: capacity, slot: slot)] = UInt64(packet.count)
    // Invariant: `packet.count <= packetBytesPerTransmit` was checked above,
    // and the slot's packet range was part of the measured object storage.
    objects.baseAddress.unsafelyUnwrapped.advanced(by: recordOffset(slot))
      .copyMemory(from: packet.base.baseAddress!, byteCount: packet.count)
    return true
  }

  private func slot(of pin: UInt64) -> Int? {
    guard let position = pins.position(of: pin) else { return nil }
    let slot = Int(pins[position, 0]) - 1
    return slot >= 0 && slot < capacity ? slot : nil
  }

  private func vectorHead(slot: Int) -> Int {
    Int(words[Self.headIndex(capacity: capacity, slot: slot)])
  }

  private func vectorCount(slot: Int) -> Int {
    Int(words[Self.vectorCountIndex(capacity: capacity, slot: slot)])
  }

  /// The number of DMA vectors registered for `pin`, or nil when absent.
  func vectorCount(_ pin: UInt64) -> Int? {
    guard let slot = slot(of: pin) else { return nil }
    return vectorCount(slot: slot)
  }

  /// Invoke `body` in registration order over every vector of `pin`.
  /// False means the pin is absent. The vector values are copied one at a
  /// time; no hosted vector list is materialized by the fixed mechanism.
  @discardableResult
  func forEachVector(_ pin: UInt64, _ body: (NetDmaVector) -> Void) -> Bool {
    guard let slot = slot(of: pin) else { return false }
    var encoded = vectorHead(slot: slot)
    var remaining = vectorCount(slot: slot)
    while remaining > 0 {
      precondition(encoded > 0 && encoded <= vectorCapacity)
      let index = encoded - 1
      body(vector(index).pointee)
      encoded = Int(words[vectorLink(index)])
      remaining -= 1
    }
    precondition(encoded == 0)
    return true
  }

  /// Invoke `body` over the contiguous transport-plus-IP header registered
  /// for `pin`. The view borrows table memory only for the call; nil means
  /// the pin is absent.
  func withPacketBytes<R>(_ pin: UInt64, body: (PacketBytes) -> R) -> R? {
    guard let slot = slot(of: pin) else { return nil }
    let count = Int(words[Self.packetCountIndex(capacity: capacity, slot: slot)])
    precondition(count > 0 && count <= Self.packetBytesPerTransmit)
    let base = objects.baseAddress.unsafelyUnwrapped.advanced(by: recordOffset(slot))
    return body(PacketBytes(UnsafeRawBufferPointer(start: UnsafeRawPointer(base), count: count)))
  }

  /// Remove one pin and return its vector slots to the shared pool. False
  /// means the pin was absent. Removal is exact even when the registration
  /// held a fragmented scatter list: cost is the vectors of that pin alone.
  @discardableResult
  func remove(_ pin: UInt64) -> Bool {
    guard let slot = slot(of: pin), pins.remove(pin) else { return false }
    var encoded = vectorHead(slot: slot)
    var remaining = vectorCount(slot: slot)
    while remaining > 0 {
      precondition(encoded > 0 && encoded <= vectorCapacity)
      let index = encoded - 1
      let next = words[vectorLink(index)]
      _ = vector(index).move()
      pushVectorSlot(index)
      encoded = Int(next)
      remaining -= 1
    }
    precondition(encoded == 0)
    words[Self.ownerIndex(capacity: capacity, slot: slot)] = 0
    words[Self.headIndex(capacity: capacity, slot: slot)] = 0
    words[Self.vectorCountIndex(capacity: capacity, slot: slot)] = 0
    words[Self.packetCountIndex(capacity: capacity, slot: slot)] = 0
    pushFreeSlot(slot)
    return true
  }

  /// Move every registration out, leaving the storage empty before its
  /// memory is released. Registration teardown is serialized and bounded by
  /// the fixed pin and vector pools.
  func removeAll() {
    for slot in 0..<capacity {
      let pin = owner(ofSlot: slot)
      if pin != 0 { _ = remove(pin) }
    }
  }
}
