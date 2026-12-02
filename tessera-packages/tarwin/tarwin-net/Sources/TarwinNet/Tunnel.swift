/// VPN tunnel endpoint mechanism (Tarwin §21.3.3). A tunnel is not an IP
/// router and it is not a VPN protocol: the application owns encapsulation,
/// cryptography and the outer transport in user space. The kernel-owned part
/// is exact traffic selection, bounded handoff of selected inner packets, and
/// admission of the application's decapsulated inner packets into ordinary
/// input demux.
///
/// Lookup cost is independent of the number of tunnels and routes: prefixes
/// are normalized into exact dictionary keys and a packet probes only the
/// prefix lengths policy actually installed, in longest-first order.
/// Replacement of one tunnel's route set is atomic — conflicts are all
/// detected before any key changes ownership.

/// One destination-prefix selection rule. The address argument is the full
/// address width (4 or 16 bytes); host bits are masked off for matching, so
/// spelling 192.0.2.1/24 selects the same prefix as 192.0.2.0/24.
public struct NetworkTunnelRoute: Equatable, Sendable {
  public let family: IpFamily
  public let prefix: [UInt8]
  public let prefixLength: UInt8

  public init?(family: IpFamily, prefix: [UInt8], prefixLength: UInt8) {
    let width = family == .v4 ? 4 : 16
    guard prefix.count == width, prefixLength <= width * 8 else { return nil }
    self.family = family
    self.prefix = prefix
    self.prefixLength = prefixLength
  }

  fileprivate var key: NetworkTunnelRouteKey {
    let parts = networkTunnelMasked(
      networkTunnelParts(prefix, at: 0, width: prefix.count), bits: Int(prefixLength))
    return NetworkTunnelRouteKey(
      family: family == .v4 ? 4 : 6, length: prefixLength, high: parts.high, low: parts.low)
  }
}

/// High 64 bits of the address in wire order. IPv4 is left-aligned in the
/// same bit positions as the first four bytes of an IPv6 address; that makes
/// one masking implementation serve both families and keeps host bits out of
/// hash/compare work.
private func networkTunnelParts(_ bytes: [UInt8], at start: Int, width: Int)
  -> (high: UInt64, low: UInt64)
{
  var high: UInt64 = 0, low: UInt64 = 0
  for index in 0..<min(width, 8) {
    high |= UInt64(bytes[start + index]) << UInt64(56 - index * 8)
  }
  if width > 8 {
    for index in 8..<width {
      low |= UInt64(bytes[start + index]) << UInt64(120 - index * 8)
    }
  }
  return (high, low)
}

private func networkTunnelMask(_ bits: Int) -> UInt64 {
  if bits <= 0 { return 0 }
  if bits >= 64 { return UInt64.max }
  return UInt64.max << UInt64(64 - bits)
}

private func networkTunnelMasked(_ address: (high: UInt64, low: UInt64), bits: Int)
  -> (high: UInt64, low: UInt64)
{
  (
    address.high & networkTunnelMask(min(bits, 64)),
    bits > 64 ? address.low & networkTunnelMask(bits - 64) : 0
  )
}

private struct NetworkTunnelRouteKey: Hashable {
  let family: UInt8
  let length: UInt8
  let high: UInt64
  let low: UInt64
}

private struct NetworkTunnelLengthKey: Hashable {
  let family: UInt8
  let length: UInt8
}

private struct NetworkTunnelDestinationKey: Hashable {
  let family: UInt8
  let high: UInt64
  let low: UInt64
}

private struct NetworkTunnelCachedLookup {
  let owner: UInt64?
}

/// Longest-prefix tunnel selection table. One exact prefix has one owner:
/// overlapping prefixes of different lengths are valid and the longest match
/// wins, while two tunnels claiming the same normalized prefix is a policy
/// conflict rather than an order-dependent route.
public struct NetworkTunnelTable: Sendable {
  private var owners: [NetworkTunnelRouteKey: UInt64] = [:]
  private var keysByTunnel: [UInt64: Set<NetworkTunnelRouteKey>] = [:]
  /// Number of live route keys at each family/length, and the lengths in
  /// descending match order. Lookup probes only lengths policy actually
  /// installed — a default-only VPN costs one dictionary probe per packet,
  /// never 33/129 speculative probes.
  private var lengthUse: [NetworkTunnelLengthKey: Int] = [:]
  private var lengthsByFamily: [UInt8: [UInt8]] = [4: [], 6: []]
  /// Exact destination memoization. Route generations change only on rare
  /// policy mutations, while packets repeat destinations at line rate. The
  /// cache is bounded; filling it resets the memo rather than letting one
  /// attacker's destination diversity allocate unbounded kernel memory.
  private var lookupCache: [NetworkTunnelDestinationKey: NetworkTunnelCachedLookup] = [:]
  private static let lookupCacheLimit = 4096
  /// Owner-chosen bound. Because it is fixed, both replacement and memory
  /// occupancy stay bounded no matter how much policy input a service sends.
  public let routeLimitPerTunnel: Int

  public init(routeLimitPerTunnel: Int = 64) {
    self.routeLimitPerTunnel = max(1, routeLimitPerTunnel)
  }

  /// Atomically replace one tunnel's selection set. False means nothing
  /// changed: malformed input cannot exist by type, but duplicates, the
  /// owner bound or another tunnel's claim can still reject the set.
  @discardableResult
  public mutating func replace(tunnel: UInt64, routes: [NetworkTunnelRoute]) -> Bool {
    guard tunnel != 0, routes.count <= routeLimitPerTunnel else { return false }
    var keys: Set<NetworkTunnelRouteKey> = []
    for route in routes {
      let key = route.key
      guard !keys.contains(key) else { return false }
      if let owner = owners[key], owner != tunnel { return false }
      keys.insert(key)
    }
    remove(tunnel: tunnel)
    for key in keys { insert(key, owner: tunnel) }
    if !keys.isEmpty { keysByTunnel[tunnel] = keys }
    lookupCache.removeAll(keepingCapacity: true)
    return true
  }

  private mutating func insert(_ key: NetworkTunnelRouteKey, owner: UInt64) {
    owners[key] = owner
    let lengthKey = NetworkTunnelLengthKey(family: key.family, length: key.length)
    let use = (lengthUse[lengthKey] ?? 0) + 1
    lengthUse[lengthKey] = use
    if use == 1 {
      var lengths = lengthsByFamily[key.family] ?? []
      let index = lengths.firstIndex { $0 < key.length } ?? lengths.count
      lengths.insert(key.length, at: index)
      lengthsByFamily[key.family] = lengths
    }
  }

  private mutating func removeKey(_ key: NetworkTunnelRouteKey) {
    owners.removeValue(forKey: key)
    let lengthKey = NetworkTunnelLengthKey(family: key.family, length: key.length)
    guard let use = lengthUse[lengthKey] else { return }
    if use > 1 {
      lengthUse[lengthKey] = use - 1
    } else {
      lengthUse.removeValue(forKey: lengthKey)
      lengthsByFamily[key.family]?.removeAll { $0 == key.length }
    }
  }

  public mutating func remove(tunnel: UInt64) {
    guard let keys = keysByTunnel.removeValue(forKey: tunnel) else { return }
    for key in keys { removeKey(key) }
    lookupCache.removeAll(keepingCapacity: true)
  }

  public func routeCount(for tunnel: UInt64) -> Int {
    keysByTunnel[tunnel]?.count ?? 0
  }

  /// The tunnel owning the longest prefix containing a destination already
  /// parsed by a transport output path. Zero-copy transmission uses this
  /// before choosing physical scatter publication: selected traffic must
  /// fall back to the contiguous tunnel handoff rather than bypassing it.
  public mutating func tunnel(family: IpFamily, destination address: [UInt8]) -> UInt64? {
    let width = family == .v4 ? 4 : 16
    guard address.count == width else { return nil }
    return selectedOwner(
      family: family == .v4 ? 4 : 6,
      destination: networkTunnelParts(address, at: 0, width: width))
  }

  /// The tunnel owning the longest prefix that contains this packet's
  /// destination, nil when the packet is not selected. Only the destination
  /// address is evidence here; full wire validation remains input/output's
  /// existing responsibility.
  public mutating func tunnel(forPacket packet: [UInt8]) -> UInt64? {
    guard !owners.isEmpty, packet.count >= 20 else { return nil }
    if packet[0] >> 4 == 4 {
      return selectedOwner(
        family: 4, destination: networkTunnelParts(packet, at: 16, width: 4))
    }
    guard packet[0] >> 4 == 6, packet.count >= 40 else { return nil }
    return selectedOwner(
      family: 6, destination: networkTunnelParts(packet, at: 24, width: 16))
  }

  private mutating func selectedOwner(
    family: UInt8, destination: (high: UInt64, low: UInt64)
  ) -> UInt64? {
    // The overwhelmingly common interface has no tunnel policy for this
    // family. It must cost no cache write and no destination memo memory;
    // selection overhead begins only when policy actually exists.
    guard lengthsByFamily[family]?.isEmpty == false else { return nil }
    let cacheKey = NetworkTunnelDestinationKey(
      family: family, high: destination.high, low: destination.low)
    if let cached = lookupCache[cacheKey] { return cached.owner }
    var match: UInt64?
    for length in lengthsByFamily[family] ?? [] {
      let masked = networkTunnelMasked(destination, bits: Int(length))
      let key = NetworkTunnelRouteKey(
        family: family, length: length, high: masked.high, low: masked.low)
      if let owner = owners[key] {
        match = owner
        break
      }
    }
    if lookupCache.count >= Self.lookupCacheLimit {
      lookupCache.removeAll(keepingCapacity: true)
    }
    lookupCache[cacheKey] = NetworkTunnelCachedLookup(owner: match)
    return match
  }
}

/// One's-complement byte sum specialized for the tunnel completion hot path.
/// Unlike the validator helper this accumulates in 64 bits and folds carries
/// once at the end; transport lengths are IP-bounded, so overflow cannot
/// occur before reduction.
private func networkTunnelSum(_ bytes: [UInt8], _ start: Int, _ length: Int, _ initial: UInt32)
  -> UInt32
{
  var sum = UInt64(initial)
  let end = start + length
  bytes.withUnsafeBytes { raw in
    var index = start
    // Eight independent byte-indexing operations dominate this checksum on
    // hosted/debug evidence. One unaligned machine-word load plus shifts is
    // the same big-endian 16-bit sum and keeps the scan linear in packet
    // bytes without making every byte pay a safe-array access.
    while index + 8 <= end {
      let loaded = raw.loadUnaligned(fromByteOffset: index, as: UInt64.self)
      #if _endian(little)
        let ordered = loaded.byteSwapped
      #else
        let ordered = loaded
      #endif
      sum += (ordered >> 48)
        + ((ordered >> 32) & 0xffff)
        + ((ordered >> 16) & 0xffff)
        + (ordered & 0xffff)
      index += 8
    }
    while index + 1 < end {
      sum += UInt64(raw[index]) << 8 | UInt64(raw[index + 1])
      index += 2
    }
    if index < end { sum += UInt64(raw[index]) << 8 }
  }
  while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
  return UInt32(sum)
}

/// Return a copy of a TCP/UDP packet whose checksum field has been finished
/// in software, or nil when the packet is not an unambiguous TCP/UDP packet.
/// Egress encoders may
/// use the interface checksum-offload seed contract; that seed is ring
/// metadata, not an inner IP packet a VPN application can legally encapsulate.
/// The worker supplies exact egress-path provenance through the finish
/// flags, so wire-exact raw traffic and software-checksum generations
/// preserve even unusual checksum bytes.
private func networkTunnelWireCopy(
  _ packet: [UInt8], finishTcp: Bool, finishUdp: Bool
) -> [UInt8]? {
  guard packet.count >= 20 else { return nil }
  let version = packet[0] >> 4
  let proto: UInt8
  let transport: Int
  let end: Int
  let addressStart: Int
  let addressWidth: Int
  if version == 4 {
    let header = Int(packet[0] & 0x0f) * 4
    guard header >= 20, packet.count >= header else { return nil }
    let total = Int(word(packet, 2))
    guard total >= header, total <= packet.count else { return nil }
    // A fragment does not carry the complete transport byte range needed
    // for an independent checksum; selection must preserve its bytes exactly.
    guard word(packet, 6) & 0x3fff == 0 else { return nil }
    proto = packet[9]
    transport = header
    end = total
    addressStart = 12
    addressWidth = 4
  } else if version == 6 {
    guard packet.count >= 40 else { return nil }
    let payload = Int(word(packet, 4))
    guard 40 + payload <= packet.count else { return nil }
    proto = packet[6]
    transport = 40
    end = 40 + payload
    addressStart = 8
    addressWidth = 16
  } else {
    return nil
  }
  guard (proto == 6 && finishTcp) || (proto == 17 && finishUdp) else { return nil }
  let checksumAt = transport + (proto == 6 ? 16 : 6)
  let minimum = proto == 6 ? 20 : 8
  guard end - transport >= minimum, checksumAt + 2 <= end else { return nil }
  // IPv4 UDP zero is the wire's no-checksum marking, not an offload seed.
  if proto == 17, version == 4, word(packet, checksumAt) == 0 { return nil }

  let transportLength = end - transport
  var pseudo = networkTunnelSum(packet, addressStart, addressWidth * 2, 0)
  pseudo += UInt32(transportLength) + UInt32(proto)
  pseudo = (pseudo & 0xffff) + (pseudo >> 16)
  // The checksum field is 16-bit aligned in both protocols and occupies two
  // bytes, so summing the before/after ranges is exactly the zeroed-field sum.
  var sum = networkTunnelSum(packet, transport, checksumAt - transport, pseudo)
  if checksumAt + 2 < end {
    sum = networkTunnelSum(packet, checksumAt + 2, end - checksumAt - 2, sum)
  }
  var completed = UInt32(0xffff) ^ sum
  if proto == 17, completed == 0 { completed = 0xffff }
  var copy = packet
  putWord(&copy, checksumAt, completed)
  return copy
}

/// Bounded kernel handoff queue for one tunnel endpoint. The queue preserves
/// NetEgress pacing departure time, flow identity and background attribution
/// across the kernel/user-space boundary; checksum-seed bytes are replaced
/// with their finished wire form before storage. Metadata survives for the
/// tunnel ring format to carry. Backpressure is honest: a full handoff queue
/// refuses publication, leaving TCP output retryable and making UDP loss a
/// normal transport result rather than silent corruption.
public struct NetworkTunnel {
  public static let maximumPackets = 1024
  public static let maximumBytes = 16 * 1024 * 1024

  public let packetLimit: Int
  public let byteLimit: Int
  private var packets: [NetEgress] = []
  public private(set) var queuedBytes = 0
  /// Endpoint-surface counters. received counts selected inner traffic the
  /// kernel handed toward the application; sent counts decapsulated traffic
  /// the application injected back into the kernel.
  public private(set) var receivedPackets: UInt64 = 0
  public private(set) var receivedBytes: UInt64 = 0
  public private(set) var sentPackets: UInt64 = 0
  public private(set) var sentBytes: UInt64 = 0
  /// Decapsulated packets accepted into the worker's ingress but not yet
  /// consumed by a pass. They share this endpoint's memory budget: ring
  /// submission cannot use the kernel input queue as unbounded storage.
  public private(set) var injectedPacketsInFlight = 0
  public private(set) var injectedBytesInFlight = 0

  public init?(packetLimit: Int, byteLimit: Int) {
    guard packetLimit > 0, packetLimit <= Self.maximumPackets,
      byteLimit > 0, byteLimit <= Self.maximumBytes
    else { return nil }
    self.packetLimit = packetLimit
    self.byteLimit = byteLimit
  }

  public var queuedPackets: Int { packets.count }
  private var usedPackets: Int { packets.count + injectedPacketsInFlight }
  private var usedBytes: Int { queuedBytes + injectedBytesInFlight }
  public var writable: Bool { usedPackets < packetLimit && usedBytes < byteLimit }

  /// Whether this queue can accept a batch atomically. TCP superframes are
  /// expanded into several independent wire packets before tunnel capture;
  /// the transport can commit that publication only when every expansion is
  /// accepted, never after a partial prefix.
  public func canEnqueueAll(_ batch: [NetEgress]) -> Bool {
    guard usedPackets <= packetLimit - batch.count else { return false }
    var bytes = 0
    for packet in batch {
      guard packet.bytes.count <= byteLimit, bytes <= byteLimit - packet.bytes.count
      else { return false }
      bytes += packet.bytes.count
    }
    return usedBytes <= byteLimit - bytes
  }

  @discardableResult
  public mutating func enqueue(
    _ packet: NetEgress, finishTcpChecksum: Bool = false, finishUdpChecksum: Bool = false
  ) -> Bool {
    guard usedPackets < packetLimit,
      packet.bytes.count <= byteLimit,
      usedBytes <= byteLimit - packet.bytes.count
    else { return false }
    var selected = packet
    if let wireBytes = networkTunnelWireCopy(
      packet.bytes, finishTcp: finishTcpChecksum, finishUdp: finishUdpChecksum)
    {
      selected = NetEgress(
        connection: packet.connection, bytes: wireBytes, notBefore: packet.notBefore,
        flow: packet.flow, background: packet.background, tcpSegmentSize: packet.tcpSegmentSize,
        packetMark: packet.packetMark)
    }
    packets.append(selected)
    queuedBytes += packet.bytes.count
    receivedPackets += 1
    receivedBytes += UInt64(packet.bytes.count)
    return true
  }

  /// Take the oldest selected packets in kernel publication order. The
  /// fixed packet bound makes removal cost bounded; ordering must never be
  /// rearranged by independent drains.
  public mutating func drain(maxPackets: Int) -> [NetEgress] {
    let count = min(max(0, maxPackets), packets.count)
    guard count > 0 else { return [] }
    let out = Array(packets.prefix(count))
    packets.removeFirst(count)
    for packet in out { queuedBytes -= packet.bytes.count }
    return out
  }

  /// Reserve input-queue memory for one decapsulated packet. The worker
  /// releases the reservation when RSS staging hands the frame to the pass;
  /// until then the bytes are accounted even though they no longer belong
  /// to the application's ring operation.
  @discardableResult
  public mutating func reserveInjection(bytes: Int) -> Bool {
    guard bytes > 0, bytes <= byteLimit,
      usedPackets < packetLimit,
      usedBytes <= byteLimit - bytes
    else { return false }
    injectedPacketsInFlight += 1
    injectedBytesInFlight += bytes
    sentPackets += 1
    sentBytes += UInt64(bytes)
    return true
  }

  public mutating func completeInjection(bytes: Int) {
    injectedPacketsInFlight = max(0, injectedPacketsInFlight - 1)
    injectedBytesInFlight = max(0, injectedBytesInFlight - max(0, bytes))
  }
}
