import TarwinNetIPv6
import TarwinNetWire

/// Runtime access an Ethernet link needs from composition. The link owns
/// no neighbor-runtime objects: implementations enumerate the runtimes of
/// one interface epoch and perform their mutation wherever composition
/// keeps those values. Every operation is serialized with the link.
public protocol EthernetLinkRuntimes {
  var runtimeCount: Int { get }
  func runtimeAddress(at index: Int) -> NetAddress?
  mutating func inputRuntime(
    _ index: Int, frame: PacketBytes, at now: UInt64, emit: (PacketBytes) -> Bool
  ) -> Bool
  func resolveRuntime(
    _ index: Int, _ ip: NetAddress, at now: UInt64, emit: (PacketBytes) -> Bool
  ) -> NeighborResolution
  mutating func serviceRuntime(
    _ index: Int, at now: UInt64, emit: (PacketBytes) -> Bool
  ) -> UInt64?
  mutating func firstRouterRuntime(_ index: Int, at now: UInt64) -> NetAddress?
  func confirmRuntime(_ index: Int, _ ip: NetAddress, at now: UInt64) -> Bool
  /// Install non-confirming link-address evidence such as an ICMPv6
  /// Redirect target link-layer option. The evidence enters NUD as STALE.
  mutating func learnRuntime(
    _ index: Int, _ ip: NetAddress, mac: LinkAddress, at now: UInt64
  ) -> Bool
}

/// One frame offered synchronously to the transmit closure. The byte view
/// is valid for that call only; the closure copies or publishes it before
/// returning. Metadata is the exact ring meaning used by the hosted form.
public struct EthernetTransmitView {
  public let bytes: PacketBytes
  public let offloads: UInt32
  public let segmentSize: UInt32
  public let vlanTag: UInt16

  public init(bytes: PacketBytes, offloads: UInt32, segmentSize: UInt32, vlanTag: UInt16) {
    self.bytes = bytes
    self.offloads = offloads
    self.segmentSize = segmentSize
    self.vlanTag = vlanTag
  }
}

public enum LinkDrop: Equatable {
  /// Shorter than an Ethernet header, or shorter than the IP packet claims.
  case malformed
  /// Addressed to another station.
  case notForUs
  /// Tagged for another VLAN, untagged on a tagged link, doubly tagged, or
  /// a tag reported by hardware that never negotiated tag removal.
  case vlan
  /// Neither IPv4, IPv6 nor ARP.
  case unsupported
}

public enum LinkUnreachable: Equatable {
  /// No on-link prefix covers the destination and there is no router.
  case noRoute
  /// The next hop did not answer address resolution.
  case neighbor
}

public enum EthernetLinkInput {
  case packet(PacketBytes)
  case consumed
  case dropped(LinkDrop)
}

public enum EthernetLinkOutput: Equatable {
  case sent
  case queued
  case backpressure
  case unreachable(LinkUnreachable)
  case malformed
}

public enum EthernetLinkHeader: Equatable {
  case written(vlanTag: UInt16, hardwareTag: Bool)
  case waiting
  case unreachable(LinkUnreachable)
  case malformed
}

private enum EthernetHop {
  case group(LinkAddress)
  case neighbor(NetAddress)
  case none
}

private enum EthernetResolution {
  case address(LinkAddress)
  case waiting(hop: NetAddress, source: NetAddress)
  case unreachable(LinkUnreachable)
  case malformed
}

/// The allocation-free Ethernet link mechanism (decision NET-121): receive
/// validation, next-hop choice, neighbor-resolution holds, expiry reports
/// and VLAN framing over storage fixed before the link exists. Route state
/// is the owner-supplied `EthernetRouteTable` passed at construction. The
/// pending-hop index is keyed, so lookup does not scan unrelated hops.
///
/// Byte storage is geometrically exact: one fixed packet slot per held
/// packet, one fixed minimum-MTU error slot per queued error, an input
/// scratch frame and an output scratch frame. Packet admission therefore
/// remains the packet-count policy the link has always had for valid IP
/// packets; memory never grows underneath it. Neighbor runtimes remain
/// composition-owned behind `EthernetLinkRuntimes`.
public struct EthernetLinkCore {
  public let mac: LinkAddress
  public let vlan: UInt16?
  public let priority: UInt8
  public let vlanOffload: Bool
  public let heldPerHop: Int
  public let heldLimit: Int
  public let hopLimit: Int
  public let holdNs: UInt64
  public let packetSlotBytes: Int
  /// Exact IPv6 destinations for which ICMPv6 Redirects override ordinary
  /// next-hop selection. This is fixed link memory, evicted oldest first.
  public let redirectLimit: Int

  private let words: UnsafeMutableBufferPointer<UInt64>
  private let bytes: UnsafeMutableRawBufferPointer
  private let routes: EthernetRouteTable
  private let hopIndex: FlowTable
  private let redirects: IPv6RedirectCache

  /// Largest ordinary non-jumbogram IP packet: 65535 payload bytes plus
  /// the IPv6 fixed header. IPv4's own maximum is smaller.
  public static var maximumPacketBytes: Int { 65_575 }
  public static var errorSlotBytes: Int { 1280 }

  private static let capacityLimit = 1 << 31
  private static let header = 16
  private static let hopWords = 12
  private static let packetWords = 5
  private static let failedWords = 3

  private static let hwHopLimit = 1
  private static let hwHeldLimit = 2
  private static let hwPacketSlotBytes = 3
  private static let hwHeldPackets = 4
  private static let hwOrderHead = 5
  private static let hwOrderTail = 6
  private static let hwPacketFree = 7
  private static let hwErrorStart = 8
  private static let hwErrorCount = 9
  private static let hwFailedCount = 10
  private static let hwDroppedFrames = 13
  private static let hwDroppedPackets = 14
  private static let hwRedirectLimit = 15

  private static func flowWords(hopLimit: Int) -> Int? {
    FlowTable.storageWords(capacity: hopLimit)
  }

  private static func redirectOffset(hopLimit: Int, heldLimit: Int) -> Int? {
    guard let flow = flowWords(hopLimit: hopLimit) else { return nil }
    return header + flow + hopLimit * hopWords + heldLimit * packetWords + heldLimit
      + hopLimit * failedWords
  }

  private static func parts(hopLimit: Int, heldLimit: Int, redirectLimit: Int) -> (
    flow: Int, hops: Int, packets: Int, errors: Int, failed: Int, redirect: Int, total: Int
  )? {
    guard hopLimit > 0, hopLimit <= capacityLimit, heldLimit > 0, heldLimit <= capacityLimit,
      redirectLimit > 0, redirectLimit <= IPv6RedirectCache.capacityBound,
      let flow = flowWords(hopLimit: hopLimit),
      let redirectWords = IPv6RedirectCache.storageWords(capacity: redirectLimit),
      let redirect = redirectOffset(hopLimit: hopLimit, heldLimit: heldLimit)
    else { return nil }
    let hops = hopLimit * hopWords
    let packets = heldLimit * packetWords
    let errors = heldLimit
    let total = redirect + redirectWords
    return (flow, header + flow, header + flow + hops, header + flow + hops + packets,
      header + flow + hops + packets + errors, redirect, total)
  }

  /// Words of control storage for one link.
  public static func storageWords(hopLimit: Int, heldLimit: Int, redirectLimit: Int = 64) -> Int? {
    parts(hopLimit: hopLimit, heldLimit: heldLimit, redirectLimit: redirectLimit)?.total
  }

  /// Bytes of packet, error and scratch storage for one link.
  public static func storageBytes(hopLimit: Int, heldLimit: Int, packetSlotBytes: Int) -> Int? {
    guard hopLimit > 0, hopLimit <= capacityLimit, heldLimit > 0, heldLimit <= capacityLimit,
      packetSlotBytes >= 0, packetSlotBytes <= maximumPacketBytes
    else { return nil }
    let frame = packetSlotBytes + 18
    let (packetBytes, overflow0) = heldLimit.multipliedReportingOverflow(by: packetSlotBytes)
    let (errorBytes, overflow1) = heldLimit.multipliedReportingOverflow(by: errorSlotBytes)
    let (scratchBytes, overflow2) = frame.multipliedReportingOverflow(by: 2)
    let (first, overflow3) = packetBytes.addingReportingOverflow(errorBytes)
    let (total, overflow4) = first.addingReportingOverflow(scratchBytes)
    guard !overflow0, !overflow1, !overflow2, !overflow3, !overflow4 else { return nil }
    return total
  }

  private var flowAt: Int { Self.header }
  private var hopsAt: Int { Self.header + hopFlowWords }
  private var packetsAt: Int { hopsAt + hopLimit * Self.hopWords }
  private var errorLengthsAt: Int { packetsAt + heldLimit * Self.packetWords }
  private var failedAt: Int { errorLengthsAt + heldLimit }
  private var redirectsAt: Int { failedAt + hopLimit * Self.failedWords }
  private var hopFlowWords: Int { Self.flowWords(hopLimit: hopLimit) ?? 0 }

  /// Format owner storage as an empty link. `pendingKey` keys the exact
  /// next-hop index and must come from composition entropy in production.
  public init?(
    mac: LinkAddress, vlan: UInt16? = nil, priority: UInt8 = 0, vlanOffload: Bool = false,
    heldPerHop: Int = 3, heldLimit: Int = 256, hopLimit: Int = 64, redirectLimit: Int = 64,
    holdNs: UInt64 = 3_000_000_000, packetSlotBytes: Int = EthernetLinkCore.maximumPacketBytes,
    routes: EthernetRouteTable, pendingKey: (UInt64, UInt64),
    words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer
  ) {
    guard mac.isUnicast, (vlan == nil || (1...4094).contains(vlan ?? 0)), priority < 8,
      heldPerHop > 0, heldLimit >= heldPerHop, hopLimit > 0, holdNs > 0,
      vlan != nil || priority == 0,
      let wordCount = Self.storageWords(
        hopLimit: hopLimit, heldLimit: heldLimit, redirectLimit: redirectLimit),
      words.count >= wordCount,
      let byteCount = Self.storageBytes(
        hopLimit: hopLimit, heldLimit: heldLimit, packetSlotBytes: packetSlotBytes),
      bytes.count >= byteCount,
      let flowBytes = Self.flowWords(hopLimit: hopLimit),
      let hopIndex = FlowTable(
        formatting: UnsafeMutableBufferPointer(rebasing: words[Self.header..<Self.header + flowBytes]),
        capacity: hopLimit, key: pendingKey),
      let redirectAt = Self.redirectOffset(hopLimit: hopLimit, heldLimit: heldLimit),
      let redirectWords = IPv6RedirectCache.storageWords(capacity: redirectLimit),
      let redirectCache = IPv6RedirectCache(
        formatting: UnsafeMutableBufferPointer(
          rebasing: words[redirectAt..<redirectAt + redirectWords]),
        capacity: redirectLimit, key: pendingKey)
    else { return nil }
    self.mac = mac
    self.vlan = vlan
    self.priority = priority
    self.vlanOffload = vlanOffload
    self.heldPerHop = heldPerHop
    self.heldLimit = heldLimit
    self.hopLimit = hopLimit
    self.holdNs = holdNs
    self.packetSlotBytes = packetSlotBytes
    self.redirectLimit = redirectLimit
    self.words = words
    self.bytes = bytes
    self.routes = routes
    self.hopIndex = hopIndex
    redirects = redirectCache
    for index in 0..<Self.header { words[index] = 0 }
    words[Self.hwHopLimit] = UInt64(hopLimit)
    words[Self.hwHeldLimit] = UInt64(heldLimit)
    words[Self.hwPacketSlotBytes] = UInt64(packetSlotBytes)
    words[Self.hwRedirectLimit] = UInt64(redirectLimit)
    for slot in 0..<heldLimit {
      setPacket(slot, field: 0, value: slot + 1 < heldLimit ? UInt64(slot + 2) : 0)
    }
    words[Self.hwPacketFree] = 1
  }

  /// Attach a link view to already formatted owner storage.
  public init?(
    attachingWords words: UnsafeMutableBufferPointer<UInt64>,
    bytes: UnsafeMutableRawBufferPointer,
    mac: LinkAddress, vlan: UInt16?, priority: UInt8, vlanOffload: Bool,
    heldPerHop: Int, holdNs: UInt64, routes: EthernetRouteTable
  ) {
    guard words.count >= Self.header else { return nil }
    let hopLimit = Int(words[Self.hwHopLimit])
    let heldLimit = Int(words[Self.hwHeldLimit])
    let packetSlotBytes = Int(words[Self.hwPacketSlotBytes])
    let redirectLimit = Int(words[Self.hwRedirectLimit])
    guard mac.isUnicast, (vlan == nil || (1...4094).contains(vlan ?? 0)), priority < 8,
      heldPerHop > 0, heldLimit >= heldPerHop, hopLimit > 0, holdNs > 0,
      vlan != nil || priority == 0,
      let wordCount = Self.storageWords(
        hopLimit: hopLimit, heldLimit: heldLimit, redirectLimit: redirectLimit),
      words.count >= wordCount,
      let byteCount = Self.storageBytes(
        hopLimit: hopLimit, heldLimit: heldLimit, packetSlotBytes: packetSlotBytes),
      bytes.count >= byteCount,
      let flowBytes = Self.flowWords(hopLimit: hopLimit),
      let hopIndex = FlowTable(
        attaching: UnsafeMutableBufferPointer(
          rebasing: words[Self.header..<Self.header + flowBytes])),
      let redirectAt = Self.redirectOffset(hopLimit: hopLimit, heldLimit: heldLimit),
      let redirectWords = IPv6RedirectCache.storageWords(capacity: redirectLimit),
      let redirectCache = IPv6RedirectCache(
        attaching: UnsafeMutableBufferPointer(
          rebasing: words[redirectAt..<redirectAt + redirectWords]))
    else { return nil }
    self.mac = mac
    self.vlan = vlan
    self.priority = priority
    self.vlanOffload = vlanOffload
    self.heldPerHop = heldPerHop
    self.heldLimit = heldLimit
    self.hopLimit = hopLimit
    self.holdNs = holdNs
    self.packetSlotBytes = packetSlotBytes
    self.redirectLimit = redirectLimit
    self.words = words
    self.bytes = bytes
    self.routes = routes
    self.hopIndex = hopIndex
    redirects = redirectCache
  }

  public var droppedFrames: UInt64 { words[Self.hwDroppedFrames] }
  public var droppedPackets: UInt64 { words[Self.hwDroppedPackets] }
  public var held: Int { Int(words[Self.hwHeldPackets]) }

  private func hop(_ slot: Int, field: Int) -> UInt64 {
    words[hopsAt + slot * Self.hopWords + field]
  }
  private func setHop(_ slot: Int, field: Int, value: UInt64) {
    words[hopsAt + slot * Self.hopWords + field] = value
  }
  private func packet(_ slot: Int, field: Int) -> UInt64 {
    words[packetsAt + slot * Self.packetWords + field]
  }
  private func setPacket(_ slot: Int, field: Int, value: UInt64) {
    words[packetsAt + slot * Self.packetWords + field] = value
  }
  private func address(high: UInt64, low: UInt64, flags: UInt64) -> NetAddress {
    flags & 1 != 0
      ? NetAddress(v6High: high, low: low)
      : NetAddress(v4: UInt32(truncatingIfNeeded: high >> 32))
  }
  private func flags(of address: NetAddress) -> UInt64 { address.isV6 ? 1 : 0 }
  private func hopAddress(_ slot: Int) -> NetAddress {
    address(high: hop(slot, field: 0), low: hop(slot, field: 1), flags: hop(slot, field: 2))
  }
  private func hopSource(_ slot: Int) -> NetAddress {
    address(high: hop(slot, field: 3), low: hop(slot, field: 4), flags: hop(slot, field: 5))
  }
  private func key(for hop: NetAddress) -> TcpFlow {
    TcpFlow(
      local: hop, remote: NetAddress.unspecified(hop.family), localPort: 0, remotePort: 0)
  }
  private func findHop(_ hop: NetAddress) -> Int? {
    guard let id = hopIndex.find(key(for: hop)) else { return nil }
    return hopIndex.slot(of: id)
  }

  private func packetBytesOffset(_ slot: Int) -> Int { slot * packetSlotBytes }
  private func errorBytesOffset(_ slot: Int) -> Int {
    heldLimit * packetSlotBytes + slot * Self.errorSlotBytes
  }
  private var inputScratchOffset: Int {
    heldLimit * (packetSlotBytes + Self.errorSlotBytes)
  }
  private var outputScratchOffset: Int {
    inputScratchOffset + packetSlotBytes + 18
  }
  private func inputScratch() -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(
      rebasing: bytes[inputScratchOffset..<inputScratchOffset + packetSlotBytes + 18])
  }
  private func outputScratch() -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(
      rebasing: bytes[outputScratchOffset..<outputScratchOffset + packetSlotBytes + 18])
  }
  private func packetSlot(_ slot: Int) -> UnsafeMutableRawBufferPointer {
    let at = packetBytesOffset(slot)
    return UnsafeMutableRawBufferPointer(rebasing: bytes[at..<at + packetSlotBytes])
  }
  private func errorSlot(_ slot: Int) -> UnsafeMutableRawBufferPointer {
    let at = errorBytesOffset(slot)
    return UnsafeMutableRawBufferPointer(rebasing: bytes[at..<at + Self.errorSlotBytes])
  }
  private func copy(_ packet: PacketBytes, into slot: Int) {
    guard packet.count > 0 else { return }
    packetSlot(slot).copyMemory(from: packet.base)
  }
  private func packetView(_ slot: Int) -> PacketBytes {
    let length = Int(packet(slot, field: 1))
    let at = packetBytesOffset(slot)
    return PacketBytes(UnsafeRawBufferPointer(rebasing: bytes[at..<at + length]))
  }

  private func allocatePacket() -> Int? {
    let name = words[Self.hwPacketFree]
    guard name != 0 else { return nil }
    let slot = Int(name - 1)
    words[Self.hwPacketFree] = packet(slot, field: 0)
    return slot
  }
  private func freePacket(_ slot: Int) {
    setPacket(slot, field: 0, value: words[Self.hwPacketFree])
    setPacket(slot, field: 1, value: 0)
    setPacket(slot, field: 4, value: 0)
    words[Self.hwPacketFree] = UInt64(slot + 1)
  }

  private func appendOrder(_ slot: Int) {
    let tail = Int(words[Self.hwOrderTail])
    setHop(slot, field: 10, value: UInt64(tail))
    setHop(slot, field: 11, value: 0)
    if tail == 0 {
      words[Self.hwOrderHead] = UInt64(slot + 1)
    } else {
      setHop(Int(tail - 1), field: 11, value: UInt64(slot + 1))
    }
    words[Self.hwOrderTail] = UInt64(slot + 1)
  }
  private func removeOrder(_ slot: Int) {
    let previous = Int(hop(slot, field: 10))
    let next = Int(hop(slot, field: 11))
    if previous == 0 { words[Self.hwOrderHead] = UInt64(next) } else {
      setHop(previous - 1, field: 11, value: UInt64(next))
    }
    if next == 0 { words[Self.hwOrderTail] = UInt64(previous) } else {
      setHop(next - 1, field: 10, value: UInt64(previous))
    }
    setHop(slot, field: 10, value: 0)
    setHop(slot, field: 11, value: 0)
  }

  private func appendPacket(_ packetSlot: Int, to hopSlot: Int) {
    setPacket(packetSlot, field: 0, value: 0)
    setPacket(packetSlot, field: 4, value: UInt64(hopSlot + 1))
    let tail = Int(hop(hopSlot, field: 8))
    if tail == 0 {
      setHop(hopSlot, field: 7, value: UInt64(packetSlot + 1))
    } else {
      setPacket(tail - 1, field: 0, value: UInt64(packetSlot + 1))
    }
    setHop(hopSlot, field: 8, value: UInt64(packetSlot + 1))
    setHop(hopSlot, field: 9, value: hop(hopSlot, field: 9) + 1)
    words[Self.hwHeldPackets] += 1
  }
  @discardableResult
  private func removeHeadPacket(of hopSlot: Int) -> Int? {
    let head = Int(hop(hopSlot, field: 7))
    guard head != 0 else { return nil }
    let slot = head - 1
    setHop(hopSlot, field: 7, value: packet(slot, field: 0))
    if hop(hopSlot, field: 7) == 0 { setHop(hopSlot, field: 8, value: 0) }
    setHop(hopSlot, field: 9, value: hop(hopSlot, field: 9) - 1)
    words[Self.hwHeldPackets] -= 1
    freePacket(slot)
    return slot
  }

  private func removeHop(_ slot: Int, reporting: Bool) {
    var dropped: UInt64 = 0
    while hop(slot, field: 7) != 0 {
      let index = Int(hop(slot, field: 7)) - 1
      if reporting { report(packetView(index), .neighbor) }
      _ = removeHeadPacket(of: slot)
      dropped += 1
    }
    words[Self.hwDroppedPackets] &+= dropped
    removeOrder(slot)
    if let id = hopIndex.id(atSlot: slot) { _ = hopIndex.remove(id) }
    for field in 0..<Self.hopWords { setHop(slot, field: field, value: 0) }
  }

  /// Drop every pending hop whose packets were resolved from `source`.
  /// This is the detach half of runtime ownership; attachment remains a
  /// composition policy outside the mechanism.
  public func discardPending(source: NetAddress) {
    var name = words[Self.hwOrderHead]
    while name != 0 {
      let slot = Int(name - 1)
      let next = hop(slot, field: 11)
      if hopSource(slot) == source { removeHop(slot, reporting: false) }
      name = next
    }
  }

  private func report(_ packet: PacketBytes, _ reason: LinkUnreachable) {
    let count = Int(words[Self.hwErrorCount])
    guard count < heldLimit else { return }
    let slot = (Int(words[Self.hwErrorStart]) + count) % heldLimit
    var writer = PacketWriter(errorSlot(slot))
    guard writeIcmpErrorPacket(
      offending: packet, kind: reason == .noRoute ? .networkUnreachable : .hostUnreachable,
      hops: 64, to: &writer)
    else { return }
    words[errorLengthsAt + slot] = UInt64(writer.count)
    words[Self.hwErrorCount] += 1
  }

  private func appendFailed(_ hop: NetAddress) {
    let count = Int(words[Self.hwFailedCount])
    guard count < hopLimit else { return }
    let at = failedAt + count * Self.failedWords
    words[at] = hop.high
    words[at + 1] = hop.low
    words[at + 2] = flags(of: hop)
    words[Self.hwFailedCount] += 1
  }

  /// Visit the failed next hops in the order they failed, then empty the
  /// list. The view visitor is synchronous and must not mutate the link.
  public func drainUnreachable(_ body: (NetAddress) -> Void) {
    let count = Int(words[Self.hwFailedCount])
    for index in 0..<count {
      let at = failedAt + index * Self.failedWords
      body(address(high: words[at], low: words[at + 1], flags: words[at + 2]))
    }
    words[Self.hwFailedCount] = 0
  }

  /// Visit queued destination-unreachable packets oldest first, then empty
  /// the ring. Each packet view is valid only for its synchronous visit.
  public func drainErrors(_ body: (PacketBytes) -> Void) {
    let count = Int(words[Self.hwErrorCount])
    let start = Int(words[Self.hwErrorStart])
    for index in 0..<count {
      let slot = (start + index) % heldLimit
      let length = Int(words[errorLengthsAt + slot])
      let at = errorBytesOffset(slot)
      body(PacketBytes(UnsafeRawBufferPointer(rebasing: bytes[at..<at + length])))
    }
    words[Self.hwErrorStart] = 0
    words[Self.hwErrorCount] = 0
  }

  private func onLinkLength(_ address: NetAddress) -> Int? {
    routes.onLinkLength(address)
  }

  private func runtimeForSource<R: EthernetLinkRuntimes>(
    _ source: NetAddress, runtimes: borrowing R
  ) -> Int? {
    var first: Int?
    var index = 0
    while index < runtimes.runtimeCount {
      if let address = runtimes.runtimeAddress(at: index), address.count == source.count {
        if address == source { return index }
        if first == nil { first = index }
      }
      index += 1
    }
    return first
  }
  private func exactRuntime<R: EthernetLinkRuntimes>(
    _ source: NetAddress, runtimes: borrowing R
  ) -> Int? {
    var index = 0
    while index < runtimes.runtimeCount {
      if runtimes.runtimeAddress(at: index) == source { return index }
      index += 1
    }
    return nil
  }

  private func hop<R: EthernetLinkRuntimes>(
    source: NetAddress, destination: NetAddress, at now: UInt64, runtimes: inout R
  ) -> EthernetHop {
    if !destination.isV6 {
      if destination == NetAddress(v4: 0xffff_ffff) { return .group(.broadcast) }
      if destination.isMulticast {
        let value: UInt64 = 0x0100_5e00_0000
          | (UInt64(destination[1] & 0x7f) << 16) | (UInt64(destination[2]) << 8)
          | UInt64(destination[3])
        return .group(LinkAddress(value))
      }
      if let length = onLinkLength(destination) {
        if length <= 30 {
          var hostBitsSet = true
          for index in 0..<4 {
            let bit = index * 8
            let hostMask: UInt8 =
              bit >= length ? 0xff : (length - bit < 8 ? UInt8(0xff >> (length - bit)) : 0)
            if destination[index] & hostMask != hostMask { hostBitsSet = false }
          }
          if hostBitsSet { return .group(.broadcast) }
        }
        return .neighbor(destination)
      }
      if destination[0] == 169, destination[1] == 254 { return .neighbor(destination) }
      if let gateway = routes.gateway(.v4) { return .neighbor(gateway) }
      return .none
    }
    if destination.isMulticast { return .group(multicastMac(destination)) }
    // RFC 4861 redirects are exact-destination host facts. They take
    // precedence over the ordinary on-link/default-router choice but never
    // widen into prefix or multicast routing.
    if let redirect = redirects.lookup(destination) { return .neighbor(redirect.target) }
    if destination.isLinkLocalV6 { return .neighbor(destination) }
    if onLinkLength(destination) != nil { return .neighbor(destination) }
    if let gateway = routes.gateway(.v6) { return .neighbor(gateway) }
    var index = 0
    while index < runtimes.runtimeCount {
      if runtimes.runtimeAddress(at: index)?.count == 16,
        let router = runtimes.firstRouterRuntime(index, at: now)
      {
        return .neighbor(router)
      }
      index += 1
    }
    return .none
  }

  private static func addresses(_ packet: PacketBytes) -> (
    source: NetAddress, destination: NetAddress
  )? {
    guard packet.count >= 20 else { return nil }
    switch packet[0] >> 4 {
    case 4:
      guard let source = NetAddress(packet, at: 12, family: .v4),
        let destination = NetAddress(packet, at: 16, family: .v4)
      else { return nil }
      return (source, destination)
    case 6:
      guard packet.count >= 40, let source = NetAddress(packet, at: 8, family: .v6),
        let destination = NetAddress(packet, at: 24, family: .v6)
      else { return nil }
      return (source, destination)
    default:
      return nil
    }
  }

  private func resolve<R: EthernetLinkRuntimes>(
    _ packet: PacketBytes, at now: UInt64, runtimes: inout R,
    emit: (EthernetTransmitView) -> Bool
  ) -> EthernetResolution {
    guard let pair = Self.addresses(packet) else { return .malformed }
    switch hop(source: pair.source, destination: pair.destination, at: now, runtimes: &runtimes) {
    case .group(let address):
      return .address(address)
    case .none:
      return .unreachable(.noRoute)
    case .neighbor(let next):
      guard let runtime = runtimeForSource(pair.source, runtimes: runtimes),
        let source = runtimes.runtimeAddress(at: runtime)
      else { return .unreachable(.noRoute) }
      switch runtimes.resolveRuntime(runtime, next, at: now, emit: {
        emitControl($0, emit: emit)
      }) {
      case .resolved(let address):
        if findHop(next) != nil { return .waiting(hop: next, source: source) }
        return .address(address)
      case .send, .waiting:
        return .waiting(hop: next, source: source)
      case .unavailable:
        if findHop(next) != nil { return .waiting(hop: next, source: source) }
        return .unreachable(.neighbor)
      }
    }
  }

  private var tagControl: UInt16 { UInt16(priority) << 13 | (vlan ?? 0) }

  private func writeUntaggedHeader(
    to destination: LinkAddress, version: UInt8, into writer: inout PacketWriter
  ) -> Bool {
    guard writer.append(destination), writer.append(mac) else { return false }
    return writer.append(word: version == 4 ? 0x0800 : 0x86dd)
  }

  private func writeFrame(
    packet: PacketBytes, destination: LinkAddress, offloads: UInt32, segmentSize: UInt32,
    emit: (EthernetTransmitView) -> Bool
  ) -> Bool {
    let tagged = vlan != nil && !vlanOffload
    let needed = packet.count + (tagged ? 18 : 14)
    guard needed <= outputScratch().count else { return false }
    var writer = PacketWriter(outputScratch())
    let version = packet[0] >> 4
    if tagged {
      guard writer.append(destination), writer.append(mac), writer.append(word: 0x8100),
        writer.append(word: tagControl), writer.append(word: version == 4 ? 0x0800 : 0x86dd),
        writer.append(packet)
      else { return false }
      return emit(EthernetTransmitView(
        bytes: writer.written, offloads: offloads, segmentSize: segmentSize, vlanTag: 0))
    }
    guard writeUntaggedHeader(to: destination, version: version, into: &writer),
      writer.append(packet)
    else { return false }
    let hardware = vlan != nil && vlanOffload
    return emit(EthernetTransmitView(
      bytes: writer.written, offloads: hardware ? offloads | netFrameOffloadVlan : offloads,
      segmentSize: segmentSize, vlanTag: hardware ? tagControl : 0))
  }

  private func emitControl(_ frame: PacketBytes, emit: (EthernetTransmitView) -> Bool) -> Bool {
    guard frame.count >= 14 else { return false }
    if vlan == nil {
      return emit(EthernetTransmitView(bytes: frame, offloads: 0, segmentSize: 0, vlanTag: 0))
    }
    if vlanOffload {
      return emit(EthernetTransmitView(
        bytes: frame, offloads: netFrameOffloadVlan, segmentSize: 0, vlanTag: tagControl))
    }
    guard frame.count + 4 <= outputScratch().count else { return false }
    var writer = PacketWriter(outputScratch())
    guard let head = frame.slice(0, 12), let tail = frame.suffix(from: 12),
      writer.append(head), writer.append(word: 0x8100), writer.append(word: tagControl),
      writer.append(tail)
    else { return false }
    return emit(EthernetTransmitView(bytes: writer.written, offloads: 0, segmentSize: 0, vlanTag: 0))
  }

  /// The VLAN identifier a received frame belongs to, zero for untagged
  /// or priority-tagged traffic and nil for a frame the receive profile
  /// rejects before demux.
  public static func vlanIdentifier(
    ofFrame frame: PacketBytes, offloads: UInt32 = 0, vlanTag: UInt16 = 0
  ) -> UInt16? {
    ethernetFrameView(frame, offloads: offloads, vlanTag: vlanTag)?.vlan
  }

  /// Validate and install one ICMPv6 Redirect frame. RFC 4861 accepts a
  /// redirect only from the first hop the destination is currently using;
  /// the cache remains exact-destination state and never becomes a prefix
  /// route. A target link-layer option is resolution evidence for the
  /// target, but enters NUD as STALE rather than reachability proof.
  private func inputRedirect<R: EthernetLinkRuntimes>(
    _ frame: PacketBytes, at now: UInt64, runtimes: inout R
  ) -> Bool {
    guard let redirect = parseIPv6Redirect(frame) else { return false }
    let current = hop(
      source: redirect.destination, destination: redirect.destination, at: now,
      runtimes: &runtimes)
    guard case .neighbor(let firstHop) = current, firstHop == redirect.source else {
      return false
    }
    guard redirects.install(
      destination: redirect.destination, target: redirect.target, targetLink: redirect.targetLink)
    else { return false }
    if let targetLink = redirect.targetLink,
      let runtime = runtimeForSource(redirect.destination, runtimes: runtimes)
    {
      _ = runtimes.learnRuntime(runtime, redirect.target, mac: targetLink, at: now)
    }
    return true
  }

  /// Receive one Ethernet frame. Runtime control traffic is consumed in
  /// place; IP payloads are views of the caller's frame, or of the fixed
  /// input scratch when a tag had to be removed. They remain valid until
  /// the next mutation of this link.
  public func input<R: EthernetLinkRuntimes>(
    _ frame: PacketBytes, offloads: UInt32 = 0, vlanTag: UInt16 = 0, at now: UInt64,
    runtimes: inout R, emit: (EthernetTransmitView) -> Bool
  ) -> EthernetLinkInput {
    func drop(_ reason: LinkDrop) -> EthernetLinkInput {
      words[Self.hwDroppedFrames] &+= 1
      return .dropped(reason)
    }
    guard frame.count >= 14, let destination = LinkAddress(frame, at: 0)
    else { return drop(.malformed) }
    guard destination.value & 0x0100_0000_0000 != 0 || destination == mac
    else { return drop(.notForUs) }
    let reported = offloads & netFrameOffloadVlan != 0
    guard let parsed = ethernetFrameView(frame, offloads: offloads, vlanTag: vlanTag)
    else { return drop(.vlan) }
    if reported, !vlanOffload { return drop(.vlan) }
    guard parsed.vlan == (vlan ?? 0) else { return drop(.vlan) }

    var linkFrame = frame
    if !reported, parsed.payload == 18 {
      guard frame.count >= 18, frame.count - 4 <= inputScratch().count else {
        return drop(.malformed)
      }
      var writer = PacketWriter(inputScratch())
      guard let head = frame.slice(0, 12), let tail = frame.suffix(from: 16),
        writer.append(head), writer.append(tail)
      else { return drop(.malformed) }
      linkFrame = writer.written
    }

    let train = offloads & 0xc != 0
    switch parsed.etherType {
    case 0x0806:
      var consumed = false
      var index = 0
      while index < runtimes.runtimeCount {
        if runtimes.runtimeAddress(at: index)?.count == 4,
          runtimes.inputRuntime(index, frame: linkFrame, at: now, emit: {
            emitControl($0, emit: emit)
          })
        {
          consumed = true
        }
        index += 1
      }
      if consumed { flush(at: now, runtimes: &runtimes, emit: emit) }
      return .consumed
    case 0x0800:
      guard linkFrame.count >= 34, linkFrame[14] >> 4 == 4 else { return drop(.malformed) }
      let total = Int(word(linkFrame, 16))
      if train {
        guard let packet = linkFrame.suffix(from: 14) else { return drop(.malformed) }
        return .packet(packet)
      }
      guard total >= 20, linkFrame.count >= 14 + total,
        let packet = linkFrame.slice(14, total)
      else { return drop(.malformed) }
      return .packet(packet)
    case 0x86dd:
      guard linkFrame.count >= 54, linkFrame[14] >> 4 == 6 else { return drop(.malformed) }
      let total = 40 + Int(word(linkFrame, 18))
      if train {
        guard let packet = linkFrame.suffix(from: 14) else { return drop(.malformed) }
        return .packet(packet)
      }
      guard linkFrame.count >= 14 + total else { return drop(.malformed) }
      if linkFrame[20] == 58, linkFrame.count > 54, (133...137).contains(linkFrame[54]) {
        var consumed = false
        if linkFrame[54] == 137 {
          consumed = inputRedirect(linkFrame, at: now, runtimes: &runtimes)
        } else {
          var index = 0
          while index < runtimes.runtimeCount {
            if runtimes.runtimeAddress(at: index)?.count == 16,
              runtimes.inputRuntime(index, frame: linkFrame, at: now, emit: {
                emitControl($0, emit: emit)
              })
            {
              consumed = true
            }
            index += 1
          }
        }
        if consumed {
          flush(at: now, runtimes: &runtimes, emit: emit)
          return .consumed
        }
      }
      guard let packet = linkFrame.slice(14, total) else { return drop(.malformed) }
      return .packet(packet)
    default:
      return drop(.unsupported)
    }
  }

  /// Write the Ethernet header of a packet whose payload goes out by
  /// reference. Nothing is queued while resolution is in flight.
  public func writeHeader<R: EthernetLinkRuntimes>(
    forPacket packet: PacketBytes, at now: UInt64, runtimes: inout R,
    into writer: inout PacketWriter, emit: (EthernetTransmitView) -> Bool
  ) -> EthernetLinkHeader {
    switch resolve(packet, at: now, runtimes: &runtimes, emit: emit) {
    case .malformed:
      words[Self.hwDroppedPackets] &+= 1
      return .malformed
    case .unreachable(let reason):
      words[Self.hwDroppedPackets] &+= 1
      report(packet, reason)
      return .unreachable(reason)
    case .waiting:
      return .waiting
    case .address(let destination):
      let version = packet[0] >> 4
      if vlan != nil, !vlanOffload {
        guard writer.append(destination), writer.append(mac), writer.append(word: 0x8100),
          writer.append(word: tagControl), writer.append(word: version == 4 ? 0x0800 : 0x86dd)
        else { return .malformed }
        return .written(vlanTag: 0, hardwareTag: false)
      }
      guard writeUntaggedHeader(to: destination, version: version, into: &writer)
      else { return .malformed }
      let hardware = vlan != nil && vlanOffload
      return .written(vlanTag: hardware ? tagControl : 0, hardwareTag: hardware)
    }
  }

  private func hold(
    _ packet: PacketBytes, hop nextHop: NetAddress, source: NetAddress,
    offloads: UInt32, segmentSize: UInt32, at now: UInt64
  ) -> EthernetLinkOutput {
    guard packet.count <= packetSlotBytes else { return .backpressure }
    if let hopSlot = findHop(nextHop) {
      let count = Int(hop(hopSlot, field: 9))
      guard held < heldLimit || count >= heldPerHop else { return .backpressure }
      if count >= heldPerHop {
        _ = removeHeadPacket(of: hopSlot)
        words[Self.hwDroppedPackets] &+= 1
      }
      guard let slot = allocatePacket() else { return .backpressure }
      copy(packet, into: slot)
      setPacket(slot, field: 1, value: UInt64(packet.count))
      setPacket(slot, field: 2, value: UInt64(offloads))
      setPacket(slot, field: 3, value: UInt64(segmentSize))
      appendPacket(slot, to: hopSlot)
      return .queued
    }
    guard hopIndex.count < hopLimit, held < heldLimit, now <= UInt64.max - holdNs,
      packet.count <= packetSlotBytes,
      let slot = allocatePacket()
    else { return .backpressure }
    guard let id = hopIndex.insert(key(for: nextHop)), let hopSlot = hopIndex.slot(of: id) else {
      freePacket(slot)
      return .backpressure
    }
    setHop(hopSlot, field: 0, value: nextHop.high)
    setHop(hopSlot, field: 1, value: nextHop.low)
    setHop(hopSlot, field: 2, value: flags(of: nextHop))
    setHop(hopSlot, field: 3, value: source.high)
    setHop(hopSlot, field: 4, value: source.low)
    setHop(hopSlot, field: 5, value: flags(of: source))
    setHop(hopSlot, field: 6, value: now + holdNs)
    setHop(hopSlot, field: 7, value: 0)
    setHop(hopSlot, field: 8, value: 0)
    setHop(hopSlot, field: 9, value: 0)
    appendOrder(hopSlot)
    copy(packet, into: slot)
    setPacket(slot, field: 1, value: UInt64(packet.count))
    setPacket(slot, field: 2, value: UInt64(offloads))
    setPacket(slot, field: 3, value: UInt64(segmentSize))
    appendPacket(slot, to: hopSlot)
    return .queued
  }

  /// Transmit or hold one IP packet.
  public func output<R: EthernetLinkRuntimes>(
    _ packet: PacketBytes, offloads: UInt32 = 0, segmentSize: UInt32 = 0, at now: UInt64,
    runtimes: inout R, emit: (EthernetTransmitView) -> Bool
  ) -> EthernetLinkOutput {
    switch resolve(packet, at: now, runtimes: &runtimes, emit: emit) {
    case .malformed:
      words[Self.hwDroppedPackets] &+= 1
      return .malformed
    case .unreachable(let reason):
      words[Self.hwDroppedPackets] &+= 1
      report(packet, reason)
      return .unreachable(reason)
    case .address(let destination):
      return writeFrame(
        packet: packet, destination: destination, offloads: offloads,
        segmentSize: segmentSize, emit: emit) ? .sent : .backpressure
    case .waiting(let hop, let source):
      return self.hold(
        packet, hop: hop, source: source, offloads: offloads,
        segmentSize: segmentSize, at: now)
    }
  }

  private func flush<R: EthernetLinkRuntimes>(
    at now: UInt64, runtimes: inout R, emit: (EthernetTransmitView) -> Bool
  ) {
    var name = words[Self.hwOrderHead]
    while name != 0 {
      let hopSlot = Int(name - 1)
      let nextName = hop(hopSlot, field: 11)
      let hopAddress = hopAddress(hopSlot)
      let source = hopSource(hopSlot)
      guard let runtime = exactRuntime(source, runtimes: runtimes) else {
        removeHop(hopSlot, reporting: false)
        name = nextName
        continue
      }
      if case .resolved(let address) = runtimes.resolveRuntime(
        runtime, hopAddress, at: now, emit: { emitControl($0, emit: emit) })
      {
        while Int(hop(hopSlot, field: 7)) != 0 {
          let packetSlot = Int(hop(hopSlot, field: 7)) - 1
          let sent = writeFrame(
            packet: packetView(packetSlot), destination: address,
            offloads: UInt32(truncatingIfNeeded: packet(packetSlot, field: 2)),
            segmentSize: UInt32(truncatingIfNeeded: packet(packetSlot, field: 3)), emit: emit)
          guard sent else { break }
          _ = removeHeadPacket(of: hopSlot)
        }
        if hop(hopSlot, field: 7) == 0 { removeHop(hopSlot, reporting: false) }
      } else if now >= hop(hopSlot, field: 6) {
        removeHop(hopSlot, reporting: true)
        appendFailed(hopAddress)
      }
      name = nextName
    }
  }

  /// Timer and transmit-ready service. Returns the next deadline, nil
  /// when neither a runtime nor a held next hop has one.
  public func service<R: EthernetLinkRuntimes>(
    at now: UInt64, runtimes: inout R, emit: (EthernetTransmitView) -> Bool
  ) -> UInt64? {
    var next: UInt64?
    var index = 0
    while index < runtimes.runtimeCount {
      if let deadline = runtimes.serviceRuntime(index, at: now, emit: {
        emitControl($0, emit: emit)
      }) {
        next = min(next ?? UInt64.max, deadline)
      }
      index += 1
    }
    flush(at: now, runtimes: &runtimes, emit: emit)
    var name = words[Self.hwOrderHead]
    while name != 0 {
      let slot = Int(name - 1)
      next = min(next ?? UInt64.max, hop(slot, field: 6))
      name = hop(slot, field: 11)
    }
    return next
  }

  /// Confirm neighbor reachability from a transport's forward progress.
  @discardableResult
  public func confirmReachability<R: EthernetLinkRuntimes>(
    source: NetAddress, destination: NetAddress, at now: UInt64, runtimes: inout R
  ) -> Bool {
    guard source.family == destination.family,
      case .neighbor(let next) = hop(
        source: source, destination: destination, at: now, runtimes: &runtimes),
      let runtime = runtimeForSource(source, runtimes: runtimes)
    else { return false }
    return runtimes.confirmRuntime(runtime, next, at: now)
  }
}
