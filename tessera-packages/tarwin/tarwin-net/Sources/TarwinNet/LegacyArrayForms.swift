import TarwinNetIPv6
import TarwinNetWire
/// Array forms of the kernel-profile operations (decision NET-036), for the
/// parts of this package that still hold packets and addresses in Swift
/// arrays, and for hosted tests. Each one only views the array's bytes and
/// calls the allocation-free form; none has behavior of its own. This file
/// is not part of the kernel-profile set (`check-kernel-profile.sh`) and
/// goes away when its last caller is converted.

extension Array where Element == UInt8 {
  /// Run `body` over a checked view of the array's bytes.
  func withPacketBytes<R>(_ body: (PacketBytes) -> R) -> R {
    withUnsafeBytes { body(PacketBytes($0)) }
  }
}

/// The hosted owner of a `NetScatter`'s span storage (decision NET-081):
/// the words are one fixed heap allocation, because a submission's vector
/// count never grows. A kernel composition sizes the storage once and uses
/// the scatter directly.
public final class NetScatterStore {
  /// The scatter over this store's words. Copying it is an independent
  /// cursor over the same spans, exactly as copying the array form was.
  public let scatter: NetScatter
  private let words: UnsafeMutableBufferPointer<UInt64>

  /// Total byte capacity of the spans.
  public var capacity: Int { scatter.capacity }

  /// A validated kernel snapshot of the iovecs, never pointers from the
  /// call frame; nil when the list is empty, over `limit`, or invalid.
  public init?(_ buffers: [UnsafeMutableRawBufferPointer], limit: Int) {
    guard !buffers.isEmpty, buffers.count <= limit,
      let needed = NetScatter.storageWords(spans: buffers.count)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let scatter = NetScatter(formatting: words, spans: buffers.count) else {
      words.deallocate()
      return nil
    }
    for buffer in buffers {
      guard scatter.add(buffer) else {
        words.deallocate()
        return nil
      }
    }
    self.words = words
    self.scatter = scatter
  }

  deinit { words.deallocate() }
}

/// Logical scatter list and contiguous header snapshot of one referenced
/// transmit. This is the hosted array rendering of `ReferencedTransmitTable`'s
/// fixed slots; kernel composition reads the table through its vector and
/// packet-view operations instead.
struct ReferencedTransmit {
  let vectors: [NetDmaVector]
  /// The contiguous transport-plus-IP header: the only part of a zero-copy
  /// packet the worker itself materialized. Link resolution reads its
  /// addresses from here while the DMA vectors carry the wire.
  let packet: [UInt8]
}

extension ReferencedTransmitTable {
  /// Array-input adapter over the fixed registration operation.
  @discardableResult
  func insert(pin: UInt64, record: ReferencedTransmit) -> Bool {
    var inserted = false
    record.packet.withPacketBytes { packet in
      record.vectors.withUnsafeBufferPointer { vectors in
        inserted = insert(pin: pin, vectors: vectors, packet: packet)
      }
    }
    return inserted
  }

  /// Copy one registration out as hosted arrays. The fixed table remains the
  /// authority; this snapshot exists for hosted workers, tests and driver
  /// bridges whose APIs still consume arrays.
  func record(_ pin: UInt64) -> ReferencedTransmit? {
    var vectors: [NetDmaVector] = []
    guard forEachVector(pin, { vectors.append($0) }) else { return nil }
    var packet: [UInt8]?
    _ = withPacketBytes(pin) { bytes in
      var copied: [UInt8] = []
      for index in 0..<bytes.count { copied.append(bytes[index]) }
      packet = copied
    }
    guard let packet else { return nil }
    return ReferencedTransmit(vectors: vectors, packet: packet)
  }
}

/// The hosted owner of one worker's Fast Open client-cookie cache storage
/// (decision NET-132). Kernel composition formats `TcpFastOpenCookieTable`
/// in memory measured and supplied by the owner graph; this owner exists so
/// the hosted worker already uses the same fixed-memory mechanism rather
/// than a parallel dictionary and array FIFO.
final class TcpFastOpenCookieStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: TcpFastOpenCookieTable

  init?(capacity: Int) {
    guard let needed = TcpFastOpenCookieTable.storageWords(capacity: capacity) else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = TcpFastOpenCookieTable(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.table = table
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one worker's endpoint binding table storage
/// (decision NET-135). Kernel composition measures `EndpointBindingTable`
/// inside its fixed worker image; this owner exists so hosted composition
/// uses the same admission, exact-key and removal behavior rather than a
/// growing dictionary.
final class EndpointBindingStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: EndpointBindingTable

  init?(capacity: Int) {
    guard let needed = EndpointBindingTable.storageWords(capacity: capacity) else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = EndpointBindingTable(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.table = table
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one worker's endpoint metadata table (decision
/// NET-137). Creation identity and the pre-bind IPv6-only override occupy
/// fixed exact-key memory bounded by endpoint admission rather than growing
/// dictionaries behind the worker's back.
final class EndpointMetadataStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: EndpointMetadataTable

  init?(capacity: Int) {
    guard let needed = EndpointMetadataTable.storageWords(capacity: capacity) else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = EndpointMetadataTable(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.table = table
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one worker's endpoint option-state table (decision
/// NET-143). Kernel composition measures `EndpointOptionStateTable` inside
/// its fixed worker image; this owner lets hosted composition use the same
/// exact-key fixed-memory mechanism rather than parallel dictionaries, sets
/// and byte arrays for small endpoint options.
final class EndpointOptionStateStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: EndpointOptionStateTable

  init?(capacity: Int) {
    guard let needed = EndpointOptionStateTable.storageWords(capacity: capacity) else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = EndpointOptionStateTable(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.table = table
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one worker's endpoint local-state table (decision
/// NET-148). Kernel composition measures `EndpointLocalStateTable` inside its
/// fixed worker image; this owner retains exactly those words in hosted
/// composition.
final class EndpointLocalStateStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: EndpointLocalStateTable

  init?(capacity: Int) {
    guard let needed = EndpointLocalStateTable.storageWords(capacity: capacity) else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = EndpointLocalStateTable(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.table = table
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one worker's dirty-readiness invalidation queue.
/// Kernel composition measures `EndpointSignalDirtyTable` inside its fixed
/// worker image; this owner retains exactly those words in hosted composition.
final class EndpointSignalDirtyStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: EndpointSignalDirtyTable

  init?(capacity: Int) {
    guard let needed = EndpointSignalDirtyTable.storageWords(capacity: capacity) else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = EndpointSignalDirtyTable(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.table = table
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one worker's reverse endpoint indexes (decision
/// NET-136) and dual-stack listener associations (decision NET-138). The
/// connection and session indexes admit at most one association per endpoint
/// object; the listener index admits two because one dual-stack listener
/// endpoint owns a primary IPv6 listener and its IPv4 shadow. The alternate
/// and canonical listener indexes have the same explicit geometry. Kernel
/// composition measures `EndpointReverseTable` storage inside its fixed
/// worker image; this owner lets hosted composition use the same exact-key
/// fixed-memory attribution rather than dictionaries.
final class EndpointReverseStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let connections: EndpointReverseTable
  let sessions: EndpointReverseTable
  let listeners: EndpointReverseTable
  let listenerAlternates: EndpointReverseTable
  let canonicalListeners: EndpointReverseTable

  init?(endpointLimit: Int) {
    guard endpointLimit > 0, endpointLimit <= Int.max / 2,
      let connectionWords = EndpointReverseTable.storageWords(capacity: endpointLimit),
      let sessionWords = EndpointReverseTable.storageWords(capacity: endpointLimit),
      let listenerWords = EndpointReverseTable.storageWords(capacity: endpointLimit * 2),
      let alternateWords = EndpointReverseTable.storageWords(capacity: endpointLimit * 2),
      let canonicalWords = EndpointReverseTable.storageWords(capacity: endpointLimit * 2)
    else { return nil }
    var total = 0
    for part in [connectionWords, sessionWords, listenerWords, alternateWords, canonicalWords] {
      guard part <= Int.max - total else { return nil }
      total += part
    }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: total)
    guard let base = words.baseAddress else {
      words.deallocate()
      return nil
    }
    var offset = 0
    func slice(_ count: Int) -> UnsafeMutableBufferPointer<UInt64> {
      let start = base.advanced(by: offset)
      offset += count
      return UnsafeMutableBufferPointer<UInt64>(start: start, count: count)
    }
    guard let connections = EndpointReverseTable(
      formatting: slice(connectionWords), capacity: endpointLimit),
      let sessions = EndpointReverseTable(formatting: slice(sessionWords), capacity: endpointLimit),
      let listeners = EndpointReverseTable(
        formatting: slice(listenerWords), capacity: endpointLimit * 2),
      let listenerAlternates = EndpointReverseTable(
        formatting: slice(alternateWords), capacity: endpointLimit * 2),
      let canonicalListeners = EndpointReverseTable(
        formatting: slice(canonicalWords), capacity: endpointLimit * 2)
    else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.connections = connections
    self.sessions = sessions
    self.listeners = listeners
    self.listenerAlternates = listenerAlternates
    self.canonicalListeners = canonicalListeners
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one worker's primary tuple-claim table (decision
/// NET-139). Kernel composition measures `EndpointTupleClaimTable` inside
/// its fixed worker image; this owner lets hosted composition use the same
/// exact-key fixed-memory endpoint ownership rather than a dictionary
/// retaining one byte array per endpoint.
final class EndpointTupleClaimStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: EndpointTupleClaimTable

  init?(capacity: Int) {
    guard let needed = EndpointTupleClaimTable.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = EndpointTupleClaimTable(formatting: words, capacity: capacity)
    else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.table = table
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one worker's dual-stack shadow port-claim table
/// (decision NET-138). Kernel composition measures
/// `EndpointShadowPortClaimTable` inside its fixed worker image; this owner
/// lets hosted composition use the same exact-key fixed-memory ownership
/// rather than a dictionary holding byte arrays.
final class EndpointShadowPortClaimStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: EndpointShadowPortClaimTable

  init?(capacity: Int) {
    guard let needed = EndpointShadowPortClaimTable.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = EndpointShadowPortClaimTable(formatting: words, capacity: capacity)
    else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.table = table
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one worker's port-ownership indexes (decision
/// NET-140). Kernel composition measures `EndpointPortOwnership` inside its
/// fixed worker image; this owner lets hosted composition use the same exact
/// scalar tuple indexes, intrusive holder chains and bounded ReuseAddress
/// membership rather than dictionaries of sets.
final class EndpointPortOwnershipStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let ownership: EndpointPortOwnership

  init?(endpointLimit: Int) {
    guard let needed = EndpointPortOwnership.storageWords(endpointLimit: endpointLimit)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let ownership = EndpointPortOwnership(formatting: words, endpointLimit: endpointLimit)
    else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.ownership = ownership
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one pump's connection-local index image (decision
/// NET-141). Kernel composition measures `PumpConnectionTables` inside its
/// fixed pump image; this owner lets the hosted pump use the same exact-key
/// bindings, ordered retry membership and FIFO adoption notifications rather
/// than parallel dictionaries, sets and arrays.
final class PumpConnectionTablesStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let tables: PumpConnectionTables

  init?(capacity: Int) {
    guard let needed = PumpConnectionTables.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let tables = PumpConnectionTables(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.tables = tables
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one pump's listener demultiplexing chains (decision
/// NET-142). Kernel composition measures `PumpListenerChains` inside its
/// fixed pump image; this owner lets the hosted pump use exact fixed memory
/// rather than the four dictionaries that previously held heads, tails and
/// intrusive links.
final class PumpListenerChainStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let chains: PumpListenerChains

  init?(capacity: Int) {
    guard let needed = PumpListenerChains.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let chains = PumpListenerChains(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.chains = chains
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one pump's UDP demultiplexing chains (decision
/// NET-151). Kernel composition measures `PumpDatagramChains` inside its
/// fixed pump image; this owner lets the hosted pump use exact fixed memory
/// rather than one dictionary of growing arrays per family and port.
final class PumpDatagramChainStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let chains: PumpDatagramChains

  init?(capacity: Int) {
    guard let needed = PumpDatagramChains.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let chains = PumpDatagramChains(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.chains = chains
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one pump's MP_JOIN key-pair correlation chains
/// (decision NET-161). Kernel composition measures `PumpSessionKeys` beside
/// the session geometry whose joins it correlates; this owner retains
/// exactly those measured words rather than one dictionary of growing id
/// arrays per key pair.
final class PumpSessionKeyStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let chains: PumpSessionKeys

  init?(capacity: Int) {
    guard let needed = PumpSessionKeys.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let chains = PumpSessionKeys(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.chains = chains
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one pump's MP_JOIN receiver-token correlation chains
/// (decision NET-162). Kernel composition measures `PumpJoinTokens` beside
/// the session geometry whose passive joins it correlates; this owner
/// retains exactly those measured words rather than one dictionary of
/// growing object arrays per receiver token.
final class PumpJoinTokenStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let chains: PumpJoinTokens

  init?(capacity: Int) {
    guard let needed = PumpJoinTokens.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let chains = PumpJoinTokens(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.chains = chains
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one pump's raw/ICMP tap demultiplexing chains
/// (decision NET-152). Kernel composition measures `PumpRawChains` inside
/// its fixed pump image; this owner lets the hosted pump use exact fixed
/// memory rather than one dictionary of growing arrays per exact key.
final class PumpRawChainStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let chains: PumpRawChains

  init?(capacity: Int, key: (UInt64, UInt64)) {
    guard let needed = PumpRawChains.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let chains = PumpRawChains(formatting: words, capacity: capacity, key: key) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.chains = chains
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one pump's fixed listener-object table (decision
/// NET-144). Kernel composition measures the object bytes and index words
/// inside its fixed pump image; this owner lets the hosted pump place every
/// `TcpListener` in owner slots rather than in one class box per listener.
/// Live objects end before either allocation is released because listener
/// destruction can release exact backlog storage the value owns.
final class TcpListenerObjectStore {
  let objects: UnsafeMutableRawBufferPointer
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: TcpListenerObjectTable

  init?(capacity: Int) {
    guard let objectBytes = TcpListenerObjectTable.objectBytes(capacity: capacity),
      let wordCount = TcpListenerObjectTable.storageWords(capacity: capacity)
    else { return nil }
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<TcpListener>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    guard let table = TcpListenerObjectTable(
      formatting: objects, words: words, capacity: capacity)
    else {
      words.deallocate()
      objects.deallocate()
      return nil
    }
    self.objects = objects
    self.words = words
    self.table = table
  }

  deinit {
    table.removeAll()
    words.deallocate()
    objects.deallocate()
  }
}

/// Fixed object-reference storage for one hosted endpoint-object population
/// (decision NET-166). Endpoint objects remain references because they
/// belong to the hosted object system, but the pump's reverse lookup no
/// longer uses a Swift dictionary whose storage grows behind composition:
/// each live object occupies one fixed reference slot and exact ids probe
/// a `WordMap` in owner memory.
struct PumpObjectReferenceTable<Object: AnyObject> {
  private let objects: UnsafeMutableRawBufferPointer
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let ids: WordMap

  private static var header: Int { 2 }

  static var objectStride: Int {
    let stride = MemoryLayout<Object?>.stride
    let alignment = MemoryLayout<Object?>.alignment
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

  init?(
    formatting objects: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>, capacity: Int
  ) {
    guard capacity > 0, capacity <= WordMap.capacityLimit,
      let neededObjects = Self.objectBytes(capacity: capacity),
      let neededWords = Self.storageWords(capacity: capacity),
      objects.count >= neededObjects, words.count >= neededWords,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<Object?>.alignment) == 0,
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

  var capacity: Int { ids.capacity }
  var count: Int { ids.count }
  private var freeCount: Int { Int(words[1]) }

  private func object(_ slot: Int) -> UnsafeMutablePointer<Object?> {
    precondition(slot >= 0 && slot < capacity)
    return objects.baseAddress!.advanced(by: slot * Self.objectStride)
      .assumingMemoryBound(to: Object?.self)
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

  func object(for id: UInt64) -> Object? {
    guard let slot = slot(of: id) else { return nil }
    return object(slot).pointee
  }

  @discardableResult
  func insert(_ id: UInt64, _ value: Object) -> Bool {
    guard id != 0, !ids.contains(id), let slot = popFreeSlot() else { return false }
    guard let position = ids.insert(id) else {
      pushFreeSlot(slot)
      return false
    }
    ids[position, 0] = UInt64(slot + 1)
    setOwner(id, ofSlot: slot)
    object(slot).initialize(to: value as Object?)
    return true
  }

  /// Replace the reference already keyed by `id` without disturbing its
  /// slot or registration index. False means the id is not live.
  @discardableResult
  func replace(_ id: UInt64, _ value: Object) -> Bool {
    guard let slot = slot(of: id) else { return false }
    object(slot).pointee = value
    return true
  }

  @discardableResult
  func remove(_ id: UInt64) -> Object? {
    guard let slot = slot(of: id) else { return nil }
    guard ids.remove(id) else { preconditionFailure() }
    setOwner(0, ofSlot: slot)
    pushFreeSlot(slot)
    return object(slot).move()
  }

  func forEach(_ body: (UInt64, Object) -> Void) {
    for slot in 0..<capacity {
      let owner = words[Self.ownerIndex(capacity: capacity, slot: slot)]
      guard owner != 0, let value = object(slot).pointee else { continue }
      body(owner, value)
    }
  }

  func removeAll() {
    for slot in 0..<capacity {
      let owner = words[Self.ownerIndex(capacity: capacity, slot: slot)]
      if owner != 0 { _ = remove(owner) }
    }
  }
}

/// Hosted memory owner of one fixed endpoint-object reference table.
final class PumpObjectReferenceStore<Object: AnyObject> {
  let objects: UnsafeMutableRawBufferPointer
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: PumpObjectReferenceTable<Object>

  init?(capacity: Int) {
    guard let objectBytes = PumpObjectReferenceTable<Object>.objectBytes(capacity: capacity),
      let wordCount = PumpObjectReferenceTable<Object>.storageWords(capacity: capacity)
    else { return nil }
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<Object?>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    guard let table = PumpObjectReferenceTable<Object>(
      formatting: objects, words: words, capacity: capacity)
    else {
      words.deallocate()
      objects.deallocate()
      return nil
    }
    self.objects = objects
    self.words = words
    self.table = table
  }

  deinit {
    table.removeAll()
    words.deallocate()
    objects.deallocate()
  }
}

/// The hosted owner of one pump's fixed multipath-session object table
/// (decision NET-164). Kernel composition measures the object bytes and
/// index words inside its fixed pump image; this owner lets the hosted
/// pump place every session in owner slots rather than in one reference
/// box per session. Live objects end before either allocation is released
/// because session destruction releases the pipe memory owner the value
/// carries in hosted composition.
final class PumpSessionObjectStore {
  let objects: UnsafeMutableRawBufferPointer
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: PumpSessionObjectTable

  init?(capacity: Int) {
    guard let objectBytes = PumpSessionObjectTable.objectBytes(capacity: capacity),
      let wordCount = PumpSessionObjectTable.storageWords(capacity: capacity)
    else { return nil }
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<PumpSessionObject>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    guard let table = PumpSessionObjectTable(
      formatting: objects, words: words, capacity: capacity)
    else {
      words.deallocate()
      objects.deallocate()
      return nil
    }
    self.objects = objects
    self.words = words
    self.table = table
  }

  deinit {
    table.removeAll()
    words.deallocate()
    objects.deallocate()
  }
}

/// The hosted owner of one pump's multipath receiver-token multiset
/// (decision NET-165). Kernel composition measures distinct half-open,
/// connection and session token state once; this owner lets the hosted
/// pump retain exactly that fixed memory instead of lazily doubling a
/// registry behind the composition owner.
final class PumpMultipathTokenStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let counts: MultipathTokenCounts

  init?(capacity: Int) {
    guard let needed = MultipathTokenCounts.storageWords(capacity: capacity) else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let counts = MultipathTokenCounts(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.counts = counts
  }

  deinit {
    words.deallocate()
  }
}

/// The hosted owner of one pump's Background-traffic membership (decision
/// NET-145). Kernel composition measures the exact-key image beside the
/// connection and listener object tables; this owner lets the hosted pump
/// retain the same fixed membership instead of a growing Swift `Set`.
final class PumpTrafficMarkStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let marks: PumpTrafficMarks

  init?(connections connectionCapacity: Int, listeners listenerCapacity: Int) {
    guard let needed = PumpTrafficMarks.storageWords(
      connections: connectionCapacity, listeners: listenerCapacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let marks = PumpTrafficMarks(
      formatting: words, connections: connectionCapacity, listeners: listenerCapacity)
    else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.marks = marks
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one pump's deadline registry (decision NET-153).
/// Kernel composition measures `TimerHeap` beside the connection and
/// listener object tables whose ids populate it; this owner lets the hosted
/// pump use exactly that fixed memory rather than doubling an array behind
/// composition.
final class TimerHeapStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let heap: TimerHeap

  init?(capacity: Int) {
    guard let needed = TimerHeap.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let heap = TimerHeap(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.heap = heap
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one pump's timer-pass due snapshot (decision
/// NET-175). Kernel composition measures the list beside the timer heap,
/// whose object capacity is exactly its own; this owner lets hosted
/// composition retain those measured words instead of copying due objects
/// into a pass-local array.
final class PumpObjectListStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let list: PumpObjectList

  init?(capacity: Int) {
    guard let needed = PumpObjectList.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let list = PumpObjectList(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.list = list
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one pump's connection/listener pacing table
/// (decision NET-155). Kernel composition measures `FlowPacerTable` beside
/// the object tables whose ids populate it; this owner lets the hosted pump
/// retain exactly that fixed memory rather than doubling it as flows appear.
final class FlowPacerTableStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: FlowPacerTable

  init?(capacity: Int) {
    guard let needed = FlowPacerTable.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = FlowPacerTable(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.table = table
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one pump's loopback reinjection memory (decision
/// NET-133). Kernel composition formats `LoopbackQueue` in memory measured
/// and supplied by the owner graph; this owner lets the hosted pump use the
/// same fixed-memory mechanism rather than a growing array of frames.
final class LoopbackQueueStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let bytes: UnsafeMutableRawBufferPointer
  let queue: LoopbackQueue

  init?(packets: Int, byteCapacity: Int) {
    guard byteCapacity > 0, let needed = LoopbackQueue.storageWords(packets: packets)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCapacity, alignment: 1)
    guard let queue = LoopbackQueue(formatting: words, bytes: bytes, packets: packets) else {
      bytes.deallocate()
      words.deallocate()
      return nil
    }
    self.words = words
    self.bytes = bytes
    self.queue = queue
  }

  deinit {
    bytes.deallocate()
    words.deallocate()
  }
}

/// Hosted memory owner of the pump's contiguous loopback-input scratch
/// (decision NET-186). Kernel composition measures the fixed extent beside
/// the reinjection ring; this owner retains it while hosted composition uses
/// the same bounded memory to make the rare frame that crosses the ring's end
/// contiguous for the packet-view input chain.
final class LoopbackInputScratchStore {
  let packet: UnsafeMutableRawBufferPointer

  init?(bytes: Int) {
    guard bytes > 0, bytes <= IpReassembly.largestDatagram else { return nil }
    packet = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
  }

  deinit { packet.deallocate() }
}

/// Hosted memory owner of the pump's UDP/IPv6 fragmentation scratch
/// (decision NET-180). Kernel composition measures the two fixed packet
/// extents beside the pump; this owner retains them while hosted
/// composition uses the same bounded streaming mechanism. `bytes` is the
/// capacity of each extent, never their combined total.
final class UdpFragmentationScratchStore {
  let datagram: UnsafeMutableRawBufferPointer
  let fragment: UnsafeMutableRawBufferPointer

  init?(bytes: Int) {
    guard bytes > 0, bytes <= UdpFragmentation.packetByteLimit else { return nil }
    let datagram = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    let fragment = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    self.datagram = datagram
    self.fragment = fragment
  }

  deinit {
    fragment.deallocate()
    datagram.deallocate()
  }
}

/// Hosted memory owner of the pump's UDP packet scratch (decision
/// NET-181). Kernel composition measures the fixed packet extent beside
/// the pump; this owner retains it while hosted composition uses the same
/// bounded streaming mechanism for singleton output, segmentation and
/// receive-train re-heading. `bytes` is the capacity of the one extent the
/// expanding writer re-heads each packet into.
final class UdpSegmentationScratchStore {
  let packet: UnsafeMutableRawBufferPointer

  init?(bytes: Int) {
    guard bytes > 0, bytes <= UdpSegmentation.packetByteLimit else { return nil }
    packet = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
  }

  deinit { packet.deallocate() }
}

/// Hosted memory owner of the pump's ICMP generation scratch (decision
/// NET-182). Kernel composition measures the fixed packet extent beside the
/// pump; this owner retains it while hosted composition uses the same
/// bounded writers rather than first materializing an echo or error packet
/// as a Swift array. `bytes` is the capacity of the one extent the
/// generating writer uses; a smaller composition bound refuses packets it
/// cannot encode.
final class IcmpGenerationScratchStore {
  let packet: UnsafeMutableRawBufferPointer

  init?(bytes: Int) {
    guard bytes > 0, bytes <= IcmpGeneration.packetByteLimit else { return nil }
    packet = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
  }

  deinit { packet.deallocate() }
}

/// Hosted memory owner of the pump's TCP reset generation scratch (decision
/// NET-189). A reset's wire length is a fixed protocol fact — at most the
/// IPv6 form's sixty bytes — so kernel composition measures one exact extent
/// beside the pump and hosted composition retains it here rather than
/// allocating a packet every time unmatched input owes a reset.
final class TcpResetScratchStore {
  let packet: UnsafeMutableRawBufferPointer

  init?() {
    packet = UnsafeMutableRawBufferPointer.allocate(byteCount: tcpResetLength(.v6), alignment: 8)
  }

  deinit { packet.deallocate() }
}

/// Hosted memory owner of the worker's TCP tunnel-segmentation scratch
/// (decision NET-188). Kernel composition measures the fixed packet extent
/// beside the tunnel object table; this owner retains it while hosted
/// composition expands one pre-offload superframe segment at a time without
/// materializing the expansion as Swift arrays. The extent holds the largest
/// single emitted segment, never the whole superframe.
final class TcpTunnelSegmentationScratchStore {
  let packet: UnsafeMutableRawBufferPointer

  init?(bytes: Int) {
    guard bytes > 0, bytes <= 65_535 else { return nil }
    packet = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
  }

  deinit { packet.deallocate() }
}

extension LoopbackFrame {
  /// Array rendering of one frame for the hosted input surface. The kernel
  /// mechanism lends `first` and `second` directly and never materializes
  /// this array.
  var bytes: [UInt8] {
    var out = [UInt8](repeating: 0, count: length)
    out.withUnsafeMutableBytes { raw in
      if first.count > 0 {
        UnsafeMutableRawBufferPointer(rebasing: raw[0..<first.count])
          .copyMemory(from: first.base)
      }
      if second.count > 0 {
        UnsafeMutableRawBufferPointer(rebasing: raw[first.count..<length])
          .copyMemory(from: second.base)
      }
    }
    return out
  }
}

/// The hosted owner of one worker's interface-address inventory (decision
/// NET-134). The registration-facing `NetInterface` already formats its
/// list in fixed memory; this owner lets the worker's mutable network-
/// service inventory use the same mechanism rather than copying it into a
/// growing array.
final class InterfaceAddressStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let list: InterfaceAddressList

  init?(limit: Int) {
    guard let needed = InterfaceAddressList.storageWords(limit: limit) else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let list = InterfaceAddressList(formatting: words, limit: limit) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.list = list
  }

  deinit { words.deallocate() }
}

/// The IPv4 bytes of an IPv4-mapped IPv6 address (::ffff/96), nil for any
/// other spelling. RFC 4291's mapped form is endpoint-surface evidence only:
/// the wire transport remains IPv4.
func ipv4MappedBytes(_ address: [UInt8]) -> [UInt8]? {
  NetAddress(address)?.mappedV4?.bytes
}

/// IPv4-mapped IPv6 surface spelling of one IPv4 wire address.
func ipv4MappedAddress(_ ipv4: [UInt8]) -> [UInt8] {
  precondition(ipv4.count == 4)
  return NetAddress(ipv4)!.v4Mapped!.bytes
}

/// The hosted owner of flow-pacer storage (decision NET-084): a
/// `FlowPacerTable` in words this owns, moved into storage twice the size
/// when another flow does not fit. A kernel composition sizes the table
/// once and uses it directly.
struct FlowPacerMap {
  private var words: [UInt64]

  init() {
    words = [UInt64](repeating: 0, count: FlowPacerTable.storageWords(capacity: 16)!)
    words.withUnsafeMutableBufferPointer { _ = FlowPacerTable(formatting: $0, capacity: 16)! }
  }

  private mutating func withTable<R>(_ body: (FlowPacerTable) -> R) -> R {
    words.withUnsafeMutableBufferPointer { body(FlowPacerTable(attaching: $0)!) }
  }

  private mutating func grow() {
    let capacity = withTable { $0.capacity * 2 }
    var larger = [UInt64](repeating: 0, count: FlowPacerTable.storageWords(capacity: capacity)!)
    let moved = withTable { table in
      larger.withUnsafeMutableBufferPointer {
        table.move(into: FlowPacerTable(formatting: $0, capacity: capacity)!)
      }
    }
    precondition(moved, "flow pacers did not fit their larger storage")
    words = larger
  }

  /// Insert `key` if absent, growing the hosted storage first when full.
  mutating func ensure(_ key: UInt64) {
    if withTable({ $0.insert(key) }) { return }
    grow()
    precondition(withTable { $0.insert(key) }, "a doubled pacer table holds every flow plus one")
  }

  /// Insert `key` if absent, then set its rate. This is the array-form
  /// equivalent of assigning a whole `FlowPacer` into a dictionary.
  mutating func setRateEnsured(_ key: UInt64, bytesPerSecond: UInt64) {
    ensure(key)
    precondition(
      withTable({ $0.setRate(key, bytesPerSecond: bytesPerSecond) }),
      "an ensured pacer accepts its rate")
  }

  /// Set the rate only of a flow already held, as dictionary subscript
  /// mutation did for connection pacers.
  @discardableResult
  mutating func setRate(_ key: UInt64, bytesPerSecond: UInt64) -> Bool {
    withTable { $0.setRate(key, bytesPerSecond: bytesPerSecond) }
  }

  /// Schedule on `key`, creating disarmed state first when absent exactly
  /// as the dictionary form's `?? FlowPacer()` followed by assignment did.
  mutating func schedule(_ key: UInt64, bytes: UInt32, now: UInt64) -> UInt64 {
    ensure(key)
    guard let departure = withTable({ $0.schedule(key, bytes: bytes, now: now) })
    else { preconditionFailure("an ensured pacer accepts a packet") }
    return departure
  }

  /// Schedule only on a flow already held; nil when absent.
  mutating func scheduleIfPresent(_ key: UInt64, bytes: UInt32, now: UInt64) -> UInt64? {
    withTable { $0.schedule(key, bytes: bytes, now: now) }
  }

  @discardableResult
  mutating func remove(_ key: UInt64) -> Bool { withTable { $0.remove(key) } }

  mutating func contains(_ key: UInt64) -> Bool { withTable { $0.contains(key) } }
}

/// The hosted owner of one pump's connection-state snapshot table
/// (decision NET-085). A pump's connection table has fixed capacity, so
/// kernel composition measures these words beside it; this owner lets the
/// hosted pump retain exactly that memory rather than backing the index
/// with a Swift array.
final class TcpStateTableStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: TcpStateTable

  init?(capacity: Int) {
    guard let needed = TcpStateTable.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = TcpStateTable(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.table = table
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one worker's closing-stream tracking table
/// (decision NET-156). There is at most one orphan record per connection,
/// so kernel composition measures this table beside the connection table;
/// this owner lets hosted composition retain exactly those measured words
/// rather than doubling them as applications close streams.
final class ClosingStreamTableStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: ClosingStreamTable

  init?(capacity: Int) {
    guard let needed = ClosingStreamTable.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = ClosingStreamTable(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.table = table
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one worker's closing-stream service snapshot
/// (decision NET-175). Its capacity is the same exact connection geometry
/// as the tracking table; the owner merely retains those measured words for
/// hosted composition.
final class ClosingStreamSnapshotStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let snapshot: ClosingStreamSnapshot

  init?(capacity: Int) {
    guard let needed = ClosingStreamSnapshot.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let snapshot = ClosingStreamSnapshot(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.snapshot = snapshot
  }

  deinit { words.deallocate() }
}

/// The hosted owner of closing-stream tracking storage (decision
/// NET-149): a `ClosingStreamTable` in words this owns, moved into storage
/// twice the size when another orphaned stream does not fit. A kernel
/// composition sizes the table beside its connection table once and uses
/// it directly.
struct ClosingStreamMap {
  private var words: [UInt64]

  init() {
    words = [UInt64](repeating: 0, count: ClosingStreamTable.storageWords(capacity: 16)!)
    words.withUnsafeMutableBufferPointer { _ = ClosingStreamTable(formatting: $0, capacity: 16)! }
  }

  private mutating func withTable<R>(_ body: (ClosingStreamTable) -> R) -> R {
    words.withUnsafeMutableBufferPointer { body(ClosingStreamTable(attaching: $0)!) }
  }

  private mutating func grow() {
    let capacity = withTable { $0.capacity * 2 }
    var larger = [UInt64](repeating: 0, count: ClosingStreamTable.storageWords(capacity: capacity)!)
    let moved = withTable { table in
      larger.withUnsafeMutableBufferPointer {
        table.move(into: ClosingStreamTable(formatting: $0, capacity: capacity)!)
      }
    }
    precondition(moved, "closing streams did not fit their larger storage")
    words = larger
  }

  /// Track one closing stream, growing the hosted storage first when full,
  /// exactly as the dictionary form never refused a new key.
  mutating func track(connection: UInt64, deadline: UInt64, application: UInt64, session: UInt64 = 0) {
    while !withTable({ $0.track(connection: connection, deadline: deadline, application: application, session: session) }) {
      grow()
    }
  }

  @discardableResult
  mutating func setDeadline(_ connection: UInt64, to deadline: UInt64) -> Bool {
    withTable { $0.setDeadline(connection, to: deadline) }
  }

  mutating func deadline(of connection: UInt64) -> UInt64? {
    withTable { $0.deadline(of: connection) }
  }

  mutating func application(of connection: UInt64) -> UInt64? {
    withTable { $0.application(of: connection) }
  }

  mutating func session(of connection: UInt64) -> UInt64? {
    withTable { $0.session(of: connection) }
  }

  @discardableResult
  mutating func forget(_ connection: UInt64) -> Bool { withTable { $0.forget(connection) } }

  mutating func contains(_ connection: UInt64) -> Bool { withTable { $0.contains(connection) } }

  var count: Int { mutating get { withTable { $0.count } } }
  var isEmpty: Bool { mutating get { count == 0 } }

  /// Snapshot every tracked stream in the table's probe order. The array
  /// is the hosted handoff the servicing pass already made of its
  /// dictionary; the kernel table exposes the same walk without one.
  mutating func snapshot() -> [(connection: UInt64, deadline: UInt64, application: UInt64, session: UInt64)] {
    withTable { table in
      var out: [(connection: UInt64, deadline: UInt64, application: UInt64, session: UInt64)] = []
      table.forEach { out.append(($0, $1, $2, $3)) }
      return out
    }
  }
}

/// The hosted owner of endpoint-readiness invalidation storage (decision
/// NET-150): a `PumpSignalTable` in words this owns, moved into storage
/// twice the size when a newly marked object does not fit. A kernel
/// composition sizes the table for its registered objects once and uses it
/// directly.
struct PumpSignalMarks {
  private var words: [UInt64]

  init() {
    words = [UInt64](repeating: 0, count: PumpSignalTable.storageWords(capacity: 16)!)
    words.withUnsafeMutableBufferPointer { _ = PumpSignalTable(formatting: $0, capacity: 16)! }
  }

  private mutating func withTable<R>(_ body: (PumpSignalTable) -> R) -> R {
    words.withUnsafeMutableBufferPointer { body(PumpSignalTable(attaching: $0)!) }
  }

  private mutating func grow() {
    let capacity = withTable { $0.capacity * 2 }
    var larger = [UInt64](repeating: 0, count: PumpSignalTable.storageWords(capacity: capacity)!)
    let moved = withTable { table in
      larger.withUnsafeMutableBufferPointer {
        table.move(into: PumpSignalTable(formatting: $0, capacity: capacity)!)
      }
    }
    precondition(moved, "signal marks did not fit their larger storage")
    words = larger
  }

  /// Mark one object, growing the hosted storage first when full, exactly
  /// as the set form never refused a new member.
  mutating func insert(_ object: PumpSignalObject) {
    let id: UInt64
    let mask: UInt64
    switch object {
    case .connection(let objectId):
      id = objectId
      mask = PumpSignalTable.connectionMask
    case .listener(let objectId):
      id = objectId
      mask = PumpSignalTable.listenerMask
    case .session(let objectId):
      id = objectId
      mask = PumpSignalTable.sessionMask
    case .datagram(let objectId):
      id = objectId
      mask = PumpSignalTable.datagramMask
    case .raw(let objectId):
      id = objectId
      mask = PumpSignalTable.rawMask
    }
    while !withTable({ $0.mark(id, mask: mask) }) { grow() }
  }

  var isEmpty: Bool { mutating get { withTable { $0.isEmpty } } }

  /// The set rendering of every mark, draining the table. Ordering is not
  /// semantic — composition recomputes current bits after the serialized
  /// pass — so the probe order the walk yields needs no sorting.
  mutating func drain() -> Set<PumpSignalObject> {
    var out: Set<PumpSignalObject> = []
    withTable { table in
      table.forEach { id, mask in
        if mask & PumpSignalTable.connectionMask != 0 { out.insert(.connection(id)) }
        if mask & PumpSignalTable.listenerMask != 0 { out.insert(.listener(id)) }
        if mask & PumpSignalTable.sessionMask != 0 { out.insert(.session(id)) }
        if mask & PumpSignalTable.datagramMask != 0 { out.insert(.datagram(id)) }
        if mask & PumpSignalTable.rawMask != 0 { out.insert(.raw(id)) }
      }
      table.removeAll()
    }
    return out
  }
}

/// The hosted owner of one pump's endpoint-readiness invalidation table
/// (decision NET-157). Kernel composition measures `PumpSignalTable` beside
/// the fixed object populations whose marks it can hold; this owner lets
/// hosted composition retain exactly those measured words.
final class PumpSignalTableStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: PumpSignalTable

  init?(capacity: Int) {
    guard let needed = PumpSignalTable.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = PumpSignalTable(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.table = table
  }

  deinit { words.deallocate() }
}

/// Fixed endpoint-readiness invalidations for one pump. The table is large
/// enough for every object the pump's explicit geometry can register, so a
/// refusal is owner-memory misuse rather than peer pressure.
struct FixedPumpSignalMarks {
  private let store: PumpSignalTableStore
  private let table: PumpSignalTable

  init?(capacity: Int) {
    guard let store = PumpSignalTableStore(capacity: capacity) else { return nil }
    self.store = store
    table = store.table
  }

  private static func keyMask(of object: PumpSignalObject) -> (id: UInt64, mask: UInt64) {
    switch object {
    case .connection(let objectId): return (objectId, PumpSignalTable.connectionMask)
    case .listener(let objectId): return (objectId, PumpSignalTable.listenerMask)
    case .session(let objectId): return (objectId, PumpSignalTable.sessionMask)
    case .datagram(let objectId): return (objectId, PumpSignalTable.datagramMask)
    case .raw(let objectId): return (objectId, PumpSignalTable.rawMask)
    }
  }

  func insert(_ object: PumpSignalObject) {
    let keyMask = Self.keyMask(of: object)
    guard table.mark(keyMask.id, mask: keyMask.mask) else { preconditionFailure() }
  }

  /// Drop one retiring object's kind bit. Retirement itself is owned by the
  /// caller, so a stale transport mark must not consume fixed table capacity
  /// or be attributed to a later object that reuses the numeric id.
  func remove(_ object: PumpSignalObject) {
    let keyMask = Self.keyMask(of: object)
    table.unmark(keyMask.id, mask: keyMask.mask)
  }

  /// Visit every mark while draining the table, without materializing a
  /// hosted collection. Ordering is not semantic — composition recomputes
  /// current bits after the serialized pass — so probe order needs no
  /// sorting. The closure must not mutate the pump's signal table.
  func drain(_ body: (PumpSignalObject) -> Void) {
    table.forEach { id, mask in
      if mask & PumpSignalTable.connectionMask != 0 { body(.connection(id)) }
      if mask & PumpSignalTable.listenerMask != 0 { body(.listener(id)) }
      if mask & PumpSignalTable.sessionMask != 0 { body(.session(id)) }
      if mask & PumpSignalTable.datagramMask != 0 { body(.datagram(id)) }
      if mask & PumpSignalTable.rawMask != 0 { body(.raw(id)) }
    }
    table.removeAll()
  }

  /// The set rendering of every mark, draining the table. This remains the
  /// compatibility surface for hosted callers that need collection custody;
  /// service paths use the closure drain above.
  func drain() -> Set<PumpSignalObject> {
    var out: Set<PumpSignalObject> = []
    drain { out.insert($0) }
    return out
  }
}

/// The hosted owner of one pump's ordered transition log (decision NET-147).
/// Kernel composition measures `TcpTransitionLog` beside the connection table;
/// this owner retains exactly the measured words in hosted composition.
final class TcpTransitionLogStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let log: TcpTransitionLog

  init?(connections: Int) {
    guard let needed = TcpTransitionLog.storageWords(connections: connections) else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let log = TcpTransitionLog(formatting: words, connections: connections) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.log = log
  }

  deinit { words.deallocate() }
}

/// The hosted owner of one pump's fixed ping-tracker memory (decision
/// NET-154). Kernel composition measures `PingTracker` inside its fixed
/// pump image; this owner lets the hosted pump retain exactly the measured
/// words instead of doubling them with peer pressure.
final class PingTrackerStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let tracker: PingTracker

  init?(capacity: Int) {
    guard let needed = PingTracker.storageWords(capacity: capacity)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let tracker = PingTracker(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.tracker = tracker
  }

  deinit { words.deallocate() }
}

/// The hosted owner of ping-tracker storage (decision NET-104): a
/// `PingTracker` in words this owns, moved into storage twice the size when
/// another outstanding request does not fit. A kernel composition sizes the
/// tracker once and uses it directly.
struct PingTrackerMap {
  private var words: [UInt64]

  init() {
    words = [UInt64](repeating: 0, count: PingTracker.storageWords(capacity: 16)!)
    words.withUnsafeMutableBufferPointer { _ = PingTracker(formatting: $0, capacity: 16)! }
  }

  private mutating func withTracker<R>(_ body: (PingTracker) -> R) -> R {
    words.withUnsafeMutableBufferPointer { body(PingTracker(attaching: $0)!) }
  }

  private mutating func grow() {
    let capacity = withTracker { $0.capacity * 2 }
    var larger = [UInt64](repeating: 0, count: PingTracker.storageWords(capacity: capacity)!)
    let moved = withTracker { tracker in
      larger.withUnsafeMutableBufferPointer {
        tracker.move(into: PingTracker(formatting: $0, capacity: capacity)!)
      }
    }
    precondition(moved, "ping tracking did not fit its larger storage")
    words = larger
  }

  mutating func nextSequence() -> UInt16 { withTracker { $0.nextSequence() } }

  /// Record one emitted request, growing the hosted storage first when full.
  mutating func record(sequence: UInt16, sentAt: UInt64, deadline: UInt64) {
    while !withTracker({ $0.record(sequence: sequence, sentAt: sentAt, deadline: deadline) }) {
      grow()
    }
  }

  @discardableResult
  mutating func reply(sequence: UInt16, at now: UInt64) -> Bool {
    withTracker { $0.reply(sequence: sequence, at: now) }
  }

  mutating func sweep(at now: UInt64) { withTracker { $0.sweep(at: now) } }

  mutating func firstOutcome() -> PingOutcome? { withTracker { $0.firstOutcome } }

  @discardableResult
  mutating func removeFirstOutcome() -> Bool { withTracker { $0.removeFirstOutcome() } }
}

/// Array form of the §15.2 peer record writer.
func storePeer(
  _ address: [UInt8], port: UInt16, interface: UInt32, to b: UnsafeMutableRawBufferPointer
) {
  precondition(address.count == 4 || address.count == 16)
  storePeer(NetAddress(address)!, port: port, interface: interface, to: b)
}

extension NetScatter {
  /// Array-slice form of the scatter copy.
  mutating func copy(_ bytes: ArraySlice<UInt8>) {
    bytes.withUnsafeBytes { copy(PacketBytes($0)) }
  }
}

func word(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  return (UInt32(bytes[at]) << 8) | UInt32(bytes[at + 1])
}

func sumBytes(_ bytes: [UInt8], _ start: Int, _ length: Int, _ initial: UInt32) -> UInt32 {
  precondition(start >= 0 && length >= 0 && start + length <= bytes.count)
  return bytes.withPacketBytes { sumBytes($0, start, length, initial) }
}

extension NetAddress {
  /// The address a 4- or 16-byte array spells; nil for any other length.
  public init?(_ bytes: [UInt8]) {
    guard let address = bytes.withPacketBytes({ NetAddress($0) }) else { return nil }
    self = address
  }

  public var bytes: [UInt8] { (0..<count).map { self[$0] } }
}

extension Sha256Digest {
  public var bytes: [UInt8] { (0..<32).map { self[$0] } }
}

public func sha256(_ input: [UInt8]) -> [UInt8] {
  input.withPacketBytes { sha256($0) }.bytes
}

public func hmacSha256(key: [UInt8], message: [UInt8]) -> [UInt8] {
  key.withPacketBytes { key in message.withPacketBytes { hmacSha256(key: key, message: $0) } }.bytes
}

func parseIpv4Packet(_ packet: [UInt8]) -> Ipv4Packet { packet.withPacketBytes { parseIpv4Packet($0) } }

func parseIpv6Chain(_ packet: [UInt8]) -> Ipv6Chain { packet.withPacketBytes { parseIpv6Chain($0) } }

/// Array form of raw/ICMP input parsing. The kernel form reads one
/// `PacketBytes` view; this compatibility surface copies only the two
/// addresses its unconverted callers still spell as arrays.
func ipPayloadView(_ packet: [UInt8]) -> (
  family: IpFamily, header: Int, end: Int, transportProtocol: UInt8,
  source: [UInt8], destination: [UInt8]
)? {
  packet.withPacketBytes { bytes in
    guard let view = rawPacketView(bytes) else { return nil }
    return (
      view.family, view.header, view.end, view.transportProtocol,
      view.source.bytes, view.destination.bytes)
  }
}

public func decodeUdp(_ bytes: [UInt8], checksumValidated: Bool = false) -> UdpDecode {
  bytes.withPacketBytes { decodeUdp($0, checksumValidated: checksumValidated) }
}

extension RssKey {
  public init?(_ bytes: [UInt8]) {
    guard let key = bytes.withPacketBytes({ RssKey($0) }) else { return nil }
    self = key
  }

  public var bytes: [UInt8] { (0..<40).map { self[$0] } }

  /// Nil when an address is malformed or the families differ.
  public func hash(
    source: [UInt8], destination: [UInt8], sourcePort: UInt16, destinationPort: UInt16
  ) -> UInt32? {
    guard let source = NetAddress(source), let destination = NetAddress(destination) else {
      return nil
    }
    return hash(
      source: source, destination: destination, sourcePort: sourcePort,
      destinationPort: destinationPort)
  }

  public func queue(
    of count: Int, source: [UInt8], destination: [UInt8], sourcePort: UInt16,
    destinationPort: UInt16
  ) -> Int? {
    guard let source = NetAddress(source), let destination = NetAddress(destination) else {
      return nil
    }
    return queue(
      of: count, source: source, destination: destination, sourcePort: sourcePort,
      destinationPort: destinationPort)
  }
}

public func nextFlow(_ heads: [FlowHead], _ now: UInt64, _ congested: Bool) -> Int {
  heads.withUnsafeBufferPointer { nextFlow($0, now, congested) }
}

/// A malformed address contributes its bytes as they are: the key degrades
/// fairness between flows, never correctness.
public func flowKey(
  family: IpFamily, source: [UInt8], destination: [UInt8], sourcePort: UInt16,
  destinationPort: UInt16, transportProtocol: UInt8
) -> UInt64 {
  var key = FlowKeyMixer(family: family)
  for b in source { key.absorb(b) }
  for b in destination { key.absorb(b) }
  return key.finish(
    sourcePort: sourcePort, destinationPort: destinationPort, transportProtocol: transportProtocol)
}

public func ipEcn(_ packet: [UInt8]) -> IpEcn? { packet.withPacketBytes { ipEcn($0) } }

func accEcnOptionBytes(order: UInt8, e0b: UInt32, ceb: UInt32, e1b: UInt32) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: accEcnOptionLength)
  bytes.withUnsafeMutableBytes {
    var writer = PacketWriter($0)
    _ = writeAccEcnOption(order: order, e0b: e0b, ceb: ceb, e1b: e1b, to: &writer)
  }
  return bytes
}

func decodeAccEcnOption(kind: UInt8, body: ArraySlice<UInt8>) -> AccEcnOption? {
  body.withUnsafeBytes { decodeAccEcnOption(kind: kind, body: PacketBytes($0)) }
}

extension AccEcnByteReceiver {
  func option(force: Bool) -> [UInt8]? {
    var bytes = [UInt8](repeating: 0, count: accEcnOptionLength)
    let written = bytes.withUnsafeMutableBytes {
      var writer = PacketWriter($0)
      return writeOption(force: force, to: &writer)
    }
    return written ? bytes : nil
  }
}

/// A deadline registry that owns and grows its storage, for the pump while
/// it still allocates. Every operation is `TimerHeap`'s.
public struct TimerQueue: Sendable {
  private var words: [UInt64]

  public init() {
    words = [UInt64](repeating: 0, count: TimerHeap.storageWords(capacity: 16)!)
    words.withUnsafeMutableBufferPointer { _ = TimerHeap(formatting: $0, capacity: 16)! }
  }

  private mutating func withHeap<R>(_ body: (TimerHeap) -> R) -> R {
    words.withUnsafeMutableBufferPointer { body(TimerHeap(attaching: $0)!) }
  }

  public var count: Int { Int(words[0]) }

  public mutating func arm(_ id: UInt64, at deadline: UInt64) {
    if withHeap({ $0.arm(id, at: deadline) }) { return }
    let capacity = Int(words[2]) * 2
    var larger = [UInt64](repeating: 0, count: TimerHeap.storageWords(capacity: capacity)!)
    larger.withUnsafeMutableBufferPointer { storage in
      let heap = TimerHeap(formatting: storage, capacity: capacity)!
      let moved = withHeap { $0.move(into: heap) }
      let armed = heap.arm(id, at: deadline)
      precondition(moved && armed, "a doubled registry holds every arming plus one")
    }
    words = larger
  }

  public mutating func disarm(_ id: UInt64) { withHeap { $0.disarm(id) } }

  public mutating func nextDeadline() -> UInt64? { withHeap { $0.nextDeadline() } }

  /// Every id due at `now`, in deadline order, disarmed as returned.
  public mutating func expire(now: UInt64) -> [UInt64] {
    withHeap { heap in
      var out: [UInt64] = []
      while let id = heap.popDue(now: now) { out.append(id) }
      return out
    }
  }
}

public struct TcpOptions {
  public internal(set) var mss: UInt16?, scale: UInt8?, sackPermitted = false,
    sacks: [SackBlock] = []
  public internal(set) var timestamp: UInt32?, timestampEcho: UInt32?
  /// RFC 7413 Fast Open option (kind 34). A request is the empty-cookie
  /// form; a nonempty cookie is 4...16 bytes. Invalid lengths and non-SYN
  /// occurrences are ignored as the RFC requires.
  public internal(set) var fastOpenCookieRequest = false
  public internal(set) var fastOpenCookie: [UInt8]?
  /// Multipath options (kind 30) as (subtype, body) pairs in wire order.
  /// Bodies start at the subtype octet itself — exactly what the per-subtype
  /// decoders (MpCapable.decode, MpJoin.decode, DssOption.decode) consume.
  public internal(set) var multipath: [(subtype: UInt8, body: ArraySlice<UInt8>)] = []
  /// RFC 9768 Accurate ECN byte-counter option (kinds 172/174), first
  /// occurrence only: later repetitions carry nothing the first does not.
  public internal(set) var accEcn: AccEcnOption?
}
public struct TcpSegment {
  public let family: IpFamily, source: [UInt8], destination: [UInt8], sourcePort: UInt16,
    destinationPort: UInt16
  public let sequence: UInt32, ack: UInt32, flags: UInt8, window: UInt16, options: TcpOptions
  public let payload: ArraySlice<UInt8>
  /// IP-ECN field of the enclosing packet and the AE flag (TCP header byte
  /// 12, low bit — RFC 9768). flags already carries CWR/ECE in 0x80/0x40.
  public let ecn: IpEcn
  public let ae: Bool
  /// How many wire segments this one stands for: more than one only for a
  /// receive-coalesced train (§21.4), which is acknowledged as the run of
  /// segments the peer sent.
  public var coalescedSegments: Int = 1
  /// The parsed segment and the packet it came from, for the view form.
  let wire: TcpWireSegment, packet: [UInt8]

  /// Run `body` over the view form of this segment.
  func withArrival<R>(_ body: (TcpArrival) -> R) -> R {
    packet.withPacketBytes {
      // Invariant: `wire` was parsed from `packet`, so its ranges lie inside.
      body(TcpArrival(wire, of: $0, coalescedSegments: coalescedSegments)!)
    }
  }
}

extension TcpSegment {
  /// The array form of a parsed segment: addresses, cookie and payload
  /// copied or sliced out of `b`, the packet `wire` was parsed from.
  init(_ wire: TcpWireSegment, of b: [UInt8]) {
    var options = TcpOptions()
    options.mss = wire.options.mss
    options.scale = wire.options.scale
    options.sackPermitted = wire.options.sackPermitted
    options.sacks = (0..<wire.options.sackCount).map { wire.options.sack($0) }
    options.timestamp = wire.options.timestamp
    options.timestampEcho = wire.options.timestampEcho
    options.fastOpenCookieRequest = wire.options.fastOpenCookieRequest
    options.fastOpenCookie = wire.options.fastOpenCookie.map {
      Array(b[$0.offset..<$0.offset + $0.count])
    }
    options.multipath = (0..<wire.options.multipathCount).map {
      let option = wire.options.multipathOption($0)
      return (option.subtype, b[option.body.offset..<option.body.offset + option.body.count])
    }
    options.accEcn = wire.options.accEcn
    self.init(
      family: wire.family, source: wire.source.bytes, destination: wire.destination.bytes,
      sourcePort: wire.sourcePort, destinationPort: wire.destinationPort,
      sequence: wire.sequence, ack: wire.ack, flags: wire.flags, window: wire.window,
      options: options, payload: b[wire.payload.offset..<wire.payload.offset + wire.payload.count],
      ecn: wire.ecn, ae: wire.ae, wire: wire, packet: b)
  }
}

extension TcpPath {
  /// The path between two addresses spelled as 4- or 16-byte arrays.
  public init?(
    local: [UInt8], remote: [UInt8], localPort: UInt16, remotePort: UInt16, mtu: Int,
    hops: UInt8 = 64, dscp: UInt8 = 0
  ) {
    guard let local = NetAddress(local), let remote = NetAddress(remote) else { return nil }
    self.init(
      local: local, remote: remote, localPort: localPort, remotePort: remotePort, mtu: mtu,
      hops: hops, dscp: dscp)
  }

  public var local: [UInt8] { localAddress.bytes }
  public var remote: [UInt8] { remoteAddress.bytes }

  func matches(_ p: TcpSegment) -> Bool {
    p.sourcePort == remotePort && p.destinationPort == localPort
      && NetAddress(p.source) == remoteAddress && NetAddress(p.destination) == localAddress
  }

  /// `writeSegment` into a new array. The caller has already bounded data
  /// and options to the path MTU.
  func encode(
    _ seq: UInt32, _ ack: UInt32, _ flags: UInt8, _ win: UInt32, _ options: [UInt8], _ data: [UInt8],
    ae: Bool = false, mark: IpEcn? = nil, segmentedChecksumSeed: Bool = false,
    referencedBytes: Int = 0
  ) -> [UInt8] {
    var b = [UInt8](repeating: 0, count: headerLength(optionBytes: options.count) + data.count)
    let written = b.withUnsafeMutableBytes { raw in
      var writer = PacketWriter(raw)
      return options.withPacketBytes { options in
        data.withPacketBytes { data in
          writeSegment(
            sequence: seq, acknowledgment: ack, flags: flags, window: win, options: options,
            data: data, ae: ae, mark: mark, segmentedChecksumSeed: segmentedChecksumSeed,
            referencedBytes: referencedBytes, to: &writer)
        }
      }
    }
    precondition(written, "segment exceeds what its path can carry")
    return b
  }
}

func tcpTimestamp(_ stamp: UInt32?, echo: UInt32) -> [UInt8] {
  guard let stamp else { return [] }
  var option = [UInt8](repeating: 0, count: tcpTimestampOptionLength)
  option.withUnsafeMutableBytes {
    var writer = PacketWriter($0)
    _ = writeTcpTimestamp(stamp, echo: echo, to: &writer)
  }
  return option
}

func tcpSynOptions(_ path: TcpPath, sack: Bool, shift: UInt8?, timestamp: UInt32?, echo: UInt32)
  -> [UInt8]
{
  var options = [UInt8](repeating: 0, count: 21)
  let count = options.withUnsafeMutableBytes { raw -> Int in
    var writer = PacketWriter(raw)
    _ = writeTcpSynOptions(path, sack: sack, shift: shift, timestamp: timestamp, echo: echo, to: &writer)
    return writer.count
  }
  options.removeLast(options.count - count)
  return options
}

public func tcpSegment(_ b: [UInt8], checksumValidated: Bool = false) -> TcpSegment? {
  b.withPacketBytes { parseTcpSegment($0, checksumValidated: checksumValidated) }.map {
    TcpSegment($0, of: b)
  }
}

public func tcpResetPacket(_ segment: TcpSegment, hops: UInt8, checksumOffload: Bool = false)
  -> [UInt8]?
{
  guard let source = NetAddress(segment.source), let destination = NetAddress(segment.destination),
    source.family == segment.family, destination.family == segment.family
  else { return nil }
  let cause = TcpResetCause(
    source: source, destination: destination, sourcePort: segment.sourcePort,
    destinationPort: segment.destinationPort, sequence: segment.sequence, ack: segment.ack,
    flags: segment.flags, payloadCount: segment.payload.count)
  var b = [UInt8](repeating: 0, count: tcpResetLength(segment.family))
  let written = b.withUnsafeMutableBytes {
    var writer = PacketWriter($0)
    return writeTcpReset(cause, hops: hops, checksumOffload: checksumOffload, to: &writer)
  }
  return written ? b : nil
}

func tcpTrainPacket(_ frame: [UInt8], segmentSize: Int) -> [UInt8]? {
  var packet = frame
  let restated = packet.withUnsafeMutableBytes { restateTcpTrain($0, segmentSize: segmentSize) }
  return restated ? packet : nil
}

public func tcpFastOpenOption(cookie: [UInt8]?) -> [UInt8]? {
  var option = [UInt8](repeating: 0, count: 2 + (cookie?.count ?? 0))
  let written = option.withUnsafeMutableBytes { raw in
    var writer = PacketWriter(raw)
    guard let cookie else { return writeTcpFastOpenOption(cookie: nil, to: &writer) }
    return cookie.withPacketBytes { writeTcpFastOpenOption(cookie: $0, to: &writer) }
  }
  return written ? option : nil
}

/// The cookie authority of a listener while keys are held in arrays behind
/// a closure. The key closure is consulted on every operation so
/// composition can rotate secrets in place. `previous` is the immediately
/// preceding key during a rotation overlap; older cookies may fail before
/// their expiry when rotation advances again, which is permitted because
/// expiry is an upper bound.
public struct TcpFastOpenCookieAuthority {
  public typealias Keys = (current: [UInt8], previous: [UInt8]?)
  public let lifetime: UInt64
  private let keys: () -> Keys

  public init?(lifetime: UInt64, keys: @escaping () -> Keys) {
    guard lifetime > 0 else { return nil }
    self.lifetime = lifetime
    self.keys = keys
  }

  /// Issue a fresh sixteen-byte cookie for one exact client IP byte string.
  /// nil means the address shape is impossible, the lifetime would overflow
  /// the monotonic clock, or composition supplied an empty current key.
  public func issue(client: [UInt8], at now: UInt64) -> [UInt8]? {
    guard let client = NetAddress(client) else { return nil }
    let cookie = keys().current.withPacketBytes {
      TcpFastOpenCookie.issue(client: client, at: now, lifetime: lifetime, key: $0)
    }
    guard let cookie else { return nil }
    var bytes = [UInt8](repeating: 0, count: TcpFastOpenCookie.byteCount)
    bytes.withUnsafeMutableBytes {
      var writer = PacketWriter($0)
      _ = cookie.write(to: &writer)
    }
    return bytes
  }

  public func valid(_ cookie: [UInt8], client: [UInt8], at now: UInt64) -> Bool {
    guard let client = NetAddress(client) else { return false }
    return cookie.withPacketBytes { valid($0, client: client, at: now) }
  }

  /// A cookie to grant `client`, held inline; nil as for the array form.
  func issue(client: NetAddress, at now: UInt64) -> TcpOptionBytes? {
    let cookie = keys().current.withPacketBytes {
      TcpFastOpenCookie.issue(client: client, at: now, lifetime: lifetime, key: $0)
    }
    guard let cookie else { return nil }
    var space = TcpOptionSpace()
    return space.compose { cookie.write(to: &$0) ? $0.count : 0 } then: {
      $0.count == 0 ? nil : TcpOptionBytes($0)
    }
  }

  /// Whether `cookie`, read where it lies, is one this authority granted
  /// `client` and has not expired.
  func valid(_ cookie: PacketBytes, client: NetAddress, at now: UInt64) -> Bool {
    guard let cookie = TcpFastOpenCookie(cookie) else { return false }
    let all = keys()
    return all.current.withPacketBytes { current in
      guard let previous = all.previous else {
        return cookie.valid(client: client, at: now, current: current, previous: nil)
      }
      return previous.withPacketBytes {
        cookie.valid(client: client, at: now, current: current, previous: $0)
      }
    }
  }


  /// The listener kernel-profile authority surface over this hosted
  /// authority's array-held rotating keys.
  var listenerAuthority: TcpFastOpenAuthority {
    TcpFastOpenAuthority(
      issue: { client, now in self.issue(client: client, at: now) },
      valid: { cookie, client, now in self.valid(cookie, client: client, at: now) })
  }
}

extension ArraySlice where Element == UInt8 {
  /// Run `body` over a checked view of the slice's bytes.
  func withPacketBytes<R>(_ body: (PacketBytes) -> R) -> R {
    withUnsafeBytes { body(PacketBytes($0)) }
  }
}

/// The bytes `write` puts into `room` bytes of fresh storage; nil when it
/// writes nothing.
private func packetArray(room: Int, _ write: (inout PacketWriter) -> Bool) -> [UInt8]? {
  var bytes = [UInt8](repeating: 0, count: room)
  let written: Int? = bytes.withUnsafeMutableBytes {
    var writer = PacketWriter($0)
    return write(&writer) ? writer.count : nil
  }
  guard let written else { return nil }
  bytes.removeSubrange(written...)
  return bytes
}

func putWord(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
  bytes[offset] = UInt8((value >> 8) & 255)
  bytes[offset + 1] = UInt8(value & 255)
}

public struct UdpRoute: Equatable {
  public let family: IpFamily
  public let source: [UInt8]
  public let destination: [UInt8]
  public let sourcePort: UInt16
  public let destinationPort: UInt16
  public let hops: UInt8
  public let mtu: UInt32
  /// DSCP/Traffic-Class marking for the emitted header (§15.2
  /// TypeOfService). Zero default preserves pre-option wire behaviour.
  public let dscp: UInt8

  public init(
    family: IpFamily, source: [UInt8], destination: [UInt8], sourcePort: UInt16,
    destinationPort: UInt16, hops: UInt8, mtu: UInt32, dscp: UInt8 = 0
  ) {
    self.family = family
    self.source = source
    self.destination = destination
    self.sourcePort = sourcePort
    self.destinationPort = destinationPort
    self.hops = hops
    self.mtu = mtu
    self.dscp = dscp
  }
}

/// The path two address arrays of `family` spell; nil when either is not
/// an address of that family.
private func ipPath(
  _ family: IpFamily, _ source: [UInt8], _ destination: [UInt8], hops: UInt8, mtu: UInt32,
  dscp: UInt8
) -> IpPath? {
  guard let source = NetAddress(source), let destination = NetAddress(destination),
    source.family == family, destination.family == family
  else { return nil }
  return IpPath(source: source, destination: destination, hops: hops, mtu: mtu, dscp: dscp)
}

public enum OutputResult: Equatable {
  case invalid
  case tooLarge
  case packet([UInt8])
}

enum UdpHeaderOutput: Equatable {
  case invalid
  case tooLarge
  case header([UInt8])
}

/// The array a packet write fills, sized exactly by the caller.
private func outputResult(room: Int, _ write: (inout PacketWriter) -> PacketWrite) -> OutputResult {
  var outcome = PacketWrite.invalid
  let bytes = packetArray(room: room) {
    outcome = write(&$0)
    return outcome == .written
  }
  if let bytes { return .packet(bytes) }
  return outcome == .tooLarge ? .tooLarge : .invalid
}

func udpOutputHeader(
  _ route: UdpRoute, payloadBytes: Int, payloadChecksum: UInt32?, checksumOffload: Bool
) -> UdpHeaderOutput {
  guard
    let path = ipPath(
      route.family, route.source, route.destination, hops: route.hops, mtu: route.mtu,
      dscp: route.dscp)
  else { return .invalid }
  let result = outputResult(room: ipHeaderLength(route.family) + 8) {
    writeUdpHeader(
      path, sourcePort: route.sourcePort, destinationPort: route.destinationPort,
      payloadBytes: payloadBytes, payloadChecksum: payloadChecksum,
      checksumOffload: checksumOffload, to: &$0)
  }
  switch result {
  case .invalid: return .invalid
  case .tooLarge: return .tooLarge
  case .packet(let header): return .header(header)
  }
}

public func udpOutput(_ route: UdpRoute, _ payload: [UInt8], checksumOffload: Bool = false) -> OutputResult {
  guard
    let path = ipPath(
      route.family, route.source, route.destination, hops: route.hops, mtu: route.mtu,
      dscp: route.dscp)
  else { return .invalid }
  return outputResult(room: ipHeaderLength(route.family) + 8 + payload.count) { writer in
    payload.withPacketBytes {
      writeUdpPacket(
        path, sourcePort: route.sourcePort, destinationPort: route.destinationPort, payload: $0,
        checksumOffload: checksumOffload, to: &writer)
    }
  }
}

public struct RawRoute {
  public let family: IpFamily
  public let source: [UInt8]
  public let destination: [UInt8]
  public let transportProtocol: UInt8
  public let hops: UInt8
  public let mtu: UInt32
  public let dscp: UInt8

  public init(
    family: IpFamily, source: [UInt8], destination: [UInt8], transportProtocol: UInt8,
    hops: UInt8, mtu: UInt32, dscp: UInt8 = 0
  ) {
    self.family = family
    self.source = source
    self.destination = destination
    self.transportProtocol = transportProtocol
    self.hops = hops
    self.mtu = mtu
    self.dscp = dscp
  }

  fileprivate var path: IpPath? {
    ipPath(family, source, destination, hops: hops, mtu: mtu, dscp: dscp)
  }
}

func rawOutput(_ route: RawRoute, _ payload: [UInt8]) -> OutputResult {
  guard let path = route.path else { return .invalid }
  return outputResult(room: ipHeaderLength(route.family) + payload.count) { writer in
    payload.withPacketBytes {
      writeRawPacket(path, transportProtocol: route.transportProtocol, payload: $0, to: &writer)
    }
  }
}

/// The addresses an ICMP message's checksum is taken with: the given
/// IPv6 pair, or for ICMPv4, whose checksum covers no address, any IPv4
/// pair.
private func icmpAddresses(v6: Bool, _ source: [UInt8], _ destination: [UInt8])
  -> (source: NetAddress, destination: NetAddress)?
{
  guard v6 else { return (.unspecified(.v4), .unspecified(.v4)) }
  guard let source = NetAddress(source), let destination = NetAddress(destination),
    source.isV6, destination.isV6
  else { return nil }
  return (source, destination)
}

func icmpChecksumValid(_ message: ArraySlice<UInt8>, v6: Bool, source: [UInt8], destination: [UInt8]) -> Bool {
  guard let addresses = icmpAddresses(v6: v6, source, destination) else { return false }
  return message.withPacketBytes {
    icmpChecksumValid($0, source: addresses.source, destination: addresses.destination)
  }
}

func icmpOutput(_ route: RawRoute, _ message: [UInt8]) -> OutputResult {
  guard message.count >= 4, let path = route.path else { return .invalid }
  return outputResult(room: ipHeaderLength(route.family) + message.count) { writer in
    message.withPacketBytes { writeIcmpPacket(path, message: $0, to: &writer) }
  }
}

public struct IcmpError: Equatable {
  public let family: IpFamily
  public let kind: IcmpErrorKind
  public let originalFamily: IpFamily
  public let originalProtocol: UInt8
  public let originalSource: [UInt8], originalDestination: [UInt8]
  public let sourcePort: UInt16?, destinationPort: UInt16?
  public let tcpSequence: UInt32?

  public init(
    family: IpFamily, kind: IcmpErrorKind, originalFamily: IpFamily, originalProtocol: UInt8,
    originalSource: [UInt8], originalDestination: [UInt8],
    sourcePort: UInt16?, destinationPort: UInt16?, tcpSequence: UInt32? = nil
  ) {
    self.family = family
    self.kind = kind
    self.originalFamily = originalFamily
    self.originalProtocol = originalProtocol
    self.originalSource = originalSource
    self.originalDestination = originalDestination
    self.sourcePort = sourcePort
    self.destinationPort = destinationPort
    self.tcpSequence = tcpSequence
  }
}

public func icmpError(
  _ b: [UInt8], v6: Bool, v6Source: [UInt8] = [], v6Destination: [UInt8] = []
) -> (error: IcmpError, embedded: Int)? {
  guard let addresses = icmpAddresses(v6: v6, v6Source, v6Destination),
    let error = b.withPacketBytes({
      parseIcmpError($0, source: addresses.source, destination: addresses.destination)
    })
  else { return nil }
  return (
    IcmpError(
      family: error.family, kind: error.kind, originalFamily: error.family,
      originalProtocol: error.originalProtocol, originalSource: error.originalSource.bytes,
      originalDestination: error.originalDestination.bytes, sourcePort: error.sourcePort,
      destinationPort: error.destinationPort, tcpSequence: error.tcpSequence),
    error.embedded
  )
}

public func icmpEcho(
  _ b: [UInt8], v6: Bool, v6Source: [UInt8] = [], v6Destination: [UInt8] = []
) -> (request: Bool, identifier: UInt16, sequence: UInt16, body: ArraySlice<UInt8>)? {
  guard let addresses = icmpAddresses(v6: v6, v6Source, v6Destination),
    let echo = b.withPacketBytes({
      parseIcmpEcho($0, source: addresses.source, destination: addresses.destination)
    })
  else { return nil }
  return (echo.request, echo.identifier, echo.sequence, b[echo.body.offset...])
}

/// Encode an echo message into `out` at `at`, returning the length
/// written. `out` must have room for it and, for ICMPv6, the addresses
/// must be IPv6 addresses.
public func icmpEchoEncode(
  _ out: inout [UInt8], at: Int, v6: Bool, request: Bool, identifier: UInt16,
  sequence: UInt16, body: ArraySlice<UInt8>, v6Source: [UInt8] = [], v6Destination: [UInt8] = []
) -> Int {
  guard let addresses = icmpAddresses(v6: v6, v6Source, v6Destination) else {
    preconditionFailure("ICMPv6 echo needs its IPv6 addresses")
  }
  let written = out.withUnsafeMutableBytes { raw in
    var writer = PacketWriter(UnsafeMutableRawBufferPointer(rebasing: raw[at...]))
    return body.withPacketBytes {
      writeIcmpEcho(
        request: request, identifier: identifier, sequence: sequence, body: $0,
        source: addresses.source, destination: addresses.destination, to: &writer)
    }
  }
  precondition(written, "no room for the echo message")
  return 8 + body.count
}

/// Encode an ICMP error into `out` at `at`, returning the length written,
/// or nil for a kind the family cannot state. `out` must have room for it.
public func icmpErrorEncode(
  _ out: inout [UInt8], at: Int, v6: Bool, kind: IcmpErrorKind, original: ArraySlice<UInt8>,
  v6Source: [UInt8] = [], v6Destination: [UInt8] = []
) -> Int? {
  precondition(out.count - at >= 8 + original.count, "no room for the error message")
  guard let addresses = icmpAddresses(v6: v6, v6Source, v6Destination) else {
    preconditionFailure("ICMPv6 error needs its IPv6 addresses")
  }
  let written = out.withUnsafeMutableBytes { raw in
    var writer = PacketWriter(UnsafeMutableRawBufferPointer(rebasing: raw[at...]))
    return original.withPacketBytes {
      writeIcmpError(
        kind: kind, original: $0, source: addresses.source, destination: addresses.destination,
        to: &writer)
    }
  }
  return written ? 8 + original.count : nil
}

public func icmpErrorPacket(
  offending: [UInt8], kind: IcmpErrorKind, hops: UInt8, source: [UInt8]? = nil
) -> [UInt8]? {
  var substitute: NetAddress?
  if let source, offending.first.map({ $0 >> 4 == 6 }) == true {
    guard let address = NetAddress(source), address.isV6 else { return nil }
    substitute = address
  }
  return packetArray(room: 1280) { writer in
    offending.withPacketBytes {
      writeIcmpErrorPacket(offending: $0, kind: kind, hops: hops, source: substitute, to: &writer)
    }
  }
}

public func icmp6ParameterProblemPacket(
  offending: [UInt8], code: UInt8, pointer: UInt32, hops: UInt8, source: [UInt8]? = nil
) -> [UInt8]? {
  var substitute: NetAddress?
  if let source {
    guard let address = NetAddress(source), address.isV6 else { return nil }
    substitute = address
  }
  return packetArray(room: 1280) { writer in
    offending.withPacketBytes {
      writeIcmp6ParameterProblem(
        offending: $0, code: code, pointer: pointer, hops: hops, source: substitute, to: &writer)
    }
  }
}

func tcpSegmentationWireBytes(
  _ packet: [UInt8], segmentSize: Int, referencedBytes: Int = 0
) -> Int? {
  packet.withPacketBytes {
    tcpSegmentationWireBytes($0, segmentSize: segmentSize, referencedBytes: referencedBytes)
  }
}

func tcpSoftwareSegments(_ packet: [UInt8], segmentSize: Int) -> [[UInt8]]? {
  packet.withPacketBytes { view -> [[UInt8]]? in
    guard let count = tcpSoftwareSegmentCount(view, segmentSize: segmentSize) else { return nil }
    var out: [[UInt8]] = []
    out.reserveCapacity(count)
    for index in 0..<count {
      let segment = packetArray(room: min(packet.count, 120 + segmentSize)) {
        writeTcpSoftwareSegment(view, segmentSize: segmentSize, index: index, to: &$0)
      }
      guard let segment else { return nil }
      out.append(segment)
    }
    return out
  }
}

public enum SegmentationResult: Equatable {
  case invalid
  case packets([[UInt8]])
}

public func udpSegmentedOutput(
  _ route: UdpRoute, _ payload: [UInt8], segmentSize: Int
) -> SegmentationResult {
  guard
    let path = ipPath(
      route.family, route.source, route.destination, hops: route.hops, mtu: route.mtu,
      dscp: route.dscp),
    let count = udpSegmentCount(path, payloadBytes: payload.count, segmentSize: segmentSize)
  else { return .invalid }
  var packets: [[UInt8]] = []
  packets.reserveCapacity(count)
  for index in 0..<count {
    let packet = packetArray(room: ipHeaderLength(route.family) + 8 + segmentSize) { writer in
      payload.withPacketBytes {
        writeUdpSegment(
          path, sourcePort: route.sourcePort, destinationPort: route.destinationPort,
          payload: $0, segmentSize: segmentSize, index: index, to: &writer) == .written
      }
    }
    guard let packet else { return .invalid }
    packets.append(packet)
  }
  return .packets(packets)
}

/// The accept queue of a worker while it still allocates: it owns its
/// storage. Tests may let it grow; the worker sizes it once at connection-table
/// capacity because every waiting promotion occupies one of those slots. Every
/// operation is `AcceptList`'s.
struct AcceptQueue {
  private var words: [UInt64]
  private let grows: Bool

  init(capacity: Int = 16, grows: Bool = true) {
    guard let needed = AcceptList.storageWords(capacity: capacity)
    else { preconditionFailure("accept queue capacity out of range") }
    self.grows = grows
    words = [UInt64](repeating: 0, count: needed)
    words.withUnsafeMutableBufferPointer { _ = AcceptList(formatting: $0, capacity: capacity)! }
  }

  private mutating func withList<R>(_ body: (AcceptList) -> R) -> R {
    words.withUnsafeMutableBufferPointer { body(AcceptList(attaching: $0)!) }
  }

  /// For the operations that only read: the list is not written through
  /// this view.
  private func reading<R>(_ body: (AcceptList) -> R) -> R {
    words.withUnsafeBufferPointer {
      body(AcceptList(attaching: UnsafeMutableBufferPointer(mutating: $0))!)
    }
  }

  var count: Int { Int(words[0]) }

  func count(listener: UInt64) -> Int { reading { $0.count(listener: listener) } }

  func listener(of connection: UInt64) -> UInt64? { reading { $0.listener(of: connection) } }

  /// Every waiting stream, oldest first. Diagnostic: linear in the queue.
  var ordered: [(connection: UInt64, listener: UInt64)] {
    reading { list in
      var result: [(connection: UInt64, listener: UInt64)] = []
      result.reserveCapacity(list.count)
      var cursor = list.oldest
      while let stream = cursor {
        result.append(stream)
        cursor = list.next(after: stream.connection)
      }
      return result
    }
  }

  @discardableResult
  mutating func append(connection: UInt64, listener: UInt64) -> Bool {
    if withList({ $0.append(connection: connection, listener: listener) }) { return true }
    guard grows else { return false }
    let capacity = withList { $0.capacity } * 2
    var larger = [UInt64](repeating: 0, count: AcceptList.storageWords(capacity: capacity)!)
    larger.withUnsafeMutableBufferPointer { storage in
      let list = AcceptList(formatting: storage, capacity: capacity)!
      let moved = withList { $0.move(into: list) }
      let appended = list.append(connection: connection, listener: listener)
      precondition(moved && appended, "a doubled accept list holds every stream plus one")
    }
    words = larger
    return true
  }

  mutating func take(listener: UInt64) -> UInt64? { withList { $0.take(listener: listener) } }

  mutating func take() -> (connection: UInt64, listener: UInt64)? { withList { $0.take() } }

  @discardableResult
  mutating func remove(connection: UInt64) -> Bool {
    withList { $0.remove(connection: connection) }
  }

  /// Every stream of one listener, oldest first, removed from the queue.
  mutating func takeAll(listener: UInt64) -> [UInt64] {
    withList { list in
      var connections: [UInt64] = []
      while let connection = list.take(listener: listener) { connections.append(connection) }
      return connections
    }
  }
}

public func liaAlphaScaled(
  contributions: [(cwnd: UInt64, rtt: UInt64)], scale: UInt64
) -> UInt64 {
  liaAlphaScaled(count: contributions.count, scale: scale) { contributions[$0] }
}

/// Coupled congestion state of a session while it still allocates: it
/// owns and grows the path storage. Every operation is `LiaCoupling`'s.
public struct LiaControl {
  public static let alphaScale = LiaCoupling.alphaScale
  private var coupling: LiaCoupling
  private var paths = [LiaPath](repeating: LiaPath(), count: 4)

  public init(initialCwndSegments: UInt64 = 2) {
    coupling = LiaCoupling(initialCwndSegments: initialCwndSegments)
  }

  public var scaledAlpha: UInt64 { coupling.scaledAlpha }
  public var subflowCount: Int { coupling.subflowCount }

  public mutating func addSubflow(_ id: UInt64, mss: UInt64) {
    if paths.withUnsafeMutableBufferPointer({ coupling.addSubflow(id, mss: mss, in: $0) }) {
      return
    }
    paths.append(contentsOf: [LiaPath](repeating: LiaPath(), count: paths.count))
    let added = paths.withUnsafeMutableBufferPointer { coupling.addSubflow(id, mss: mss, in: $0) }
    precondition(added, "doubled path storage holds every subflow plus one")
  }
  public mutating func removeSubflow(_ id: UInt64) {
    paths.withUnsafeMutableBufferPointer { coupling.removeSubflow(id, in: $0) }
  }
  public func cwnd(_ id: UInt64) -> UInt64? {
    // Read only: the paths are not written through this view.
    paths.withUnsafeBufferPointer {
      coupling.cwnd(id, in: UnsafeMutableBufferPointer(mutating: $0))
    }
  }
  public mutating func updateRtt(_ id: UInt64, nanoseconds: UInt64) {
    paths.withUnsafeMutableBufferPointer {
      coupling.updateRtt(id, nanoseconds: nanoseconds, in: $0)
    }
  }
  public mutating func updateFlightSize(_ id: UInt64, bytes: UInt64?) {
    paths.withUnsafeMutableBufferPointer { coupling.updateFlightSize(id, bytes: bytes, in: $0) }
  }
  public mutating func recomputeAlpha() {
    paths.withUnsafeMutableBufferPointer { coupling.recomputeAlpha(in: $0) }
  }
  @discardableResult
  public mutating func acknowledge(_ id: UInt64, bytesAcked: UInt64) -> Bool {
    paths.withUnsafeMutableBufferPointer {
      coupling.acknowledge(id, bytesAcked: bytesAcked, in: $0)
    }
  }
  public mutating func congestion(_ id: UInt64) {
    paths.withUnsafeMutableBufferPointer { coupling.congestion(id, in: $0) }
  }
  public mutating func recoveryEnd(_ id: UInt64) {
    paths.withUnsafeMutableBufferPointer { coupling.recoveryEnd(id, in: $0) }
  }
  public mutating func timeout(_ id: UInt64) {
    paths.withUnsafeMutableBufferPointer { coupling.timeout(id, in: $0) }
  }
}

extension TcpReceiveAck {
  public var sacks: [SackBlock] { (0..<sackCount).map { sack($0) } }

  /// SACK option only; caller reserves room for other options and pads the final header.
  public func sackOption(available: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 34)
    let n = out.withUnsafeMutableBytes { raw -> Int in
      var writer = PacketWriter(raw)
      return writeSackOption(to: &writer, available: available)
    }
    out.removeLast(out.count - n)
    return out
  }
}

/// Receive half of a stream while its connection still allocates: it owns
/// the ring and the run words. Every operation is `TcpReassembly`'s; the
/// pieces a reader is shown are slices of the ring itself.
public struct TcpReceiveWindow: ~Copyable {
  private var core: TcpReassembly
  private var bytes: [UInt8]
  private var runs: [UInt64]

  public init?(
    next: UInt32, capacity: Int, maxGaps: Int = 16, sackNegotiated: Bool,
    swsMss: Int? = nil
  ) {
    guard
      let core = TcpReassembly(
        next: next, capacity: capacity, maxGaps: maxGaps, sackNegotiated: sackNegotiated,
        swsMss: swsMss)
    else { return nil }
    self.core = core
    bytes = [UInt8](repeating: 0, count: capacity)
    runs = [UInt64](repeating: 0, count: maxGaps)
  }

  public var acknowledgement: TcpReceiveAck {
    runs.withUnsafeBufferPointer { core.acknowledgement(runs: $0) }
  }
  public var readable: Int { core.readable }
  var firstSequence: UInt32 { core.firstSequence }
  var capacity: Int { core.capacity }
  var finished: Bool { core.finished }
  public var atEnd: Bool { core.atEnd }

  func peek(upTo: Int, copy: (ArraySlice<UInt8>) -> Void) -> Int {
    bytes.withUnsafeBytes { ring in
      core.peek(upTo: upTo, ring: ring) { piece in
        let at = ring.baseAddress!.distance(to: piece.base.baseAddress!)
        copy(bytes[at..<at + piece.count])
      }
    }
  }

  /// The pieces of `peek(upTo:)` at once: the second is empty unless the
  /// bytes cross the ring's end.
  func withReadable<R>(upTo: Int, _ body: (PacketBytes, PacketBytes) -> R) -> R {
    bytes.withUnsafeBytes { core.withReadable(upTo: upTo, ring: $0, body) }
  }

  @_disfavoredOverload func peek(upTo: Int, view: (PacketBytes) -> Void) -> Int {
    bytes.withUnsafeBytes { core.peek(upTo: upTo, ring: $0, copy: view) }
  }

  mutating func acceptInitialContiguous(_ initial: PacketBytes) {
    bytes.withUnsafeMutableBytes { core.acceptInitialContiguous(initial, ring: $0) }
  }

  mutating func acceptInitialContiguous(_ initial: [UInt8]) {
    initial.withPacketBytes { initial in
      bytes.withUnsafeMutableBytes { core.acceptInitialContiguous(initial, ring: $0) }
    }
  }

  /// False means control/policy processing owns this packet. An admitted
  /// duplicate or out-of-window packet changes no bytes; send the current ACK.
  @discardableResult public mutating func receive(_ packet: TcpSegment, admit: (TcpSegment) -> Bool)
    -> Bool
  {
    guard TcpReassembly.takes(flags: packet.flags), admit(packet) else { return false }
    return packet.payload.withUnsafeBytes { payload in
      bytes.withUnsafeMutableBytes { ring in
        runs.withUnsafeMutableBufferPointer {
          core.receive(
            sequence: packet.sequence, flags: packet.flags, payload: PacketBytes(payload),
            ring: ring, runs: $0)
        }
      }
    }
  }

  /// Take one segment's payload; false, changing nothing, for flags
  /// `TcpReassembly.takes(flags:)` refuses.
  @discardableResult mutating func receive(sequence: UInt32, flags: UInt8, payload: PacketBytes)
    -> Bool
  {
    bytes.withUnsafeMutableBytes { ring in
      runs.withUnsafeMutableBufferPointer {
        core.receive(sequence: sequence, flags: flags, payload: payload, ring: ring, runs: $0)
      }
    }
  }

  @_disfavoredOverload mutating func read(upTo: Int, view: (PacketBytes) -> Bool) -> Int {
    var core = self.core
    let done = bytes.withUnsafeBytes { ring in
      runs.withUnsafeMutableBufferPointer {
        core.read(upTo: upTo, ring: ring, runs: $0, copy: view)
      }
    }
    self.core = core
    return done
  }

  /// Advances the advertised right edge only by bytes actually accepted.
  /// Provide a pinned destination; if the second span fails, the first
  /// accepted span remains consumed and must not be copied a second time.
  public mutating func read(upTo: Int, copy: (ArraySlice<UInt8>) -> Bool) -> Int {
    var core = self.core
    let done = bytes.withUnsafeBytes { ring in
      runs.withUnsafeMutableBufferPointer { runs in
        core.read(upTo: upTo, ring: ring, runs: runs) { piece in
          let at = ring.baseAddress!.distance(to: piece.base.baseAddress!)
          return copy(bytes[at..<at + piece.count])
        }
      }
    }
    self.core = core
    return done
  }
}

/// `IpFragmentVerdict` with the completed datagram as an array.
public enum IpReassemblyResult: Equatable {
  /// Input is a well-formed datagram that was never fragmented.
  case notFragment
  /// Input was a valid fragment; no complete datagram is available yet.
  case fragment
  /// Input completed or atomically contained a reassembled datagram.
  case complete([UInt8])
  /// Input violates the IP encoding or overlaps differently.
  case invalid
  /// Input uses a version or pre-fragment extension outside this profile.
  case unsupported
  /// The bounded reassembly cache cannot retain this fragment.
  case full
}

/// `IpFragmentVerdict` with a completed datagram still in the reassembler's
/// fixed output area. The packet view is synchronous: consume it before the
/// next reassembly input. Nonfragments are not copied or retained.
public enum IpReassemblyPacketResult {
  /// Input is a well-formed datagram that was never fragmented.
  case notFragment
  /// Input was a valid fragment; no complete datagram is available yet.
  case fragment
  /// Input completed or atomically contained a reassembled datagram.
  case complete(PacketBytes)
  /// Input violates the IP encoding or overlaps differently.
  case invalid
  /// Input uses a version or pre-fragment extension outside this profile.
  case unsupported
  /// The bounded reassembly cache cannot retain this fragment.
  case full
}

/// Fragment reassembly while the pump still allocates: it owns the words
/// `IpReassembly` works in and the area a completed datagram is written
/// to. Every operation is `IpReassembly`'s. Copies share the storage.
public struct IpReassembler {
  private final class Storage {
    let words: UnsafeMutableBufferPointer<UInt64>
    let datagram: UnsafeMutableRawBufferPointer
    init(words count: Int) {
      // Not cleared: formatting writes what it reads, and records are set
      // as datagrams take them, so untouched records cost no memory.
      words = .allocate(capacity: count)
      datagram = .allocate(byteCount: IpReassembly.largestDatagram, alignment: 8)
    }
    deinit {
      words.deallocate()
      datagram.deallocate()
    }
  }
  private let storage: Storage
  private let core: IpReassembly
  public var maxDatagrams: Int { core.maxDatagrams }
  public var maxBytes: Int { core.maxBytes }
  public var timeout: UInt64 { core.timeout }
  public var datagrams: Int { core.datagrams }
  public var bytesStored: Int { core.bytesStored }

  public init?(
    maxDatagrams: Int = 64, maxBytes: Int = 1_048_576, timeout: UInt64 = 30_000_000_000,
    key: (UInt64, UInt64) = (0, 0)
  ) {
    guard let count = IpReassembly.storageWords(maxDatagrams: maxDatagrams) else { return nil }
    let storage = Storage(words: count)
    guard
      let core = IpReassembly(
        formatting: storage.words, maxDatagrams: maxDatagrams, maxBytes: maxBytes,
        timeout: timeout, key: key)
    else { return nil }
    self.storage = storage
    self.core = core
  }

  public mutating func expire(at now: UInt64) -> Int { core.expire(at: now) }

  /// Returns the transport-ready packet only when the fragment sequence is
  /// complete. Nonfragments are not copied or retained.
  public mutating func input(_ packet: [UInt8], at now: UInt64) -> IpReassemblyResult {
    var writer = PacketWriter(storage.datagram)
    switch packet.withPacketBytes({ core.input($0, at: now, into: &writer) }) {
    case .notFragment: return .notFragment
    case .fragment: return .fragment
    case .complete: return .complete(Array(writer.written.base))
    case .invalid: return .invalid
    case .unsupported: return .unsupported
    case .full: return .full
    }
  }

  /// Feed one packet view without rendering a completed datagram as a
  /// hosted array (decision NET-186). A complete result names the fixed
  /// output area and must be consumed before the next input.
  public mutating func input(_ packet: PacketBytes, at now: UInt64) -> IpReassemblyPacketResult {
    var writer = PacketWriter(storage.datagram)
    switch core.input(packet, at: now, into: &writer) {
    case .notFragment: return .notFragment
    case .fragment: return .fragment
    case .complete: return .complete(writer.written)
    case .invalid: return .invalid
    case .unsupported: return .unsupported
    case .full: return .full
    }
  }
}

/// The interface input path owns exactly one reassembler. The delivery closure
/// is called only with a complete datagram, never with a fragment or retained
/// driver storage.
public struct UdpInput {
  private var reassembler: IpReassembler
  public init(reassembler: IpReassembler) { self.reassembler = reassembler }
  public var datagrams: Int { reassembler.datagrams }
  public var bytesStored: Int { reassembler.bytesStored }
  @discardableResult public mutating func expire(at now: UInt64) -> Int {
    reassembler.expire(at: now)
  }
  public mutating func input(
    _ packet: [UInt8], at now: UInt64, deliver: ([UInt8]) -> DatagramAdmission
  ) -> DatagramAdmission {
    switch reassembler.input(packet, at: now) {
    case .notFragment: return deliver(packet)
    case .complete(let whole): return deliver(whole)
    case .fragment: return .reassembling
    case .invalid, .unsupported, .full: return .ignored
    }
  }
}

extension LinkAddress {
  /// The address a 6-byte array spells; nil for any other length.
  public init?(_ bytes: [UInt8]) {
    guard bytes.count == 6, let address = bytes.withPacketBytes({ LinkAddress($0) }) else {
      return nil
    }
    self = address
  }

  public var bytes: [UInt8] { (0..<6).map { self[$0] } }
}

func unicastMac(_ m: [UInt8]) -> Bool { LinkAddress(m)?.isUnicast ?? false }

func validNextHop(_ ip: [UInt8]) -> Bool { NetAddress(ip).map { validNextHop($0) } ?? false }

func solicited(_ target: [UInt8]) -> [UInt8] {
  guard let address = NetAddress(target), address.isV6 else {
    preconditionFailure("solicited-node address of a non-IPv6 address")
  }
  return solicited(address).bytes
}

func multicastMac(_ ip: [UInt8]) -> [UInt8] {
  guard let address = NetAddress(ip), address.isV6 else {
    preconditionFailure("Ethernet group address of a non-IPv6 address")
  }
  return multicastMac(address).bytes
}

func ndSum(_ b: [UInt8], _ n: Int) -> UInt32 { b.withPacketBytes { ndSum($0, n) } }

struct NdArrayOptions { let link: [UInt8]? }

func ndOptions(_ b: [UInt8], type: UInt8) -> NdArrayOptions? {
  b.withPacketBytes { ndOptions($0, type: type) }.map { NdArrayOptions(link: $0.link?.bytes) }
}

/// One frame written by `body` into a buffer of the longest neighbor frame.
private func neighborFrame(_ body: (inout PacketWriter) -> Bool) -> [UInt8]? {
  var bytes = [UInt8](repeating: 0, count: NeighborLink.frameBytes)
  let count: Int? = bytes.withUnsafeMutableBytes {
    var writer = PacketWriter($0)
    return body(&writer) ? writer.count : nil
  }
  guard let count else { return nil }
  bytes.removeLast(bytes.count - count)
  return bytes
}

/// `NeighborLink` over array addresses and frames.
public struct NeighborInterface: Equatable {
  public let mac: [UInt8], address: [UInt8]
  let link: NeighborLink
  public init?(mac: [UInt8], address: [UInt8]) {
    guard let linkAddress = LinkAddress(mac), let netAddress = NetAddress(address),
      let link = NeighborLink(mac: linkAddress, address: netAddress)
    else { return nil }
    self.mac = mac
    self.address = address
    self.link = link
  }
  public func probe(_ target: [UInt8]) -> [UInt8]? {
    guard let target = NetAddress(target) else { return nil }
    return neighborFrame { link.writeProbe(target, into: &$0) }
  }
  public func refreshProbe(_ target: [UInt8], mac peerMac: [UInt8]) -> [UInt8]? {
    guard let target = NetAddress(target), let peer = LinkAddress(peerMac) else { return nil }
    return neighborFrame { link.writeRefreshProbe(target, mac: peer, into: &$0) }
  }
  public func reply(_ b: [UInt8]) -> [UInt8]? {
    neighborFrame { out in b.withPacketBytes { link.writeReply(to: $0, into: &out) } }
  }
}

public enum NeighborStep: Equatable {
  case send([UInt8])
  case resolved([UInt8])
  case waiting, unavailable
}

/// `NeighborCache` owning its storage, over array addresses and frames.
/// Copies name the same cache.
public struct NeighborTable {
  private final class Storage {
    let words: UnsafeMutableBufferPointer<UInt64>
    init(words count: Int) { words = .allocate(capacity: count) }
    deinit { words.deallocate() }
  }
  public let interface: NeighborInterface
  private let storage: Storage
  private let core: NeighborCache

  /// `key` keys the neighbor index; the composition draws it from its
  /// entropy source.
  public init?(
    interface: NeighborInterface, limit: Int, retryNs: UInt64, reachableNs: UInt64,
    attempts: Int = 3, delayNs: UInt64 = 5_000_000_000, key: (UInt64, UInt64) = (0, 0)
  ) {
    guard let count = NeighborCache.storageWords(limit: limit) else { return nil }
    let storage = Storage(words: count)
    guard
      let core = NeighborCache(
        formatting: storage.words, link: interface.link, limit: limit, retryNs: retryNs,
        reachableNs: reachableNs, attempts: attempts, delayNs: delayNs, key: key)
    else { return nil }
    self.interface = interface
    self.storage = storage
    self.core = core
  }

  public mutating func state(of ip: [UInt8], now: UInt64) -> NeighborReachability? {
    guard let ip = NetAddress(ip) else { return nil }
    return core.state(of: ip, now: now)
  }

  public mutating func resolve(_ ip: [UInt8], now: UInt64) -> NeighborStep {
    guard let ip = NetAddress(ip) else { return .unavailable }
    var step = NeighborResolution.unavailable
    let frame = neighborFrame {
      step = core.resolve(ip, now: now, into: &$0)
      return step == .send
    }
    switch step {
    case .send: return frame.map { .send($0) } ?? .unavailable
    case .resolved(let mac): return .resolved(mac.bytes)
    case .waiting: return .waiting
    case .unavailable: return .unavailable
    }
  }

  /// One send step for every probe due at `now`, in deadline order.
  public mutating func service(now: UInt64) -> [NeighborStep] {
    guard core.startService(now: now) else { return [] }
    var out: [NeighborStep] = []
    while let frame = neighborFrame({ core.serviceNext(into: &$0) }) { out.append(.send(frame)) }
    return out
  }

  public func nextDeadline() -> UInt64? { core.nextDeadline() }

  public mutating func confirm(_ frame: [UInt8], now: UInt64) -> Bool {
    frame.withPacketBytes { core.confirm($0, now: now) }
  }

  public mutating func confirmReachability(_ ip: [UInt8], now: UInt64) -> Bool {
    guard let ip = NetAddress(ip) else { return false }
    return core.confirmReachability(ip, now: now)
  }
}

/// `RssInputLanes` owning its lane storage and one fixed byte extent for
/// every staging slot, over array frames at the hosted boundary. The staging
/// area never grows: capacity and per-frame bytes are composition memory
/// geometry, fullness is input backpressure, and input can consume a frame
/// where it lies through the packet-view form (decision NET-187). Copies
/// name the same staging.
public struct RssIngress {
  public struct Frame: Equatable, Sendable {
    public let bytes: [UInt8]
    /// Hardware queue that delivered the frame.
    public let arrivalQueue: Int
    /// Logical input lane selected for processing.
    public let steeringQueue: Int
    /// Driver receive-offload report, carried verbatim from the ring
    /// completion. Zero is an ordinary frame.
    public let offloads: UInt32
    public let segmentSize: UInt32
    /// Tunnel endpoint whose decapsulated write supplied the frame, nil for
    /// driver/loopback input. The worker uses this only to release the
    /// endpoint's bounded input-memory reservation when the frame leaves
    /// staging; steering and wire validation remain identical.
    public let tunnel: UInt64?
  }

  private final class Storage {
    let words: UnsafeMutableBufferPointer<UInt64>
    let bytes: UnsafeMutableRawBufferPointer
    let lanes: RssInputLanes

    init(
      words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer,
      lanes: RssInputLanes
    ) {
      self.words = words
      self.bytes = bytes
      self.lanes = lanes
    }

    deinit {
      bytes.deallocate()
      words.deallocate()
    }
  }

  public let key: RssKey?
  public let queueCount: Int
  /// Hash-slot indirection entries. Nil means the queue count itself is a
  /// power of two and the masked hash is already the queue number.
  public let indirection: [Int]?
  /// Simultaneous staged-frame and per-frame byte geometry.
  public let capacity: Int
  public let frameBytes: Int
  private let storage: Storage

  private static func lanes(
    key: RssKey?, queueCount: Int, indirection: [Int]?, capacity: Int, frameBytes: Int
  ) -> (UnsafeMutableBufferPointer<UInt64>, UnsafeMutableRawBufferPointer, RssInputLanes)? {
    guard
      let wordCount = RssLanes.storageWords(
        capacity: capacity, queueCount: queueCount, indirectionCount: indirection?.count ?? 0),
      let byteCount = RssInputLanes.byteStorageCount(capacity: capacity, frameBytes: frameBytes)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 8)
    let formatted: RssInputLanes?
    if let indirection {
      formatted = indirection.withUnsafeBufferPointer {
        RssInputLanes(
          formatting: words, bytes: bytes, key: key, queueCount: queueCount, indirection: $0,
          capacity: capacity, frameBytes: frameBytes)
      }
    } else {
      formatted = RssInputLanes(
        formatting: words, bytes: bytes, key: key, queueCount: queueCount,
        capacity: capacity, frameBytes: frameBytes)
    }
    guard let formatted else {
      bytes.deallocate()
      words.deallocate()
      return nil
    }
    return (words, bytes, formatted)
  }

  /// Format hosted staging. The default byte extent admits every packet of
  /// this stack's non-jumbogram IP profile; a composition that knows its
  /// driver's smaller maximum frame may state that smaller extent exactly.
  public init?(
    key: RssKey? = nil, queueCount: Int, indirection: [Int]? = nil,
    capacity: Int = 64, frameBytes: Int = IpReassembly.largestDatagram
  ) {
    guard
      let (words, bytes, lanes) = Self.lanes(
        key: key, queueCount: queueCount, indirection: indirection,
        capacity: capacity, frameBytes: frameBytes)
    else { return nil }
    self.key = key
    self.queueCount = queueCount
    self.indirection = indirection
    self.capacity = capacity
    self.frameBytes = frameBytes
    storage = Storage(words: words, bytes: bytes, lanes: lanes)
  }

  public func steeringQueue(for packet: [UInt8], arrivalQueue: Int) -> Int? {
    packet.withPacketBytes { storage.lanes.steeringQueue(for: $0, arrivalQueue: arrivalQueue) }
  }

  /// Stage one frame already held in memory. The result distinguishes an
  /// unknown hardware queue, fixed-slot fullness and an overlarge frame;
  /// every refusal leaves ownership with the caller.
  @discardableResult
  public func enqueue(
    _ packet: PacketBytes, arrivalQueue: Int, offloads: UInt32 = 0, segmentSize: UInt32 = 0,
    tunnel: UInt64? = nil
  ) -> RssInputStaging {
    storage.lanes.enqueue(
      packet, arrivalQueue: arrivalQueue, offloads: offloads, segmentSize: segmentSize,
      tunnel: tunnel)
  }

  /// Stage one array frame. False is the union of the fixed-memory refusal
  /// cases above; ownership of the frame remains with the caller.
  @discardableResult
  public func enqueue(
    _ bytes: [UInt8], arrivalQueue: Int, offloads: UInt32 = 0, segmentSize: UInt32 = 0,
    tunnel: UInt64? = nil
  ) -> Bool {
    bytes.withPacketBytes {
      if case .staged = enqueue(
        $0, arrivalQueue: arrivalQueue, offloads: offloads, segmentSize: segmentSize,
        tunnel: tunnel)
      { return true }
      return false
    }
  }

  public var pending: Int { storage.lanes.pending }

  /// Consume the oldest frame where it lies. Removal happens after `body`
  /// returns, so input may stage a frame reentrantly without overwriting
  /// the packet it is still reading.
  @discardableResult
  public func withFirstPacket<R>(_ body: (RssInputFrame) -> R) -> R? {
    storage.lanes.withOldest(body)
  }

  /// Take one frame in persistent round-robin lane order; each lane is
  /// first in, first out. This hosted compatibility form copies the fixed
  /// bytes before the slot is freed.
  public func dequeue() -> Frame? {
    var frame: Frame?
    withFirstPacket { input in
      frame = Frame(
        bytes: packetCopy(input.bytes), arrivalQueue: input.arrivalQueue,
        steeringQueue: input.steeringQueue, offloads: input.offloads,
        segmentSize: input.segmentSize, tunnel: input.tunnel)
    }
    return frame
  }
}

func packetFilterFacts(
  _ packet: [UInt8], includeFlow: Bool = true
) -> (transportProtocol: UInt8, flow: UInt64) {
  packet.withPacketBytes { packetFilterFacts($0, includeFlow: includeFlow) }
}

// MARK: - MPTCP options (array forms of Mptcp.swift)

/// An option body written into a fresh array. No MPTCP option body exceeds
/// the 38 octets a TCP option can carry after its kind and length.
private func mpBody(_ write: (inout PacketWriter) -> Bool) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 38)
  let count = bytes.withUnsafeMutableBytes { raw -> Int in
    var writer = PacketWriter(raw)
    return write(&writer) ? writer.written.count : 0
  }
  bytes.removeLast(38 - count)
  return bytes
}
private func mpMacBytes(_ mac: MpTruncatedMac) -> [UInt8] { (0..<mac.count).map { mac[$0] } }

/// The injected hash is the module's own SHA-256 everywhere; these forms
/// keep the parameter their callers pass and compute with it.
public func mptcpToken(_ key: UInt64, sha256: ([UInt8]) -> [UInt8]) -> UInt32 {
  let digest = sha256((0..<8).map { UInt8(truncatingIfNeeded: key >> UInt64(56 - 8 * $0)) })
  guard digest.count == 32 else { return 0 }
  return UInt32(digest[0]) << 24 | UInt32(digest[1]) << 16 | UInt32(digest[2]) << 8
    | UInt32(digest[3])
}
public func mptcpIdsn(_ key: UInt64, sha256: ([UInt8]) -> [UInt8]) -> UInt64 {
  let digest = sha256((0..<8).map { UInt8(truncatingIfNeeded: key >> UInt64(56 - 8 * $0)) })
  guard digest.count == 32 else { return 0 }
  var idsn: UInt64 = 0
  for i in 24..<32 { idsn = idsn << 8 | UInt64(digest[i]) }
  return idsn
}
public func mpHmacSha256(
  key1: UInt64, key2: UInt64, message: [UInt8], sha256: ([UInt8]) -> [UInt8]
) -> [UInt8] {
  var keyBlock = [UInt8](repeating: 0, count: 64)
  for i in 0..<8 {
    keyBlock[i] = UInt8(truncatingIfNeeded: key1 >> UInt64(56 - 8 * i))
    keyBlock[8 + i] = UInt8(truncatingIfNeeded: key2 >> UInt64(56 - 8 * i))
  }
  let inner = sha256(keyBlock.map { $0 ^ 0x36 } + message)
  guard inner.count == 32 else { return [] }
  return sha256(keyBlock.map { $0 ^ 0x5c } + inner)
}
public func mpJoinHmac(
  ownKey: UInt64, peerKey: UInt64, ownNonce: UInt32, peerNonce: UInt32,
  sha256: ([UInt8]) -> [UInt8]
) -> [UInt8] {
  func be32(_ v: UInt32) -> [UInt8] {
    stride(from: 24, through: 0, by: -8).map { UInt8(truncatingIfNeeded: v >> $0) }
  }
  return mpHmacSha256(
    key1: ownKey, key2: peerKey, message: be32(ownNonce) + be32(peerNonce), sha256: sha256)
}
public func mpAddAddrHmac(
  ownKey: UInt64, peerKey: UInt64, addressId: UInt8, address: [UInt8], port: UInt16?,
  sha256: ([UInt8]) -> [UInt8]
) -> [UInt8] {
  let message =
    [addressId] + address + [UInt8((port ?? 0) >> 8), UInt8(truncatingIfNeeded: port ?? 0)]
  let full = mpHmacSha256(key1: ownKey, key2: peerKey, message: message, sha256: sha256)
  guard full.count == 32 else { return [] }
  return Array(full.suffix(8))
}
public func mpDssChecksum(
  dsn: UInt64, subflowSequence: UInt32, dataLevelLength: UInt16, payload: [UInt8]
) -> UInt16 {
  payload.withPacketBytes {
    mpDssChecksum(
      dsn: dsn, subflowSequence: subflowSequence, dataLevelLength: dataLevelLength, payload: $0)
  }
}

extension MpCapable {
  public func encode(role: MpCapableRole, checksum: Bool) -> [UInt8] {
    mpBody { write(role: role, checksum: checksum, to: &$0) }
  }
  public static func decode(_ body: ArraySlice<UInt8>) -> MpCapable? {
    Array(body).withPacketBytes { decode($0) }
  }
}
extension DssOption {
  public func encode(ack64: Bool, dsn64: Bool) -> [UInt8] {
    mpBody { write(ack64: ack64, dsn64: dsn64, to: &$0) }
  }
  public static func decode(_ body: ArraySlice<UInt8>, checksumNegotiated: Bool) -> DssOption? {
    Array(body).withPacketBytes { decode($0, checksumNegotiated: checksumNegotiated) }
  }
}
extension MpJoin {
  /// Nil when the HMAC is longer than any MP_JOIN carries.
  public init?(
    backup: Bool, addressId: UInt8, receiverToken: UInt32?, senderNonce: UInt32?,
    truncatedHmac: [UInt8]
  ) {
    guard let mac = truncatedHmac.withPacketBytes({ MpTruncatedMac($0) }) else { return nil }
    self.init(
      backup: backup, addressId: addressId, receiverToken: receiverToken, senderNonce: senderNonce,
      mac: mac)
  }
  public var truncatedHmac: [UInt8] { mpMacBytes(mac) }
  public func encode(role: MpJoinRole) -> [UInt8] { mpBody { write(role: role, to: &$0) } }
  public static func decode(_ body: ArraySlice<UInt8>) -> MpJoin? {
    Array(body).withPacketBytes { decode($0) }
  }
}
extension MpTcpRst {
  public func encode() -> [UInt8] { mpBody { write(to: &$0) } }
  public static func decode(_ body: ArraySlice<UInt8>) -> MpTcpRst? {
    Array(body).withPacketBytes { decode($0) }
  }
}
extension MpPrio {
  public func encode() -> [UInt8] { mpBody { write(to: &$0) } }
  public static func decode(_ body: ArraySlice<UInt8>) -> MpPrio? {
    Array(body).withPacketBytes { decode($0) }
  }
}
extension MpAddAddr {
  /// Nil when the address is neither IPv4 nor IPv6, or the HMAC is longer
  /// than the option carries.
  public init?(
    echoing: Bool, addressId: UInt8, address: [UInt8], port: UInt16?, truncatedHmac: [UInt8]
  ) {
    guard let address = address.withPacketBytes({ NetAddress($0) }),
      let mac = truncatedHmac.withPacketBytes({ MpTruncatedMac($0) }), mac.count <= 8
    else { return nil }
    self.init(echoing: echoing, addressId: addressId, address: address, port: port, mac: mac)
  }
  public var address: [UInt8] { (0..<netAddress.count).map { netAddress[$0] } }
  public var truncatedHmac: [UInt8] { mpMacBytes(mac) }
  public func encode() -> [UInt8] { mpBody { write(to: &$0) } }
  public static func decode(_ body: ArraySlice<UInt8>) -> MpAddAddr? {
    Array(body).withPacketBytes { decode($0) }
  }
}
extension MpRemoveAddr {
  /// Nil when there are more identifiers than one option holds.
  public init?(addressIds: [UInt8]) {
    self.init()
    for id in addressIds where !append(id) { return nil }
  }
  public var addressIds: [UInt8] { (0..<count).map { self[$0] } }
  public func encode() -> [UInt8] { mpBody { write(to: &$0) } }
  public static func decode(_ body: ArraySlice<UInt8>) -> MpRemoveAddr? {
    Array(body).withPacketBytes { decode($0) }
  }
}
extension MpFail {
  public func encode() -> [UInt8] { mpBody { write(to: &$0) } }
  public static func decode(_ body: ArraySlice<UInt8>) -> MpFail? {
    Array(body).withPacketBytes { decode($0) }
  }
}
extension MpFastClose {
  public func encode() -> [UInt8] { mpBody { write(to: &$0) } }
  public static func decode(_ body: ArraySlice<UInt8>) -> MpFastClose? {
    Array(body).withPacketBytes { decode($0) }
  }
}

// MARK: - MPTCP handshakes (array forms of MpHandshake.swift)

/// A written option body, or nil where the machine had none to write.
private func mpOptionalBody(_ write: (inout PacketWriter) -> Bool) -> [UInt8]? {
  let body = mpBody(write)
  return body.isEmpty ? nil : body
}
/// An option body as the bytes a machine reads, absent when the segment
/// carried none.
private func mpOption<R>(_ body: ArraySlice<UInt8>?, _ use: (PacketBytes?) -> R) -> R {
  guard let body else { return use(nil) }
  return Array(body).withPacketBytes { use($0) }
}

extension MpHandshake {
  public func synOptionBody() -> [UInt8] { mpBody { writeSynOption(to: &$0) } }
  public mutating func receiveSynAck(_ body: ArraySlice<UInt8>?) {
    var machine = self
    mpOption(body) { machine.receiveSynAck(option: $0) }
    self = machine
  }
  public func ackOptionBody() -> [UInt8]? { mpOptionalBody { writeAckOption(to: &$0) } }
  func firstDataOptionBody(length: UInt16, checksum: UInt16?) -> [UInt8]? {
    mpOptionalBody { writeFirstDataOption(length: length, checksum: checksum, to: &$0) }
  }
}
extension MpResponder {
  public mutating func receiveSyn(_ body: ArraySlice<UInt8>?) {
    var machine = self
    mpOption(body) { machine.receiveSyn(option: $0) }
    self = machine
  }
  public func synAckOptionBody() -> [UInt8]? { mpOptionalBody { writeSynAckOption(to: &$0) } }
  public mutating func receiveAck(_ body: ArraySlice<UInt8>?) {
    var machine = self
    mpOption(body) { machine.receiveAck(option: $0) }
    self = machine
  }
}
extension MpJoinHandshake {
  public func synOptionBody() -> [UInt8] { mpBody { writeSynOption(to: &$0) } }
  public mutating func receiveSynAck(_ body: ArraySlice<UInt8>?) {
    var machine = self
    mpOption(body) { machine.receiveSynAck(option: $0) }
    self = machine
  }
  public func ackOptionBody() -> [UInt8]? { mpOptionalBody { writeAckOption(to: &$0) } }
}
extension MpJoinResponder {
  public mutating func receiveSyn(_ body: ArraySlice<UInt8>?) {
    var machine = self
    mpOption(body) { machine.receiveSyn(option: $0) }
    self = machine
  }
  public func synAckOptionBody() -> [UInt8]? { mpOptionalBody { writeSynAckOption(to: &$0) } }
  public mutating func receiveAck(_ body: ArraySlice<UInt8>?) {
    var machine = self
    mpOption(body) { machine.receiveAck(option: $0) }
    self = machine
  }
  func verifiesAck(_ body: ArraySlice<UInt8>?) -> Bool {
    mpOption(body) { verifiesAck(option: $0) }
  }
}

// MARK: - Interfaces (array forms of NetInterface.swift)

func validUtf8(_ bytes: [UInt8]) -> Bool { bytes.withPacketBytes { validUtf8($0) } }

extension InterfaceName {
  /// Nil when `bytes` is longer than `limit` or is not UTF-8.
  public init?(_ bytes: [UInt8]) {
    guard let name = bytes.withPacketBytes({ InterfaceName($0) }) else { return nil }
    self = name
  }

  public var bytes: [UInt8] { (0..<count).map { self[$0] } }
}

extension InterfaceAddress {
  public init?(
    family: IpFamily, bytes: [UInt8], prefixLength: UInt8,
    validUntil: UInt64? = nil, preferredUntil: UInt64? = nil, temporary: Bool = false
  ) {
    guard let address = NetAddress(bytes), address.family == family else { return nil }
    self.init(
      address: address, prefixLength: prefixLength, validUntil: validUntil,
      preferredUntil: preferredUntil, temporary: temporary)
  }

  public var bytes: [UInt8] { address.bytes }
}

/// An `InterfaceRegistration` owning its address list and indirection
/// table, over array names and addresses.
public struct NetInterface: Equatable, Sendable {
  public private(set) var registration: InterfaceRegistration
  /// The `InterfaceAddressList`. It is dense, so equal words are equal
  /// lists.
  private var addressWords: [UInt64]
  /// The driver-programmed indirection table the hash's low bits index.
  /// Required for non-power-of-two queue counts, optional otherwise —
  /// nil means the masked hash is the queue number directly.
  public let rssIndirection: [Int]?

  public var index: UInt32 { registration.index }
  public var name: [UInt8] { registration.name.bytes }
  public var kind: InterfaceKind { registration.kind }
  /// Ethernet-format hardware address; empty on loopback.
  public var hardwareAddress: [UInt8] { registration.hardwareAddress?.bytes ?? [] }
  public var mtuRange: ClosedRange<UInt32> { registration.mtuRange }
  public var queueCount: UInt32 { registration.queueCount }
  public var offloads: InterfaceOffloads { registration.offloads }
  public var epoch: UInt64 { registration.epoch }
  public var link: LinkState { registration.link }
  public var speed: UInt64 { registration.speed }
  public var stats: InterfaceStats { registration.stats }
  public var addressLimit: Int { registration.addressLimit }
  public var rssKey: RssKey? { registration.rssKey }

  public init?(
    index: UInt32, name: [UInt8] = [], kind: InterfaceKind, hardwareAddress: [UInt8] = [],
    mtuRange: ClosedRange<UInt32>, queueCount: UInt32,
    offloads: InterfaceOffloads = [], link: LinkState = .down, speed: UInt64 = 0,
    addressLimit: Int = 8, rssKey: RssKey? = nil, rssIndirection: [Int]? = nil
  ) {
    var station: LinkAddress?
    if !hardwareAddress.isEmpty {
      guard hardwareAddress.count == 6, let address = LinkAddress(hardwareAddress) else {
        return nil
      }
      station = address
    }
    // A table on loopback describes rings that do not exist, even an
    // empty one.
    if kind == .loopback, rssIndirection != nil { return nil }
    guard let name = InterfaceName(name),
      let registration = InterfaceRegistration(
        index: index, name: name, kind: kind, hardwareAddress: station, mtuRange: mtuRange,
        queueCount: queueCount, offloads: offloads, link: link, speed: speed,
        addressLimit: addressLimit, rssKey: rssKey,
        indirectionCount: rssIndirection?.count ?? 0),
      let needed = InterfaceAddressList.storageWords(limit: addressLimit)
    else { return nil }
    self.registration = registration
    self.rssIndirection = rssIndirection
    addressWords = [UInt64](repeating: 0, count: needed)
    addressWords.withUnsafeMutableBufferPointer {
      _ = InterfaceAddressList(formatting: $0, limit: addressLimit)!
    }
  }

  private func withAddresses<R>(_ body: (InterfaceAddressList) -> R) -> R {
    var words = addressWords
    return words.withUnsafeMutableBufferPointer { body(InterfaceAddressList(attaching: $0)!) }
  }

  private mutating func changeAddresses<R>(_ body: (InterfaceAddressList) -> R) -> R {
    addressWords.withUnsafeMutableBufferPointer { body(InterfaceAddressList(attaching: $0)!) }
  }

  /// Scoped fixed snapshot of the interface inventory for composition
  /// inside this package. The legacy owner still retains the words and the
  /// snapshot does not mutate them, but consumers through this seam see
  /// only the fixed list representation and need not materialize one hosted
  /// record array merely to copy the inventory.
  func withFixedAddressSnapshot<R>(_ body: (InterfaceAddressList) -> R) -> R {
    withAddresses(body)
  }

  public var addresses: [InterfaceAddress] {
    withAddresses { list in (0..<list.count).map { list[$0] } }
  }

  /// Input steering for this interface's registered shape, ready to hand
  /// to the worker. nil when the shape cannot reproduce hardware steering —
  /// a multi-queue registration without its key — and on loopback, whose
  /// queueless path needs no staging at all.
  public func rssIngress() -> RssIngress? {
    guard kind == .hardware else { return nil }
    return RssIngress(
      key: rssKey, queueCount: Int(queueCount), indirection: rssIndirection)
  }

  public mutating func restart() { registration.restart() }
  public mutating func transmitted(bytes: UInt64) { registration.transmitted(bytes: bytes) }
  public mutating func received(bytes: UInt64) { registration.received(bytes: bytes) }
  public mutating func txError() { registration.txError() }
  public mutating func rxError() { registration.rxError() }
  public mutating func setLink(_ state: LinkState, speed: UInt64) {
    registration.setLink(state, speed: speed)
  }

  /// Assign or refresh an address. Same bytes+family refreshes lifetimes;
  /// expired entries are reclaimed lazily on mutation.
  @discardableResult public mutating func assign(_ address: InterfaceAddress, at now: UInt64)
    -> Bool
  {
    changeAddresses { $0.assign(address, at: now) }
  }

  public mutating func unassign(family: IpFamily, bytes: [UInt8]) {
    guard let address = NetAddress(bytes), address.family == family else { return }
    changeAddresses { $0.unassign(address) }
  }

  /// The first valid, preferred address of a family.
  public func sourceAddress(family: IpFamily, at now: UInt64) -> [UInt8]? {
    withAddresses { $0.sourceAddress(family: family, at: now) }?.bytes
  }
}

/// Hosted array adapters over the fixed driver-egress queue. The kernel
/// form copies the packet prefix into owner memory synchronously; the array
/// form only renders that fixed frame back out for hosted workers, tests
/// and direct-driver seams that still spell packets as arrays.
private func netEgressFacts(_ egress: NetEgress) -> NetEgressFacts {
  NetEgressFacts(
    connection: egress.connection, notBefore: egress.notBefore, flow: egress.flow,
    background: egress.background, tcpSegmentSize: egress.tcpSegmentSize,
    packetMark: egress.packetMark, payloadReference: egress.payloadReference,
    referenceChecksumPartial: egress.referenceChecksumPartial,
    udpChecksumPartial: egress.udpChecksumPartial)
}

extension NetEgressQueue {
  /// Copy one hosted array publication into fixed queue memory.
  @discardableResult
  func enqueue(_ egress: NetEgress) -> Bool {
    egress.bytes.withPacketBytes { enqueue($0, facts: netEgressFacts(egress)) }
  }

  /// Copy the oldest fixed frame out as the hosted array publication form.
  func dequeue() -> NetEgress? {
    guard let frame = first() else { return nil }
    let facts = frame.facts
    guard let bytes = packetArray(room: frame.length, { frame.write(to: &$0) })
    else { preconditionFailure("fixed egress frame did not fit its exact rendering") }
    removeFirst()
    return NetEgress(
      connection: facts.connection, bytes: bytes, notBefore: facts.notBefore,
      flow: facts.flow, background: facts.background, tcpSegmentSize: facts.tcpSegmentSize,
      packetMark: facts.packetMark, payloadReference: facts.payloadReference,
      referenceChecksumPartial: facts.referenceChecksumPartial,
      udpChecksumPartial: facts.udpChecksumPartial)
  }
}

/// Hosted memory owner of one worker's fixed driver-egress queue
/// (decision NET-173, byte ownership NET-178). Kernel composition measures
/// the queue beside the interface; this owner only retains the memory while
/// hosted composition uses the same publication geometry.
final class NetEgressQueueStore {
  let objects: UnsafeMutableRawBufferPointer
  let words: UnsafeMutableBufferPointer<UInt64>
  let bytes: UnsafeMutableRawBufferPointer
  let queue: NetEgressQueue

  init?(capacity: Int, byteCapacity: Int) {
    guard byteCapacity > 0,
      let objectBytes = NetEgressQueue.objectBytes(capacity: capacity),
      let wordCount = NetEgressQueue.storageWords(capacity: capacity)
    else { return nil }
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<NetEgressFacts>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCapacity, alignment: 8)
    guard
      let queue = NetEgressQueue(
        formatting: objects, words: words, bytes: bytes, capacity: capacity)
    else {
      bytes.deallocate()
      words.deallocate()
      objects.deallocate()
      return nil
    }
    self.objects = objects
    self.words = words
    self.bytes = bytes
    self.queue = queue
  }

  deinit {
    queue.removeAll()
    bytes.deallocate()
    words.deallocate()
    objects.deallocate()
  }
}

/// Hosted memory owner of one worker's fixed stream-source registry.
/// Kernel composition measures the registry beside the connection tables;
/// this owner only retains the memory while hosted composition uses the
/// same zero-copy source geometry.
final class StreamSourceStore {
  let objects: UnsafeMutableRawBufferPointer
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: StreamSourceTable

  init?(capacity: Int) {
    guard let objectBytes = StreamSourceTable.objectBytes(capacity: capacity),
      let wordCount = StreamSourceTable.storageWords(capacity: capacity)
    else { return nil }
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<StreamSendSource>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    guard let table = StreamSourceTable(formatting: objects, words: words, capacity: capacity)
    else {
      words.deallocate()
      objects.deallocate()
      return nil
    }
    self.objects = objects
    self.words = words
    self.table = table
  }

  deinit {
    table.removeAll()
    words.deallocate()
    objects.deallocate()
  }
}

/// Hosted memory owner of one worker's fixed referenced-transmit metadata
/// registry. The owner is independently retainable because bridge release
/// closures must not retain the worker; the fixed table memory still has
/// exactly the composition's simultaneous-pin geometry.
final class ReferencedTransmitStore {
  let objects: UnsafeMutableRawBufferPointer
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: ReferencedTransmitTable

  init?(capacity: Int, vectorCapacity: Int? = nil) {
    guard let objectBytes = ReferencedTransmitTable.objectBytes(
      capacity: capacity, vectorCapacity: vectorCapacity),
      let wordCount = ReferencedTransmitTable.storageWords(
        capacity: capacity, vectorCapacity: vectorCapacity)
    else { return nil }
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<NetDmaVector>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    guard let table = ReferencedTransmitTable(
      formatting: objects, words: words, capacity: capacity, vectorCapacity: vectorCapacity)
    else {
      words.deallocate()
      objects.deallocate()
      return nil
    }
    self.objects = objects
    self.words = words
    self.table = table
  }

  deinit {
    table.removeAll()
    words.deallocate()
    objects.deallocate()
  }
}

// MARK: - Application policy hosted storage

/// Hosted memory owner of one worker's fixed application-policy table
/// (decision NET-168). Kernel composition measures
/// `ApplicationPolicyTable` inside its fixed worker image; this owner lets
/// hosted composition use the same exact endpoint/application geometry
/// rather than doubling storage behind the composition owner.
final class ApplicationPolicyStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: ApplicationPolicyTable

  init?(endpoints: Int, applications: Int) {
    guard let needed = ApplicationPolicyTable.storageWords(
      endpoints: endpoints, applications: applications)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = ApplicationPolicyTable(
      formatting: words, endpoints: endpoints, applications: applications)
    else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.table = table
  }

  deinit { words.deallocate() }
}

/// Hosted memory owner of one worker generation's fixed packet-filter
/// attachment table (decision NET-171). Kernel composition measures the
/// attachment slots and exact token index as interface-generation memory;
/// this owner only retains that memory while the generation lives.
final class PacketFilterAttachmentStore {
  let objects: UnsafeMutableRawBufferPointer
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: PacketFilterAttachmentTable

  init?(attachments: Int) {
    guard let objectBytes = PacketFilterAttachmentTable.objectBytes(attachments: attachments),
      let wordCount = PacketFilterAttachmentTable.storageWords(attachments: attachments)
    else { return nil }
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<PacketFilterAttachment>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    guard let table = PacketFilterAttachmentTable(
      formatting: objects, words: words, attachments: attachments)
    else {
      words.deallocate()
      objects.deallocate()
      return nil
    }
    self.objects = objects
    self.words = words
    self.table = table
  }

  deinit {
    table.removeAll()
    words.deallocate()
    objects.deallocate()
  }
}

/// Hosted memory owner of one worker's fixed endpoint-filter attachment
/// table (decision NET-170). The probe dispatcher owns what a handler
/// captures; the worker-owned attachment records and chain links occupy
/// exact measured slots rather than dictionary and array storage that grows
/// behind kernel composition.
final class EndpointFilterAttachmentStore {
  let objects: UnsafeMutableRawBufferPointer
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: EndpointFilterAttachmentTable

  init?(attachments: Int, endpoints: Int) {
    guard let objectBytes = EndpointFilterAttachmentTable.objectBytes(attachments: attachments),
      let wordCount = EndpointFilterAttachmentTable.storageWords(
        attachments: attachments, endpoints: endpoints)
    else { return nil }
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<EndpointFilterAttachment>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    guard let table = EndpointFilterAttachmentTable(
      formatting: objects, words: words, attachments: attachments, endpoints: endpoints)
    else {
      words.deallocate()
      objects.deallocate()
      return nil
    }
    self.objects = objects
    self.words = words
    self.table = table
  }

  deinit {
    table.removeAll()
    words.deallocate()
    objects.deallocate()
  }
}

// MARK: - Router discovery (array forms of RouterDiscovery.swift)

/// How an interface chooses the interface identifiers of the addresses it
/// configures from advertised prefixes, as closures over arrays.
public struct AddressGeneration {
  /// `TemporaryAddressPolicy` with the random source beside it.
  public struct Temporary {
    /// Fresh random bits on every call.
    public var random: () -> UInt64
    public var preferredSeconds: UInt32
    public var validSeconds: UInt32
    public var desyncSeconds: UInt32
    public init(
      random: @escaping () -> UInt64, preferredSeconds: UInt32 = 86_400,
      validSeconds: UInt32 = 172_800, desyncSeconds: UInt32 = 600
    ) {
      self.random = random
      self.preferredSeconds = preferredSeconds
      self.validSeconds = validSeconds
      self.desyncSeconds = desyncSeconds
    }
  }
  /// The identifier of the stable address for a prefix (8 bytes each).
  public var stable: (_ prefix: [UInt8], _ attempt: UInt8) -> [UInt8]
  public var temporary: Temporary?
  public init(
    stable: @escaping (_ prefix: [UInt8], _ attempt: UInt8) -> [UInt8], temporary: Temporary? = nil
  ) {
    self.stable = stable
    self.temporary = temporary
  }
  /// `OpaqueAddressIdentifiers.stable` with array names, a secret of any
  /// length and the caller's hash.
  public static func opaque(
    interface: [UInt8], network: [UInt8] = [], secret: [UInt8],
    sha256: @escaping ([UInt8]) -> [UInt8], temporary: Temporary? = nil
  ) -> AddressGeneration {
    AddressGeneration(
      stable: { prefix, attempt in
        var input = prefix
        input.append(UInt8(truncatingIfNeeded: interface.count))
        input += interface
        input.append(UInt8(truncatingIfNeeded: network.count))
        input += network
        input.append(attempt)
        input += secret
        return Array(sha256(input).prefix(8))
      }, temporary: temporary)
  }
  static func usable(_ identifier: [UInt8]) -> Bool {
    identifier.count == 8 && usableIdentifier(quadValue(identifier))
  }
}

private func quadValue(_ bytes: [UInt8]) -> UInt64 { bytes.reduce(0) { $0 << 8 | UInt64($1) } }
private func quadBytes(_ value: UInt64) -> [UInt8] {
  (0..<8).map { UInt8(truncatingIfNeeded: value >> (56 - 8 * UInt64($0))) }
}

extension AddressGeneration: AddressIdentifiers {
  /// An answer that is not eight bytes names no host: zero, which is
  /// never configured.
  public func stable(prefix: UInt64, attempt: UInt8) -> UInt64 {
    let identifier = stable(quadBytes(prefix), attempt)
    return identifier.count == 8 ? quadValue(identifier) : 0
  }
  public func random() -> UInt64 { temporary?.random() ?? 0 }
}

/// One configured address and what it may be used for.
public struct ConfiguredAddress: Equatable {
  public let address: [UInt8]
  public let use: AddressUse
  public let temporary: Bool
}

/// `RouterDiscoveryTable` owning its storage, over array addresses and
/// frames. A copy is a separate link state.
public struct RouterDiscovery {
  private var words: [UInt64]
  private let link: NeighborInterface, capacity: Int, retries: Int, interval: UInt32
  private var generation: AddressGeneration
  private var policy: TemporaryAddressPolicy? {
    generation.temporary.map {
      TemporaryAddressPolicy(
        preferredSeconds: $0.preferredSeconds, validSeconds: $0.validSeconds,
        desyncSeconds: $0.desyncSeconds)
    }
  }
  public init?(
    link: NeighborInterface, identifier: [UInt8], capacity: Int = 16, dadTransmits: Int = 1,
    retransmitSeconds: UInt32 = 1
  ) {
    guard identifier.count == 8, identifier.contains(where: { $0 != 0 }) else { return nil }
    self.init(
      link: link, generation: AddressGeneration(stable: { _, _ in identifier }),
      capacity: capacity, dadTransmits: dadTransmits, retransmitSeconds: retransmitSeconds)
  }
  public init?(
    link: NeighborInterface, generation: AddressGeneration, capacity: Int = 16,
    dadTransmits: Int = 1, retransmitSeconds: UInt32 = 1
  ) {
    guard let needed = RouterDiscoveryTable.storageWords(capacity: capacity) else { return nil }
    var words = [UInt64](repeating: 0, count: needed)
    let formatted = words.withUnsafeMutableBufferPointer {
      RouterDiscoveryTable(
        formatting: $0, link: link.link, capacity: capacity, dadTransmits: dadTransmits,
        retransmitSeconds: retransmitSeconds) != nil
    }
    guard formatted else { return nil }
    self.words = words
    self.link = link
    self.generation = generation
    self.capacity = capacity
    retries = dadTransmits
    interval = retransmitSeconds
  }
  private mutating func withTable<R>(
    _ body: (RouterDiscoveryTable, inout AddressGeneration) -> R
  ) -> R {
    let policy = policy
    var identifiers = generation
    return words.withUnsafeMutableBufferPointer {
      body(
        RouterDiscoveryTable(
          attaching: $0, link: link.link, capacity: capacity, dadTransmits: retries,
          retransmitSeconds: interval, temporary: policy)!, &identifiers)
    }
  }
  public var nextReview: UInt64? {
    var copy = self
    return copy.withTable { table, _ in table.nextReview }
  }
  public func routerSolicitation() -> [UInt8] {
    var copy = self
    var bytes = [UInt8](repeating: 0, count: 70)
    let written = copy.withTable { table, _ in
      bytes.withUnsafeMutableBytes {
        var writer = PacketWriter($0)
        return table.writeRouterSolicitation(into: &writer)
      }
    }
    precondition(written, "a router solicitation fits its frame")
    return bytes
  }
  public mutating func receiveAdvertisement(
    _ bytes: [UInt8], at now: UInt64,
    allowRouter: ([UInt8], [UInt8]) -> Bool
  ) -> Bool {
    withTable { table, identifiers in
      bytes.withPacketBytes {
        table.receiveAdvertisement($0, at: now, identifiers: &identifiers) {
          allowRouter($0.bytes, $1.bytes)
        }
      }
    }
  }
  public mutating func defaultRouters(at now: UInt64) -> [[UInt8]] {
    withTable { table, identifiers in
      guard table.advance(to: now, identifiers: &identifiers) else { return [] }
      return (0..<table.routerCount).compactMap { table.router(at: $0)?.bytes }
    }
  }
  public mutating func addresses(at now: UInt64) -> [([UInt8], AddressUse)] {
    configured(at: now).map { ($0.address, $0.use) }
  }
  /// Every configured address, in the order they were made.
  public mutating func configured(at now: UInt64) -> [ConfiguredAddress] {
    withTable { table, identifiers in
      guard table.advance(to: now, identifiers: &identifiers) else { return [] }
      return (0..<table.addressCount).compactMap { table.address(at: $0, now: now) }.map {
        ConfiguredAddress(address: $0.address.bytes, use: $0.use, temporary: $0.temporary)
      }
    }
  }
  public mutating func probeTentative(at now: UInt64, send: ([UInt8]) -> Bool) -> Bool {
    var frame = [UInt8](repeating: 0, count: RouterDiscoveryTable.frameBytes)
    return withTable { table, identifiers in
      frame.withUnsafeMutableBytes {
        var writer = PacketWriter($0)
        return table.probeTentative(at: now, identifiers: &identifiers, into: &writer) { written in
          send((0..<written.count).map { written[$0] })
        }
      }
    }
  }
  public mutating func observeConflict(_ b: [UInt8], at now: UInt64) -> Bool {
    withTable { table, identifiers in
      b.withPacketBytes { table.observeConflict($0, at: now, identifiers: &identifiers) }
    }
  }
}

// MARK: - Group membership (array form of GroupMembership.swift)

/// `GroupMembershipTable` holding its own words, with array addresses and
/// packets. It grows when every group slot is taken, so a join is refused
/// only for an address that is not a group of the family.
public struct GroupMembership {
  public enum Message: Equatable {
    /// A complete report packet the interface must transmit. `group` is the
    /// first group the packet reports.
    case report(group: [UInt8], packet: [UInt8])
    /// A complete packet saying the host stopped listening to `group`.
    case leave(group: [UInt8], packet: [UInt8])
  }
  public typealias Version = GroupVersion
  private var words: [UInt64]
  private let family: IpFamily
  private let seed = UInt64.random(in: 0...UInt64.max)
  private static let sources = 1024

  public init?(family: IpFamily, source: [UInt8]) {
    guard let address = NetAddress(source), address.family == family,
      let needed = GroupMembershipTable.storageWords(capacity: 16, sources: Self.sources)
    else { return nil }
    var words = [UInt64](repeating: 0, count: needed)
    let seed = seed
    let formatted = words.withUnsafeMutableBufferPointer {
      GroupMembershipTable(
        formatting: $0, family: family, source: address, capacity: 16, sources: Self.sources,
        seed: seed) != nil
    }
    guard formatted else { return nil }
    self.words = words
    self.family = family
  }
  private mutating func withTable<R>(_ body: (GroupMembershipTable) -> R) -> R {
    words.withUnsafeMutableBufferPointer { body(GroupMembershipTable(attaching: $0)!) }
  }
  /// Attach for an operation that only reads, without copying the words.
  private func read<R>(_ body: (GroupMembershipTable) -> R) -> R {
    words.withUnsafeBufferPointer {
      body(GroupMembershipTable(attaching: UnsafeMutableBufferPointer(mutating: $0))!)
    }
  }
  /// Run one operation with a packet buffer, gathering what it emits.
  private mutating func emitting(
    _ body: (
      GroupMembershipTable, UnsafeMutableRawBufferPointer,
      (GroupMessage, NetAddress, PacketBytes) -> Void
    ) -> Void
  ) -> [Message] {
    var out: [Message] = []
    var scratch = [UInt8](repeating: 0, count: GroupMembershipTable.packetBytes(family))
    withTable { table in
      scratch.withUnsafeMutableBytes { buffer in
        body(table, buffer) { kind, group, packet in
          let bytes = (0..<packet.count).map { packet[$0] }
          out.append(
            kind == .report
              ? .report(group: group.bytes, packet: bytes)
              : .leave(group: group.bytes, packet: bytes))
        }
      }
    }
    return out
  }
  /// Interface source address: primary IPv4 or link-local IPv6.
  public var source: [UInt8] { read { $0.source.bytes } }
  /// Joined group addresses, in join order.
  public var membership: [[UInt8]] {
    var groups: [[UInt8]] = []
    read { $0.forEachGroup { groups.append($0.bytes) } }
    return groups
  }
  public var isEmpty: Bool { read { $0.isEmpty } }
  public func isIdle(at now: UInt64) -> Bool { read { $0.isIdle(at: now) } }
  public func version(at now: UInt64) -> Version { read { $0.version(at: now) } }
  public var robustness: Int { read { $0.robustness } }
  public var nextDeadline: UInt64? { read { $0.nextDeadline } }
  @discardableResult
  public mutating func setSource(_ address: [UInt8]) -> Bool {
    guard let address = NetAddress(address) else { return false }
    return withTable { $0.setSource(address) }
  }
  /// Double the group slots and move the table into the new words.
  private mutating func grow() {
    let capacity = withTable { $0.capacity } * 2
    var larger = [UInt64](
      repeating: 0,
      count: GroupMembershipTable.storageWords(capacity: capacity, sources: Self.sources)!)
    let source = withTable { $0.source }
    let seed = seed
    let family = family
    withTable { table in
      larger.withUnsafeMutableBufferPointer {
        let other = GroupMembershipTable(
          formatting: $0, family: family, source: source, capacity: capacity,
          sources: Self.sources, seed: seed)!
        precondition(table.move(into: other))
      }
    }
    words = larger
  }
  public mutating func join(
    _ group: [UInt8], at now: UInt64, random: (UInt64) -> UInt64
  ) -> [Message] {
    guard let address = NetAddress(group) else { return [] }
    var full = false
    let out = emitting { table, scratch, emit in
      full = table.join(address, at: now, scratch: scratch, random: random, emit: emit) == .full
    }
    guard full else { return out }
    grow()
    return emitting { table, scratch, emit in
      table.join(address, at: now, scratch: scratch, random: random, emit: emit)
    }
  }
  public mutating func leave(
    _ group: [UInt8], at now: UInt64, random: (UInt64) -> UInt64
  ) -> [Message] {
    guard let address = NetAddress(group) else { return [] }
    return emitting { table, scratch, emit in
      table.leave(address, at: now, scratch: scratch, random: random, emit: emit)
    }
  }
  public mutating func forget(_ group: [UInt8]) {
    guard let address = NetAddress(group) else { return }
    withTable { $0.forget(address) }
  }
  /// One IGMP/MLD packet received on this interface. A query's answer is
  /// owed later, so nothing is transmitted from here.
  public mutating func input(
    _ packet: [UInt8], at now: UInt64, random: (UInt64) -> UInt64
  ) -> [Message] {
    withTable { table in packet.withPacketBytes { table.input($0, at: now, random: random) } }
    return []
  }
  public mutating func timer(at now: UInt64) -> [Message] {
    emitting { table, scratch, emit in table.timer(at: now, scratch: scratch, emit: emit) }
  }
}


// MARK: - Pump multicast membership ownership

/// The hosted owner of one family of a pump's interface membership tables
/// (decision NET-160). Kernel composition measures `GroupMembershipSet`
/// beside the interface geometry whose control state it can hold; this owner
/// retains exactly those measured words instead of growing one hosted table
/// whenever another group is joined.
final class GroupMembershipSetStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let set: GroupMembershipSet

  init?(family: IpFamily, interfaces: Int, groups: Int, sources: Int, seed: UInt64) {
    guard let needed = GroupMembershipSet.storageWords(
      interfaces: interfaces, groups: groups, sources: sources)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard
      let set = GroupMembershipSet(
        formatting: words, family: family, interfaces: interfaces, groups: groups,
        sources: sources, seed: seed)
    else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.set = set
  }

  deinit { words.deallocate() }
}

/// Fixed wire-side multicast control memory of one pump. A worker serves one
/// interface generation and passes one; direct hosted compositions pass the
/// number of interfaces they really serve. Group capacity is explicit because
/// fixed memory can never stay consistent with an unlimited number of distinct
/// joined groups. One scratch frame is shared by the serialized pump: control
/// emission is synchronous and the packet is copied into egress before the
/// operation returns.
final class PumpMembershipStore {
  private let v4Store: GroupMembershipSetStore
  private let v6Store: GroupMembershipSetStore
  let scratch: UnsafeMutableRawBufferPointer

  init?(interfaces: Int, groups: Int, sources: Int, seed: UInt64) {
    guard
      let v4Store = GroupMembershipSetStore(
        family: .v4, interfaces: interfaces, groups: groups, sources: sources, seed: seed),
      let v6Store = GroupMembershipSetStore(
        family: .v6, interfaces: interfaces, groups: groups, sources: sources,
        seed: seed ^ 0x9e37_79b9_7f4a_7c15)
    else { return nil }
    self.v4Store = v4Store
    self.v6Store = v6Store
    scratch = .allocate(byteCount: GroupMembershipTable.packetBytes(.v6), alignment: 8)
  }

  deinit { scratch.deallocate() }

  func set(for family: IpFamily) -> GroupMembershipSet {
    family == .v4 ? v4Store.set : v6Store.set
  }

}

// MARK: - Neighbor runtime (array form of NdRuntime.swift)

/// `NeighborRuntime` owning its cache, its address table and its frame
/// buffer, over array addresses and frames.
public final class NdRuntime {
  public let interface: NeighborInterface
  private let cacheWords: UnsafeMutableBufferPointer<UInt64>
  private let discoveryWords: UnsafeMutableBufferPointer<UInt64>?
  private let scratch: UnsafeMutableRawBufferPointer
  private var core: NeighborRuntime
  private var generation: AddressGeneration

  /// `cacheKey` keys the neighbor cache's index; the composition draws it
  /// from its entropy source, so on-link senders cannot choose addresses
  /// that share one probe run.
  public init?(
    interface: NeighborInterface, cacheLimit: Int = 256, retryNs: UInt64 = 1_000_000_000,
    reachableNs: UInt64 = 30_000_000_000, identifier: [UInt8]? = nil,
    generation: AddressGeneration? = nil, cacheKey: (UInt64, UInt64) = (0, 0)
  ) {
    guard let needed = NeighborCache.storageWords(limit: cacheLimit) else { return nil }
    let cacheWords = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard
      let cache = NeighborCache(
        formatting: cacheWords, link: interface.link, limit: cacheLimit, retryNs: retryNs,
        reachableNs: reachableNs, key: cacheKey)
    else {
      cacheWords.deallocate()
      return nil
    }
    var chosen = generation
    if chosen == nil, let identifier, identifier.count == 8, identifier.contains(where: { $0 != 0 }) {
      chosen = AddressGeneration(stable: { _, _ in identifier })
    }
    var discovery: RouterDiscoveryTable?
    var discoveryWords: UnsafeMutableBufferPointer<UInt64>?
    if interface.address.count == 16, let chosen,
      let needed = RouterDiscoveryTable.storageWords(capacity: 16)
    {
      let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
      discovery = RouterDiscoveryTable(
        formatting: words, link: interface.link, capacity: 16,
        temporary: chosen.temporary.map {
          TemporaryAddressPolicy(
            preferredSeconds: $0.preferredSeconds, validSeconds: $0.validSeconds,
            desyncSeconds: $0.desyncSeconds)
        })
      if discovery == nil { words.deallocate() } else { discoveryWords = words }
    }
    guard let core = NeighborRuntime(cache: cache, discovery: discovery) else {
      cacheWords.deallocate()
      discoveryWords?.deallocate()
      return nil
    }
    self.interface = interface
    self.cacheWords = cacheWords
    self.discoveryWords = discoveryWords
    self.core = core
    self.generation = chosen ?? AddressGeneration(stable: { _, _ in [] })
    scratch = .allocate(byteCount: NeighborRuntime.frameBytes, alignment: 8)
  }

  deinit {
    cacheWords.deallocate()
    discoveryWords?.deallocate()
    scratch.deallocate()
  }

  private static func array(_ frame: PacketBytes) -> [UInt8] {
    (0..<frame.count).map { frame[$0] }
  }

  /// Egress-side resolution. A `.send` frame has been handed to `emit`.
  public func resolve(_ ip: [UInt8], at now: UInt64, emit: ([UInt8]) -> Bool) -> NeighborStep {
    guard let address = NetAddress(ip) else { return .unavailable }
    var sent: [UInt8] = []
    let step = core.resolve(address, at: now, scratch: scratch) {
      sent = Self.array($0)
      return emit(sent)
    }
    switch step {
    case .send: return .send(sent)
    case .resolved(let mac): return .resolved(mac.bytes)
    case .waiting: return .waiting
    case .unavailable: return .unavailable
    }
  }

  /// Ingress demux for one Ethernet frame; true means it was consumed.
  public func inputFrame(
    _ frame: [UInt8], at now: UInt64,
    allowRouter: ([UInt8], [UInt8]) -> Bool = { _, _ in true },
    emit: ([UInt8]) -> Bool
  ) -> Bool {
    frame.withPacketBytes {
      core.inputFrame(
        $0, at: now, identifiers: &generation, scratch: scratch,
        allowRouter: { allowRouter($0.bytes, $1.bytes) }, emit: { emit(Self.array($0)) })
    }
  }

  /// Install non-confirming neighbor evidence for the Ethernet link's
  /// redirect runtime access. Array API users ordinarily receive this
  /// through `EthernetLink` rather than calling it directly.
  @discardableResult
  func learn(_ ip: NetAddress, mac: LinkAddress, at now: UInt64) -> Bool {
    core.learn(ip, mac: mac, at: now)
  }

  @discardableResult
  public func startRouterSolicitations(at now: UInt64, delayNs: UInt64 = 0) -> UInt64? {
    core.startRouterSolicitations(at: now, delayNs: delayNs)
  }

  /// Timer service; the next nanosecond deadline, nil when nothing is
  /// outstanding.
  public func service(at now: UInt64, emit: ([UInt8]) -> Bool) -> UInt64? {
    core.service(at: now, identifiers: &generation, scratch: scratch) { emit(Self.array($0)) }
  }

  public func confirmReachability(_ ip: [UInt8], at now: UInt64) -> Bool {
    guard let address = NetAddress(ip) else { return false }
    return core.confirmReachability(address, at: now)
  }

  public func neighborDeadline() -> UInt64? { core.neighborDeadline() }

  public func routerSolicitation() -> [UInt8]? {
    var out = PacketWriter(scratch)
    return core.writeRouterSolicitation(into: &out) ? Self.array(out.written) : nil
  }

  public func defaultRouters(at now: UInt64) -> [[UInt8]] {
    var routers: [[UInt8]] = []
    core.forEachRouter(at: now, identifiers: &generation) { routers.append($0.bytes) }
    return routers
  }
  public func addresses(at now: UInt64) -> [([UInt8], AddressUse)] {
    configured(at: now).map { ($0.address, $0.use) }
  }
  /// The configured addresses with whether each is temporary.
  public func configured(at now: UInt64) -> [ConfiguredAddress] {
    var found: [ConfiguredAddress] = []
    core.forEachAddress(at: now, identifiers: &generation) {
      found.append(ConfiguredAddress(address: $0.address.bytes, use: $0.use, temporary: $0.temporary))
    }
    return found
  }
}

// MARK: - MPTCP data planes (growing forms of MptcpData.swift)

/// `MpSendStream` owning its ring and words, both growing as needed, over
/// collections. The unfreed bytes are kept in one piece, so a chunk is
/// bounded only by its limit.
public struct MpSendPlane {
  private var core: MpSendStream
  private var ring: [UInt8]
  private var words: [UInt64]
  public init(idsn: UInt64) {
    core = MpSendStream(idsn: idsn, capacity: 256, maxChunks: 8)!
    ring = [UInt8](repeating: 0, count: 256)
    words = [UInt64](repeating: 0, count: MpSendStream.storageWords(maxChunks: 8)!)
  }
  var base: UInt64 { core.base }
  /// Unfreed connection-level payload bytes.
  public var bufferedBytes: Int { core.bufferedBytes }

  private mutating func withStorage<R>(
    _ body: (inout MpSendStream, UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> R
  ) -> R {
    var core = self.core
    var ring: [UInt8] = []
    var words: [UInt64] = []
    swap(&ring, &self.ring)
    swap(&words, &self.words)
    let result = ring.withUnsafeMutableBytes { bytes in
      words.withUnsafeMutableBufferPointer { body(&core, bytes, $0) }
    }
    swap(&ring, &self.ring)
    swap(&words, &self.words)
    self.core = core
    return result
  }
  /// Move to storage of at least these sizes.
  private mutating func grow(capacity: Int, maxChunks: Int) {
    var newRing = [UInt8](repeating: 0, count: capacity)
    var newWords = [UInt64](repeating: 0, count: MpSendStream.storageWords(maxChunks: maxChunks)!)
    let moved = withStorage { core, ring, words in
      newRing.withUnsafeMutableBytes { bytes in
        newWords.withUnsafeMutableBufferPointer {
          core.move(from: ring, words, into: bytes, $0, capacity: capacity, maxChunks: maxChunks)
        }
      }
    }
    precondition(moved, "a larger send plane holds the smaller one's data")
    ring = newRing
    words = newWords
  }
  /// Append connection-level data. Nothing may be written after the fin.
  public mutating func write<C: Collection>(_ data: C) -> Bool where C.Element == UInt8 {
    let bytes = Array(data)
    if bytes.count > core.linearRoom {
      var capacity = core.capacity
      while capacity < 2 * (core.bufferedBytes + bytes.count) { capacity *= 2 }
      grow(capacity: capacity, maxChunks: core.maxChunks)
    }
    return withStorage { core, ring, words in
      bytes.withPacketBytes { core.write($0, ring: ring, words: words) }
    }
  }
  public mutating func writeFin() -> Bool { core.writeFin() }
  public mutating func schedule(subflow: UInt64, limit: Int, allowFinOnPayload: Bool = true)
    -> (MpMapping, ArraySlice<UInt8>)?
  {
    if core.issuedChunks == core.maxChunks {
      grow(capacity: core.capacity, maxChunks: 2 * core.maxChunks)
    }
    return withStorage { core, ring, words in
      core.schedule(
        subflow: subflow, limit: limit, allowFinOnPayload: allowFinOnPayload, ring: ring,
        words: words
      ).map { mapping, payload in (mapping, (0..<payload.count).map { payload[$0] }[...]) }
    }
  }
  func canShortenUnsent(_ mapping: MpMapping, to limit: Int) -> Bool {
    words.withUnsafeBufferPointer {
      // Invariant: the query only reads the words.
      core.canShortenUnsent(mapping, to: limit, words: UnsafeMutableBufferPointer(mutating: $0))
    }
  }
  mutating func shortenUnsent(_ mapping: MpMapping, to limit: Int) -> MpMapping? {
    withStorage { core, _, words in core.shortenUnsent(mapping, to: limit, words: words) }
  }
  /// Record subflow-level acknowledgment of one issued chunk; its payload
  /// bytes the first time.
  @discardableResult
  public mutating func chunkSubflowAcknowledged(dsn: UInt64, subflow: UInt64) -> Int? {
    withStorage { core, _, words in
      core.chunkSubflowAcknowledged(dsn: dsn, subflow: subflow, words: words)
    }
  }
  @discardableResult
  public mutating func dataAck(_ value: UInt64) -> Bool {
    withStorage { core, _, words in core.dataAck(value, words: words) }
  }
  public mutating func subflowFailed(_ subflow: UInt64) {
    withStorage { core, _, words in core.subflowFailed(subflow, words: words) }
  }
  public var unacknowledgedTip: UInt64? { core.unacknowledgedTip }
  public var nextDataSequence: UInt64 { core.nextDataSequence }
  public mutating func beginInfiniteFallback() {
    withStorage { core, _, words in core.beginInfiniteFallback(words: words) }
  }
}

/// `MpReceiveStream` owning its ring and runs, over array slices. The ring
/// is made when payload first arrives out of order, as large as the
/// largest `capacity` given so far.
public struct MpReceivePlane {
  private var core: MpReceiveStream
  private var ring: [UInt8] = []
  private var runs: [UInt64]
  public init(idsn: UInt64) {
    core = MpReceiveStream(idsn: idsn, capacity: 0, maxRuns: 32)!
    runs = [UInt64](repeating: 0, count: 32)
  }
  var tip: UInt64 { core.tip }
  var finReceived: Bool { core.finReceived }
  /// The cumulative data acknowledgment for the next outgoing DSS option.
  public var dataAck: UInt64 { core.dataAck }
  /// Payload held out of order in the reassembly ring. The words are only
  /// read; the mutable view is the storage form the core already takes.
  var heldBytes: Int {
    runs.withUnsafeBufferPointer {
      core.heldBytes(runs: UnsafeMutableBufferPointer(mutating: $0))
    }
  }
  /// True when this mapping carries the next ordered byte.
  func coversTip(dsn: UInt64, length: Int) -> Bool {
    core.coversTip(dsn: dsn, length: length)
  }
  /// Payload bytes in this mapping not already settled or held.
  func uncoveredPayloadBytes(dsn: UInt64, length: Int) -> Int {
    runs.withUnsafeBufferPointer {
      core.uncoveredPayloadBytes(
        dsn: dsn, length: length, runs: UnsafeMutableBufferPointer(mutating: $0))
    }
  }

  private mutating func withStorage<R>(
    _ body: (inout MpReceiveStream, UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> R
  ) -> R {
    var core = self.core
    var ring: [UInt8] = []
    var runs: [UInt64] = []
    swap(&ring, &self.ring)
    swap(&runs, &self.runs)
    let result = ring.withUnsafeMutableBytes { bytes in
      runs.withUnsafeMutableBufferPointer { body(&core, bytes, $0) }
    }
    swap(&ring, &self.ring)
    swap(&runs, &self.runs)
    self.core = core
    return result
  }
  mutating func discardHeld(from position: UInt64) {
    withStorage { core, _, runs in core.discardHeld(from: position, runs: runs) }
  }
  /// Ingest one mapping whose bytes the caller delivers itself; true when
  /// this call completes the DATA_FIN.
  @discardableResult
  mutating func receive(dsn: UInt64, payload: PacketBytes, dataFin: Bool, capacity: Int) -> Bool {
    grow(to: capacity, for: dsn)
    return withStorage { core, ring, runs in
      core.receive(dsn: dsn, payload: payload, dataFin: dataFin, ring: ring, runs: runs) { _ in }
    }
  }
  private mutating func grow(to capacity: Int, for dsn: UInt64) {
    if capacity > core.capacity, Int64(bitPattern: dsn &- core.tip) > 0 {
      var newRing = [UInt8](repeating: 0, count: capacity)
      let moved = withStorage { core, ring, runs in
        newRing.withUnsafeMutableBytes {
          core.move(from: ring, into: $0, capacity: capacity, runs: runs)
        }
      }
      if moved { ring = newRing }
    }
  }
  /// Ingest one mapping; true when this call completes the DATA_FIN.
  @discardableResult
  public mutating func receive(
    dsn: UInt64, payload: ArraySlice<UInt8>, dataFin: Bool, capacity: Int,
    emit: (ArraySlice<UInt8>) -> Void
  ) -> Bool {
    grow(to: capacity, for: dsn)
    return withStorage { core, ring, runs in
      payload.withUnsafeBytes {
        core.receive(
          dsn: dsn, payload: PacketBytes($0), dataFin: dataFin, ring: ring, runs: runs
        ) { piece in emit((0..<piece.count).map { piece[$0] }[...]) }
      }
    }
  }
}

// MARK: - MPTCP session scheduler (growing form of MpScheduler.swift)

/// `MpSendSchedule` owning its storage, all of it growing as needed, over
/// collections. A backup marking given before its subflow registers is
/// kept for it.
public struct MpScheduler {
  private var core: MpSendSchedule
  private var ring: [UInt8]
  private var words: [UInt64]
  private var paths = [LiaPath](repeating: LiaPath(), count: 4)
  private var flights = [UInt64](repeating: 0, count: MpScheduleStorage.flightWords(subflows: 4))
  private var early: Set<UInt64> = []

  public init(idsn: UInt64) {
    core = MpSendSchedule(idsn: idsn, capacity: 256, maxChunks: 8)!
    ring = [UInt8](repeating: 0, count: 256)
    words = [UInt64](repeating: 0, count: MpSendStream.storageWords(maxChunks: 8)!)
  }

  private mutating func withStorage<R>(_ body: (inout MpSendSchedule, MpScheduleStorage) -> R) -> R {
    var core = self.core
    var ring: [UInt8] = []
    var words: [UInt64] = []
    var paths: [LiaPath] = []
    var flights: [UInt64] = []
    swap(&ring, &self.ring)
    swap(&words, &self.words)
    swap(&paths, &self.paths)
    swap(&flights, &self.flights)
    let result = ring.withUnsafeMutableBytes { ring in
      words.withUnsafeMutableBufferPointer { words in
        paths.withUnsafeMutableBufferPointer { paths in
          flights.withUnsafeMutableBufferPointer { flights in
            body(&core, MpScheduleStorage(ring: ring, words: words, paths: paths, flights: flights))
          }
        }
      }
    }
    swap(&ring, &self.ring)
    swap(&words, &self.words)
    swap(&paths, &self.paths)
    swap(&flights, &self.flights)
    self.core = core
    return result
  }
  /// For queries: nothing is written through the storage.
  private func reading<R>(_ body: (MpSendSchedule, MpScheduleStorage) -> R) -> R {
    ring.withUnsafeBytes { ring in
      words.withUnsafeBufferPointer { words in
        paths.withUnsafeBufferPointer { paths in
          flights.withUnsafeBufferPointer { flights in
            body(
              core,
              MpScheduleStorage(
                ring: UnsafeMutableRawBufferPointer(mutating: ring),
                words: UnsafeMutableBufferPointer(mutating: words),
                paths: UnsafeMutableBufferPointer(mutating: paths),
                flights: UnsafeMutableBufferPointer(mutating: flights)))
          }
        }
      }
    }
  }
  private mutating func grow(capacity: Int, maxChunks: Int) {
    var newRing = [UInt8](repeating: 0, count: capacity)
    var newWords = [UInt64](repeating: 0, count: MpSendStream.storageWords(maxChunks: maxChunks)!)
    let moved = withStorage { core, storage in
      newRing.withUnsafeMutableBytes { bytes in
        newWords.withUnsafeMutableBufferPointer {
          core.moveStream(from: storage, into: bytes, $0, capacity: capacity, maxChunks: maxChunks)
        }
      }
    }
    precondition(moved, "a larger send plane holds the smaller one's data")
    ring = newRing
    words = newWords
  }
  private mutating func growChunksWhenFull() {
    if core.stream.issuedChunks == core.stream.maxChunks {
      grow(capacity: core.stream.capacity, maxChunks: 2 * core.stream.maxChunks)
    }
  }

  public mutating func addSubflow(_ id: UInt64, mss: UInt64) {
    if !withStorage({ core, storage in core.addSubflow(id, mss: mss, storage) }) {
      paths.append(contentsOf: [LiaPath](repeating: LiaPath(), count: paths.count))
      flights.append(contentsOf: [UInt64](repeating: 0, count: flights.count))
      let added = withStorage { core, storage in core.addSubflow(id, mss: mss, storage) }
      precondition(added, "doubled subflow storage holds every subflow plus one")
    }
    if early.remove(id) != nil { withStorage { core, storage in _ = core.setBackup(id, true, storage) } }
  }
  public mutating func removeSubflow(_ id: UInt64) {
    early.remove(id)
    withStorage { core, storage in core.removeSubflow(id, storage) }
  }
  public mutating func setBackup(_ id: UInt64, _ isBackup: Bool) {
    if withStorage({ core, storage in core.setBackup(id, isBackup, storage) }) { return }
    if isBackup { early.insert(id) } else { early.remove(id) }
  }
  public func isBackup(_ id: UInt64) -> Bool {
    early.contains(id) || reading { core, storage in core.isBackup(id, storage) }
  }
  public mutating func subflowCongestion(_ id: UInt64) {
    withStorage { core, storage in core.subflowCongestion(id, storage) }
  }
  public mutating func subflowRecoveryEnd(_ id: UInt64) {
    withStorage { core, storage in core.subflowRecoveryEnd(id, storage) }
  }
  public mutating func subflowTimeout(_ id: UInt64) {
    withStorage { core, storage in core.subflowTimeout(id, storage) }
  }
  public mutating func subflowRtt(_ id: UInt64, nanoseconds: UInt64) {
    withStorage { core, storage in core.subflowRtt(id, nanoseconds: nanoseconds, storage) }
  }
  public mutating func subflowAcknowledged(_ id: UInt64, bytes: UInt64) {
    withStorage { core, storage in core.subflowAcknowledged(id, bytes: bytes, storage) }
  }
  public mutating func windowAssignment(limit: Int)
    -> (subflow: UInt64, mapping: MpMapping, payload: ArraySlice<UInt8>)?
  {
    growChunksWhenFull()
    return withStorage { core, storage in
      core.windowAssignment(limit: limit, storage).map { subflow, mapping, payload in
        (subflow, mapping, (0..<payload.count).map { payload[$0] }[...])
      }
    }
  }
  /// Append connection-level data. False after the fin.
  @discardableResult
  public mutating func write<C: Collection>(_ data: C) -> Bool where C.Element == UInt8 {
    let bytes = Array(data)
    if bytes.count > core.stream.linearRoom {
      var capacity = core.stream.capacity
      while capacity < 2 * (core.bufferedBytes + bytes.count) { capacity *= 2 }
      grow(capacity: capacity, maxChunks: core.stream.maxChunks)
    }
    return withStorage { core, storage in bytes.withPacketBytes { core.write($0, storage) } }
  }
  @discardableResult
  public mutating func writeFin() -> Bool { core.writeFin() }
  public mutating func assignment(subflow: UInt64, limit: Int, allowFinOnPayload: Bool = true)
    -> (mapping: MpMapping, payload: ArraySlice<UInt8>)?
  {
    growChunksWhenFull()
    return withStorage { core, storage in
      core.assignment(
        subflow: subflow, limit: limit, allowFinOnPayload: allowFinOnPayload, storage
      ).map { mapping, payload in (mapping, (0..<payload.count).map { payload[$0] }[...]) }
    }
  }
  func canShortenUnsent(_ mapping: MpMapping, to limit: Int) -> Bool {
    reading { core, storage in core.canShortenUnsent(mapping, to: limit, storage) }
  }
  mutating func shortenUnsent(_ mapping: MpMapping, to limit: Int) -> MpMapping? {
    withStorage { core, storage in core.shortenUnsent(mapping, to: limit, storage) }
  }
  public mutating func chunkAcknowledged(dsn: UInt64, subflow: UInt64) {
    withStorage { core, storage in core.chunkAcknowledged(dsn: dsn, subflow: subflow, storage) }
  }
  @discardableResult
  public mutating func dataAck(_ value: UInt64) -> Bool {
    withStorage { core, storage in core.dataAck(value, storage) }
  }
  public mutating func subflowFailed(_ subflow: UInt64) {
    withStorage { core, storage in core.subflowFailed(subflow, storage) }
  }
  public var bufferedBytes: Int { core.bufferedBytes }
  public var nextDataSequence: UInt64 { core.nextDataSequence }
  public mutating func beginInfiniteFallback() {
    withStorage { core, storage in core.beginInfiniteFallback(storage) }
  }
  public var unacknowledgedTip: UInt64? { core.unacknowledgedTip }
  public func coupledCwnd(_ id: UInt64) -> UInt64? {
    reading { core, storage in core.coupledCwnd(id, storage) }
  }
  public var scaledAlpha: UInt64 { core.scaledAlpha }
}

// MARK: - MPTCP session (growing form of MpSession.swift)

/// `MpSessionTable` owning its records, which grow as needed, over byte
/// arrays. An address that is not 4 or 16 bytes long is refused wherever
/// it is given.
public struct MpSession {
  /// One subflow's identity within the session.
  public struct Subflow: Equatable {
    public let local: [UInt8], remote: [UInt8]
    public let localPort: UInt16, remotePort: UInt16
    public let localAddressId: UInt8?, remoteAddressId: UInt8?
    public let active: Bool
  }

  /// An authenticated address and the port to use when joining it.
  public struct PeerAdvertisement: Equatable {
    public let address: [UInt8]
    public let port: UInt16
  }

  public typealias Role = MpSessionTable.Role

  private var core: MpSessionTable
  private var words = [UInt64](repeating: 0, count: MpSessionTable.storageWords(records: 8))

  public init(
    role: Role, localKey: UInt64, peerKey: UInt64, entropy: UInt64,
    checksumRequired: Bool = false
  ) {
    core = MpSessionTable(
      role: role, localKey: localKey, peerKey: peerKey, entropy: entropy,
      checksumRequired: checksumRequired)
  }

  public var role: Role { core.role }
  public var localKey: UInt64 { core.localKey }
  public var peerKey: UInt64 { core.peerKey }
  public var checksumRequired: Bool { core.checksumRequired }
  public var receiverToken: UInt32 { core.receiverToken }
  public var localIdsn: UInt64 { core.localIdsn }
  public var peerIdsn: UInt64 { core.peerIdsn }
  public var peerToken: UInt32 { core.peerToken }
  public var subflowCount: Int { core.subflowCount }

  /// Run a change with room for whatever it adds: no operation adds more
  /// records than there are plus a few.
  private mutating func change<R>(
    _ body: (inout MpSessionTable, UnsafeMutableBufferPointer<UInt64>) -> R
  ) -> R {
    let capacity = words.count / MpSessionTable.recordWords
    if capacity - core.recordCount < core.recordCount + 4 {
      words.append(contentsOf: [UInt64](repeating: 0, count: words.count + 4 * MpSessionTable.recordWords))
    }
    var core = self.core
    let result = words.withUnsafeMutableBufferPointer { body(&core, $0) }
    self.core = core
    return result
  }
  /// For queries: nothing is written through the words.
  private func reading<R>(_ body: (MpSessionTable, UnsafeMutableBufferPointer<UInt64>) -> R) -> R {
    words.withUnsafeBufferPointer { body(core, UnsafeMutableBufferPointer(mutating: $0)) }
  }

  /// Token lookup closure in the exact shape TcpListener's multipathJoin
  /// parameter consumes.
  public func joinLookup() -> (UInt32) -> (localKey: UInt64, peerKey: UInt64)? {
    let core = self.core
    return { core.keys(forToken: $0) }
  }
  public mutating func drawNonce() -> UInt32? { core.drawNonce() }

  @discardableResult
  public mutating func setInitialLocalAddress(_ address: [UInt8]) -> Bool {
    guard let address = NetAddress(address) else { return false }
    return change { core, words in core.setInitialLocalAddress(address, words) }
  }
  mutating func restrictPeerSourceJoins(address: [UInt8], port: UInt16) {
    guard let address = NetAddress(address) else { return }
    core.restrictPeerSourceJoins(address: address, port: port)
  }
  func permitsPeerJoin(address: [UInt8], port: UInt16) -> Bool {
    guard let address = NetAddress(address) else { return false }
    return reading { core, words in core.permitsPeerJoin(address: address, port: port, words) }
  }
  mutating func reserveLocalAddress(_ address: [UInt8], id: UInt8) -> Bool {
    guard let address = NetAddress(address) else { return false }
    return change { core, words in core.reserveLocalAddress(address, id: id, words) }
  }
  mutating func joinParameters(localAddress: [UInt8]) -> (nonce: UInt32, addressId: UInt8)? {
    guard let address = NetAddress(localAddress) else { return nil }
    return change { core, words in core.joinParameters(localAddress: address, words) }
  }
  public mutating func joinInitiator(localAddress: [UInt8], backup: Bool = false)
    -> (handshake: MpJoinHandshake, addressId: UInt8)?
  {
    guard let address = NetAddress(localAddress) else { return nil }
    return change { core, words in
      core.joinInitiator(localAddress: address, backup: backup, words)
    }
  }
  @discardableResult
  public mutating func attach(_ subflow: Subflow) -> Bool {
    guard let local = NetAddress(subflow.local), let remote = NetAddress(subflow.remote) else {
      return false
    }
    let tuple = MpSubflowTuple(
      local: local, remote: remote, localPort: subflow.localPort,
      remotePort: subflow.remotePort, localAddressId: subflow.localAddressId,
      remoteAddressId: subflow.remoteAddressId, active: subflow.active)
    return change { core, words in core.attach(tuple, words) }
  }
  var subflows: [Subflow] {
    var all: [Subflow] = []
    reading { core, words in
      core.forEachSubflow(words) {
        all.append(
          Subflow(
            local: $0.local.bytes, remote: $0.remote.bytes, localPort: $0.localPort,
            remotePort: $0.remotePort, localAddressId: $0.localAddressId,
            remoteAddressId: $0.remoteAddressId, active: $0.active))
      }
    }
    return all
  }
  public func observedPeerAddresses(for id: UInt8) -> [[UInt8]] {
    var all: [[UInt8]] = []
    reading { core, words in core.forEachObservedPeerAddress(for: id, words) { all.append($0.bytes) } }
    return all
  }
  public func advertisedPeerAddresses(for id: UInt8) -> [PeerAdvertisement] {
    var all: [PeerAdvertisement] = []
    reading { core, words in
      core.forEachAdvertisedPeerAddress(for: id, words) {
        all.append(PeerAdvertisement(address: $0.bytes, port: $1))
      }
    }
    return all
  }
  mutating func recordPeerAdvertisement(
    id: UInt8, address: [UInt8], port: UInt16?, sourcePort: UInt16
  ) -> Bool {
    guard let address = NetAddress(address) else { return false }
    return change { core, words in
      core.recordPeerAdvertisement(
        id: id, address: address, port: port, sourcePort: sourcePort, words)
    }
  }
  mutating func withdrawPeerAddress(id: UInt8) -> Bool {
    change { core, words in core.withdrawPeerAddress(id: id, words) }
  }
  @discardableResult
  public mutating func detach(local: [UInt8], remote: [UInt8], localPort: UInt16, remotePort: UInt16)
    -> Bool
  {
    guard let local = NetAddress(local), let remote = NetAddress(remote) else { return false }
    return change { core, words in
      core.detach(local: local, remote: remote, localPort: localPort, remotePort: remotePort, words)
    }
  }

  /// The exact table core — keys, role, checksum decision, nonce draws and
  /// withdrawal history — with its live records copied into memory of
  /// `records` fixed capacity (decision NET-129). Live records are packed
  /// in the first `recordCount` slots of the growing words, so the copy
  /// loses nothing the table knows. Nil when the live records exceed the
  /// fixed capacity: a pipe adopts sessions at birth, where the count is
  /// the initial local address at most, so a refusal is owner-memory
  /// geometry damage rather than wire pressure.
  func frozen(records capacity: Int) -> (core: MpSessionTable, words: [UInt64])? {
    guard core.recordCount <= capacity else { return nil }
    var frozen = [UInt64](repeating: 0, count: MpSessionTable.storageWords(records: capacity))
    let live = core.recordCount * MpSessionTable.recordWords
    if live > 0 { frozen.replaceSubrange(0..<live, with: words.prefix(live)) }
    return (core, frozen)
  }
}

/// Registry for hosts holding multiple sessions: the token-indexed lookup
/// listeners actually consume. One host may serve many multipath sessions
/// on the same port; the registry fans the token out to the right one.
public struct MpSessionRegistry {
  private var entries: [UInt32: (localKey: UInt64, peerKey: UInt64)] = [:]
  public init() {}
  /// Register a session's token binding. False when the token collides —
  /// the session cannot be joined on this host until the collision
  /// resolves (RFC 8684 §3.2 leaves the host free to refuse).
  @discardableResult
  public mutating func register(_ session: MpSession) -> Bool {
    let token = session.receiverToken
    guard entries[token] == nil else { return false }
    entries[token] = (localKey: session.localKey, peerKey: session.peerKey)
    return true
  }
  public mutating func unregister(_ session: MpSession) {
    entries.removeValue(forKey: session.receiverToken)
  }
  /// The lookup closure in listener shape.
  public func lookup() -> (UInt32) -> (localKey: UInt64, peerKey: UInt64)? {
    let table = entries
    return { token in table[token] }
  }
  public var count: Int { entries.count }
}

/// The binding of a datagram endpoint over array addresses, owning the
/// words its groups and posted receives live in. Every decision is
/// `DatagramBinding`'s.
public struct UdpEndpoint: Equatable {
  public let process: UInt64
  public let family: IpFamily
  public let port: UInt16
  public let limit: Int
  public var local: [UInt8] = []
  public var peer: [UInt8] = []
  public var peerPort: UInt16 = 0
  public var interfaceId: UInt64 = 0
  public var multicastTtl: UInt8 = 1
  public var multicastLoop = true
  public var dualStack = false
  public internal(set) var closed: Bool = false
  /// Empty until the first join and the first post.
  private var groupWords: [UInt64] = []
  private var postWords: [UInt64] = []

  public init(process: UInt64, family: IpFamily, port: UInt16, limit: Int) {
    self.process = process
    self.family = family
    self.port = port
    self.limit = limit
  }

  /// What a bound array spells: no binding for an empty or all-zero one,
  /// an address, or nil for bytes that are no address and match nothing.
  private static func bound(_ bytes: [UInt8]) -> NetAddress?? {
    if bytes.allSatisfy({ $0 == 0 }) { return .some(nil) }
    guard let address = NetAddress(bytes) else { return nil }
    return address
  }

  /// The binding these fields spell; nil when an address is malformed.
  var binding: DatagramBinding? {
    guard let local = Self.bound(local), let peer = Self.bound(peer) else { return nil }
    var binding = DatagramBinding(process: process, family: family, port: port)
    binding.local = local
    binding.peer = peer
    binding.peerPort = peerPort
    binding.interfaceId = interfaceId
    binding.multicastTtl = multicastTtl
    binding.multicastLoop = multicastLoop
    binding.dualStack = dualStack
    binding.closed = closed
    return binding
  }

  private func withGroups<R>(_ body: (DatagramGroups?) -> R) -> R {
    groupWords.withUnsafeBufferPointer {
      body(DatagramGroups(attaching: UnsafeMutableBufferPointer(mutating: $0)))
    }
  }

  private func withPosts<R>(_ body: (ReceivePosts?) -> R) -> R {
    postWords.withUnsafeBufferPointer {
      body(ReceivePosts(attaching: UnsafeMutableBufferPointer(mutating: $0)))
    }
  }

  /// Multicast groups joined on this endpoint, in join order.
  public var groups: [[UInt8]] {
    withGroups { list in
      guard let list else { return [] }
      return (0..<list.count).map { list.group(at: $0).bytes }
    }
  }

  /// Whether this endpoint currently holds `group`, without copying the
  /// membership list for an aggregate scan.
  func holdsGroup(_ group: [UInt8]) -> Bool {
    guard let address = NetAddress(group) else { return false }
    return withGroups { $0?.contains(address) ?? false }
  }

  /// The receives posted and not yet completed, oldest first.
  public var receives: [RegisteredReceive] {
    withPosts { posts in
      guard let posts else { return [] }
      return (0..<posts.count).map { posts.receive(at: $0) }
    }
  }
  public var count: Int { withPosts { $0?.count ?? 0 } }

  public mutating func post(
    _ r: RegisteredReceive, _ pinWritable: (UInt64, UInt64, UInt64, UInt32) -> Bool
  ) -> Bool {
    guard let binding else { return false }
    if postWords.isEmpty {
      guard limit > 0, let needed = ReceivePosts.storageWords(limit: limit) else { return false }
      postWords = [UInt64](repeating: 0, count: needed)
      postWords.withUnsafeMutableBufferPointer { _ = ReceivePosts(formatting: $0, limit: limit) }
    }
    return postWords.withUnsafeMutableBufferPointer {
      guard let posts = ReceivePosts(attaching: $0) else { return false }
      return binding.post(r, to: posts, pinWritable)
    }
  }

  public mutating func deliver(
    _ bytes: [UInt8], _ iface: UInt64, _ permitted: (UInt64, UInt64, [UInt8]) -> Bool,
    _ writePinned: (RegisteredReceive, [UInt8], Int, Int) -> Bool,
    _ done: (RegisteredReceive, UInt32, Bool) -> Void
  ) -> ReceiveResult {
    guard let binding else { return .noMatch }
    // Before the first post there is no ring: one of no slots decides the same.
    var none = [UInt64](repeating: 0, count: ReceivePosts.storageWords(limit: 0)!)
    let groupWords = groupWords
    func run(_ storage: UnsafeMutableBufferPointer<UInt64>) -> ReceiveResult {
      guard let posts = ReceivePosts(attaching: storage) else { return .noMatch }
      return groupWords.withUnsafeBufferPointer { words in
        bytes.withPacketBytes { view in
          binding.deliver(
            view, interface: iface, posts: posts,
            groups: DatagramGroups(attaching: UnsafeMutableBufferPointer(mutating: words)),
            { process, interface, _ in permitted(process, interface, bytes) },
            { receive, _, offset, length in writePinned(receive, bytes, offset, length) }, done)
        }
      }
    }
    return postWords.isEmpty
      ? none.withUnsafeMutableBufferPointer { run($0) }
      : postWords.withUnsafeMutableBufferPointer { run($0) }
  }

  func matches(_ d: Datagram, _ bytes: [UInt8], _ iface: UInt64) -> Bool {
    guard let binding else { return false }
    return withGroups { groups in
      bytes.withPacketBytes { binding.matches(d, $0, interface: iface, groups: groups) }
    }
  }

  public func effectiveHops(destination: [UInt8], routeHops: UInt8) -> UInt8 {
    guard let binding else { return routeHops }
    return binding.effectiveHops(destination: NetAddress(destination), routeHops: routeHops)
  }

  @discardableResult public mutating func join(_ group: [UInt8]) -> Bool {
    guard let binding, let group = NetAddress(group) else { return false }
    if groupWords.isEmpty {
      groupWords = [UInt64](repeating: 0, count: DatagramGroups.storageWords)
      groupWords.withUnsafeMutableBufferPointer {
        _ = DatagramGroups(formatting: $0, family: family)
      }
    }
    return groupWords.withUnsafeMutableBufferPointer {
      guard let groups = DatagramGroups(attaching: $0) else { return false }
      return binding.join(group, in: groups)
    }
  }

  @discardableResult public mutating func leave(_ group: [UInt8]) -> Bool {
    guard let group = NetAddress(group), !groupWords.isEmpty else { return true }
    return groupWords.withUnsafeMutableBufferPointer {
      guard let groups = DatagramGroups(attaching: $0) else { return true }
      _ = groups.leave(group)
      return true
    }
  }

  public mutating func shutdown(_ cancel: (RegisteredReceive) -> Void) {
    closed = true
    guard !postWords.isEmpty else { return }
    postWords.withUnsafeMutableBufferPointer {
      guard let posts = ReceivePosts(attaching: $0) else { return }
      var binding = DatagramBinding(process: process, family: family, port: port)
      binding.shutdown(posts, cancel)
    }
  }
}

/// `PeerAddress` over an address array.
public struct DatagramPeer: Equatable {
  public let address: [UInt8], port: UInt16, scope: UInt32
  public init?(address: [UInt8], port: UInt16, scope: UInt32 = 0) {
    guard let spelled = NetAddress(address),
      let peer = PeerAddress(address: spelled, port: port, scope: scope)
    else { return nil }
    self.address = address
    self.port = peer.port
    self.scope = peer.scope
  }
  public init?(record: UnsafeRawBufferPointer) {
    guard record.baseAddress != nil, let peer = PeerAddress(record: PacketBytes(record)) else {
      return nil
    }
    address = peer.address.bytes
    port = peer.port
    scope = peer.scope
  }
}

/// The messages held for an endpoint while its owner still allocates: it
/// owns the ring's storage and grows the bytes, up to the endpoint's
/// budget, when a message needs them. Every decision is `MessageRing`'s
/// and `admitMessage`'s.
struct MessageQueue {
  private var words: [UInt64]
  private var bytes: [UInt8] = []

  init(packets: Int) {
    words = [UInt64](repeating: 0, count: MessageRing.storageWords(packets: packets)!)
    words.withUnsafeMutableBufferPointer { storage in
      _ = MessageRing(formatting: storage, bytes: UnsafeMutableRawBufferPointer(start: nil, count: 0), packets: packets)
    }
  }

  var count: Int { Int(words[0]) }
  var bytesQueued: Int { Int(words[4]) }

  private mutating func withRing<R>(_ body: (MessageRing) -> R) -> R {
    words.withUnsafeMutableBufferPointer { storage in
      bytes.withUnsafeMutableBytes { body(MessageRing(attaching: storage, bytes: $0)!) }
    }
  }

  /// Make room for `length` more payload bytes when the ring's bytes are
  /// the only thing in the way.
  private mutating func reserve(_ length: Int) {
    let needed = bytesQueued + length
    guard needed > bytes.count else { return }
    var larger = [UInt8](repeating: 0, count: max(needed, 2 * bytes.count, 2048))
    var largerWords = [UInt64](repeating: 0, count: words.count)
    let packets = Int(words[1])
    let moved = largerWords.withUnsafeMutableBufferPointer { storage in
      larger.withUnsafeMutableBytes { room in
        guard let ring = MessageRing(formatting: storage, bytes: room, packets: packets) else {
          return false
        }
        return withRing { $0.move(into: ring) }
      }
    }
    precondition(moved, "a larger ring of as many slots holds every message")
    words = largerWords
    bytes = larger
  }

  /// `admitMessage` into this queue.
  mutating func admit(
    _ payload: PacketBytes, origin: MessageOrigin, budget: Int, direct: DirectReceiveList?,
    fill: (UInt64, PacketBytes) -> Bool
  ) -> DatagramAdmission {
    // Bytes are grown only for a message the ring is about to hold.
    if payload.count <= budget - bytesQueued, count < Int(words[1]),
      (direct?.registered ?? 0) == 0
    {
      reserve(payload.count)
    }
    return withRing {
      admitMessage(payload, origin: origin, budget: budget, ring: $0, direct: direct, fill: fill)
    }
  }

  /// The message `offset` after the oldest, copied out.
  mutating func message(at offset: Int) -> (bytes: [UInt8], origin: MessageOrigin) {
    withRing { ring in
      let held = ring.message(at: offset)
      var copy = [UInt8](repeating: 0, count: held.length)
      copy.withUnsafeMutableBytes {
        var writer = PacketWriter($0)
        _ = held.write(prefix: held.length, to: &writer)
      }
      return (copy, held.origin)
    }
  }

  /// Drop the oldest message; its payload length.
  @discardableResult mutating func removeFirst() -> Int {
    withRing { ring in
      let length = ring.message(at: 0).length
      ring.removeFirst()
      return length
    }
  }

  mutating func removeAll() { withRing { $0.removeAll() } }
}

extension DatagramPath {
  /// The path `route` spells; nil when its addresses are not of its family.
  init?(_ route: UdpRoute) {
    guard let source = NetAddress(route.source), let destination = NetAddress(route.destination),
      source.family == route.family, destination.family == route.family
    else { return nil }
    self.init(
      path: IpPath(
        source: source, destination: destination, hops: route.hops, mtu: route.mtu,
        dscp: route.dscp),
      sourcePort: route.sourcePort, destinationPort: route.destinationPort)
  }

  var udpRoute: UdpRoute {
    UdpRoute(
      family: path.source.family, source: path.source.bytes, destination: path.destination.bytes,
      sourcePort: sourcePort, destinationPort: destinationPort, hops: path.hops, mtu: path.mtu,
      dscp: path.dscp)
  }
}

/// The packets an endpoint holds for its interface while its owner still
/// allocates: it owns the ring's storage and grows the bytes, up to the
/// send budget, when a packet needs them. Every decision is
/// `DatagramEgressRing`'s.
struct DatagramEgress {
  /// The endpoint's send buffer: the most packet bytes held at once.
  var byteLimit: Int
  private var words: [UInt64]
  private var storage: [UInt8] = []

  init(packets: Int, bytes: Int) {
    byteLimit = bytes
    words = [UInt64](repeating: 0, count: DatagramEgressRing.storageWords(packets: packets)!)
    words.withUnsafeMutableBufferPointer {
      _ = DatagramEgressRing(
        formatting: $0, bytes: UnsafeMutableRawBufferPointer(start: nil, count: 0),
        packets: packets)
    }
  }

  var count: Int { Int(words[0]) }
  var bytes: Int { Int(words[4]) }
  var room: Int { Int(words[1]) - count }

  private mutating func withRing<R>(_ body: (DatagramEgressRing) -> R) -> R {
    words.withUnsafeMutableBufferPointer { ring in
      storage.withUnsafeMutableBytes { body(DatagramEgressRing(attaching: ring, bytes: $0)!) }
    }
  }

  /// Make room for `length` more packet bytes when the ring's bytes are
  /// the only thing in the way.
  private mutating func reserve(_ length: Int) {
    let needed = bytes + length
    guard needed > storage.count else { return }
    var larger = [UInt8](repeating: 0, count: max(needed, 2 * storage.count, 2048))
    var largerWords = [UInt64](repeating: 0, count: words.count)
    let packets = Int(words[1])
    let moved = largerWords.withUnsafeMutableBufferPointer { ring in
      larger.withUnsafeMutableBytes { room in
        guard let ring = DatagramEgressRing(formatting: ring, bytes: room, packets: packets) else {
          return false
        }
        return withRing { $0.move(into: ring) }
      }
    }
    precondition(moved, "a larger ring of as many slots holds every packet")
    words = largerWords
    storage = larger
  }

  /// Hold one datagram on `route` whose payload is `prefix` followed by
  /// `spans`. False, holding nothing, when the ring refuses it.
  mutating func append(
    _ route: UdpRoute, prefix: [UInt8]?, spans: [UnsafeRawBufferPointer], departure: UInt64
  ) -> Bool {
    guard let path = DatagramPath(route) else { return false }
    var payloadBytes = prefix?.count ?? 0
    for span in spans { payloadBytes += span.count }
    let length = path.headerBytes + payloadBytes
    // Bytes are grown only for a packet the ring is about to hold.
    if room > 0, length <= byteLimit - bytes { reserve(length) }
    let budget = byteLimit
    return withRing { ring in
      guard case (.written, var reservation?) = ring.reserve(
        path, payloadBytes: payloadBytes, budget: budget)
      else { return false }
      if let prefix {
        guard prefix.withPacketBytes({ ring.write($0, to: &reservation) }) else { return false }
      }
      for span in spans {
        guard ring.write(PacketBytes(span), to: &reservation) else { return false }
      }
      return ring.commit(reservation, departure: departure)
    }
  }

  /// `DatagramEgressRing.publish`, with the packet copied out for `send`.
  mutating func publish(
    permit: (UdpRoute) -> Bool, send: (UdpRoute, [UInt8], UInt64) -> Bool
  ) -> DatagramPublish {
    withRing { ring in
      ring.publish(permit: { permit($0.udpRoute) }) { packet in
        let ip = packetArray(room: packet.length) { packet.write(to: &$0) }
        guard let ip else { return false }
        return send(packet.route.udpRoute, ip, packet.departure)
      }
    }
  }

  mutating func clear() { withRing { $0.removeAll() } }
}

// MARK: - VPN tunnels (array and growing forms of Tunnel.swift)

/// `TunnelRoute` spelled with a byte array (4 or 16 bytes).
public struct NetworkTunnelRoute: Equatable, Sendable {
  public let family: IpFamily
  public let prefix: [UInt8]
  public let prefixLength: UInt8
  let route: TunnelRoute

  public init?(family: IpFamily, prefix: [UInt8], prefixLength: UInt8) {
    guard let address = NetAddress(prefix), address.family == family,
      let route = TunnelRoute(prefix: address, prefixLength: prefixLength)
    else { return nil }
    self.family = family
    self.prefix = prefix
    self.prefixLength = prefixLength
    self.route = route
  }

  public static func == (a: NetworkTunnelRoute, b: NetworkTunnelRoute) -> Bool {
    a.family == b.family && a.prefix == b.prefix && a.prefixLength == b.prefixLength
  }
}

/// The tunnel selection of a worker while it still allocates: a
/// `TunnelRouteTable` in words this owns, moved into storage twice the size
/// when the routes or the tunnels do not fit. Every decision is the
/// table's.
public struct NetworkTunnelTable: Sendable {
  private var words: [UInt64]
  private let key: (UInt64, UInt64)
  public let routeLimitPerTunnel: Int
  private static let memoSlots = 1024

  public init(routeLimitPerTunnel: Int = 64, key: (UInt64, UInt64) = (0, 0)) {
    let limit = min(max(1, routeLimitPerTunnel), TunnelRouteTable.routeBound)
    self.routeLimitPerTunnel = limit
    self.key = key
    words = Self.formatted(routes: limit, tunnels: 4, limit: limit, key: key)
  }

  private static func formatted(routes: Int, tunnels: Int, limit: Int, key: (UInt64, UInt64))
    -> [UInt64]
  {
    guard let needed = TunnelRouteTable.storageWords(
      routes: routes, tunnels: tunnels, routeLimitPerTunnel: limit, memoSlots: memoSlots)
    else { preconditionFailure("tunnel route capacity out of range") }
    var fresh = [UInt64](repeating: 0, count: needed)
    fresh.withUnsafeMutableBufferPointer {
      _ = TunnelRouteTable(
        formatting: $0, routes: routes, tunnels: tunnels, routeLimitPerTunnel: limit,
        memoSlots: memoSlots, key: key)!
    }
    return fresh
  }

  private mutating func withTable<R>(_ body: (TunnelRouteTable) -> R) -> R {
    words.withUnsafeMutableBufferPointer { body(TunnelRouteTable(attaching: $0)!) }
  }

  /// Atomically replace one tunnel's selection. False means nothing
  /// changed: a duplicate, the owner bound or another tunnel's claim.
  @discardableResult
  public mutating func replace(tunnel: UInt64, routes: [NetworkTunnelRoute]) -> Bool {
    let plain = routes.map(\.route)
    while true {
      let outcome = plain.withUnsafeBufferPointer { plain in
        withTable { $0.replace(tunnel: tunnel, routes: plain) }
      }
      switch outcome {
      case .replaced: return true
      case .refused: return false
      case .full:
        let (routes, tunnels) = withTable { ($0.routeCapacity * 2, $0.tunnelCapacity * 2) }
        guard routes <= TunnelRouteTable.routeBound, tunnels <= TunnelRouteTable.tunnelBound
        else { return false }
        var larger = Self.formatted(
          routes: routes, tunnels: tunnels, limit: routeLimitPerTunnel, key: key)
        let moved = withTable { table in
          larger.withUnsafeMutableBufferPointer { table.move(into: TunnelRouteTable(attaching: $0)!) }
        }
        precondition(moved, "tunnel routes did not fit their larger storage")
        words = larger
      }
    }
  }

  public mutating func remove(tunnel: UInt64) { withTable { $0.remove(tunnel: tunnel) } }

  public mutating func routeCount(for tunnel: UInt64) -> Int {
    withTable { $0.routeCount(for: tunnel) }
  }

  public mutating func tunnel(family: IpFamily, destination address: [UInt8]) -> UInt64? {
    guard let destination = NetAddress(address), destination.family == family else { return nil }
    return withTable { $0.tunnel(for: destination) }
  }

  public mutating func tunnel(forPacket packet: [UInt8]) -> UInt64? {
    withTable { table in packet.withPacketBytes { table.tunnel(forPacket: $0) } }
  }
}

/// Hosted memory owner of one worker's fixed tunnel-selection table
/// (decision NET-169). Kernel composition measures `TunnelRouteTable`
/// inside its fixed worker image; this owner lets hosted composition retain
/// exactly those words instead of doubling the selection behind the
/// composition owner.
final class TunnelRouteStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: TunnelRouteTable

  init?(
    routes: Int, tunnels: Int, routeLimitPerTunnel: Int, memoSlots: Int,
    key: (UInt64, UInt64)
  ) {
    guard let needed = TunnelRouteTable.storageWords(
      routes: routes, tunnels: tunnels, routeLimitPerTunnel: routeLimitPerTunnel,
      memoSlots: memoSlots)
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = TunnelRouteTable(
      formatting: words, routes: routes, tunnels: tunnels,
      routeLimitPerTunnel: routeLimitPerTunnel, memoSlots: memoSlots, key: key)
    else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.table = table
  }

  deinit { words.deallocate() }
}

/// Hosted memory owner of one fixed tunnel-object table (decision NET-179).
/// The ring-word and byte extents are part of the owner's fixed measurement;
/// activation formats a ring inside them and never allocates one lazily.
final class TunnelObjectStore {
  let objects: UnsafeMutableRawBufferPointer
  let words: UnsafeMutableBufferPointer<UInt64>
  let ringWords: UnsafeMutableBufferPointer<UInt64>
  let ringBytes: UnsafeMutableRawBufferPointer
  let table: TunnelObjectTable

  init?(capacity: Int, packetLimit: Int = 256, byteLimit: Int = 1 << 20) {
    guard let objectBytes = TunnelObjectTable.objectBytes(capacity: capacity),
      let wordCount = TunnelObjectTable.storageWords(capacity: capacity),
      let ringWordCount = TunnelObjectTable.ringWordCount(
        capacity: capacity, packetLimit: packetLimit),
      let ringByteCount = TunnelObjectTable.ringByteCount(
        capacity: capacity, byteLimit: byteLimit)
    else { return nil }
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<TunnelRing>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    let ringWords = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: ringWordCount)
    let ringBytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: ringByteCount, alignment: 1)
    guard
      let table = TunnelObjectTable(
        formatting: objects, words: words, ringWords: ringWords, ringBytes: ringBytes,
        capacity: capacity, packetLimit: packetLimit, byteLimit: byteLimit)
    else {
      ringBytes.deallocate()
      ringWords.deallocate()
      words.deallocate()
      objects.deallocate()
      return nil
    }
    self.objects = objects
    self.words = words
    self.ringWords = ringWords
    self.ringBytes = ringBytes
    self.table = table
  }

  deinit {
    table.removeAll()
    ringBytes.deallocate()
    ringWords.deallocate()
    words.deallocate()
    objects.deallocate()
  }
}

/// Hosted `NetEgress` adaptation of the fixed tunnel ring. These helpers
/// copy across the array boundary exactly as the old owning `NetworkTunnel`
/// facade did; the ring underneath remains the fixed owner-memory mechanism.
extension TunnelRing {
  /// Whether the queue takes every packet of `batch` together.
  func canEnqueueAll(_ batch: [NetEgress]) -> Bool {
    var bytes = 0
    for packet in batch {
      guard packet.bytes.count <= byteLimit - bytes else { return false }
      bytes += packet.bytes.count
    }
    return admits(
      packets: batch.count,
      bytes: bytes)
  }

  @discardableResult
  func enqueue(
    _ packet: NetEgress, finishTcpChecksum: Bool = false, finishUdpChecksum: Bool = false
  ) -> Bool {
    // A tunnel takes whole packets; a referenced payload is not in `bytes`.
    guard packet.payloadReference == nil else { return false }
    let facts = TunnelPacketFacts(
      connection: packet.connection, notBefore: packet.notBefore, flow: packet.flow,
      background: packet.background, tcpSegmentSize: packet.tcpSegmentSize,
      packetMark: packet.packetMark)
    return packet.bytes.withPacketBytes {
      enqueue(
        $0, facts: facts, finishTcpChecksum: finishTcpChecksum,
        finishUdpChecksum: finishUdpChecksum)
    }
  }

  /// Take the oldest selected packets in kernel publication order.
  func drain(maxPackets: Int) -> [NetEgress] {
    var out: [NetEgress] = []
    while out.count < maxPackets, let packet = next {
      guard let bytes = packetArray(room: packet.length, { packet.write(to: &$0) }) else { break }
      let facts = packet.facts
      out.append(
        NetEgress(
          connection: facts.connection, bytes: bytes, notBefore: facts.notBefore,
          flow: facts.flow, background: facts.background, tcpSegmentSize: facts.tcpSegmentSize,
          packetMark: facts.packetMark))
      removeFirst()
    }
    return out
  }
}

// MARK: - Connection table hosted storage owner

/// The hosted owner of a converted connection object table. The primitive
/// table places every live `TcpConnection` directly in one fixed slot of
/// owner memory and lends that slot one uniform slab for the connection's
/// rings; this class only allocates the object bytes, slab storage and flow
/// index words once, for the hosted composition. No per-connection heap box
/// or slab allocation remains on the pump's connection-creation paths.
public final class ConnectionTable {
  private let objectStorage: UnsafeMutableRawBufferPointer
  private let slabWordStorage: UnsafeMutableBufferPointer<UInt64>
  private let slabByteStorage: UnsafeMutableRawBufferPointer
  private let flowWords: UnsafeMutableBufferPointer<UInt64>
  private let objects: TcpConnectionObjectTable
  public let capacity: Int
  public let slotLayout: TcpConnectionLayout
  public var count: Int { objects.count }

  /// `key` keys the demultiplexing hash; the owner draws it from its
  /// entropy source so peers cannot aim tuples at one probe run.
  /// `receiveBytes` and `scratchBytes` size the uniform slot layout. A
  /// connection whose creation parameters exceed them is refused before it
  /// touches a slot — fixed-table backpressure, never silent truncation.
  public init(
    capacity: Int, key: (UInt64, UInt64) = (0, 0), receiveBytes: Int = 1_048_576,
    scratchBytes: Int = TcpConnection.maximumSegmentScratchBytes
  ) {
    precondition(capacity > 0)
    guard
      let layout = TcpConnectionLayout(
        sendBudget: TcpConnection.outputByteCapacity, receiveBytes: receiveBytes,
        scratchBytes: scratchBytes),
      let needed = TcpConnectionObjectTable.storageWords(capacity: capacity),
      let objectBytes = TcpConnectionObjectTable.objectBytes(capacity: capacity),
      let slabWords = TcpConnectionObjectTable.slabWords(capacity: capacity, layout: layout),
      let slabBytes = TcpConnectionObjectTable.slabBytes(capacity: capacity, layout: layout)
    else { preconditionFailure("connection table capacity or layout out of range") }
    let objectStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<TcpConnection>.alignment)
    let slabWordStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: slabWords)
    let slabByteStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: slabBytes, alignment: 8)
    let flowWords = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard
      let objects = TcpConnectionObjectTable(
        formatting: objectStorage, slabWords: slabWordStorage, slabBytes: slabByteStorage,
        flowWords: flowWords, capacity: capacity, layout: layout, key: key)
    else {
      flowWords.deallocate()
      slabByteStorage.deallocate()
      slabWordStorage.deallocate()
      objectStorage.deallocate()
      preconditionFailure("connection table storage does not meet its own layout")
    }
    self.capacity = capacity
    slotLayout = layout
    self.objectStorage = objectStorage
    self.slabWordStorage = slabWordStorage
    self.slabByteStorage = slabByteStorage
    self.flowWords = flowWords
    self.objects = objects
  }

  deinit {
    // Live connection destruction can report pinned sources and inspect its
    // slab rings, so all objects end before any table storage is released.
    objects.removeAll()
    flowWords.deallocate()
    slabByteStorage.deallocate()
    slabWordStorage.deallocate()
    objectStorage.deallocate()
  }

  /// Create an active-open connection over the slab of the slot the next
  /// insertion will use. No memory is allocated here. This is module-internal
  /// composition: the borrowed slab must be inserted promptly and must not
  /// outlive the table.
  func makeConnection(
    path: TcpPath, initialSequence: UInt32, receiveBytes: Int, retries: Int = 5,
    timestampOffset: UInt32? = nil, control: TcpControlLaw = .bbr,
    multipathKey: UInt64? = nil, multipathRequireChecksum: Bool = false,
    multipathJoin: MpJoinHandshake? = nil
  ) -> TcpConnection? {
    objects.makeConnection(
      path: path, initialSequence: initialSequence, receiveBytes: receiveBytes,
      retries: retries, timestampOffset: timestampOffset, control: control,
      multipathKey: multipathKey, multipathRequireChecksum: multipathRequireChecksum,
      multipathJoin: multipathJoin)
  }

  /// Create a promoted passive connection over the slab of the slot the
  /// next insertion will use. No memory is allocated here.
  func makeConnection(
    accepted path: TcpPath, localNext: UInt32, peer: TcpPeerSyn,
    payload: PacketBytes = PacketBytes(UnsafeRawBufferPointer(start: nil, count: 0)), capacity: Int,
    timestampOffset: UInt32?, now: UInt64, control: TcpControlLaw = .bbr,
    multipathResponder: MpResponder? = nil,
    multipathJoinResponder: MpJoinResponder? = nil,
    earlySynReceived: Bool = false
  ) -> TcpConnection? {
    objects.makeConnection(
      accepted: path, localNext: localNext, peer: peer, payload: payload,
      capacity: capacity, timestampOffset: timestampOffset, now: now, control: control,
      multipathResponder: multipathResponder, multipathJoinResponder: multipathJoinResponder,
      earlySynReceived: earlySynReceived)
  }

  /// Whether a connection works over one of this table's slab slots.
  public func usesTableSlab(_ connection: borrowing TcpConnection) -> Bool {
    objects.usesTableSlab(connection)
  }

  /// Move a connection in. Nil means the table is full or the tuple is
  /// already registered — tuple collisions are never silently merged.
  public func insert(_ connection: consuming TcpConnection) -> UInt64? {
    objects.insert(consume connection)
  }

  /// Move a connection out by id. Stale ids (slot reused since) yield nil.
  public func remove(_ id: UInt64) -> TcpConnection?? {
    guard let removed = objects.remove(id) else { return nil }
    let connection: TcpConnection? = removed
    return connection
  }

  /// Flow lookup for input demux. This is the receive fast path: one exact
  /// hash lookup, never a scan whose cost grows with unrelated connections.
  public func find(_ flow: TcpFlow) -> UInt64? {
    objects.find(flow)
  }

  /// Tuple lookup for hosted callers; conversion to the indexed flow is inline.
  public func find(_ tuple: TcpTuple) -> UInt64? {
    guard let flow = TcpFlow(tuple) else { return nil }
    return find(flow)
  }

  /// Mutating access under the owner's serialization. The connection cannot
  /// escape the closure; removal inside the closure is impossible because
  /// removal needs the id and the table — do it outside.
  @discardableResult
  public func withConnection<T>(_ id: UInt64, _ body: (inout TcpConnection) -> T) -> T? {
    objects.withConnection(id, body)
  }

  /// Live ids in slot order, for timer-driven pump cycles. Snapshot: the
  /// owner re-validates each id at use since mutations may interleave.
  public func liveIds() -> [UInt64] {
    var out: [UInt64] = []
    for slot in 0..<capacity {
      if let id = objects.id(atSlot: slot) { out.append(id) }
    }
    return out
  }
}

/// A connection's flights over a `TcpFlightRing` whose storage this owns
/// and grows, for the connection until it takes storage from its owner.
struct TcpFlightQueue {
  private var words: [UInt64]
  private var storage: [UInt8] = []

  init() {
    words = [UInt64](repeating: 0, count: TcpFlightRing.storageWords(flights: 4)!)
    words.withUnsafeMutableBufferPointer {
      _ = TcpFlightRing(
        formatting: $0, bytes: UnsafeMutableRawBufferPointer(start: nil, count: 0), flights: 4)
    }
  }

  private mutating func withRing<R>(_ body: (TcpFlightRing) -> R) -> R {
    words.withUnsafeMutableBufferPointer { ring in
      storage.withUnsafeMutableBytes { body(TcpFlightRing(attaching: ring, bytes: $0)!) }
    }
  }

  /// The ring for reading only: nothing is written through it.
  private func reading<R>(_ body: (TcpFlightRing) -> R) -> R {
    words.withUnsafeBufferPointer { ring in
      storage.withUnsafeBytes {
        body(
          TcpFlightRing(
            attaching: UnsafeMutableBufferPointer(mutating: ring),
            bytes: UnsafeMutableRawBufferPointer(mutating: $0))!)
      }
    }
  }

  var count: Int { Int(words[3]) }
  var isEmpty: Bool { words[3] == 0 }
  private var capacity: Int { Int(words[1]) }
  private var ownedBytes: Int { Int(words[5]) }
  /// Sequence space neither selectively acknowledged nor lost.
  var outstanding: Int { Int(words[8]) }
  /// Payload bytes of every flight.
  var payloadBytes: Int { Int(words[9]) }
  var first: TcpFlight? { reading { $0.first } }
  var last: TcpFlight? { reading { $0.last } }

  subscript(index: Int) -> TcpFlight {
    get {
      guard let flight = reading({ $0.flight(index) }) else {
        preconditionFailure("no flight \(index)")
      }
      return flight
    }
    set {
      let replaced = withRing { $0.replace(index, with: newValue) }
      precondition(replaced, "no flight \(index)")
    }
  }

  /// Move into storage of `bytes` bytes and `flights` records.
  private mutating func grow(bytes: Int, flights: Int) {
    var larger = [UInt8](repeating: 0, count: bytes)
    var largerWords = [UInt64](repeating: 0, count: TcpFlightRing.storageWords(flights: flights)!)
    let moved = largerWords.withUnsafeMutableBufferPointer { ring in
      larger.withUnsafeMutableBytes { room in
        guard let ring = TcpFlightRing(formatting: ring, bytes: room, flights: flights) else {
          return false
        }
        return withRing { $0.move(into: ring) }
      }
    }
    precondition(moved, "a larger flight ring holds every flight")
    words = largerWords
    storage = larger
  }

  private mutating func reserve(_ more: Int) {
    let needed = ownedBytes + more
    guard needed > storage.count else { return }
    grow(bytes: max(needed, 2 * storage.count, 4096), flights: capacity)
  }

  /// Add `flight` as the newest, owning a copy of `data`.
  mutating func append(_ flight: TcpFlight, data: [UInt8] = []) {
    if count == capacity { grow(bytes: storage.count, flights: 2 * capacity) }
    reserve(data.count)
    let taken = data.withPacketBytes { held in withRing { $0.append(flight, payload: held) } }
    precondition(taken, "a flight has owned bytes or a range, and the ring was grown for it")
  }

  /// Add `flight` as the newest, owning a copy of `payload`.
  mutating func append(_ flight: TcpFlight, payload: TcpPayload) {
    if count == capacity { grow(bytes: storage.count, flights: 2 * capacity) }
    reserve(payload.count)
    let taken = withRing { $0.append(flight, payload: payload) }
    precondition(taken, "a flight has owned bytes or a range, and the ring was grown for it")
  }

  /// Run `body` over the owned payload of flight `index` where it lies, or
  /// over `count` bytes of it from `from`; the payload is empty when the
  /// flight owns none there.
  func withPayload<R>(
    _ index: Int, from: Int = 0, count: Int? = nil, _ body: (TcpPayload) -> R
  ) -> R {
    reading { ring in
      guard let flight = ring.flight(index) else { return body(TcpPayload()) }
      let n = min(count ?? Int.max, max(0, flight.ownedBytes - from))
      guard n > 0, let held = ring.payload(index, from: from, n) else { return body(TcpPayload()) }
      return body(TcpPayload(held.first, held.second))
    }
  }

  /// The owned payload of flight `index`, or `count` bytes of it from
  /// `from`; empty when the flight owns none there.
  func data(_ index: Int, from: Int = 0, count: Int? = nil) -> [UInt8] {
    reading { ring in
      guard let flight = ring.flight(index) else { return [] }
      let n = min(count ?? Int.max, max(0, flight.ownedBytes - from))
      guard n > 0, let held = ring.payload(index, from: from, n) else { return [] }
      return packetArray(room: n) { $0.append(held.first) && $0.append(held.second) } ?? []
    }
  }

  /// Run `body` over the owned payload of flight `index`, in at most two
  /// pieces; nil when the flight owns no payload.
  func withPayload<R>(_ index: Int, _ body: (PacketBytes, PacketBytes) -> R) -> R? {
    reading { ring in
      guard let flight = ring.flight(index),
        let held = ring.payload(index, from: 0, flight.ownedBytes)
      else { return nil }
      return body(held.first, held.second)
    }
  }

  /// Give storage back once what is left is a small part of it.
  private mutating func shrink() {
    let bytes =
      storage.count >= 8192 && ownedBytes <= storage.count / 4
      ? max(2 * ownedBytes, 4096) : storage.count
    let flights = capacity >= 64 && count <= capacity / 4 ? max(2 * count, 8) : capacity
    if bytes != storage.count || flights != capacity { grow(bytes: bytes, flights: flights) }
  }

  mutating func removeFirst() {
    let removed = withRing { $0.removeFirst() }
    precondition(removed)
    shrink()
  }

  /// Drop the first `n` payload bytes of the oldest flight.
  mutating func trimFirst(_ n: Int) {
    let trimmed = withRing { $0.trimFirst(n) }
    precondition(trimmed)
    shrink()
  }

  mutating func removeAll() {
    self = TcpFlightQueue()
  }

  func index(ofSequence sequence: UInt32) -> Int? { reading { $0.index(ofSequence: sequence) } }

  mutating func acknowledgeSelectively(
    left: UInt32, right: UInt32, each: (TcpFlight) -> Void
  ) {
    withRing { $0.acknowledgeSelectively(left: left, right: right, each: each) }
  }

  mutating func markLost(
    sentBefore advanced: UInt64, deliveredEnd: UInt32, now: UInt64, window: UInt64
  ) -> Int {
    withRing {
      $0.markLost(sentBefore: advanced, deliveredEnd: deliveredEnd, now: now, window: window)
    }
  }

  mutating func firstLost(from index: Int = 0) -> Int? {
    withRing { $0.firstLost(from: index) }
  }

  /// Replace the range of every flight naming `source` with owned copies
  /// of its bytes. False when a range could not be read; the flights are
  /// then unchanged.
  mutating func adopt(
    _ source: UInt64, read: (Int, UnsafeMutableRawBufferPointer) -> Bool
  ) -> Bool {
    // Room for every payload byte, whoever holds it now.
    reserve(payloadBytes - ownedBytes)
    return withRing { $0.adopt(source, read: read) }
  }
}

/// A subflow's bound mappings over an `MpMappingRing` whose storage this
/// owns and grows, for the connection until it takes storage from its
/// owner.
struct MpMappingQueue {
  private var words: [UInt64]

  init() {
    words = [UInt64](repeating: 0, count: MpMappingRing.storageWords(mappings: 4)!)
    words.withUnsafeMutableBufferPointer { _ = MpMappingRing(formatting: $0, mappings: 4) }
  }

  private mutating func withRing<R>(_ body: (MpMappingRing) -> R) -> R {
    words.withUnsafeMutableBufferPointer { body(MpMappingRing(attaching: $0)!) }
  }

  /// The ring for reading only: nothing is written through it.
  private func reading<R>(_ body: (MpMappingRing) -> R) -> R {
    words.withUnsafeBufferPointer {
      body(MpMappingRing(attaching: UnsafeMutableBufferPointer(mutating: $0))!)
    }
  }

  var isEmpty: Bool { words[2] == 0 }

  /// False when the mapping starts before the last one ends.
  mutating func append(_ mapping: MpSubflowMapping) -> Bool {
    if words[2] == words[0] {
      let mappings = Int(words[0]) * 2
      var larger = [UInt64](repeating: 0, count: MpMappingRing.storageWords(mappings: mappings)!)
      let moved = larger.withUnsafeMutableBufferPointer { room in
        withRing { $0.move(into: MpMappingRing(formatting: room, mappings: mappings)!) }
      }
      precondition(moved, "a ring twice the size holds every mapping")
      words = larger
    }
    return withRing { $0.append(mapping) }
  }

  func mapping(startingAt sequence: UInt32) -> MpSubflowMapping? {
    reading { $0.mapping(startingAt: sequence) }
  }
  func index(of mapping: MpSubflowMapping) -> Int? { reading { $0.index(of: mapping) } }
  func continuesMapping(at sequence: UInt32) -> Bool {
    reading { $0.continuesMapping(at: sequence) }
  }
  mutating func shorten(_ index: Int, to length: Int) -> Bool {
    withRing { $0.shorten(index, to: length) }
  }
  mutating func removeAcknowledged(through acknowledged: UInt32, each: (UInt64) -> Void) {
    withRing { ring in _ = ring.removeAcknowledged(through: acknowledged, each: each) }
  }
}

/// A subflow's events for its session over an `MpSubflowEvents` whose
/// storage this owns and grows, for the connection until it takes storage
/// from its owner. A subflow that reports nothing holds no storage.
struct MpSubflowEventQueue {
  private var words: [UInt64] = []

  private mutating func withEvents<R>(_ body: (MpSubflowEvents) -> R) -> R {
    if words.isEmpty {
      let capacity = MpSubflowEventCapacity(
        inbound: 4, control: 2, resets: 1, acknowledgments: 4, dataAcks: 4, checksumFailures: 1)
      words = [UInt64](repeating: 0, count: MpSubflowEvents.storageWords(capacity)!)
      words.withUnsafeMutableBufferPointer { _ = MpSubflowEvents(formatting: $0, capacity) }
    }
    return words.withUnsafeMutableBufferPointer { body(MpSubflowEvents(attaching: $0)!) }
  }

  /// Run `append`, first doubling the room of `kind` when it is full.
  private mutating func appending(_ kind: MpSubflowEventKind, _ append: (MpSubflowEvents) -> Bool) {
    let full = withEvents { $0.isFull(kind) }
    if full {
      var capacity = withEvents { $0.capacity }
      capacity[kind] *= 2
      var larger = [UInt64](repeating: 0, count: MpSubflowEvents.storageWords(capacity)!)
      let moved = larger.withUnsafeMutableBufferPointer { room in
        withEvents { $0.move(into: MpSubflowEvents(formatting: room, capacity)!) }
      }
      precondition(moved, "a queue with more room holds every event")
      words = larger
    }
    let appended = withEvents(append)
    precondition(appended, "an event fits a queue that is not full")
  }

  /// One event out of storage that exists; a queue that never held one
  /// has none.
  private mutating func take<Event>(_ take: (MpSubflowEvents) -> Event?) -> Event? {
    words.isEmpty ? nil : withEvents(take)
  }

  mutating func append(_ mapping: MpInboundMapping) { appending(.inbound) { $0.append(mapping) } }
  mutating func append(_ reset: MpSubflowReset) { appending(.reset) { $0.append(reset) } }
  mutating func append(_ fact: MpAcknowledgmentFact) {
    appending(.acknowledgment) { $0.append(fact) }
  }
  mutating func appendDataAck(_ value: UInt64) { appending(.dataAck) { $0.appendDataAck(value) } }
  mutating func appendChecksumFailure(_ dsn: UInt64) {
    appending(.checksumFailure) { $0.appendChecksumFailure(dsn) }
  }
  /// A body longer than a TCP option can carry is not an option: nothing
  /// is held for it.
  mutating func appendControl(subtype: UInt8, body: PacketBytes) {
    guard body.count <= MpSubflowEvents.controlBodyLimit else { return }
    appending(.control) { $0.appendControl(subtype: subtype, body: body) }
  }
  mutating func appendControl(subtype: UInt8, body: ArraySlice<UInt8>) {
    guard body.count <= MpSubflowEvents.controlBodyLimit else { return }
    appending(.control) { events in
      body.withUnsafeBytes { events.appendControl(subtype: subtype, body: PacketBytes($0)) }
    }
  }

  mutating func takeInbound() -> MpInboundMapping? { take { $0.takeInbound() } }
  mutating func takeReset() -> MpSubflowReset? { take { $0.takeReset() } }
  mutating func takeAcknowledgment() -> MpAcknowledgmentFact? { take { $0.takeAcknowledgment() } }
  mutating func takeDataAck() -> UInt64? { take { $0.takeDataAck() } }
  mutating func takeChecksumFailure() -> UInt64? { take { $0.takeChecksumFailure() } }
  mutating func takeControl(into body: inout PacketWriter) -> UInt8? {
    guard !words.isEmpty else { return nil }
    return withEvents { $0.takeControl(into: &body) }
  }
  /// Drop every event; the queue holds no storage afterwards.
  mutating func removeAll() { words = [] }
}

/// A copy of a view's bytes.
func packetCopy(_ bytes: PacketBytes) -> [UInt8] {
  packetArray(room: bytes.count) { $0.append(bytes) } ?? []
}

/// The array forms of what a connection sends and is given to send: each
/// views the array for the form in `TcpConnection.swift`, and hands on a
/// copy of each segment.
extension TcpConnection {
  /// Process one already checksum-validated segment in its array form.
  public mutating func input(_ p: TcpSegment, at now: UInt64, admit: (TcpSegment) -> Bool) -> Bool {
    p.withArrival { arrival in
      input(arrival, at: now, admit: { (_: TcpArrival) in admit(p) })
    }
  }
  /// `peek` with each piece copied to an array slice.
  func peek(upTo: Int, copy: (ArraySlice<UInt8>) -> Void) -> Int {
    peek(upTo: upTo, copy: { (piece: PacketBytes) in copy(packetCopy(piece)[...]) })
  }
  /// `read` with each piece copied to an array slice.
  public mutating func read(upTo: Int, copy: (ArraySlice<UInt8>) -> Bool) -> Int {
    read(upTo: upTo, copy: { (piece: PacketBytes) in copy(packetCopy(piece)[...]) })
  }
  @discardableResult
  public mutating func reset(at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool {
    reset(at: now, emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
  }
  public mutating func connect(at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool {
    connect(at: now, emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
  }
  public mutating func connect(
    at now: UInt64, fastOpen startKind: TcpFastOpenStart, data: ArraySlice<UInt8>,
    emit: ([UInt8]) -> Bool
  ) -> Bool {
    data.withPacketBytes {
      connect(
        at: now, fastOpen: startKind, data: $0,
        emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
    }
  }
  public mutating func write(_ bytes: ArraySlice<UInt8>, at now: UInt64, emit: ([UInt8]) -> Bool)
    -> Int
  {
    bytes.withPacketBytes {
      write($0, at: now, emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
    }
  }
  public mutating func writeBuffered(
    _ bytes: ArraySlice<UInt8>, at now: UInt64, drain: Bool = true, emit: ([UInt8]) -> Bool
  ) -> Int {
    bytes.withPacketBytes {
      writeBuffered(
        $0, at: now, drain: drain, emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
    }
  }
  public mutating func finish(at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool {
    finish(at: now, emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
  }
  @discardableResult public mutating func pump(at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool {
    pump(at: now, emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
  }
  mutating func enqueueOutput<C: Collection>(_ bytes: C, flags: UInt32, at now: UInt64)
  where C.Element == UInt8 {
    let queued: Void? = bytes.withContiguousStorageIfAvailable {
      enqueueOutput(PacketBytes(UnsafeRawBufferPointer($0)), flags: flags, at: now)
    }
    if queued == nil {
      Array(bytes).withPacketBytes { enqueueOutput($0, flags: flags, at: now) }
    }
  }
  mutating func writeReferenced(
    _ range: TcpReference, sink: TcpReferenceSink, at now: UInt64, emit: ([UInt8]) -> Bool
  ) -> Bool {
    writeReferenced(
      range, release: { sink.report(source: $0, delivered: $1) }, at: now,
      emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
  }
  mutating func sendTcpRst(
    transient: Bool, reason: UInt8, at now: UInt64, emit: ([UInt8]) -> Bool
  ) -> Bool {
    sendTcpRst(
      transient: transient, reason: reason, at: now,
      emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
  }
  mutating func sendMultipathControl(
    body: [UInt8], at now: UInt64, emit: ([UInt8]) -> Bool
  ) -> Bool {
    body.withPacketBytes {
      sendMultipathControl(
        body: $0, at: now, emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
    }
  }
  mutating func sendMultipathFail(
    dataSequence: UInt64, at now: UInt64, emit: ([UInt8]) -> Bool
  ) -> Bool {
    sendMultipathFail(
      dataSequence: dataSequence, at: now,
      emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
  }
  mutating func sendRemovalProbe(at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool {
    sendRemovalProbe(at: now, emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
  }
  @discardableResult
  mutating func resetWithMultipathFail(
    dataSequence: UInt64, at now: UInt64, emit: ([UInt8]) -> Bool
  ) -> Bool {
    resetWithMultipathFail(
      dataSequence: dataSequence, at: now,
      emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
  }
  mutating func resetForMultipathError(
    reason: UInt8, at now: UInt64, emit: ([UInt8]) -> Bool
  ) -> Bool {
    resetForMultipathError(
      reason: reason, at: now, emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
  }
  mutating func resetForSubflow(at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool {
    resetForSubflow(at: now, emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
  }
  mutating func resetWithMultipathFastClose(
    receiverKey: UInt64, emit: ([UInt8]) -> Bool
  ) -> Bool {
    resetWithMultipathFastClose(
      receiverKey: receiverKey, emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
  }
  /// `adoptReferences` with a reader that returns each range as an array.
  mutating func adoptReferences(_ source: UInt64, read: (Int, Int) -> [UInt8]?) -> Bool {
    adoptReferences(source) { (offset: Int, room: UnsafeMutableRawBufferPointer) in
      guard let copy = read(offset, room.count), copy.count == room.count else { return false }
      room.copyBytes(from: copy)
      return true
    }
  }
  /// The unacknowledged data of a Fast Open SYN, copied.
  var fastOpenMappingPayload: [UInt8]? {
    withFastOpenMappingPayload { payload in
      packetArray(room: payload.count) { $0.append(payload.first) && $0.append(payload.second) }
        ?? []
    }
  }
  /// The data the SYN was accepted with, copied and taken from the stream.
  mutating func takeFastOpenPrefix() -> [UInt8] {
    var prefix: [UInt8] = []
    takeFastOpenPrefix { prefix.append(contentsOf: packetCopy($0)) }
    return prefix
  }
}

extension MpPipe {
  /// `fastclose` with the reset copied to an array.
  @discardableResult
  public mutating func fastclose(
    subflow id: UInt64, connection: inout TcpConnection, emit: ([UInt8]) -> Bool
  ) -> Bool {
    fastclose(
      subflow: id, connection: &connection,
      emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
  }
  /// `service` with each segment copied to an array.
  @discardableResult
  public mutating func service(
    subflow id: UInt64, connection: inout TcpConnection, at now: UInt64,
    limit: Int, emit: ([UInt8]) -> Bool
  ) -> Int {
    service(
      subflow: id, connection: &connection, at: now, limit: limit,
      emit: { (segment: TcpEmission) in emit(packetCopy(segment.wire)) })
  }
}

// MARK: - The peer's SYN (array forms of TcpPeerSyn.swift)

extension TcpOptionBytes {
  /// A copy of `bytes`; nil when they are more than forty.
  public init?(_ bytes: [UInt8]) {
    guard let held = bytes.withPacketBytes({ TcpOptionBytes($0) }) else { return nil }
    self = held
  }
  public var bytes: [UInt8] { with { packetCopy($0) } }
}

extension TcpFastOpenStart {
  /// A cookie longer than any option carries opens as the empty cookie
  /// does: the open is refused.
  public static func cookie(_ bytes: [UInt8]) -> TcpFastOpenStart {
    // Invariant: no bytes are at most forty.
    .cookie(TcpOptionBytes(bytes) ?? TcpOptionBytes([UInt8]())!)
  }
}

extension TcpPeerSyn {
  init(_ p: TcpSegment) { self = p.withArrival { TcpPeerSyn($0) } }

  /// `writeReply` into a new array.
  func reply(
    path: TcpPath, sequence local: UInt32, capacity: Int, stamp: UInt32?, accurate: Bool = false,
    mpResponder: MpResponder? = nil, mpJoinResponder: MpJoinResponder? = nil,
    fastOpenCookie: [UInt8]? = nil, omitFastOpen: Bool = false, omitAccEcn: Bool = false
  ) -> [UInt8] {
    // A cookie too long to hold is one no option carries: it is not sent.
    let reply = packetArray(room: path.headerLength(optionBytes: tcpOptionLimit)) {
      writeReply(
        path: path, sequence: local, capacity: capacity, stamp: stamp, accurate: accurate,
        mpResponder: mpResponder, mpJoinResponder: mpJoinResponder,
        fastOpenCookie: fastOpenCookie.flatMap { TcpOptionBytes($0) }, omitFastOpen: omitFastOpen,
        omitAccEcn: omitAccEcn, to: &$0)
    }
    guard let reply else { preconditionFailure("a SYN/ACK exceeds what its path can carry") }
    return reply
  }
}

extension TcpJoinReset {
  /// `write` into a new array.
  func frame() -> [UInt8] {
    let frame = packetArray(room: path.headerLength(optionBytes: tcpOptionLimit)) { write(to: &$0) }
    guard let frame else { preconditionFailure("a reset exceeds what its path can carry") }
    return frame
  }
}

/// The array forms of a listener (decision NET-074): each views the array
/// for the form in `TcpListener.swift` and hands on a copy of each answer.
extension TcpListener {
  /// Nil, besides the view form's reasons, when `local` is neither four
  /// nor sixteen bytes.
  public init?(
    serverEntitled: Bool, local: [UInt8], port: UInt16, interface: UInt64, epoch: UInt64,
    backlog: Int, receiveBytes: Int, control: TcpControlLaw = .bbr,
    fastOpen: TcpFastOpenCookieAuthority? = nil,
    multipathKeys: (() -> UInt64)? = nil,
    multipathJoin: (
      lookup: (UInt32) -> (localKey: UInt64, peerKey: UInt64)?, nonce: () -> UInt32, addressId: UInt8
    )? = nil,
    multipathJoinParameters: ((UInt32, [UInt8]) -> (nonce: UInt32, addressId: UInt8)?)? = nil
  ) {
    guard let address = NetAddress(local) else { return nil }
    let parameters: ((UInt32, NetAddress) -> (nonce: UInt32, addressId: UInt8)?)? =
      multipathJoinParameters.map { resolve in { token, local in resolve(token, local.bytes) } }
    self.init(
      serverEntitled: serverEntitled, local: address, port: port, interface: interface,
      epoch: epoch, backlog: backlog, receiveBytes: receiveBytes, control: control,
      fastOpen: fastOpen?.listenerAuthority, multipathKeys: multipathKeys,
      multipathJoin: multipathJoin, multipathJoinParameters: parameters)
  }

  /// Tokens reserved by half-open MP_CAPABLE negotiations.
  func multipathTokens() -> Set<UInt32> {
    var held = Set<UInt32>()
    eachMultipathToken { held.insert($0) }
    return held
  }

  /// `input` of a segment in its array form.
  public mutating func input(
    _ p: TcpSegment, path: TcpPath, interface: UInt64, epoch: UInt64,
    at now: UInt64, permit: (TcpSegment) -> Bool, initial: () -> (UInt32, UInt32?),
    canPromote: () -> Bool, emit: (TcpPath, [UInt8]) -> Bool,
    multipathTokenInUse: ((UInt32) -> Bool)? = nil,
    multipathTokenChange: ((UInt32, Int) -> Void)? = nil
  ) -> TcpListenInput {
    var result: TcpListenInput?
    p.withArrival { arrival in
      result = input(
        arrival, path: path, interface: interface, epoch: epoch, at: now,
        permit: { (_: TcpArrival) in permit(p) }, initial: initial, canPromote: canPromote,
        emit: { (path: TcpPath, wire: PacketBytes) in emit(path, packetCopy(wire)) },
        multipathTokenInUse: { multipathTokenInUse?($0) ?? false },
        multipathTokenChange: { multipathTokenChange?($0, $1) })
    }
    // Invariant: `withArrival` ran its body, which assigned the result.
    return result.take()!
  }

  /// `pump` with each answer copied to an array.
  public mutating func pump(
    at now: UInt64, emit: (TcpPath, [UInt8]) -> Bool,
    multipathTokenChange: ((UInt32, Int) -> Void)? = nil
  ) {
    pump(
      at: now, emit: { (path: TcpPath, wire: PacketBytes) in emit(path, packetCopy(wire)) },
      multipathTokenChange: { multipathTokenChange?($0, $1) })
  }
}

/// The array forms of what a connection reports to its MPTCP session
/// (decision NET-075): each takes every event of its kind into an array.
extension TcpConnection {
  private mutating func drain<Event>(_ take: (inout TcpConnection) -> Event?) -> [Event] {
    var out: [Event] = []
    while let event = take(&self) { out.append(event) }
    return out
  }
  mutating func drainMultipathDataAckCandidates() -> [UInt64] {
    drain { $0.takeMultipathDataAckCandidate() }
  }
  mutating func drainMultipathChecksumFailures() -> [UInt64] {
    drain { $0.takeMultipathChecksumFailure() }
  }
  mutating func drainMultipathAckFacts() -> [(hasDataAck: Bool, forData: Bool)] {
    drain { $0.takeMultipathAckFact().map { (hasDataAck: $0.hasDataAck, forData: $0.forData) } }
  }
  mutating func drainTcpRst() -> [(transient: Bool, reason: UInt8)] {
    drain { $0.takeTcpRst().map { (transient: $0.transient, reason: $0.reason) } }
  }
  mutating func drainMultipathInbound() -> [(dsn: UInt64, ssn: UInt32, length: UInt16, fin: Bool)] {
    drain {
      $0.takeMultipathInbound().map { (dsn: $0.dsn, ssn: $0.ssn, length: $0.length, fin: $0.fin) }
    }
  }
  mutating func drainMultipathControl() -> [(subtype: UInt8, body: [UInt8])] {
    drain { connection in
      var body = [UInt8](repeating: 0, count: MpSubflowEvents.controlBodyLimit)
      let taken: (UInt8, Int)? = body.withUnsafeMutableBytes { room in
        var writer = PacketWriter(room)
        guard let subtype = connection.takeMultipathControl(into: &writer) else { return nil }
        return (subtype, writer.count)
      }
      guard let taken else { return nil }
      body.removeLast(body.count - taken.1)
      return (subtype: taken.0, body: body)
    }
  }
  mutating func drainMultipathSubflowAcked() -> [UInt64] {
    var dropped: [UInt64] = []
    removeMultipathSubflowAcked { dropped.append($0) }
    return dropped
  }
}

/// Hosted memory owner of one worker's fixed outstanding-operation FIFO
/// (decision NET-174). Kernel composition measures the table beside the
/// endpoint objects once; this owner follows the ring table's growth rule
/// of decision NET-079 instead — an append that does not fit moves every
/// live operation, in submission order, into storage twice the size at
/// that admission boundary, so the hosted worker's submission never fails
/// while no pass or cancellation walk ever allocates.
final class OperationTableStore {
  private var objects: UnsafeMutableRawBufferPointer
  private var words: UnsafeMutableBufferPointer<UInt64>
  private(set) var table: OperationTable

  init?(capacity: Int) {
    guard let objectBytes = OperationTable.objectBytes(capacity: capacity),
      let wordCount = OperationTable.storageWords(capacity: capacity)
    else { return nil }
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<WorkerOperation>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    guard let table = OperationTable(formatting: objects, words: words, capacity: capacity)
    else {
      words.deallocate()
      objects.deallocate()
      return nil
    }
    self.objects = objects
    self.words = words
    self.table = table
  }

  /// Append `operation` after every live operation, growing the fixed
  /// storage twofold first when every slot is occupied.
  func submit(_ operation: WorkerOperation) {
    if !table.append(operation) {
      grow()
      precondition(table.append(operation))
    }
  }

  private func grow() {
    let capacity = table.capacity
    guard capacity <= Int.max / 2,
      let objectBytes = OperationTable.objectBytes(capacity: capacity * 2),
      let wordCount = OperationTable.storageWords(capacity: capacity * 2)
    else { preconditionFailure() }
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<WorkerOperation>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    guard let larger = OperationTable(formatting: objects, words: words, capacity: capacity * 2),
      table.moveContents(into: larger)
    else {
      words.deallocate()
      objects.deallocate()
      preconditionFailure()
    }
    self.words.deallocate()
    self.objects.deallocate()
    self.objects = objects
    self.words = words
    table = larger
  }

  deinit {
    table.removeAll()
    words.deallocate()
    objects.deallocate()
  }
}
