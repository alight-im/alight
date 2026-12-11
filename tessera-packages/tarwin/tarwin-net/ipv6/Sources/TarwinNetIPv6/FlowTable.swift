/// A stream's identity in inline form: the 4-tuple. Path properties (MTU,
/// hop limit) are not identity — a path MTU change never re-keys a stream.
public struct TcpFlow: Equatable, Sendable {
  public let local: NetAddress
  public let remote: NetAddress
  public let localPort: UInt16
  public let remotePort: UInt16

  public init(local: NetAddress, remote: NetAddress, localPort: UInt16, remotePort: UInt16) {
    self.local = local
    self.remote = remote
    self.localPort = localPort
    self.remotePort = remotePort
  }

  /// How the stream appears in ICMP errors and in peer-originated lookups:
  /// the embedded original packet carries the stream's own addresses in the
  /// local positions.
  public var reversed: TcpFlow {
    TcpFlow(local: remote, remote: local, localPort: remotePort, remotePort: localPort)
  }
}

/// The slots of a connection table and the demultiplexing index over them:
/// which slot a 4-tuple names, which slots are free, and the generation
/// that tells a slot's occupant from the one before it. The connections
/// themselves live with the owner, one per slot.
///
/// Allocation-free (decisions NET-036, NET-038). All state lives in words
/// the owner supplies, sized by `storageWords(capacity:)`. Input finds a
/// stream with one keyed hash and a short probe, whatever the table holds:
/// the index is open-addressed, at most half full and closed by
/// backward-shift deletion, and its hash is SipHash-1-3 under a key the
/// owner draws, so a peer choosing addresses and ports cannot aim them at
/// one probe run. Copies of this value name the same storage.
///
/// A stream's id is its slot in the low 32 bits and the slot's generation
/// above: an id handed out before a slot was reused never names the new
/// occupant.
///
/// Storage layout, in 64-bit words:
///   0 live count, 1 capacity, 2 first free slot (index + 1, 0 none),
///   3 index slot count, 4...5 hash key, 6...7 unused,
///   then `capacity` entries of 6 words: generation (low 32 bits) and the
///   occupied flag (bit 63); for an occupied slot the two words of the
///   local address, the two of the remote address, and the ports and
///   address families; a free slot chains to the next through word 1.
///   Then the index: one word per index slot, a slot's index + 1 or 0.
public struct FlowTable {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 8
  private static let entryWords = 6
  private static let occupied: UInt64 = 1 << 63

  /// The largest capacity one table can be formatted with: a slot index
  /// fits the low half of an id.
  public static var capacityLimit: Int { 1 << 31 }

  /// The smallest power of two that keeps `capacity` streams at most half
  /// full, and at least four. `capacity` is within 1...capacityLimit.
  private static func indexSlots(for capacity: Int) -> Int {
    let wanted = UInt64(max(capacity * 2, 4))
    return 1 << (64 - (wanted - 1).leadingZeroBitCount)
  }

  /// Words of storage a table of `capacity` streams needs; nil for a
  /// capacity outside 1...capacityLimit.
  public static func storageWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit else { return nil }
    return header + capacity * entryWords + indexSlots(for: capacity)
  }

  /// Format `storage` as an empty table hashing under `key`, which the
  /// owner draws from its entropy source. Nil when the storage is shorter
  /// than `storageWords(capacity:)`.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int,
    key: (UInt64, UInt64)
  ) {
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed
    else { return nil }
    words = storage
    // Invariant: `needed <= storage.count`, so every word written below is
    // inside the owner's storage.
    for i in 0..<needed { words[i] = 0 }
    words[1] = UInt64(capacity)
    words[3] = UInt64(Self.indexSlots(for: capacity))
    words[4] = key.0
    words[5] = key.1
    // Free slots chain in slot order, so an empty table fills from slot 0.
    for slot in 0..<capacity {
      words[Self.header + slot * Self.entryWords + 1] = slot + 1 < capacity ? UInt64(slot + 2) : 0
    }
    words[2] = 1
  }

  /// Use `storage` a table was formatted in. Nil when its header does not
  /// describe a table that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[1] >= 1,
      storage[1] <= UInt64(Self.capacityLimit)
    else { return nil }
    let capacity = Int(storage[1])
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      storage[0] <= storage[1], storage[2] <= storage[1],
      storage[3] == UInt64(Self.indexSlots(for: capacity))
    else { return nil }
    words = storage
  }

  public var count: Int { Int(words[0]) }
  public var capacity: Int { Int(words[1]) }
  /// The slot the next successful insertion will use, or nil when full.
  /// Owners that lend per-slot resources use this to prepare exactly that
  /// slot; insertion itself remains the only state mutation.
  public var nextFreeSlot: Int? {
    guard words[2] != 0 else { return nil }
    return Int(words[2] - 1)
  }
  private var indexSlots: Int { Int(words[3]) }

  // Invariant for the accessors below: slots are below `capacity` and index
  // slots below `indexSlots`; both initializers proved the storage holds
  // that many entries and index words after the header.
  private func entry(_ slot: Int) -> Int { Self.header + slot * Self.entryWords }
  private func indexWord(_ indexSlot: Int) -> Int {
    Self.header + capacity * Self.entryWords + indexSlot
  }

  private func isOccupied(_ slot: Int) -> Bool { words[entry(slot)] & Self.occupied != 0 }

  private func id(_ slot: Int) -> UInt64 {
    (words[entry(slot)] & 0xffff_ffff) << 32 | UInt64(slot)
  }

  private static func ports(_ flow: TcpFlow) -> UInt64 {
    UInt64(flow.localPort) << 16 | UInt64(flow.remotePort)
      | (flow.local.isV6 ? 1 << 32 : 0) | (flow.remote.isV6 ? 1 << 33 : 0)
  }

  private func holds(_ slot: Int, _ flow: TcpFlow) -> Bool {
    let e = entry(slot)
    return words[e + 1] == flow.local.high && words[e + 2] == flow.local.low
      && words[e + 3] == flow.remote.high && words[e + 4] == flow.remote.low
      && words[e + 5] == Self.ports(flow)
  }

  private func address(_ high: UInt64, _ low: UInt64, v6: Bool) -> NetAddress {
    v6 ? NetAddress(v6High: high, low: low) : NetAddress(v4: UInt32(truncatingIfNeeded: high >> 32))
  }

  private func flow(atOccupied slot: Int) -> TcpFlow {
    let e = entry(slot)
    let ports = words[e + 5]
    return TcpFlow(
      local: address(words[e + 1], words[e + 2], v6: ports & (1 << 32) != 0),
      remote: address(words[e + 3], words[e + 4], v6: ports & (1 << 33) != 0),
      localPort: UInt16(truncatingIfNeeded: ports >> 16),
      remotePort: UInt16(truncatingIfNeeded: ports))
  }

  /// SipHash-1-3 state: one compression round per word, three to finish.
  struct Sip {
    var v0: UInt64, v1: UInt64, v2: UInt64, v3: UInt64

    init(_ key0: UInt64, _ key1: UInt64) {
      v0 = key0 ^ 0x736f_6d65_7073_6575
      v1 = key1 ^ 0x646f_7261_6e64_6f6d
      v2 = key0 ^ 0x6c79_6765_6e65_7261
      v3 = key1 ^ 0x7465_6462_7974_6573
    }

    mutating func round() {
      v0 = v0 &+ v1
      v1 = (v1 << 13 | v1 >> 51) ^ v0
      v0 = v0 << 32 | v0 >> 32
      v2 = v2 &+ v3
      v3 = (v3 << 16 | v3 >> 48) ^ v2
      v0 = v0 &+ v3
      v3 = (v3 << 21 | v3 >> 43) ^ v0
      v2 = v2 &+ v1
      v1 = (v1 << 17 | v1 >> 47) ^ v2
      v2 = v2 << 32 | v2 >> 32
    }

    mutating func absorb(_ word: UInt64) {
      v3 ^= word
      round()
      v0 ^= word
    }

    mutating func finish() -> UInt64 {
      v2 ^= 0xff
      round()
      round()
      round()
      return v0 ^ v1 ^ v2 ^ v3
    }
  }

  /// SipHash-1-3 of the five words that spell a flow, under the table's key.
  private func home(
    _ a: UInt64, _ b: UInt64, _ c: UInt64, _ d: UInt64, _ e: UInt64
  ) -> Int {
    var sip = Sip(words[4], words[5])
    sip.absorb(a)
    sip.absorb(b)
    sip.absorb(c)
    sip.absorb(d)
    sip.absorb(e)
    // The length block: forty bytes were absorbed.
    sip.absorb(40 << 56)
    return Int(sip.finish() & UInt64(indexSlots - 1))
  }

  private func home(_ flow: TcpFlow) -> Int {
    home(flow.local.high, flow.local.low, flow.remote.high, flow.remote.low, Self.ports(flow))
  }

  private func home(ofOccupied slot: Int) -> Int {
    let e = entry(slot)
    return home(words[e + 1], words[e + 2], words[e + 3], words[e + 4], words[e + 5])
  }

  /// The index slot naming `flow`'s slot, or the empty one its probe run
  /// ends at. The index is at most half full, so the probe ends.
  private func probe(_ flow: TcpFlow) -> (indexSlot: Int, slot: Int?) {
    var indexSlot = home(flow)
    while true {
      let name = words[indexWord(indexSlot)]
      if name == 0 { return (indexSlot, nil) }
      let slot = Int(name - 1)
      if holds(slot, flow) { return (indexSlot, slot) }
      indexSlot = (indexSlot + 1) & (indexSlots - 1)
    }
  }

  /// Register a stream and name its slot. Nil, changing nothing, when the
  /// table is full or the tuple is already registered — tuple collisions
  /// are never silently merged.
  public func insert(_ flow: TcpFlow) -> UInt64? {
    let place = probe(flow)
    guard place.slot == nil, words[2] != 0 else { return nil }
    let slot = Int(words[2] - 1)
    let e = entry(slot)
    words[2] = words[e + 1]
    words[e] = ((words[e] &+ 1) & 0xffff_ffff) | Self.occupied
    words[e + 1] = flow.local.high
    words[e + 2] = flow.local.low
    words[e + 3] = flow.remote.high
    words[e + 4] = flow.remote.low
    words[e + 5] = Self.ports(flow)
    words[indexWord(place.indexSlot)] = UInt64(slot + 1)
    words[0] += 1
    return id(slot)
  }

  /// The slot `id` names, or nil when the id is stale: its slot is free or
  /// has been reused since.
  public func slot(of id: UInt64) -> Int? {
    let slot = Int(id & 0xffff_ffff)
    guard slot < capacity, isOccupied(slot), self.id(slot) == id else { return nil }
    return slot
  }

  /// The tuple registered under `id`; nil for a stale id.
  public func flow(of id: UInt64) -> TcpFlow? {
    guard let slot = slot(of: id) else { return nil }
    return flow(atOccupied: slot)
  }

  /// The id of the stream in `slot`, or nil when the slot is free or out
  /// of range. Walking 0..<capacity visits every stream in slot order.
  public func id(atSlot slot: Int) -> UInt64? {
    guard slot >= 0, slot < capacity, isOccupied(slot) else { return nil }
    return id(slot)
  }

  /// Tuple lookup for input demultiplexing: one keyed hash and a short
  /// probe, never a scan of the streams.
  public func find(_ flow: TcpFlow) -> UInt64? {
    guard let slot = probe(flow).slot else { return nil }
    return id(slot)
  }

  /// Free the slot `id` names; the slot it returns is the next one handed
  /// out. Nil, changing nothing, for a stale id.
  public func remove(_ id: UInt64) -> Int? {
    guard let slot = slot(of: id) else { return nil }
    let place = probe(flow(atOccupied: slot))
    guard place.slot == slot else { preconditionFailure("flow index disagrees with its slots") }
    // Close the gap: every later name of the same probe run moves back
    // when its home lies at or before the gap, so no probe meets an empty
    // index slot before its stream.
    var gap = place.indexSlot
    var indexSlot = (gap + 1) & (indexSlots - 1)
    while true {
      let name = words[indexWord(indexSlot)]
      if name == 0 { break }
      let distance = (indexSlot &- home(ofOccupied: Int(name - 1))) & (indexSlots - 1)
      if distance >= ((indexSlot &- gap) & (indexSlots - 1)) {
        words[indexWord(gap)] = name
        gap = indexSlot
      }
      indexSlot = (indexSlot + 1) & (indexSlots - 1)
    }
    words[indexWord(gap)] = 0
    let e = entry(slot)
    words[e] &= 0xffff_ffff
    words[e + 1] = words[2]
    words[2] = UInt64(slot + 1)
    words[0] -= 1
    return slot
  }

  /// Move every stream into `other`, which must be empty, freshly
  /// formatted and at least as large. Every stream keeps its slot and its
  /// generation, so every id handed out stays valid and stale ids stay
  /// stale; `other` keeps its own hash key. False, changing nothing,
  /// otherwise. This table is empty afterwards.
  public func move(into other: FlowTable) -> Bool {
    guard other.count == 0, other.capacity >= capacity,
      other.words.baseAddress != words.baseAddress
    else { return false }
    // Rebuild the free chain of `other` in slot order over the slots that
    // stay free, carrying every generation across.
    var lastFree = 0
    other.words[2] = 0
    for slot in 0..<other.capacity {
      let to = other.entry(slot)
      if slot < capacity {
        let from = entry(slot)
        if isOccupied(slot) {
          for i in 0..<Self.entryWords { other.words[to + i] = words[from + i] }
          let place = other.probe(flow(atOccupied: slot))
          other.words[other.indexWord(place.indexSlot)] = UInt64(slot + 1)
          other.words[0] += 1
          continue
        }
        other.words[to] = words[from] & 0xffff_ffff
      }
      other.words[to + 1] = 0
      if lastFree == 0 { other.words[2] = UInt64(slot + 1) } else {
        other.words[other.entry(lastFree - 1) + 1] = UInt64(slot + 1)
      }
      lastFree = slot + 1
    }
    // Empty this table: every slot free in slot order, generations kept so
    // ids it handed out cannot name a later occupant here either.
    for indexSlot in 0..<indexSlots { words[indexWord(indexSlot)] = 0 }
    for slot in 0..<capacity {
      let e = entry(slot)
      words[e] &= 0xffff_ffff
      words[e + 1] = slot + 1 < capacity ? UInt64(slot + 2) : 0
    }
    words[2] = 1
    words[0] = 0
    return true
  }
}
