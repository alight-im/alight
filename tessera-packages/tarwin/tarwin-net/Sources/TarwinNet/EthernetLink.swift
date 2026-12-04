import TarwinNetWire

/// One frame for an Ethernet interface's transmit ring. `bytes` is the
/// whole frame. When `offloads` carries the VLAN bit the device inserts
/// `vlanTag`; otherwise any tag is already in `bytes`.
public struct LinkFrame: Equatable {
  public let bytes: [UInt8]
  public let offloads: UInt32, segmentSize: UInt32
  public let vlanTag: UInt16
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

public enum LinkInput: Equatable {
  /// An IP packet for the network worker, with link framing and any frame
  /// padding removed.
  case packet([UInt8])
  /// Address resolution or router discovery consumed the frame.
  case consumed
  case dropped(LinkDrop)
}

public enum LinkUnreachable: Equatable {
  /// No on-link prefix covers the destination and there is no router.
  case noRoute
  /// The next hop did not answer address resolution.
  case neighbor
}

public enum LinkOutput: Equatable {
  /// The frame was handed to `emit`.
  case sent
  /// The link holds the packet until the next hop's address is known.
  case queued
  /// `emit` refused, or the held-packet budget is spent. The caller still
  /// owns the packet.
  case backpressure
  case unreachable(LinkUnreachable)
  /// Not an IPv4 or IPv6 packet.
  case malformed
}

/// One scatter/gather IP packet after Ethernet next-hop resolution. The
/// vectors are the packet's original DMA vectors (IP header first); `header`
/// is the contiguous Ethernet header the driver transmits ahead of them.
/// `offloads`, `segmentSize` and `vlanTag` are the exact ring metadata: when
/// the VLAN bit is set the device inserts `vlanTag`; otherwise any tag is
/// already inside `header`.
public struct LinkScatterFrame: Equatable {
  public let header: [UInt8]
  public let vectors: [NetDmaVector]
  public let offloads: UInt32, segmentSize: UInt32
  public let vlanTag: UInt16

  public init(
    header: [UInt8], vectors: [NetDmaVector], offloads: UInt32, segmentSize: UInt32,
    vlanTag: UInt16
  ) {
    self.header = header
    self.vectors = vectors
    self.offloads = offloads
    self.segmentSize = segmentSize
    self.vlanTag = vlanTag
  }
}

public enum LinkHeader: Equatable {
  /// The bytes that precede the IP packet on the wire, and the tag for the
  /// device to insert (meaningful when `hardwareTag` is true).
  case header([UInt8], vlanTag: UInt16, hardwareTag: Bool)
  /// Address resolution is in flight; ask again later.
  case waiting
  case unreachable(LinkUnreachable)
  case malformed
}

/// The Ethernet layer of one interface (§21.1, §21.4): it sits between the
/// driver's rings, which carry Ethernet frames, and the network worker,
/// which handles IP packets.
///
/// Receive: checks the destination address, removes an 802.1Q tag (from the
/// frame or from the driver's report), gives ARP, neighbor discovery and
/// router advertisements to the address runtimes and hands IPv4 and IPv6
/// packets on without padding.
///
/// Transmit: chooses the next hop (the destination when an on-link prefix
/// covers it, otherwise a router), maps multicast and broadcast
/// destinations directly, resolves unicast next hops through the address
/// runtime of the packet's source, holds a bounded number of packets while
/// resolution is in flight, and adds the header and tag.
///
/// The caller serializes it with the worker. Interfaces that carry IP
/// packets without link framing (cellular, tunnels) do not use it.
public final class EthernetLink {
  public let mac: [UInt8]
  /// VLAN identifier (1...4094) every frame of this link carries; nil for
  /// an untagged link.
  public let vlan: UInt16?
  /// 802.1p priority put in transmitted tags.
  public let priority: UInt8
  /// The interface negotiated tag insertion and removal (§21.4).
  public let vlanOffload: Bool

  private var runtimes: [NdRuntime] = []
  private let runtimeLimit: Int

  /// On-link prefixes and default gateways in the allocation-free route
  /// table (NET-090). The hosted link owns the table's words; a kernel
  /// composition sizes and uses the table directly.
  private var routeWords: [UInt64]

  private struct Held {
    let packet: [UInt8]
    let offloads: UInt32, segmentSize: UInt32
  }
  private struct Pending {
    var packets: [Held]
    let source: [UInt8]
    /// Resolution is given up at this time.
    let deadline: UInt64
  }
  /// Packets waiting for a next hop's address, by next hop.
  private var pending: [[UInt8]: Pending] = [:]
  /// Next hops in the order their first packet was held.
  private var pendingOrder: [[UInt8]] = []
  private var heldPackets = 0
  private let heldPerHop: Int, heldLimit: Int, hopLimit: Int
  private let holdNs: UInt64
  /// Next hops given up on since the last `takeUnreachable`.
  private var failed: [[UInt8]] = []
  /// Destination-unreachable messages for packets this link could not
  /// send, since the last `takeErrors`.
  private var errors: [[UInt8]] = []

  public private(set) var droppedFrames: UInt64 = 0
  public private(set) var droppedPackets: UInt64 = 0

  /// `heldPerHop` packets wait per unresolved next hop (RFC 4861 section
  /// 7.2.2 asks for at least one), `heldLimit` in total across `hopLimit`
  /// next hops, each for at most `holdNs`.
  public init?(
    mac: [UInt8], vlan: UInt16? = nil, priority: UInt8 = 0, vlanOffload: Bool = false,
    heldPerHop: Int = 3, heldLimit: Int = 256, hopLimit: Int = 64,
    holdNs: UInt64 = 3_000_000_000, runtimeLimit: Int = 16, prefixLimit: Int = 64,
    routeKey: (UInt64, UInt64) = (0, 0)
  ) {
    guard unicastMac(mac), vlan.map({ (1...4094).contains($0) }) ?? true, priority < 8,
      heldPerHop > 0, heldLimit >= heldPerHop, hopLimit > 0, holdNs > 0, runtimeLimit > 0,
      prefixLimit > 0, vlan != nil || priority == 0
    else { return nil }
    self.mac = mac
    self.vlan = vlan
    self.priority = priority
    self.vlanOffload = vlanOffload
    self.heldPerHop = heldPerHop
    self.heldLimit = heldLimit
    self.hopLimit = hopLimit
    self.holdNs = holdNs
    self.runtimeLimit = runtimeLimit
    guard let routeWords = EthernetRouteTable.storageWords(capacity: prefixLimit).map({
      [UInt64](repeating: 0, count: $0)
    }) else { return nil }
    self.routeWords = routeWords
    let formatted = self.routeWords.withUnsafeMutableBufferPointer {
      EthernetRouteTable(formatting: $0, capacity: prefixLimit, key: routeKey) != nil
    }
    guard formatted else { return nil }
  }

  private func withRoutes<R>(_ body: (EthernetRouteTable) -> R) -> R {
    routeWords.withUnsafeMutableBufferPointer { body(EthernetRouteTable(attaching: $0)!) }
  }

  // MARK: Configuration

  /// Add the address runtime of one assigned address. Its interface must
  /// carry this link's hardware address. The first runtime of a family
  /// resolves for packets whose source has no runtime of its own.
  @discardableResult
  public func attach(_ runtime: NdRuntime) -> Bool {
    guard runtime.interface.mac == mac, runtimes.count < runtimeLimit,
      !runtimes.contains(where: { $0.interface.address == runtime.interface.address })
    else { return false }
    runtimes.append(runtime)
    return true
  }

  /// Remove the runtime of an address that left the interface. Packets
  /// held for resolution from that source are dropped.
  @discardableResult
  public func detach(address: [UInt8]) -> Bool {
    guard let index = runtimes.firstIndex(where: { $0.interface.address == address }) else {
      return false
    }
    runtimes.remove(at: index)
    for hop in pendingOrder where pending[hop]?.source == address { discard(hop) }
    return true
  }

  /// Declare a prefix on-link: its destinations are neighbors. The prefix
  /// must be canonical (host bits clear); duplicate declarations are
  /// reference-counted as before.
  @discardableResult
  public func addOnLink(prefix: [UInt8], length: Int) -> Bool {
    guard let address = NetAddress(prefix) else { return false }
    return withRoutes { $0.add(prefix: address, length: length) }
  }

  @discardableResult
  public func removeOnLink(prefix: [UInt8], length: Int) -> Bool {
    guard let address = NetAddress(prefix) else { return false }
    return withRoutes { $0.remove(prefix: address, length: length) }
  }

  /// Set or clear the router for destinations no on-link prefix covers.
  /// Without one, IPv6 uses the routers its advertisements announced.
  @discardableResult
  public func setGateway(family: IpFamily, _ address: [UInt8]?) -> Bool {
    let inline: NetAddress?
    if let address {
      guard let parsed = NetAddress(address) else { return false }
      inline = parsed
    } else {
      inline = nil
    }
    return withRoutes { $0.setGateway(family: family, inline) }
  }

  // MARK: Receive

  /// The VLAN identifier a received frame belongs to: 0 for an untagged or
  /// priority-tagged frame, nil for a frame no link accepts. An interface
  /// that carries several VLANs gives each frame to the link this names.
  public static func vlanIdentifier(
    ofFrame frame: [UInt8], offloads: UInt32 = 0, vlanTag: UInt16 = 0
  ) -> UInt16? {
    frame.withPacketBytes { bytes in
      ethernetFrameView(bytes, offloads: offloads, vlanTag: vlanTag)
    }?.vlan
  }

  /// One received Ethernet frame, with the driver's offload report.
  /// `emit` transmits answers (ARP replies, neighbor advertisements) and
  /// packets that were waiting for the address this frame supplied.
  public func input(
    _ frame: [UInt8], offloads: UInt32 = 0, vlanTag: UInt16 = 0, at now: UInt64,
    emit: (LinkFrame) -> Bool
  ) -> LinkInput {
    func drop(_ reason: LinkDrop) -> LinkInput {
      droppedFrames &+= 1
      return .dropped(reason)
    }
    guard frame.count >= 14 else { return drop(.malformed) }
    // A group address is accepted here; the IP layer decides membership.
    guard frame[0] & 1 == 1 || frame[0..<6].elementsEqual(mac) else { return drop(.notForUs) }
    let reported = offloads & netFrameOffloadVlan != 0
    if reported, !vlanOffload { return drop(.vlan) }
    guard let parsed = frame.withPacketBytes({ bytes in
      ethernetFrameView(bytes, offloads: offloads, vlanTag: vlanTag)
    }), parsed.vlan == (vlan ?? 0)
    else { return drop(.vlan) }
    var untagged = frame
    if !reported, frame[12] == 0x81, frame[13] == 0 { untagged.removeSubrange(12..<16) }
    // A coalesced train's length fields describe one of its segments, so
    // only an ordinary frame is cut to the length its IP header states.
    let train = offloads & 0xc != 0
    let type = UInt16(untagged[12]) << 8 | UInt16(untagged[13])
    switch type {
    case 0x0806:
      var consumed = false
      for runtime in runtimes where runtime.interface.address.count == 4 {
        if runtime.inputFrame(untagged, at: now, emit: { self.emitControl($0, emit) }) {
          consumed = true
        }
      }
      if consumed { flush(at: now, emit: emit) }
      return .consumed
    case 0x0800:
      guard untagged.count >= 34, untagged[14] >> 4 == 4 else { return drop(.malformed) }
      let total = Int(untagged[16]) << 8 | Int(untagged[17])
      if train { return .packet(Array(untagged[14...])) }
      guard total >= 20, untagged.count >= 14 + total else { return drop(.malformed) }
      return .packet(Array(untagged[14..<14 + total]))
    case 0x86dd:
      guard untagged.count >= 54, untagged[14] >> 4 == 6 else { return drop(.malformed) }
      let total = 40 + (Int(untagged[18]) << 8 | Int(untagged[19]))
      if train { return .packet(Array(untagged[14...])) }
      guard untagged.count >= 14 + total else { return drop(.malformed) }
      if untagged[20] == 58, untagged.count > 54, (133...137).contains(untagged[54]) {
        var consumed = false
        for runtime in runtimes where runtime.interface.address.count == 16 {
          if runtime.inputFrame(untagged, at: now, emit: { self.emitControl($0, emit) }) {
            consumed = true
          }
        }
        if consumed {
          flush(at: now, emit: emit)
          return .consumed
        }
      }
      return .packet(Array(untagged[14..<14 + total]))
    default:
      return drop(.unsupported)
    }
  }

  // MARK: Transmit

  private var tagControl: UInt16 { UInt16(priority) << 13 | (vlan ?? 0) }

  /// Frame an untagged Ethernet frame for the ring: the tag goes into the
  /// bytes, or into the request when the device inserts it.
  private func tagged(_ frame: [UInt8], offloads: UInt32, segmentSize: UInt32) -> LinkFrame {
    guard vlan != nil else {
      return LinkFrame(bytes: frame, offloads: offloads, segmentSize: segmentSize, vlanTag: 0)
    }
    if vlanOffload {
      return LinkFrame(
        bytes: frame, offloads: offloads | netFrameOffloadVlan, segmentSize: segmentSize,
        vlanTag: tagControl)
    }
    var bytes = frame
    bytes.insert(contentsOf: [0x81, 0, UInt8(tagControl >> 8), UInt8(tagControl & 0xff)], at: 12)
    return LinkFrame(bytes: bytes, offloads: offloads, segmentSize: segmentSize, vlanTag: 0)
  }

  private func emitControl(_ frame: [UInt8], _ emit: (LinkFrame) -> Bool) -> Bool {
    emit(tagged(frame, offloads: 0, segmentSize: 0))
  }

  private enum Hop {
    case group([UInt8])
    case neighbor([UInt8])
    case none
  }

  /// Longest on-link prefix covering `address`, as its length.
  private func onLinkLength(_ address: [UInt8]) -> Int? {
    guard let inline = NetAddress(address) else { return nil }
    return withRoutes { $0.onLinkLength(inline) }
  }

  private func hop(source: [UInt8], destination: [UInt8], at now: UInt64) -> Hop {
    let broadcast: [UInt8] = [255, 255, 255, 255, 255, 255]
    if destination.count == 4 {
      if destination == [255, 255, 255, 255] { return .group(broadcast) }
      if destination[0] >> 4 == 14 {
        return .group([1, 0, 0x5e, destination[1] & 0x7f, destination[2], destination[3]])
      }
      if let length = onLinkLength(destination) {
        // The all-ones host of an on-link prefix is its broadcast address.
        if length <= 30 {
          var hostBitsSet = true
          for index in 0..<4 {
            let bit = index * 8
            let hostMask: UInt8 =
              bit >= length ? 0xff : (length - bit < 8 ? UInt8(0xff >> (length - bit)) : 0)
            if destination[index] & hostMask != hostMask { hostBitsSet = false }
          }
          if hostBitsSet { return .group(broadcast) }
        }
        return .neighbor(destination)
      }
      if destination[0] == 169, destination[1] == 254 { return .neighbor(destination) }
      if let gateway = withRoutes({ $0.gateway(.v4) }) { return .neighbor(gateway.bytes) }
      return .none
    }
    if destination[0] == 0xff { return .group(multicastMac(destination)) }
    if destination[0] == 0xfe, destination[1] & 0xc0 == 0x80 { return .neighbor(destination) }
    if onLinkLength(destination) != nil { return .neighbor(destination) }
    if let gateway = withRoutes({ $0.gateway(.v6) }) { return .neighbor(gateway.bytes) }
    for runtime in runtimes where runtime.interface.address.count == 16 {
      if let router = runtime.defaultRouters(at: now).first { return .neighbor(router) }
    }
    return .none
  }

  private func runtime(forSource source: [UInt8]) -> NdRuntime? {
    var first: NdRuntime?
    for runtime in runtimes where runtime.interface.address.count == source.count {
      if runtime.interface.address == source { return runtime }
      if first == nil { first = runtime }
    }
    return first
  }

  /// Source and destination of an IP packet, from its fixed header.
  private static func addresses(_ packet: UnsafeRawBufferPointer) -> (
    source: [UInt8], destination: [UInt8]
  )? {
    guard packet.count >= 20 else { return nil }
    switch packet[0] >> 4 {
    case 4:
      return (Array(packet[12..<16]), Array(packet[16..<20]))
    case 6:
      guard packet.count >= 40 else { return nil }
      return (Array(packet[8..<24]), Array(packet[24..<40]))
    default:
      return nil
    }
  }

  private enum Resolution {
    case address([UInt8])
    case waiting(hop: [UInt8], source: [UInt8])
    case unreachable(LinkUnreachable)
    case malformed
  }

  private func resolve(
    _ packet: UnsafeRawBufferPointer, at now: UInt64, emit: (LinkFrame) -> Bool
  ) -> Resolution {
    guard let (source, destination) = Self.addresses(packet) else { return .malformed }
    switch hop(source: source, destination: destination, at: now) {
    case .group(let address):
      return .address(address)
    case .none:
      return .unreachable(.noRoute)
    case .neighbor(let next):
      guard let runtime = runtime(forSource: source) else { return .unreachable(.noRoute) }
      switch runtime.resolve(next, at: now, emit: { self.emitControl($0, emit) }) {
      case .resolved(let address):
        // Packets already held for this next hop go first.
        if pending[next] != nil {
          return .waiting(hop: next, source: runtime.interface.address)
        }
        return .address(address)
      case .send, .waiting:
        return .waiting(hop: next, source: runtime.interface.address)
      case .unavailable:
        // A resolution this link is already holding packets for is still
        // in flight; the runtime only refused to start another probe.
        if pending[next] != nil {
          return .waiting(hop: next, source: runtime.interface.address)
        }
        return .unreachable(.neighbor)
      }
    }
  }

  private func header(to destination: [UInt8], version: UInt8) -> [UInt8] {
    destination + mac + (version == 4 ? [0x08, 0x00] : [0x86, 0xdd])
  }

  /// The link header for a packet whose payload is transmitted by
  /// reference (§21.2): the caller sends these bytes ahead of the packet's
  /// own vectors. `packet` needs only the IP header. Nothing is held: while
  /// resolution is in flight the caller keeps the packet queued.
  public func header(
    forPacket packet: UnsafeRawBufferPointer, at now: UInt64, emit: (LinkFrame) -> Bool
  ) -> LinkHeader {
    switch resolve(packet, at: now, emit: emit) {
    case .malformed:
      droppedPackets &+= 1
      return .malformed
    case .unreachable(let reason):
      droppedPackets &+= 1
      report(Array(packet), reason)
      return .unreachable(reason)
    case .waiting:
      return .waiting
    case .address(let destination):
      var bytes = header(to: destination, version: packet[0] >> 4)
      guard vlan != nil else { return .header(bytes, vlanTag: 0, hardwareTag: false) }
      if vlanOffload { return .header(bytes, vlanTag: tagControl, hardwareTag: true) }
      bytes.insert(contentsOf: [0x81, 0, UInt8(tagControl >> 8), UInt8(tagControl & 0xff)], at: 12)
      return .header(bytes, vlanTag: 0, hardwareTag: false)
    }
  }

  /// Transmit one IP packet. `offloads` and `segmentSize` are the worker's
  /// request for the frame and pass through unchanged.
  public func output(
    _ packet: [UInt8], offloads: UInt32 = 0, segmentSize: UInt32 = 0, at now: UInt64,
    emit: (LinkFrame) -> Bool
  ) -> LinkOutput {
    let resolution = packet.withUnsafeBytes { resolve($0, at: now, emit: emit) }
    switch resolution {
    case .malformed:
      droppedPackets &+= 1
      return .malformed
    case .unreachable(let reason):
      droppedPackets &+= 1
      report(packet, reason)
      return .unreachable(reason)
    case .address(let destination):
      let frame = header(to: destination, version: packet[0] >> 4) + packet
      return emit(tagged(frame, offloads: offloads, segmentSize: segmentSize))
        ? .sent : .backpressure
    case .waiting(let hop, let source):
      let held = Held(packet: packet, offloads: offloads, segmentSize: segmentSize)
      if var entry = pending[hop] {
        guard heldPackets < heldLimit || entry.packets.count >= heldPerHop else {
          return .backpressure
        }
        if entry.packets.count >= heldPerHop {
          // The newest packets are the ones a reply will still be useful
          // for; the oldest held one gives way.
          entry.packets.removeFirst()
          heldPackets -= 1
          droppedPackets &+= 1
        }
        entry.packets.append(held)
        pending[hop] = entry
      } else {
        guard pending.count < hopLimit, heldPackets < heldLimit, now <= UInt64.max - holdNs
        else { return .backpressure }
        pending[hop] = Pending(packets: [held], source: source, deadline: now + holdNs)
        pendingOrder.append(hop)
      }
      heldPackets += 1
      return .queued
    }
  }

  /// Record the error a router would have sent for `packet`: the
  /// transports learn of a local delivery failure the same way as of a
  /// remote one.
  private func report(_ packet: [UInt8], _ reason: LinkUnreachable) {
    guard errors.count < heldLimit,
      let error = icmpErrorPacket(
        offending: packet, kind: reason == .noRoute ? .networkUnreachable : .hostUnreachable,
        hops: 64)
    else { return }
    errors.append(error)
  }

  private func discard(_ hop: [UInt8], reporting: Bool = false) {
    guard let entry = pending.removeValue(forKey: hop) else { return }
    heldPackets -= entry.packets.count
    droppedPackets &+= UInt64(entry.packets.count)
    if reporting { for held in entry.packets { report(held.packet, .neighbor) } }
    pendingOrder.removeAll { $0 == hop }
  }

  /// Send what was waiting for next hops that are now resolved, and give
  /// up on the ones whose time ran out.
  private func flush(at now: UInt64, emit: (LinkFrame) -> Bool) {
    for hop in pendingOrder {
      guard var entry = pending[hop] else { continue }
      guard let runtime = runtimes.first(where: { $0.interface.address == entry.source }) else {
        discard(hop)
        continue
      }
      if case .resolved(let address) = runtime.resolve(
        hop, at: now, emit: { self.emitControl($0, emit) })
      {
        while let held = entry.packets.first {
          let frame = header(to: address, version: held.packet[0] >> 4) + held.packet
          guard emit(tagged(frame, offloads: held.offloads, segmentSize: held.segmentSize))
          else { break }
          entry.packets.removeFirst()
          heldPackets -= 1
        }
        if entry.packets.isEmpty {
          pending[hop] = nil
          pendingOrder.removeAll { $0 == hop }
        } else {
          // The ring refused: the rest goes out on a later call.
          pending[hop] = entry
        }
      } else if now >= entry.deadline {
        discard(hop, reporting: true)
        if failed.count < hopLimit { failed.append(hop) }
      }
    }
  }

  /// Timer and transmit-ready service: retransmits probes, sends held
  /// packets whose next hop resolved and expires the rest. Returns the next
  /// time it must run, nil when nothing is outstanding. Held packets a full
  /// ring refused have no deadline; call again when the ring has room.
  public func service(at now: UInt64, emit: (LinkFrame) -> Bool) -> UInt64? {
    var next: UInt64?
    for runtime in runtimes {
      if let deadline = runtime.service(at: now, emit: { self.emitControl($0, emit) }) {
        next = min(next ?? .max, deadline)
      }
    }
    flush(at: now, emit: emit)
    for hop in pendingOrder {
      if let deadline = pending[hop]?.deadline { next = min(next ?? .max, deadline) }
    }
    return next
  }

  /// Next hops that did not answer since the last call, for the worker to
  /// report as unreachable to the transports using them.
  public func takeUnreachable() -> [[UInt8]] {
    let out = failed
    failed = []
    return out
  }

  /// Destination-unreachable messages (RFC 1122 section 3.3.1, RFC 4861
  /// section 7.2.2) for packets that had no route or whose next hop never
  /// answered, as IP packets for this interface's worker: delivered like
  /// received packets, they reach the connection or endpoint that sent the
  /// original.
  public func takeErrors() -> [[UInt8]] {
    let out = errors
    errors = []
    return out
  }

  /// Packets currently held for address resolution.
  public var held: Int { heldPackets }

  /// A transport's forward progress to `destination` (an acknowledgment
  /// that advanced) confirms the next hop it goes through (RFC 4861
  /// section 7.3.1).
  @discardableResult
  public func confirmReachability(
    source: [UInt8], destination: [UInt8], at now: UInt64
  ) -> Bool {
    guard source.count == destination.count, source.count == 4 || source.count == 16,
      case .neighbor(let next) = hop(source: source, destination: destination, at: now),
      let runtime = runtime(forSource: source)
    else { return false }
    return runtime.confirmReachability(next, at: now)
  }
}
