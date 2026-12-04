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

extension TcpFlow {
  /// The flow of a connection path, without passing through the array form.
  init(path: TcpPath) {
    self.init(
      local: path.localAddress, remote: path.remoteAddress, localPort: path.localPort,
      remotePort: path.remotePort)
  }

  /// The inline form of a tuple; nil when an address is not 4 or 16 bytes.
  init?(_ tuple: TcpTuple) {
    guard let local = NetAddress(tuple.local), let remote = NetAddress(tuple.remote) else {
      return nil
    }
    self.init(
      local: local, remote: remote, localPort: tuple.localPort, remotePort: tuple.remotePort)
  }
}

/// The connections of a pump while it still allocates: the slots, the ids
/// and the demultiplexing index are a `FlowTable` in words this owns, and
/// the connections sit beside it, one per slot.
public final class ConnectionTable {
  private final class Slot {
    var connection: TcpConnection?
    init() { connection = nil }
  }
  private let slots: [Slot]
  /// The `FlowTable`: bounded by `capacity`, so by the same fixed kernel
  /// memory fact as the slots.
  private var words: [UInt64]
  public let capacity: Int
  public var count: Int { Int(words[0]) }

  /// `key` keys the demultiplexing hash; the owner draws it from its
  /// entropy source so peers cannot aim tuples at one probe run.
  public init(capacity: Int, key: (UInt64, UInt64) = (0, 0)) {
    precondition(capacity > 0)
    self.capacity = capacity
    slots = (0..<capacity).map { _ in Slot() }
    guard let needed = FlowTable.storageWords(capacity: capacity) else {
      preconditionFailure("connection table capacity out of range")
    }
    words = [UInt64](repeating: 0, count: needed)
    words.withUnsafeMutableBufferPointer {
      _ = FlowTable(formatting: $0, capacity: capacity, key: key)!
    }
  }

  private func withFlows<R>(_ body: (FlowTable) -> R) -> R {
    words.withUnsafeMutableBufferPointer { body(FlowTable(attaching: $0)!) }
  }

  /// Move a connection in. Nil means the table is full or the tuple is
  /// already registered — tuple collisions are never silently merged.
  public func insert(_ connection: consuming TcpConnection) -> UInt64? {
    guard let id = withFlows({ $0.insert(TcpFlow(path: connection.path)) })
    else { return nil }
    slots[Int(id & 0xffff_ffff)].connection = consume connection
    return id
  }

  /// Move a connection out by id. Stale ids (slot reused since) yield nil.
  public func remove(_ id: UInt64) -> TcpConnection?? {
    guard let slot = withFlows({ $0.remove(id) }) else { return nil }
    return slots[slot].connection.take()
  }

  /// Flow lookup for input demux. This is the receive fast path: one exact
  /// hash lookup, never a scan whose cost grows with unrelated connections.
  public func find(_ flow: TcpFlow) -> UInt64? {
    withFlows { $0.find(flow) }
  }

  /// Array-form tuple lookup, for the hosted callers not yet converted.
  public func find(_ tuple: TcpTuple) -> UInt64? {
    guard let flow = TcpFlow(tuple) else { return nil }
    return find(flow)
  }

  /// Mutating access under the owner's serialization. The connection cannot
  /// escape the closure; removal inside the closure is impossible because
  /// removal needs the id and the table — do it outside.
  @discardableResult
  public func withConnection<T>(_ id: UInt64, _ body: (inout TcpConnection) -> T) -> T? {
    guard let slot = withFlows({ $0.slot(of: id) }) else { return nil }
    return body(&slots[slot].connection!)
  }

  /// Live ids in slot order, for timer-driven pump cycles. Snapshot: the
  /// owner re-validates each id at use since mutations may interleave.
  public func liveIds() -> [UInt64] {
    withFlows { flows in
      var out: [UInt64] = []
      for slot in 0..<capacity {
        if let id = flows.id(atSlot: slot) { out.append(id) }
      }
      return out
    }
  }
}
