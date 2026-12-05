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
/// owner memory, beside the `FlowTable` that names the slots. This is the
/// object-placement half of the converted connection table: the table never
/// puts a connection behind a heap box, and slot memory is reused only after
/// the old occupant has been moved out or destroyed. Copies of this value
/// name the same storage; the owner serializes every mutation.
///
/// `objects` is `objectStride` bytes per slot, aligned for `TcpConnection`;
/// `flowWords` is `FlowTable.storageWords(capacity:)` words. Object memory
/// starts uninitialized. Formatting only formats the flow index — it does
/// not write object memory — and attachment trusts the same invariant the
/// table maintains: every occupied flow slot holds an initialized object,
/// every free slot holds none.
public struct TcpConnectionObjectTable {
  private let objects: UnsafeMutableRawBufferPointer
  private let flows: FlowTable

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

  /// Words of flow-index storage for `capacity` connections.
  public static func storageWords(capacity: Int) -> Int? {
    FlowTable.storageWords(capacity: capacity)
  }

  private static func valid(
    objects: UnsafeMutableRawBufferPointer, capacity: Int
  ) -> Bool {
    guard let needed = objectBytes(capacity: capacity), objects.count >= needed,
      let base = objects.baseAddress
    else { return false }
    let alignment = MemoryLayout<TcpConnection>.alignment
    return UInt(UInt(bitPattern: base)) % UInt(alignment) == 0
  }

  /// Format empty table state in owner memory. Nil when either storage is
  /// too short, the capacity is out of range or the object memory is not
  /// aligned for a connection.
  public init?(
    formatting objects: UnsafeMutableRawBufferPointer,
    flowWords: UnsafeMutableBufferPointer<UInt64>, capacity: Int,
    key: (UInt64, UInt64)
  ) {
    guard Self.valid(objects: objects, capacity: capacity),
      let flows = FlowTable(formatting: flowWords, capacity: capacity, key: key)
    else { return nil }
    self.objects = objects
    self.flows = flows
  }

  /// Attach existing table memory. The object-placement invariant cannot be
  /// proven from bytes, so composition uses this only for memory the table
  /// itself formatted and has maintained since.
  public init?(
    attaching objects: UnsafeMutableRawBufferPointer,
    flowWords: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard let flows = FlowTable(attaching: flowWords),
      Self.valid(objects: objects, capacity: flows.capacity)
    else { return nil }
    self.objects = objects
    self.flows = flows
  }

  public var count: Int { flows.count }
  public var capacity: Int { flows.capacity }

  // Invariant: `slot` is below capacity, and `objects` holds at least
  // `capacity` aligned strides from a nonnull aligned base, as both
  // initializers proved.
  private func object(_ slot: Int) -> UnsafeMutablePointer<TcpConnection> {
    precondition(slot >= 0 && slot < capacity)
    return objects.baseAddress!.advanced(by: slot * Self.objectStride)
      .assumingMemoryBound(to: TcpConnection.self)
  }

  /// Move a connection into a free slot and register its tuple. Nil means
  /// the table is full or the tuple is already registered; the consumed
  /// connection is then destroyed unused, exactly as the hosted table's
  /// insertion contract already handled a refusal.
  public func insert(_ connection: consuming TcpConnection) -> UInt64? {
    guard let id = flows.insert(TcpFlow(path: connection.path)) else { return nil }
    object(Int(id & 0xffff_ffff)).initialize(to: consume connection)
    return id
  }

  /// Move the connection `id` names out of the table. Nil means the id is
  /// stale; object destruction is then the returned value's ordinary end.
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

