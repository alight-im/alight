import TarwinNetIPv6
/// Connection identity for the composition runtime (COMPOSITION.md §4):
/// the 4-tuple. Path properties (mtu, hops) are not identity — a path MTU
/// change must never re-key a connection. The kernel-profile form is inline:
/// no array spelling belongs in the fast path (decision NET-097).
public struct TcpTuple: Equatable, Hashable, Sendable {
  public let local: NetAddress, remote: NetAddress
  public let localPort: UInt16, remotePort: UInt16

  public init(local: NetAddress, remote: NetAddress, localPort: UInt16, remotePort: UInt16) {
    self.local = local
    self.remote = remote
    self.localPort = localPort
    self.remotePort = remotePort
  }

  public init(path: TcpPath) {
    self.init(
      local: path.localAddress, remote: path.remoteAddress, localPort: path.localPort,
      remotePort: path.remotePort)
  }

  /// The reversed tuple is how this connection appears in ICMP errors and
  /// in peer-originated lookups: the embedded original packet carries the
  /// connection's own addresses in the local positions.
  public var reversed: TcpTuple {
    TcpTuple(local: remote, remote: local, localPort: remotePort, remotePort: localPort)
  }
}

extension TcpFlow {
  /// The flow of a connection path, without passing through the array form.
  init(path: TcpPath) {
    self.init(
      local: path.localAddress, remote: path.remoteAddress, localPort: path.localPort,
      remotePort: path.remotePort)
  }

  /// The flow of a tuple; nil when its ends are not one address family.
  init?(_ tuple: TcpTuple) {
    guard tuple.local.family == tuple.remote.family else { return nil }
    self.init(
      local: tuple.local, remote: tuple.remote, localPort: tuple.localPort,
      remotePort: tuple.remotePort)
  }
}

/// The live connection objects of one table generation, one in each slot of
/// owner memory, beside the `FlowTable` that names the slots and the uniform
/// slab memory each slot lends its connection. This is the converted
/// connection table's storage owner: neither the connection object nor its
/// rings are heap boxes. An object slot can be reused when its occupant
/// moves out; the slab that occupant borrowed stays lent until the
/// connection ends, so reuse never aliases live ring memory. Copies of this
/// value name the same storage; the owner serializes every mutation and
/// owner memory outlives every connection made over it.
///
/// `objects` is `objectStride` bytes per slot, aligned for `TcpConnection`;
/// `slabWords` is one owner state word plus `layout.wordCount` words per
/// slot; `slabBytes` is the layout's byte count per slot, stride-aligned to
/// eight bytes; `flowWords` is `FlowTable.storageWords(capacity:)` words.
/// Object memory starts uninitialized. Formatting formats the flow index
/// and zeroes every slab state word; attachment trusts the invariant the
/// table maintains: every occupied flow slot holds an initialized object,
/// every free flow slot holds none, and a nonzero slab state word names
/// ring memory a live connection still uses.
public struct TcpConnectionObjectTable {
  private let objects: UnsafeMutableRawBufferPointer
  private let slabWords: UnsafeMutableBufferPointer<UInt64>
  private let slabBytes: UnsafeMutableRawBufferPointer
  private let flows: FlowTable
  private let layout: TcpConnectionLayout
  private let wordStride: Int
  private let byteStride: Int

  /// Byte stride of one object slot, aligned so every slot is a valid
  /// `TcpConnection` address when the base is.
  public static var objectStride: Int {
    let stride = MemoryLayout<TcpConnection>.stride
    let alignment = MemoryLayout<TcpConnection>.alignment
    return (stride + alignment - 1) / alignment * alignment
  }

  /// Bytes of object storage for `capacity` connections; nil outside the
  /// flow table's capacity range or when the memory cannot be addressed.
  public static func objectBytes(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= FlowTable.capacityLimit,
      capacity <= Int.max / objectStride
    else { return nil }
    return capacity * objectStride
  }

  /// Byte stride of one slab byte slot under `layout`; nil when aligning it
  /// cannot be represented.
  public static func slabByteStride(layout: TcpConnectionLayout) -> Int? {
    guard layout.byteCount <= Int.max - 7 else { return nil }
    return (layout.byteCount + 7) / 8 * 8
  }

  /// Words of slab storage for `capacity` connections under `layout`.
  public static func slabWords(capacity: Int, layout: TcpConnectionLayout) -> Int? {
    guard capacity >= 1, capacity <= FlowTable.capacityLimit,
      let stride = slabWordStride(layout: layout), capacity <= Int.max / stride
    else { return nil }
    return capacity * stride
  }

  /// Words in one slab slot: one owner state word, then the connection's
  /// layout words. The state word is zero exactly while the slab may be lent.
  private static func slabWordStride(layout: TcpConnectionLayout) -> Int? {
    guard layout.wordCount > 0, layout.wordCount < Int.max else { return nil }
    return layout.wordCount + 1
  }

  /// Bytes of slab storage for `capacity` connections under `layout`.
  public static func slabBytes(capacity: Int, layout: TcpConnectionLayout) -> Int? {
    guard capacity >= 1, capacity <= FlowTable.capacityLimit,
      let stride = slabByteStride(layout: layout), capacity <= Int.max / stride
    else { return nil }
    return capacity * stride
  }

  /// Words of flow-index storage for `capacity` connections.
  public static func storageWords(capacity: Int) -> Int? {
    FlowTable.storageWords(capacity: capacity)
  }

  private static func valid(
    objects: UnsafeMutableRawBufferPointer,
    slabWords: UnsafeMutableBufferPointer<UInt64>,
    slabBytes: UnsafeMutableRawBufferPointer,
    capacity: Int, layout: TcpConnectionLayout
  ) -> Bool {
    guard let neededObjects = objectBytes(capacity: capacity),
      let neededWords = Self.slabWords(capacity: capacity, layout: layout),
      let neededBytes = Self.slabBytes(capacity: capacity, layout: layout),
      objects.count >= neededObjects, slabWords.count >= neededWords,
      slabBytes.count >= neededBytes,
      let objectBase = objects.baseAddress, let byteBase = slabBytes.baseAddress
    else { return false }
    let alignment = MemoryLayout<TcpConnection>.alignment
    return UInt(UInt(bitPattern: objectBase)) % UInt(alignment) == 0
      && UInt(UInt(bitPattern: byteBase)) % 8 == 0
  }

  /// Format empty table state in owner memory. Nil when any storage is too
  /// short, the capacity is out of range or the object or slab memory is not
  /// aligned for what it must hold.
  public init?(
    formatting objects: UnsafeMutableRawBufferPointer,
    slabWords: UnsafeMutableBufferPointer<UInt64>,
    slabBytes: UnsafeMutableRawBufferPointer,
    flowWords: UnsafeMutableBufferPointer<UInt64>, capacity: Int,
    layout: TcpConnectionLayout, key: (UInt64, UInt64)
  ) {
    guard Self.valid(
      objects: objects, slabWords: slabWords, slabBytes: slabBytes,
      capacity: capacity, layout: layout),
      let stride = Self.slabByteStride(layout: layout),
      let wordsStride = Self.slabWordStride(layout: layout),
      let flows = FlowTable(formatting: flowWords, capacity: capacity, key: key)
    else { return nil }
    self.objects = objects
    self.slabWords = slabWords
    self.slabBytes = slabBytes
    self.flows = flows
    self.layout = layout
    wordStride = wordsStride
    byteStride = stride
    for slot in 0..<capacity { slabWords[slot * wordsStride] = 0 }
  }

  /// Attach existing table memory. The object-placement invariant cannot be
  /// proven from bytes, so composition uses this only for memory the table
  /// itself formatted and has maintained since. `layout` must be the one the
  /// memory was formatted for.
  public init?(
    attaching objects: UnsafeMutableRawBufferPointer,
    slabWords: UnsafeMutableBufferPointer<UInt64>,
    slabBytes: UnsafeMutableRawBufferPointer,
    flowWords: UnsafeMutableBufferPointer<UInt64>, layout: TcpConnectionLayout
  ) {
    guard let flows = FlowTable(attaching: flowWords),
      Self.valid(
        objects: objects, slabWords: slabWords, slabBytes: slabBytes,
        capacity: flows.capacity, layout: layout),
      let stride = Self.slabByteStride(layout: layout),
      let wordsStride = Self.slabWordStride(layout: layout)
    else { return nil }
    self.objects = objects
    self.slabWords = slabWords
    self.slabBytes = slabBytes
    self.flows = flows
    self.layout = layout
    wordStride = wordsStride
    byteStride = stride
  }

  public var count: Int { flows.count }
  public var capacity: Int { flows.capacity }
  /// The uniform layout every slot can hold. A connection needing more is
  /// refused before it touches the slot.
  public var slotLayout: TcpConnectionLayout { layout }

  // Invariant: `slot` is below capacity, and every storage holds at least
  // `capacity` strides from a nonnull aligned base, as both initializers
  // proved.
  private func object(_ slot: Int) -> UnsafeMutablePointer<TcpConnection> {
    precondition(slot >= 0 && slot < capacity)
    return objects.baseAddress!.advanced(by: slot * Self.objectStride)
      .assumingMemoryBound(to: TcpConnection.self)
  }

  private func slab(_ slot: Int) -> (
    words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer
  ) {
    precondition(slot >= 0 && slot < capacity)
    let wordBase = slabWords.baseAddress!.advanced(by: slot * wordStride + 1)
    let byteBase = slabBytes.baseAddress!.advanced(by: slot * byteStride)
    return (
      UnsafeMutableBufferPointer(start: wordBase, count: layout.wordCount),
      UnsafeMutableRawBufferPointer(start: byteBase, count: byteStride)
    )
  }

  private func slabOwner(_ slot: Int) -> UnsafeMutablePointer<UInt64> {
    precondition(slot >= 0 && slot < capacity)
    return slabWords.baseAddress!.advanced(by: slot * wordStride)
  }

  /// The slab of the slot the next successful insertion will use when it is
  /// not lent. A lent slot answers nil even though the flow slot is free:
  /// lending it again would alias a connection that was moved out or has not
  /// been inserted yet.
  private func nextFreeSlab() -> (
    words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer,
    owner: UnsafeMutablePointer<UInt64>
  )? {
    guard let slot = flows.nextFreeSlot else { return nil }
    let owner = slabOwner(slot)
    guard owner.pointee == 0 else { return nil }
    let memory = slab(slot)
    return (memory.words, memory.bytes, owner)
  }

  /// Whether `connection` works over one of this table's slab slots. This is
  /// owner evidence for the converted composition; placement is decided by
  /// slot arithmetic, never by scanning the slots.
  public func usesTableSlab(_ connection: borrowing TcpConnection) -> Bool {
    guard let wordBase = connection.slabWordBase, let byteBase = connection.slabByteBase,
      let firstWord = slabWords.baseAddress, let firstByte = slabBytes.baseAddress
    else { return false }
    let wordAddress = UInt(UInt(bitPattern: wordBase))
    let byteAddress = UInt(UInt(bitPattern: byteBase))
    let wordOrigin = UInt(UInt(bitPattern: firstWord))
    let byteOrigin = UInt(UInt(bitPattern: firstByte))
    guard wordAddress >= wordOrigin, byteAddress >= byteOrigin else { return false }
    let wordStride = UInt(self.wordStride) * UInt(MemoryLayout<UInt64>.stride)
    let byteStride = UInt(self.byteStride)
    let wordOffset = wordAddress - wordOrigin
    let byteOffset = byteAddress - byteOrigin
    let ownerWordBytes = UInt(MemoryLayout<UInt64>.stride)
    guard wordOffset >= ownerWordBytes else { return false }
    let connectionWordOffset = wordOffset - ownerWordBytes
    guard wordStride > 0, byteStride > 0, connectionWordOffset % wordStride == 0,
      byteOffset % byteStride == 0
    else { return false }
    let wordSlot = connectionWordOffset / wordStride
    let byteSlot = byteOffset / byteStride
    return wordSlot == byteSlot && wordSlot < UInt(capacity)
  }

  /// Whether a creation layout stays inside the uniform slot's individual
  /// capacities. Total byte size alone is not the test: receive sizing and
  /// emission scratch are owner policy, not slack one region may borrow from
  /// another.
  private static func fits(_ needed: TcpConnectionLayout, in layout: TcpConnectionLayout) -> Bool {
    needed.receiveBytes <= layout.receiveBytes && needed.sendBudget <= layout.sendBudget
      && needed.references <= layout.references && needed.flights <= layout.flights
      && needed.holds <= layout.holds && needed.receiveGaps <= layout.receiveGaps
      && needed.scratchRange.count <= layout.scratchRange.count
      && needed.wordCount <= layout.wordCount && needed.byteCount <= layout.byteCount
  }

  /// Create an active-open connection over the slab of the slot the next
  /// insertion will use. Nil means the table is full, that slab is still lent,
  /// the creation parameters are invalid or they need more than the uniform
  /// slot layout holds. A nil creation touches no table state. The returned
  /// connection borrows table memory: insert it promptly and never let it
  /// outlive the owner memory.
  public func makeConnection(
    path: TcpPath, initialSequence: UInt32, receiveBytes: Int, retries: Int = 5,
    timestampOffset: UInt32? = nil, control: TcpControlLaw = .bbr,
    multipathKey: UInt64? = nil, multipathRequireChecksum: Bool = false,
    multipathJoin: MpJoinHandshake? = nil
  ) -> TcpConnection? {
    guard let needed = TcpConnectionLayout(
      sendBudget: TcpConnection.outputByteCapacity, receiveBytes: receiveBytes,
      scratchBytes: TcpConnection.segmentScratchBytes(path: path)),
      Self.fits(needed, in: layout),
      let slab = nextFreeSlab()
    else { return nil }
    slab.owner.pointee = 1
    guard
      var connection = TcpConnection(
        path: path, initialSequence: initialSequence, receiveBytes: receiveBytes,
        retries: retries, timestampOffset: timestampOffset, control: control,
        multipathKey: multipathKey, multipathRequireChecksum: multipathRequireChecksum,
        multipathJoin: multipathJoin, slabWords: slab.words, slabBytes: slab.bytes,
        ownsSlab: false)
    else {
      slab.owner.pointee = 0
      return nil
    }
    connection.adoptSlabOwner(slab.owner)
    return connection
  }

  /// Create a promoted passive connection over the slab of the slot the
  /// next insertion will use, with the same nil and ownership contract as
  /// active creation.
  func makeConnection(
    accepted path: TcpPath, localNext: UInt32, peer: TcpPeerSyn,
    payload: PacketBytes = PacketBytes(UnsafeRawBufferPointer(start: nil, count: 0)), capacity: Int,
    timestampOffset: UInt32?, now: UInt64, control: TcpControlLaw = .bbr,
    multipathResponder: MpResponder? = nil,
    multipathJoinResponder: MpJoinResponder? = nil,
    earlySynReceived: Bool = false
  ) -> TcpConnection? {
    guard let needed = TcpConnectionLayout(
      sendBudget: TcpConnection.outputByteCapacity, receiveBytes: capacity,
      scratchBytes: TcpConnection.segmentScratchBytes(path: path)),
      Self.fits(needed, in: layout),
      let slab = nextFreeSlab()
    else { return nil }
    slab.owner.pointee = 1
    guard
      var connection = TcpConnection(
        accepted: path, localNext: localNext, peer: peer, payload: payload,
        capacity: capacity, timestampOffset: timestampOffset, now: now, control: control,
        multipathResponder: multipathResponder, multipathJoinResponder: multipathJoinResponder,
        earlySynReceived: earlySynReceived, slabWords: slab.words, slabBytes: slab.bytes,
        ownsSlab: false)
    else {
      slab.owner.pointee = 0
      return nil
    }
    connection.adoptSlabOwner(slab.owner)
    return connection
  }

  /// Move a connection into a free slot and register its tuple. Nil means
  /// the table is full or the tuple is already registered; the consumed
  /// connection is then destroyed unused, exactly as the hosted table's
  /// insertion contract already handled a refusal. The connection's slab is
  /// ordinarily the slot memory `makeConnection` supplied, but the primitive
  /// does not require that: composition may own equivalent memory elsewhere.
  public func insert(_ connection: consuming TcpConnection) -> UInt64? {
    guard let id = flows.insert(TcpFlow(path: connection.path)) else { return nil }
    object(Int(id & 0xffff_ffff)).initialize(to: consume connection)
    return id
  }

  /// Move the connection `id` names out of the table. Nil means the id is
  /// stale; object destruction is then the returned value's ordinary end. A
  /// connection over table slab memory keeps that slab lent until it ends,
  /// and owner memory must outlive it.
  public func remove(_ id: UInt64) -> TcpConnection? {
    guard let slot = flows.remove(id) else { return nil }
    return object(slot).move()
  }

  /// Flow lookup for input demultiplexing.
  public func find(_ flow: TcpFlow) -> UInt64? { flows.find(flow) }

  /// The id occupying `slot`, or nil when the slot is free or out of range.
  public func id(atSlot slot: Int) -> UInt64? { flows.id(atSlot: slot) }

  /// Mutating access under the owner's serialization. The connection cannot
  /// escape the closure; removal remains an operation outside the borrow.
  @discardableResult
  public func withConnection<T>(_ id: UInt64, _ body: (inout TcpConnection) -> T) -> T? {
    guard let slot = flows.slot(of: id) else { return nil }
    return body(&object(slot).pointee)
  }

  /// Destroy every live connection and empty the flow index. Teardown uses
  /// this when the owner, rather than a moved-out connection value, is
  /// ending the generation.
  public func removeAll() {
    for slot in 0..<capacity {
      guard let id = flows.id(atSlot: slot), flows.remove(id) != nil else { continue }
      object(slot).deinitialize(count: 1)
    }
  }
}
