/// A user trace counter's service-side identity. User records supply category
/// and name bytes, never a track UUID; this key is what the trace service
/// interns.
public struct PerfettoCounterKey: Hashable, Sendable {
  public let category: String
  public let name: String

  public init(category: String, name: String) {
    self.category = category
    self.name = name
  }
}

/// One track UUID and the descriptor packet that must enter the export before
/// any event that uses the UUID.
public struct PerfettoTrackDeclaration: Sendable {
  public let uuid: UInt64
  public let packet: [UInt8]

  public init(uuid: UInt64, packet: [UInt8]) {
    self.uuid = uuid
    self.packet = packet
  }
}

/// Allocates every Perfetto track UUID of one exported trace. Regular CPU and
/// thread tracks come from the same counter as interned user-counter tracks,
/// so a user event can never land on another track by collision or by bytes in
/// its record. The caller serializes the service loop that owns this value.
///
/// Counter interning is bounded by the service-supplied capacity. A repeated
/// counter is one dictionary lookup and emits no duplicate descriptor; only a
/// newly interned counter carries a descriptor packet.
public struct PerfettoTrackAllocator: Sendable {
  public let counterCapacity: Int
  private var nextTrack: UInt64
  private var counters: [PerfettoCounterKey: UInt64] = [:]

  /// Nil when `firstTrack` is zero (the implicit global track) or the counter
  /// capacity is negative. UUID exhaustion is the end of the allocator rather
  /// than a wrap onto track zero or an older track.
  public init?(firstTrack: UInt64 = 1, counterCapacity: Int) {
    guard firstTrack != 0, counterCapacity >= 0 else { return nil }
    nextTrack = firstTrack
    self.counterCapacity = counterCapacity
  }

  /// Allocate a regular kernel-CPU or user-thread track and its descriptor.
  public mutating func declareTrack(_ label: String, counter: Bool = false)
    -> PerfettoTrackDeclaration?
  {
    guard nextTrack != 0 else { return nil }
    let uuid = nextTrack
    nextTrack = nextTrack == UInt64.max ? 0 : nextTrack + 1
    return PerfettoTrackDeclaration(uuid: uuid, packet: perfettoTrack(uuid, label, counter))
  }

  /// Resolve a user counter's service-interned track. The descriptor is
  /// present only the first time this `(category, name)` is interned; a full
  /// table interns nothing and allocates no UUID.
  public mutating func counterTrack(
    category: String, name: String
  ) -> (uuid: UInt64, declaration: PerfettoTrackDeclaration?)? {
    let key = PerfettoCounterKey(category: category, name: name)
    if let uuid = counters[key] { return (uuid, nil) }
    guard counters.count < counterCapacity else { return nil }
    guard let declaration = declareTrack(category + "/" + name, counter: true) else { return nil }
    counters[key] = declaration.uuid
    return (declaration.uuid, declaration)
  }
}
