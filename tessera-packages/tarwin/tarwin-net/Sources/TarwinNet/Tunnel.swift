import TarwinNetIPv6
/// VPN tunnel endpoint mechanism (Tarwin §21.3.3). A tunnel is not an IP
/// router and it is not a VPN protocol: the application owns encapsulation,
/// cryptography and the outer transport in user space. The kernel-owned part
/// is exact traffic selection (`TunnelRouteTable`), bounded handoff of
/// selected inner packets (`TunnelRing`), and admission of the
/// application's decapsulated inner packets into ordinary input demux.
///
/// Allocation-free (decisions NET-036, NET-061). Every structure lives in
/// storage the owner supplies; a full one refuses and changes nothing.

/// One destination-prefix selection rule. Host bits are spelling, not
/// identity: 192.0.2.1/24 is the route 192.0.2.0/24.
public struct TunnelRoute: Equatable, Sendable {
  /// The prefix with its host bits cleared.
  public let prefix: NetAddress
  public let prefixLength: UInt8

  /// Nil when `prefixLength` is more than the address has bits.
  public init?(prefix: NetAddress, prefixLength: UInt8) {
    guard Int(prefixLength) <= prefix.count * 8 else { return nil }
    self.prefix = tunnelMasked(prefix, bits: Int(prefixLength))
    self.prefixLength = prefixLength
  }
}

private func tunnelMask(_ bits: Int) -> UInt64 {
  if bits <= 0 { return 0 }
  if bits >= 64 { return UInt64.max }
  return UInt64.max << UInt64(64 - bits)
}

/// `address` with every bit after the first `bits` cleared. An IPv4
/// address lies in the top four bytes of `high`, so one mask serves both
/// families.
private func tunnelMasked(_ address: NetAddress, bits: Int) -> NetAddress {
  let high = address.high & tunnelMask(min(bits, 64))
  if !address.isV6 { return NetAddress(v4: UInt32(truncatingIfNeeded: high >> 32)) }
  return NetAddress(v6High: high, low: bits > 64 ? address.low & tunnelMask(bits - 64) : 0)
}

/// Longest-prefix tunnel selection. One exact prefix has one owner:
/// overlapping prefixes of different lengths are valid and the longest
/// match wins, while two tunnels claiming the same prefix is a conflict,
/// never an order-dependent route.
///
/// A lookup costs the same however many tunnels and routes are installed:
/// it probes one keyed index (`FlowTable`) once for each prefix length some
/// route of the destination's family has, longest first, so a default-only
/// VPN costs one probe a packet. The answer for a destination is kept in a
/// direct-mapped memo, which a change of routes empties by advancing a
/// generation; a destination that lands on another's memo slot replaces it,
/// so a peer choosing destinations costs probes and never memory.
///
/// Replacing a tunnel's routes is atomic and costs the old and the new set:
/// the new routes are entered beside the old under a stamp, and only when
/// the whole set stands are the old ones left out dropped; a refusal takes
/// the new ones out again. The index keeps `routeLimitPerTunnel` slots
/// beyond `routeCapacity` for that moment.
///
/// Storage layout, in 64-bit words:
///   0 route capacity, 1 tunnel capacity, 2 routes a tunnel may hold,
///   3 memo slots, 4 the last stamp, 5 the memo generation, 6 the memo's
///   hash key, 7 unused; then how many routes have each prefix length (33
///   words for IPv4, 129 for IPv6) and a bitmap of the lengths in use (one
///   word for IPv4, three for IPv6); the route index; three words a route
///   slot (owner, stamp, the owner's next route as slot + 1); the tunnels
///   (`WordMap`: first route as slot + 1, route count); four words a memo
///   slot (the destination's two halves, generation * 2 + 1 for IPv6, the
///   owner or zero).
/// Copies of this value name the same storage.
public struct TunnelRouteTable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let flows: FlowTable
  private let owners: WordMap
  private let entriesAt: Int
  private let memoAt: Int

  private static let header = 8
  private static let lengthWords = 33 + 129
  private static let countsAt = header
  private static let bitmapAt = header + lengthWords
  private static let flowsAt = bitmapAt + 4
  private static let entryWords = 3
  private static let memoWords = 4

  /// The largest table one storage can be formatted for.
  public static var routeBound: Int { 1 << 20 }
  public static var tunnelBound: Int { 1 << 20 }
  public static var memoBound: Int { 1 << 20 }

  public enum Replace: Equatable, Sendable {
    /// The tunnel selects exactly the given routes.
    case replaced
    /// Nothing changed: more routes than a tunnel may hold, the same route
    /// twice, or a route another tunnel holds.
    case refused
    /// Nothing changed: the table has no room for the routes or the tunnel.
    case full
  }

  private static func parts(routes: Int, tunnels: Int, routeLimitPerTunnel: Int, memoSlots: Int)
    -> (flows: Int, map: Int)?
  {
    guard routes >= 1, routes <= routeBound, tunnels >= 1, tunnels <= tunnelBound,
      routeLimitPerTunnel >= 1, routeLimitPerTunnel <= routes, memoSlots >= 1,
      memoSlots <= memoBound, memoSlots & (memoSlots - 1) == 0,
      let flows = FlowTable.storageWords(capacity: routes + routeLimitPerTunnel),
      let map = WordMap.storageWords(capacity: tunnels, valueWords: 2)
    else { return nil }
    return (flows, map)
  }

  /// Words of storage for `routes` routes among `tunnels` tunnels, each
  /// holding at most `routeLimitPerTunnel`, with a memo of `memoSlots`
  /// destinations (a power of two). Nil for a parameter out of range.
  public static func storageWords(
    routes: Int, tunnels: Int, routeLimitPerTunnel: Int, memoSlots: Int
  ) -> Int? {
    guard let parts = parts(
      routes: routes, tunnels: tunnels, routeLimitPerTunnel: routeLimitPerTunnel,
      memoSlots: memoSlots)
    else { return nil }
    return flowsAt + parts.flows + (routes + routeLimitPerTunnel) * entryWords + parts.map
      + memoSlots * memoWords
  }

  /// Format `storage` as an empty table. `key` keys the route index and the
  /// memo; the owner draws it from its entropy source. Nil when a parameter
  /// is out of range or the storage is shorter than `storageWords`.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, routes: Int, tunnels: Int,
    routeLimitPerTunnel: Int, memoSlots: Int, key: (UInt64, UInt64)
  ) {
    guard let parts = Self.parts(
      routes: routes, tunnels: tunnels, routeLimitPerTunnel: routeLimitPerTunnel,
      memoSlots: memoSlots)
    else { return nil }
    let slots = routes + routeLimitPerTunnel
    let entriesAt = Self.flowsAt + parts.flows
    let mapAt = entriesAt + slots * Self.entryWords
    let memoAt = mapAt + parts.map
    guard storage.count >= memoAt + memoSlots * Self.memoWords else { return nil }
    // Invariant: every range below ends at or before
    // `memoAt + memoSlots * memoWords <= storage.count`.
    for i in 0..<Self.flowsAt { storage[i] = 0 }
    for i in entriesAt..<mapAt { storage[i] = 0 }
    for i in memoAt..<memoAt + memoSlots * Self.memoWords { storage[i] = 0 }
    storage[0] = UInt64(routes)
    storage[1] = UInt64(tunnels)
    storage[2] = UInt64(routeLimitPerTunnel)
    storage[3] = UInt64(memoSlots)
    storage[5] = 1
    storage[6] = key.0 ^ (key.1 << 1 | key.1 >> 63)
    guard
      let flows = FlowTable(
        formatting: UnsafeMutableBufferPointer(rebasing: storage[Self.flowsAt..<entriesAt]),
        capacity: slots, key: key),
      let owners = WordMap(
        formatting: UnsafeMutableBufferPointer(rebasing: storage[mapAt..<memoAt]),
        capacity: tunnels, valueWords: 2)
    else { return nil }
    words = storage
    self.flows = flows
    self.owners = owners
    self.entriesAt = entriesAt
    self.memoAt = memoAt
  }

  /// Key an empty table afresh, invalidating every selection memo with it.
  /// False when any tunnel owner or route remains. Rekeying is fixed-memory
  /// renewal of the same table: because it is empty, formatting the route
  /// index region again cannot drop a live route.
  @discardableResult
  public func rekey(key: (UInt64, UInt64)) -> Bool {
    guard owners.count == 0, flows.count == 0 else { return false }
    let slots = routeCapacity + routeLimitPerTunnel
    guard let flowWords = FlowTable.storageWords(capacity: slots),
      entriesAt - Self.flowsAt >= flowWords,
      FlowTable(
        formatting: UnsafeMutableBufferPointer(rebasing: words[Self.flowsAt..<entriesAt]),
        capacity: slots, key: key) != nil
    else { return false }
    words[5] += 1
    words[6] = key.0 ^ (key.1 << 1 | key.1 >> 63)
    return true
  }

  /// Use `storage` a table was formatted in. Nil when its header does not
  /// describe a table that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[0] <= UInt64(Self.routeBound),
      storage[1] <= UInt64(Self.tunnelBound), storage[2] <= UInt64(Self.routeBound),
      storage[3] <= UInt64(Self.memoBound),
      let parts = Self.parts(
        routes: Int(storage[0]), tunnels: Int(storage[1]), routeLimitPerTunnel: Int(storage[2]),
        memoSlots: Int(storage[3]))
    else { return nil }
    let slots = Int(storage[0]) + Int(storage[2])
    let entriesAt = Self.flowsAt + parts.flows
    let mapAt = entriesAt + slots * Self.entryWords
    let memoAt = mapAt + parts.map
    guard storage.count >= memoAt + Int(storage[3]) * Self.memoWords, storage[5] >= 1,
      let flows = FlowTable(
        attaching: UnsafeMutableBufferPointer(rebasing: storage[Self.flowsAt..<entriesAt])),
      flows.capacity == slots,
      let owners = WordMap(
        attaching: UnsafeMutableBufferPointer(rebasing: storage[mapAt..<memoAt])),
      owners.capacity == Int(storage[1]), owners.valueWords == 2
    else { return nil }
    words = storage
    self.flows = flows
    self.owners = owners
    self.entriesAt = entriesAt
    self.memoAt = memoAt
  }

  public var routeCapacity: Int { Int(words[0]) }
  public var tunnelCapacity: Int { Int(words[1]) }
  public var routeLimitPerTunnel: Int { Int(words[2]) }
  private var memoSlots: Int { Int(words[3]) }
  /// Routes held, and tunnels holding at least one.
  public var routeCount: Int { flows.count }
  public var tunnelCount: Int { owners.count }

  // Invariant for the accessors below: a route slot is one the index
  // handed out, below `routeCapacity + routeLimitPerTunnel`, and both
  // initializers proved the storage holds that many entries.
  private func entry(_ slot: Int) -> Int { entriesAt + slot * Self.entryWords }

  private static func flow(_ route: TunnelRoute) -> TcpFlow {
    TcpFlow(
      local: route.prefix, remote: NetAddress(v4: 0), localPort: UInt16(route.prefixLength),
      remotePort: 0)
  }

  /// Count one more (`by` 1) or one fewer (-1) route of a prefix length,
  /// keeping the bitmap of lengths in use.
  private func countLength(v6: Bool, _ length: Int, by change: Int) {
    let at = Self.countsAt + (v6 ? 33 + length : length)
    let bitmap = Self.bitmapAt + (v6 ? 1 + length / 64 : 0)
    let bit: UInt64 = 1 << UInt64(v6 ? length % 64 : length)
    if change > 0 {
      words[at] += 1
      words[bitmap] |= bit
    } else {
      words[at] -= 1
      if words[at] == 0 { words[bitmap] &= ~bit }
    }
  }

  /// Enter `route` for `owner` in front of the route in `next`. Nil when
  /// the index has no slot or already holds the route.
  private func enter(_ route: TunnelRoute, owner: UInt64, stamp: UInt64, next: UInt64) -> Int? {
    guard let id = flows.insert(Self.flow(route)) else { return nil }
    let slot = Int(id & 0xffff_ffff)
    let e = entry(slot)
    words[e] = owner
    words[e + 1] = stamp
    words[e + 2] = next
    countLength(v6: route.prefix.isV6, Int(route.prefixLength), by: 1)
    return slot
  }

  /// Take the route in `slot` out of the index. The caller unlinks it.
  private func drop(_ slot: Int) {
    guard let id = flows.id(atSlot: slot), let flow = flows.flow(of: id) else { return }
    _ = flows.remove(id)
    countLength(v6: flow.local.isV6, Int(flow.localPort), by: -1)
  }

  /// Make `routes` the whole selection of `tunnel` (nonzero). Anything but
  /// `.replaced` changed nothing.
  public func replace(tunnel: UInt64, routes: UnsafeBufferPointer<TunnelRoute>) -> Replace {
    guard tunnel != 0, routes.count <= routeLimitPerTunnel else { return .refused }
    var oldHead: UInt64 = 0
    var oldCount = 0
    var unknown = false
    if let position = owners.position(of: tunnel) {
      oldHead = owners[position, 0]
      oldCount = Int(owners[position, 1])
    } else {
      if routes.count == 0 { return .replaced }
      unknown = true
    }
    words[4] += 1
    let stamp = words[4]
    var head = oldHead
    var firstFresh: UInt64 = 0
    var kept = 0
    var fresh = 0
    var outcome = Replace.replaced
    var index = 0
    while index < routes.count, outcome == .replaced {
      let route = routes[index]
      index += 1
      if let id = flows.find(Self.flow(route)) {
        let e = entry(Int(id & 0xffff_ffff))
        // Another tunnel's route, or one this set already named.
        if words[e] != tunnel || words[e + 1] == stamp {
          outcome = .refused
        } else {
          words[e + 1] = stamp
          kept += 1
        }
      } else if let slot = enter(route, owner: tunnel, stamp: stamp, next: head) {
        head = UInt64(slot + 1)
        if firstFresh == 0 { firstFresh = head }
        fresh += 1
      } else {
        outcome = .full
      }
    }
    // A set that is refused is refused whatever room there is.
    if outcome == .replaced,
      flows.count - (oldCount - kept) > routeCapacity
        || (unknown && owners.count >= owners.capacity)
    {
      outcome = .full
    }
    guard outcome == .replaced else {
      // The routes entered are the ones in front of the old first route.
      while head != oldHead {
        let slot = Int(head - 1)
        head = words[entry(slot) + 2]
        drop(slot)
      }
      return outcome
    }
    // Drop the old routes the new set left out.
    var previous = firstFresh
    var at = oldHead
    while at != 0 {
      let slot = Int(at - 1)
      let e = entry(slot)
      let next = words[e + 2]
      if words[e + 1] != stamp {
        drop(slot)
        if previous == 0 { head = next } else { words[entry(Int(previous - 1)) + 2] = next }
      } else {
        previous = at
      }
      at = next
    }
    if kept + fresh == 0 {
      _ = owners.remove(tunnel)
    } else if let position = owners.insert(tunnel) {
      // Room for a new tunnel was checked before anything changed.
      owners[position, 0] = head
      owners[position, 1] = UInt64(kept + fresh)
    }
    words[5] += 1
    return .replaced
  }

  /// Withdraw every route of `tunnel`.
  public func remove(tunnel: UInt64) {
    guard let position = owners.position(of: tunnel) else { return }
    var at = owners[position, 0]
    while at != 0 {
      let slot = Int(at - 1)
      at = words[entry(slot) + 2]
      drop(slot)
    }
    _ = owners.remove(tunnel)
    words[5] += 1
  }

  /// Routes `tunnel` holds.
  public func routeCount(for tunnel: UInt64) -> Int {
    guard let position = owners.position(of: tunnel) else { return 0 }
    return Int(owners[position, 1])
  }

  /// The tunnel holding exactly `route`; nil when none does.
  public func owner(of route: TunnelRoute) -> UInt64? {
    guard let id = flows.find(Self.flow(route)) else { return nil }
    return words[entry(Int(id & 0xffff_ffff))]
  }

  /// The owner of the longest installed prefix of `destination` among the
  /// lengths in `bits`, a bitmap whose bit zero is prefix length `base`.
  private func longest(_ destination: NetAddress, _ bits: UInt64, base: Int) -> UInt64? {
    var left = bits
    while left != 0 {
      let bit = 63 - left.leadingZeroBitCount
      left &= ~(1 << UInt64(bit))
      let length = base + bit
      let flow = TcpFlow(
        local: tunnelMasked(destination, bits: length), remote: NetAddress(v4: 0),
        localPort: UInt16(length), remotePort: 0)
      if let id = flows.find(flow) { return words[entry(Int(id & 0xffff_ffff))] }
    }
    return nil
  }

  /// The tunnel owning the longest prefix that contains `destination`; nil
  /// when no route selects it.
  public func tunnel(for destination: NetAddress) -> UInt64? {
    let v6 = destination.isV6
    // The common interface has no route of this family: no hash, no memo.
    if v6 {
      guard words[Self.bitmapAt + 1] | words[Self.bitmapAt + 2] | words[Self.bitmapAt + 3] != 0
      else { return nil }
    } else {
      guard words[Self.bitmapAt] != 0 else { return nil }
    }
    var x = destination.high ^ (destination.low << 29 | destination.low >> 35) ^ words[6]
    if v6 { x = ~x }
    x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
    x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
    // Invariant: the memo slot is below `memoSlots`, a power of two, and
    // the storage holds that many memo records from `memoAt`.
    let m = memoAt + Int((x ^ (x >> 31)) & UInt64(memoSlots - 1)) * Self.memoWords
    let tag = words[5] << 1 | (v6 ? 1 : 0)
    if words[m + 2] == tag, words[m] == destination.high, words[m + 1] == destination.low {
      return words[m + 3] == 0 ? nil : words[m + 3]
    }
    var match: UInt64?
    if v6 {
      match =
        longest(destination, words[Self.bitmapAt + 3], base: 128)
        ?? longest(destination, words[Self.bitmapAt + 2], base: 64)
        ?? longest(destination, words[Self.bitmapAt + 1], base: 0)
    } else {
      match = longest(destination, words[Self.bitmapAt], base: 0)
    }
    words[m] = destination.high
    words[m + 1] = destination.low
    words[m + 2] = tag
    words[m + 3] = match ?? 0
    return match
  }

  /// The tunnel selecting the IP packet `packet` by its destination
  /// address; nil when none does or the bytes hold no destination. Only
  /// the destination is evidence here; validating the packet stays with
  /// input and output.
  public func tunnel(forPacket packet: PacketBytes) -> UInt64? {
    guard flows.count != 0, packet.count >= 20 else { return nil }
    let version = packet[0] >> 4
    if version == 4 {
      guard let destination = NetAddress(packet, at: 16, family: .v4) else { return nil }
      return tunnel(for: destination)
    }
    guard version == 6, let destination = NetAddress(packet, at: 24, family: .v6) else {
      return nil
    }
    return tunnel(for: destination)
  }

  /// Move every route into `other`, which must be empty and at least as
  /// large in every measure; this table is then empty. False, changing
  /// nothing, otherwise.
  public func move(into other: TunnelRouteTable) -> Bool {
    guard other.routeCount == 0, other.tunnelCount == 0, other.routeCapacity >= routeCapacity,
      other.tunnelCapacity >= tunnelCapacity,
      other.routeLimitPerTunnel >= routeLimitPerTunnel,
      other.words.baseAddress != words.baseAddress
    else { return false }
    var slot = 0
    while slot < flows.capacity {
      if let id = flows.id(atSlot: slot), let flow = flows.flow(of: id),
        let route = TunnelRoute(prefix: flow.local, prefixLength: UInt8(flow.localPort)),
        let position = other.owners.insert(words[entry(slot)]),
        let to = other.enter(
          route, owner: words[entry(slot)], stamp: 0, next: other.owners[position, 0])
      {
        // `other` has room for every tunnel and route (checked above).
        other.owners[position, 0] = UInt64(to + 1)
        other.owners[position, 1] += 1
        drop(slot)
      }
      slot += 1
    }
    // Every route left; forget the tunnels by formatting their map again.
    var at = Self.header
    while at < Self.flowsAt {
      words[at] = 0
      at += 1
    }
    _ = WordMap(
      formatting: UnsafeMutableBufferPointer(
        rebasing: words[(entriesAt + flows.capacity * Self.entryWords)..<memoAt]),
      capacity: tunnelCapacity, valueWords: 2)
    words[5] += 1
    other.words[5] += 1
    return true
  }
}

/// The folded one's-complement sum of `length` bytes at `start`, continuing
/// from `initial`. It accumulates in 64 bits, a machine word a step, and
/// folds once at the end: IP bounds the length, so the sum cannot overflow.
private func tunnelSum(_ bytes: PacketBytes, _ start: Int, _ length: Int, _ initial: UInt32)
  -> UInt32
{
  guard let range = bytes.slice(start, length) else { return initial }
  // Invariant: every load below lies inside `range`, which `slice` proved
  // lies inside the packet.
  let raw = range.base
  var sum = UInt64(initial)
  var index = 0
  while index + 8 <= length {
    let loaded = raw.loadUnaligned(fromByteOffset: index, as: UInt64.self)
    #if _endian(little)
      let ordered = loaded.byteSwapped
    #else
      let ordered = loaded
    #endif
    sum += (ordered >> 48) + ((ordered >> 32) & 0xffff) + ((ordered >> 16) & 0xffff)
      + (ordered & 0xffff)
    index += 8
  }
  while index + 1 < length {
    sum += UInt64(range[index]) << 8 | UInt64(range[index + 1])
    index += 2
  }
  if index < length { sum += UInt64(range[index]) << 8 }
  return foldSum(sum)
}

/// Where the transport checksum of the TCP or UDP packet `packet` lies and
/// the value that finishes it in software; nil when the packet is not an
/// unambiguous whole TCP (`finishTcp`) or UDP (`finishUdp`) packet, whose
/// bytes then stand as they are. An egress encoder may leave the
/// interface's checksum-offload seed in the field; the seed is ring
/// metadata, not an inner packet a VPN application can encapsulate.
func tunnelChecksumCompletion(_ packet: PacketBytes, finishTcp: Bool, finishUdp: Bool)
  -> (at: Int, value: UInt16)?
{
  guard finishTcp || finishUdp, packet.count >= 20 else { return nil }
  let version = packet[0] >> 4
  let transportProtocol: UInt8
  let transport: Int
  let end: Int
  let addressStart: Int
  let addressWidth: Int
  if version == 4 {
    let header = Int(packet[0] & 0x0f) * 4
    guard header >= 20, packet.count >= header else { return nil }
    let total = Int(word(packet, 2))
    guard total >= header, total <= packet.count else { return nil }
    // A fragment does not carry the whole transport; its bytes stand.
    guard word(packet, 6) & 0x3fff == 0 else { return nil }
    transportProtocol = packet[9]
    transport = header
    end = total
    addressStart = 12
    addressWidth = 4
  } else if version == 6 {
    guard packet.count >= 40 else { return nil }
    let payload = Int(word(packet, 4))
    guard 40 + payload <= packet.count else { return nil }
    transportProtocol = packet[6]
    transport = 40
    end = 40 + payload
    addressStart = 8
    addressWidth = 16
  } else {
    return nil
  }
  guard (transportProtocol == 6 && finishTcp) || (transportProtocol == 17 && finishUdp) else {
    return nil
  }
  let checksumAt = transport + (transportProtocol == 6 ? 16 : 6)
  guard end - transport >= (transportProtocol == 6 ? 20 : 8) else { return nil }
  // IPv4 UDP zero is the wire's marking for no checksum, not a seed.
  if transportProtocol == 17, version == 4, word(packet, checksumAt) == 0 { return nil }
  var pseudo = tunnelSum(packet, addressStart, addressWidth * 2, 0)
  pseudo = foldSum(UInt64(pseudo) + UInt64(end - transport) + UInt64(transportProtocol))
  // The field is two bytes at an even offset of the transport, so summing
  // what lies before and after it is the sum with the field zero.
  var sum = tunnelSum(packet, transport, checksumAt - transport, pseudo)
  sum = tunnelSum(packet, checksumAt + 2, end - checksumAt - 2, sum)
  var completed = UInt16(truncatingIfNeeded: 0xffff ^ sum)
  if transportProtocol == 17, completed == 0 { completed = 0xffff }
  return (checksumAt, completed)
}

/// What the kernel knows of a selected packet beside its bytes. The tunnel
/// ring format carries it to the application, so pacing, fairness and QoS
/// survive the boundary.
public struct TunnelPacketFacts: Equatable, Sendable {
  public var connection: UInt64
  /// The departure time congestion control set (§21.5).
  public var notBefore: UInt64
  public var flow: UInt64
  public var background: Bool
  /// TCP payload bytes a segment when the packet is a segmentation
  /// superframe; zero for an ordinary packet.
  public var tcpSegmentSize: UInt32
  /// A packet filter's mark; zero for none.
  public var packetMark: UInt64

  public init(
    connection: UInt64, notBefore: UInt64, flow: UInt64, background: Bool,
    tcpSegmentSize: UInt32 = 0, packetMark: UInt64 = 0
  ) {
    self.connection = connection
    self.notBefore = notBefore
    self.flow = flow
    self.background = background
    self.tcpSegmentSize = tcpSegmentSize
    self.packetMark = packetMark
  }
}

/// One held packet. Its bytes are `first` followed by `second`: a packet
/// that crosses the end of the ring's bytes is in two pieces. The views are
/// of the ring's storage and stand until the ring changes.
public struct HeldTunnelPacket {
  public let facts: TunnelPacketFacts
  public let first: PacketBytes
  public let second: PacketBytes

  public var length: Int { first.count + second.count }

  /// Append the whole packet to `writer`. False, writing nothing, when it
  /// does not fit.
  public func write(to writer: inout PacketWriter) -> Bool {
    guard length <= writer.remaining else { return false }
    return writer.append(first) && writer.append(second)
  }
}

/// The handoff queue of one tunnel endpoint: the selected inner packets it
/// holds for the application, oldest first, their bytes in a ring with
/// each packet's facts beside it, and the account of the decapsulated
/// packets the application gave back that the stack has not taken yet. The
/// two share one budget of packets and bytes, so the application cannot
/// use the kernel's input queue as storage. A full queue refuses: TCP
/// output stays retryable and a UDP datagram is lost as on any full link.
///
/// Storage: `words`, sized by `storageWords(packets:)`, and `bytes`, the
/// packet bytes it can hold at once. Layout of the words:
///   0 packets held, 1 slots, 2 the oldest packet's slot, 3 where its
///   bytes start, 4 packet bytes held, 5 the length of the bytes, 6 the
///   byte budget, 7 and 8 packets and bytes handed toward the application,
///   9 and 10 packets and bytes the application gave back, 11 and 12 the
///   packets and bytes of those the stack has not taken; then six words a
///   slot: where the packet starts (bit 63 set for background); its length
///   in bits 0..<32 and the TCP segment size above; the connection; the
///   departure time; the flow; the mark.
/// Copies of this value name the same storage.
public struct TunnelRing {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let bytes: UnsafeMutableRawBufferPointer

  private static let header = 13
  private static let slotWords = 6
  private static let background: UInt64 = 1 << 63

  /// The most packets and bytes one tunnel endpoint may be given.
  public static var packetBound: Int { 1024 }
  public static var byteBound: Int { 16 * 1024 * 1024 }

  /// Words of storage for `packets` packets; nil outside 1...packetBound.
  public static func storageWords(packets: Int) -> Int? {
    guard packets >= 1, packets <= packetBound else { return nil }
    return header + packets * slotWords
  }

  /// Format the storage as an empty queue of `packets` packets with a
  /// budget of `byteLimit` bytes. `bytes` is what the queue can hold now;
  /// an owner that does not grow it passes `byteLimit` bytes. Nil when
  /// `words` is shorter than `storageWords(packets:)`, `byteLimit` is
  /// outside 1...byteBound or `bytes` is longer than `byteLimit`.
  public init?(
    formatting words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer,
    packets: Int, byteLimit: Int
  ) {
    guard let needed = Self.storageWords(packets: packets), words.count >= needed,
      byteLimit >= 1, byteLimit <= Self.byteBound, bytes.count <= byteLimit
    else { return nil }
    self.words = words
    self.bytes = bytes
    for i in 0..<Self.header { words[i] = 0 }
    words[1] = UInt64(packets)
    words[5] = UInt64(bytes.count)
    words[6] = UInt64(byteLimit)
  }

  /// Use storage a queue was formatted in. Nil when the header does not
  /// describe a queue that fits it.
  public init?(
    attaching words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer
  ) {
    guard words.count >= Self.header, words[1] >= 1, words[1] <= UInt64(Self.packetBound),
      let needed = Self.storageWords(packets: Int(words[1])), words.count >= needed,
      words[5] == UInt64(bytes.count), words[6] >= 1, words[6] <= UInt64(Self.byteBound),
      words[5] <= words[6], words[0] <= words[1], words[2] < words[1], words[4] <= words[5],
      words[3] < max(words[5], 1), words[11] <= words[1], words[12] <= words[6]
    else { return nil }
    self.words = words
    self.bytes = bytes
  }

  public var queuedPackets: Int { Int(words[0]) }
  public var packetLimit: Int { Int(words[1]) }
  public var queuedBytes: Int { Int(words[4]) }
  public var byteCapacity: Int { Int(words[5]) }
  public var byteLimit: Int { Int(words[6]) }
  /// Selected inner traffic handed toward the application.
  public var receivedPackets: UInt64 { words[7] }
  public var receivedBytes: UInt64 { words[8] }
  /// Decapsulated traffic the application gave back.
  public var sentPackets: UInt64 { words[9] }
  public var sentBytes: UInt64 { words[10] }
  /// Decapsulated packets accepted and not yet taken by the stack.
  public var injectedPacketsInFlight: Int { Int(words[11]) }
  public var injectedBytesInFlight: Int { Int(words[12]) }

  private var usedPackets: Int { queuedPackets + injectedPacketsInFlight }
  private var usedBytes: Int { queuedBytes + injectedBytesInFlight }
  /// The budget has room for a packet.
  public var writable: Bool { usedPackets < packetLimit && usedBytes < byteLimit }

  /// True when the budget admits `packets` more packets of `bytes` bytes
  /// together. A segmentation superframe becomes several packets, which
  /// are held all or none.
  public func admits(packets: Int, bytes: Int) -> Bool {
    packets >= 0 && bytes >= 0 && packets <= packetLimit - usedPackets
      && bytes <= byteLimit - usedBytes
  }

  // Invariant for the accessors below: the oldest slot is below
  // `packetLimit` and `queuedPackets <= packetLimit` (kept by every
  // mutation, checked on attach), so a slot computed modulo `packetLimit`
  // lies inside the words.
  private func slot(_ offset: Int) -> Int {
    Self.header + ((Int(words[2]) + offset) % packetLimit) * Self.slotWords
  }

  /// The `length` bytes at `start` in the ring, as the piece up to the
  /// ring's end and the piece from its start. The caller keeps
  /// `start < byteCapacity` and `length <= byteCapacity`.
  private func pieces(_ start: Int, _ length: Int) -> (
    first: UnsafeMutableRawBufferPointer, second: UnsafeMutableRawBufferPointer
  ) {
    let head = min(length, byteCapacity - start)
    // Invariant: `start + head <= byteCapacity` and `length - head <= start`.
    return (
      UnsafeMutableRawBufferPointer(rebasing: bytes[start..<start + head]),
      UnsafeMutableRawBufferPointer(rebasing: bytes[0..<length - head])
    )
  }

  private func store(_ source: PacketBytes, at start: Int) {
    let room = pieces(start, source.count)
    var first = PacketWriter(room.first)
    var second = PacketWriter(room.second)
    // Both appends fit: the pieces are exactly `source.count` bytes.
    if let a = source.slice(0, room.first.count), let b = source.suffix(from: room.first.count) {
      _ = first.append(a)
      _ = second.append(b)
    }
  }

  /// Hold `packet` as the newest. Its TCP or UDP checksum is finished in
  /// the held bytes when the caller says the field holds an offload seed.
  /// False, holding nothing, for an empty packet or one the budget or the
  /// bytes have no room for.
  public func enqueue(
    _ packet: PacketBytes, facts: TunnelPacketFacts, finishTcpChecksum: Bool = false,
    finishUdpChecksum: Bool = false
  ) -> Bool {
    let length = packet.count
    guard length > 0, admits(packets: 1, bytes: length), length <= byteCapacity - queuedBytes
    else { return false }
    // `byteCapacity > 0`: a nonempty packet fits it.
    let start = (Int(words[3]) + queuedBytes) % byteCapacity
    store(packet, at: start)
    if let completion = tunnelChecksumCompletion(
      packet, finishTcp: finishTcpChecksum, finishUdp: finishUdpChecksum)
    {
      // Invariant: the field lies inside the packet just stored, so both
      // offsets, taken round the end, are inside `bytes`.
      bytes.storeBytes(
        of: UInt8(truncatingIfNeeded: completion.value >> 8),
        toByteOffset: (start + completion.at) % byteCapacity, as: UInt8.self)
      bytes.storeBytes(
        of: UInt8(truncatingIfNeeded: completion.value),
        toByteOffset: (start + completion.at + 1) % byteCapacity, as: UInt8.self)
    }
    let s = slot(queuedPackets)
    words[s] = UInt64(start) | (facts.background ? Self.background : 0)
    words[s + 1] = UInt64(length) | UInt64(facts.tcpSegmentSize) << 32
    words[s + 2] = facts.connection
    words[s + 3] = facts.notBefore
    words[s + 4] = facts.flow
    words[s + 5] = facts.packetMark
    words[0] += 1
    words[4] += UInt64(length)
    words[7] += 1
    words[8] += UInt64(length)
    return true
  }

  /// The packet `offset` packets after the oldest one held.
  public func packet(at offset: Int) -> HeldTunnelPacket {
    precondition(offset >= 0 && offset < queuedPackets)
    let s = slot(offset)
    let held = pieces(Int(words[s] & ~Self.background), Int(words[s + 1] & 0xffff_ffff))
    return HeldTunnelPacket(
      facts: TunnelPacketFacts(
        connection: words[s + 2], notBefore: words[s + 3], flow: words[s + 4],
        background: words[s] & Self.background != 0,
        tcpSegmentSize: UInt32(truncatingIfNeeded: words[s + 1] >> 32), packetMark: words[s + 5]),
      first: PacketBytes(UnsafeRawBufferPointer(held.first)),
      second: PacketBytes(UnsafeRawBufferPointer(held.second)))
  }

  /// The oldest packet held; nil when there is none.
  public var next: HeldTunnelPacket? { queuedPackets == 0 ? nil : packet(at: 0) }

  /// Drop the oldest packet: the application has it.
  public func removeFirst() {
    precondition(queuedPackets > 0)
    let length = words[slot(0) + 1] & 0xffff_ffff
    words[2] = UInt64((Int(words[2]) + 1) % packetLimit)
    words[0] -= 1
    words[4] -= length
    // An empty ring starts again at the front, so packets cross the end of
    // the bytes only under sustained load.
    words[3] = words[0] == 0 ? 0 : (words[3] + length) % UInt64(byteCapacity)
  }

  /// Account one decapsulated packet of `bytes` bytes the stack is about to
  /// take. False, changing nothing, when the budget has no room.
  public func reserveInjection(bytes: Int) -> Bool {
    guard bytes > 0, admits(packets: 1, bytes: bytes) else { return false }
    words[11] += 1
    words[12] += UInt64(bytes)
    words[9] += 1
    words[10] += UInt64(bytes)
    return true
  }

  /// The stack took a reserved packet of `bytes` bytes.
  public func completeInjection(bytes: Int) {
    guard words[11] > 0 else { return }
    words[11] -= 1
    words[12] -= min(words[12], UInt64(max(bytes, 0)))
  }

  /// The stack refused a reserved packet of `bytes` bytes: it was never
  /// given back.
  public func cancelInjection(bytes: Int) {
    guard words[11] > 0, words[9] > 0 else { return }
    let count = UInt64(max(bytes, 0))
    words[11] -= 1
    words[12] -= min(words[12], count)
    words[9] -= 1
    words[10] -= min(words[10], count)
  }

  /// Move every packet and the whole account into `other`, which must be
  /// empty, have a slot and the bytes for every packet and the same
  /// budget; this queue is then empty. False, changing nothing, otherwise.
  public func move(into other: TunnelRing) -> Bool {
    guard other.queuedPackets == 0, other.injectedPacketsInFlight == 0,
      other.packetLimit >= packetLimit, other.byteCapacity >= queuedBytes,
      other.byteLimit == byteLimit, other.words.baseAddress != words.baseAddress
    else { return false }
    var offset = 0
    var at = 0
    while offset < queuedPackets {
      let from = slot(offset)
      let length = Int(words[from + 1] & 0xffff_ffff)
      let held = pieces(Int(words[from] & ~Self.background), length)
      other.store(PacketBytes(UnsafeRawBufferPointer(held.first)), at: at)
      if held.second.count > 0 {
        other.store(PacketBytes(UnsafeRawBufferPointer(held.second)), at: at + held.first.count)
      }
      let to = Self.header + offset * Self.slotWords
      other.words[to] = UInt64(at) | (words[from] & Self.background)
      var word = 1
      while word < Self.slotWords {
        other.words[to + word] = words[from + word]
        word += 1
      }
      at += length
      offset += 1
    }
    other.words[0] = words[0]
    other.words[2] = 0
    other.words[3] = 0
    other.words[4] = words[4]
    var word = 7
    while word < Self.header {
      other.words[word] = words[word]
      words[word] = 0
      word += 1
    }
    words[0] = 0
    words[2] = 0
    words[3] = 0
    words[4] = 0
    return true
  }
}
