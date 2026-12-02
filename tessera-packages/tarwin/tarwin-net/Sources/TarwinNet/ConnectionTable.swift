/// Connection registry for the composition runtime (COMPOSITION.md §4).
/// Fixed capacity, slot-id stable while occupied — the id is what the timer
/// queue and interface generation key off. Connections are noncopyable and
/// kernel-exclusive: they move in, they move out, access is always through
/// a mutating closure so borrow discipline is structural. Serialization is
/// the owner's, as everywhere in this package.

/// Connection identity: the 4-tuple. Path properties (mtu, hops) are not
/// identity — a path MTU change must never re-key a connection.
public struct TcpTuple: Equatable, Hashable, Sendable {
  public let local: [UInt8], remote: [UInt8], localPort: UInt16, remotePort: UInt16
  public init(local: [UInt8], remote: [UInt8], localPort: UInt16, remotePort: UInt16) {
    self.local = local
    self.remote = remote
    self.localPort = localPort
    self.remotePort = remotePort
  }
  public init(path: TcpPath) {
    self.init(
      local: path.local, remote: path.remote, localPort: path.localPort,
      remotePort: path.remotePort)
  }
  /// The reversed tuple is how this connection appears in ICMP errors and
  /// in peer-originated lookups: the embedded original packet carries the
  /// connection's own addresses in the local positions.
  public var reversed: TcpTuple {
    TcpTuple(local: remote, remote: local, localPort: remotePort, remotePort: localPort)
  }
}

public final class ConnectionTable {
  private final class Slot {
    var connection: TcpConnection?
    var generation: UInt64 = 0
    init() { connection = nil }
  }
  private let slots: [Slot]
  /// Tuple demux index. Network input cannot scan the connection inventory:
  /// the cost of receiving one packet is independent of how many unrelated
  /// streams exist. The table is bounded by `capacity`, so the index is
  /// bounded by the same fixed kernel memory fact.
  private var tupleIndex: [TcpTuple: Int]
  /// Free slot numbers, with the tail as the allocation end. Slot recycling
  /// is constant-time whether the table has one connection or is nearly full.
  private var freeSlots: [Int]
  public let capacity: Int
  public private(set) var count = 0

  public init(capacity: Int) {
    precondition(capacity > 0)
    self.capacity = capacity
    slots = (0..<capacity).map { _ in Slot() }
    tupleIndex = Dictionary(minimumCapacity: capacity)
    freeSlots = Array((0..<capacity).reversed())
  }

  /// Slot identity is index + generation: reuse of a slot never collides
  /// with a stale id handed out before the previous occupant was removed.
  private func id(_ index: Int, generation: UInt64) -> UInt64 {
    UInt64(generation) << 32 | UInt64(index)
  }

  /// Move a connection in. Nil means the table is full or the tuple is
  /// already registered — tuple collisions are never silently merged.
  public func insert(_ connection: consuming TcpConnection) -> UInt64? {
    let tuple = TcpTuple(path: connection.path)
    guard tupleIndex[tuple] == nil, let index = freeSlots.popLast() else { return nil }
    slots[index].generation &+= 1
    slots[index].connection = consume connection
    tupleIndex[tuple] = index
    count += 1
    return id(index, generation: slots[index].generation)
  }

  /// Move a connection out by id. Stale ids (slot reused since) yield nil.
  public func remove(_ id: UInt64) -> TcpConnection?? {
    let index = Int(id & 0xffff_ffff)
    guard index < capacity, slots[index].connection != nil,
      self.id(index, generation: slots[index].generation) == id
    else { return nil }
    if let tuple: TcpTuple = withConnection(id, { TcpTuple(path: $0.path) }) {
      tupleIndex[tuple] = nil
    }
    count -= 1
    freeSlots.append(index)
    return slots[index].connection.take()
  }

  /// Tuple lookup for input demux. This is the receive fast path: one exact
  /// hash lookup, never a scan whose cost grows with unrelated connections.
  public func find(_ tuple: TcpTuple) -> UInt64? {
    guard let index = tupleIndex[tuple], index < capacity, slots[index].connection != nil
    else { return nil }
    return id(index, generation: slots[index].generation)
  }

  /// Mutating access under the owner's serialization. The connection cannot
  /// escape the closure; removal inside the closure is impossible because
  /// removal needs the id and the table — do it outside.
  @discardableResult
  public func withConnection<T>(_ id: UInt64, _ body: (inout TcpConnection) -> T) -> T? {
    let index = Int(id & 0xffff_ffff)
    guard index < capacity, slots[index].connection != nil,
      self.id(index, generation: slots[index].generation) == id
    else { return nil }
    return body(&slots[index].connection!)
  }

  /// Live ids in slot order, for timer-driven pump cycles. Snapshot: the
  /// owner re-validates each id at use since mutations may interleave.
  public func liveIds() -> [UInt64] {
    var out: [UInt64] = []
    for (index, slot) in slots.enumerated() where slot.connection != nil {
      out.append(id(index, generation: slot.generation))
    }
    return out
  }
}
