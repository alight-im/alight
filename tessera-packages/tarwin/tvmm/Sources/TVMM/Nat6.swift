// The IPv6 half of the network a NAT attachment gives a guest (Tarwin
// §24.3, "NAT by default"): the same private link as the
// IPv4 engine, with this engine as its only router. The guest
// autoconfigures in the link's unique-local /64 from the router
// advertisements it solicits, resolves the router and the name server by
// neighbour discovery, and reaches the world through the host's IPv6
// sockets. The advertised name server is translated onto the host's IPv4
// resolver, so a guest needs no IPv6 DNS of its own and the host needs no
// IPv6 connectivity for name resolution alone.
//
// What the IPv4 half says of itself holds here: the engine is the guest's
// peer for TCP, bytes are held and never frames, memory per connection is
// bounded, and nothing is dropped between the guest and the host. IPv6
// differences are honest ones: the router never fragments in transit but
// fragments what it generates when a datagram outgrows the link, and
// transport checksums are mandatory at every layer.
//
// Everything runs on the machine lane. The host's IPv6 sockets are the
// `TvmmNatSockets` extension methods below, which a host without IPv6
// answers with refusal: the guest's router still stands, and its
// connections are refused exactly as a host without a route refuses them.
//
// The advertisement clock is lazy: the engine asks for ticks only once
// the guest has sent its first IPv6 frame, so a machine whose guest never
// uses the family pays nothing for it.

/// An IPv6 address as two big-endian 64-bit words. The engine keeps no
/// text form: it never prints one and never parses one.
public struct Nat6Address: Hashable, Sendable {
  public var high: UInt64
  public var low: UInt64

  public init(high: UInt64, low: UInt64) {
    self.high = high
    self.low = low
  }

  /// The IPv4 address `value` in the engine's key space. This is not a
  /// v4-mapped IPv6 address and never goes on the wire; it exists so one
  /// key type can name both families, the family flag beside it always
  /// saying which it is.
  init(v4 value: UInt32) {
    high = 0
    low = UInt64(value)
  }

  /// The IPv4 address of a key-space entry made by `init(v4:)`; only the
  /// family flag beside it says whether the entry really is one.
  var low32: UInt32 { UInt32(truncatingIfNeeded: low) }

  /// The address's sixteen bytes in wire order.
  public var bytes: [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(16)
    for shift in [56, 48, 40, 32, 24, 16, 8, 0] as [UInt64] {
      out.append(UInt8(truncatingIfNeeded: high >> shift))
    }
    for shift in [56, 48, 40, 32, 24, 16, 8, 0] as [UInt64] {
      out.append(UInt8(truncatingIfNeeded: low >> shift))
    }
    return out
  }

  /// The address whose sixteen wire-order bytes are `bytes`; nil for any
  /// other count.
  public init?(_ bytes: ArraySlice<UInt8>) {
    guard bytes.count == 16 else { return nil }
    var high: UInt64 = 0
    var low: UInt64 = 0
    for index in 0..<8 { high = high << 8 | UInt64(bytes[bytes.startIndex + index]) }
    for index in 8..<16 { low = low << 8 | UInt64(bytes[bytes.startIndex + index]) }
    self.init(high: high, low: low)
  }

  /// The all-zero address, which a guest uses before it has one.
  static let unspecified = Nat6Address(high: 0, low: 0)
  /// All nodes of the link, where unsolicited router advertisements go.
  static let allNodes = Nat6Address(high: 0xff02_0000_0000_0000, low: 1)

  var isLinkLocal: Bool { high >> 48 == 0xfe80 }
  var isMulticast: Bool { high >> 56 == 0xff }
}

/// The IPv6 half of the link's configuration. Stateless
/// autoconfiguration fixes the prefix at 64 bits; the engine's stations
/// are the second and third addresses of it, matching the IPv4 layout.
public struct TvmmNat6Configuration: Sendable {
  /// Whether the link carries IPv6 at all. With it off the engine is
  /// silent about the family: no advertisements, no answers, no
  /// forwarding.
  public var enabled = true
  /// The high 64 bits of the link's unique-local prefix. The default is
  /// a locally generated ULA in fd00::/8.
  public var prefixHigh: UInt64 = 0xfd52_5554_0000_0000
  /// The router-advertisement refresh interval in nanoseconds. The
  /// interval is well inside the announced router lifetime, so a guest
  /// never ages its default route out while the machine runs.
  public var advertiseInterval: UInt64 = 28_800_000_000_000  // eight hours
  /// The announced router lifetime in seconds: the largest the sixteen
  /// bit field carries, refreshed before it can lapse.
  public static let routerLifetime: UInt16 = 0xffff

  public init() {}

  /// Whether the prefix is one a guest may autoconfigure in: neither
  /// zero, nor link-local, nor multicast.
  var valid: Bool {
    prefixHigh != 0 && prefixHigh >> 56 != 0xff && prefixHigh >> 48 != 0xfe80
  }
}

extension TvmmNatSockets {
  /// Start a TCP connection to an IPv6 destination; nil when the host can
  /// open no more, or has no IPv6. The default is no IPv6: connection
  /// attempts are refused exactly as a host without a route refuses them.
  func connect6(address: Nat6Address, port: UInt16) -> UInt64? { nil }
  /// A socket for IPv6 datagrams to any destination. The default is no
  /// IPv6, so datagrams to the world go unanswered.
  func open6(_ kind: TvmmNatDatagramKind) -> UInt64? { nil }
  func send6(_ socket: UInt64, to address: Nat6Address, port: UInt16, _ bytes: [UInt8]) -> Bool {
    false
  }
  func receiveDatagram6(_ socket: UInt64) -> (address: Nat6Address, port: UInt16, bytes: [UInt8])? {
    nil
  }
}

extension Array where Element == UInt8 {
  mutating func natPut64(_ value: UInt64) {
    natPut32(UInt32(value >> 32))
    natPut32(UInt32(truncatingIfNeeded: value))
  }
  mutating func natPut6(_ address: Nat6Address) {
    natPut64(address.high)
    natPut64(address.low)
  }
}

extension TvmmNat {
  // MARK: IPv6 packet composition

  /// One IPv6 packet as a frame. The payload must fit the link: what does
  /// not is fragmented by `deliver6`, never truncated here.
  func packet6(
    proto: UInt8, source: Nat6Address, destination: Nat6Address, payload: ArraySlice<UInt8>,
    to mac: [UInt8]? = nil, hopLimit: UInt8 = 64
  ) -> [UInt8] {
    var frame = ethernet(0x86dd, to: mac)
    frame.reserveCapacity(14 + 40 + payload.count)
    frame.natPut32(0x6000_0000)
    frame.natPut16(UInt16(payload.count))
    frame += [proto, hopLimit]
    frame.natPut6(source)
    frame.natPut6(destination)
    frame += payload
    return frame
  }

  /// The MAC of a multicast IPv6 destination: 33:33:xx:xx:xx:xx of its
  /// low 32 bits.
  private func multicastMac(_ destination: Nat6Address) -> [UInt8] {
    let low32 = UInt32(truncatingIfNeeded: destination.low)
    return [
      0x33, 0x33, UInt8(low32 >> 24), UInt8(truncatingIfNeeded: low32 >> 16),
      UInt8(truncatingIfNeeded: low32 >> 8), UInt8(truncatingIfNeeded: low32),
    ]
  }

  /// Queue a datagram's packets toward the guest: one, or fragments of
  /// it when it outgrows the link. The engine fragments only what it
  /// generates itself, in the standard form: one fragment header in
  /// every piece, each non-final piece a multiple of eight bytes.
  func deliver6(
    proto: UInt8, source: Nat6Address, destination: Nat6Address, payload: [UInt8],
    multicast: Bool = false, hopLimit: UInt8 = 64
  ) {
    let mac = multicast ? multicastMac(destination) : nil
    if payload.count <= configuration.mtu - 40 {
      queue(
        packet6(
          proto: proto, source: source, destination: destination, payload: payload[...], to: mac,
          hopLimit: hopLimit))
      return
    }
    let room = (configuration.mtu - 40 - 8) & ~7
    guard payload.count <= 65_535, room > 0 else { return }
    identification6 &+= 1
    var offset = 0
    while offset < payload.count {
      let end = min(offset + room, payload.count)
      var piece: [UInt8] = []
      piece.reserveCapacity(8 + (end - offset))
      piece.append(proto)  // the fragmented next header
      piece.append(0)  // reserved
      piece.natPut16(UInt16(offset / 8) << 3 | (end < payload.count ? 1 : 0))
      piece.natPut32(UInt32(truncatingIfNeeded: identification6))
      piece += payload[offset..<end]
      queue(
        packet6(proto: 44, source: source, destination: destination, payload: piece[...], to: mac))
      offset = end
    }
  }

  /// The pseudo-header sum of a transport message between two IPv6
  /// stations: source and destination, then the message length and next
  /// header as 32-bit words.
  func pseudoSum6(_ proto: UInt8, _ source: Nat6Address, _ destination: Nat6Address, _ length: Int)
    -> UInt32
  {
    var sum = UInt64(0)
    for value in [source.high, source.low, destination.high, destination.low] {
      sum +=
        UInt64(value >> 48) + UInt64((value >> 32) & 0xffff) + UInt64((value >> 16) & 0xffff)
        + UInt64(value & 0xffff)
    }
    sum += UInt64(length >> 16) + UInt64(length & 0xffff)
    sum += UInt64(proto)
    while sum > 0xffff_ffff { sum = (sum & 0xffff_ffff) + (sum >> 32) }
    return UInt32(sum)
  }

  /// A transport message with its checksum over the IPv6 pseudo-header
  /// set at `checksumAt`. UDP in IPv6 never sends the zero checksum: a
  /// computed zero goes out as all ones.
  func sealed6(
    _ message: [UInt8], proto: UInt8, source: Nat6Address, destination: Nat6Address,
    checksumAt: Int
  ) -> [UInt8] {
    var message = message
    let sum = natFold(natSum(message[...], pseudoSum6(proto, source, destination, message.count)))
    message.natSet16(checksumAt, proto == 17 && sum == 0 ? 0xffff : sum)
    return message
  }

  /// A transport message whose checksum field holds the sum of the IPv6
  /// pseudo-header alone, for a reader that adds the rest.
  func unsealed6(
    _ message: [UInt8], proto: UInt8, source: Nat6Address, destination: Nat6Address,
    checksumAt: Int
  ) -> [UInt8] {
    var message = message
    message.natSet16(checksumAt, ~natFold(pseudoSum6(proto, source, destination, message.count)))
    return message
  }

  // MARK: From the guest

  /// A frame of ethertype 86dd the guest sent. The payload-length
  /// boundary is authoritative for an ordinary datagram: bytes behind it
  /// are Ethernet padding. A segmented packet is as long as its frame,
  /// whatever its header says: the prototype header's own length field
  /// cannot name the superframe, the segmentation metadata does.
  func internet6(_ body: ArraySlice<UInt8>, segmented: Bool) {
    guard configuration.ipv6.enabled, configuration.ipv6.valid else { return }
    let base = body.startIndex
    guard body.count >= 40, body[base] >> 4 == 6 else { return }
    let stated = Int(natWord16(body, 4))
    let payloadBytes = segmented ? body.count - 40 : stated
    guard payloadBytes <= body.count - 40 else { return }
    guard let source = Nat6Address(body[(base + 8)..<(base + 24)]),
      let destination = Nat6Address(body[(base + 24)..<(base + 40)])
    else { return }
    arm6()
    var next = body[base + 6]
    var transport = base + 40
    let end = base + 40 + payloadBytes
    // Length-encoded extension headers are walked; a fragmented packet's
    // pieces are not put together, so beyond a fragment header nothing of
    // the transport is known.
    var walk = 0
    while next == 0 || next == 43 || next == 60 || next == 51 || next == 135 || next == 139
      || next == 140
    {
      walk += 1
      guard walk <= 8, transport + 2 <= end else { return }
      let following = body[transport]
      let encoded = body[transport + 1]
      let length = next == 51 ? (Int(encoded) + 2) * 4 : (Int(encoded) + 1) * 8
      guard length >= 8, transport + length <= end else { return }
      next = following
      transport += length
    }
    guard next != 44 else { return }
    let payload = body[transport..<end]
    switch next {
    case 6: stream6(source: source, destination: destination, payload)
    case 17: datagram6(source: source, destination: destination, payload)
    case 58: icmp6(source: source, destination: destination, payload)
    default: break
    }
  }

  /// The guest uses IPv6: the advertisement clock starts and the engine
  /// needs ticking until the machine ends or the device is reset.
  private func arm6() {
    guard !ipv6Active else { return }
    ipv6Active = true
    // The advertisement clock runs from the link's first use, not the
    // first tick: a machine ticked rarely still refreshes inside the
    // lifetime its guests believe.
    if nextAdvertisement == 0 {
      nextAdvertisement = sockets.now() + configuration.ipv6.advertiseInterval
    }
    if unacknowledged.isEmpty { sockets.deadlineArmed() }
  }

  /// Whether `source` is a station of the link the engine forwards for:
  /// inside the autoconfiguration prefix and none of the engine's own
  /// addresses.
  func linkStation6(_ source: Nat6Address) -> Bool {
    guard source.high == configuration.ipv6.prefixHigh, !source.isMulticast else { return false }
    return source.low != 0 && source.low != 2 && source.low != 3
  }

  var gateway6: Nat6Address {
    Nat6Address(high: configuration.ipv6.prefixHigh, low: 2)
  }
  /// The router's link-local station. Router advertisements must be
  /// sourced link-local (RFC 4861), because that is the address a guest
  /// installs as its default gateway and neighbour-discovers; the
  /// engine answers discovery for it as one of its own.
  var linkLocal6: Nat6Address {
    Nat6Address(high: 0xfe80_0000_0000_0000, low: 2)
  }
  var nameServer6: Nat6Address {
    Nat6Address(high: configuration.ipv6.prefixHigh, low: 3)
  }

  /// Where a guest's IPv6 destination is on the host's side; nil for one
  /// that is nowhere. The name server's translation is answered before
  /// this question is asked.
  func route6(_ destination: Nat6Address, port: UInt16) -> Nat6Address? {
    if destination == gateway6 || destination == nameServer6 { return nil }
    guard !destination.isMulticast, !destination.isLinkLocal, destination != .unspecified,
      destination.high != configuration.ipv6.prefixHigh
    else { return nil }
    return destination
  }

  // MARK: Neighbour discovery and router advertisements

  /// An ICMPv6 message. Router and neighbour discovery and echo are the
  /// link's own; nothing else ICMPv6 is carried, because ICMPv6 errors
  /// quote stateful flow state the host sockets cannot supply, and a
  /// silence is more honest than a lie.
  private func icmp6(source: Nat6Address, destination: Nat6Address, _ message: ArraySlice<UInt8>) {
    guard message.count >= 4 else { return }
    switch message[message.startIndex] {
    case 133: routerSolicitation(source: source, message)
    case 135: neighbourSolicitation(source: source, message)
    case 128: echo6(source: source, destination: destination, message)
    default: break
    }
  }

  /// A router solicitation: answer with the link's advertisement, to the
  /// asker when it has an address yet and to every node when it does not.
  private func routerSolicitation(source: Nat6Address, _ message: ArraySlice<UInt8>) {
    guard message.count >= 8 else { return }
    advertise(to: source == .unspecified ? nil : source)
  }

  /// Compose and queue the link's router advertisement. It carries the
  /// prefix the guest autoconfigures in, the link's MTU, the engine's
  /// link-layer address and the name server, all with lifetimes that do
  /// not end inside the announced router lifetime.
  func advertise(to station: Nat6Address?) {
    var body: [UInt8] = []
    body += [134, 0, 0, 0]
    body.append(64)  // the hop limit the guest uses for its own packets
    body.append(0)  // neither managed nor other configuration: stateless
    body.natPut16(TvmmNat6Configuration.routerLifetime)
    body.natPut32(0)  // reachable time: the guest's own
    body.natPut32(0)  // retransmission timer: the guest's own
    // Source link-layer address.
    body += [1, 1]
    body += configuration.gatewayMac
    // MTU.
    body += [5, 1, 0, 0]
    body.natPut32(UInt32(configuration.mtu))
    // Prefix information: on-link and autonomous, lifetimes that do not
    // end while the machine runs.
    body += [3, 4, 64, 0xc0]
    body.natPut32(0xffff_ffff)
    body.natPut32(0xffff_ffff)
    body.natPut32(0)
    body.natPut6(Nat6Address(high: configuration.ipv6.prefixHigh, low: 0))
    // Recursive DNS server (RFC 8106): the translation station, with a
    // lifetime as long as the prefix's.
    if configuration.resolver != nil {
      body += [25, 3, 0, 0]
      body.natPut32(0xffff_ffff)
      body.natPut6(nameServer6)
    }
    let destination = station ?? .allNodes
    let sealedMessage = sealed6(
      body, proto: 58, source: linkLocal6, destination: destination, checksumAt: 2)
    // Router advertisements travel with hop limit 255 exactly as RFC
    // 4861 requires the receiver to demand.
    deliver6(
      proto: 58, source: linkLocal6, destination: destination, payload: sealedMessage,
      multicast: station == nil, hopLimit: 255)
  }

  /// A neighbour solicitation for one of the engine's own stations is
  /// answered with the router's link-layer address; anything else is the
  /// guest's own duplicate detection or a station that is not here. A
  /// probe from the unspecified address is duplicate detection, which no
  /// station of this engine's ever collides with.
  private func neighbourSolicitation(source: Nat6Address, _ message: ArraySlice<UInt8>) {
    guard message.count >= 24 else { return }
    let base = message.startIndex
    guard let target = Nat6Address(message[(base + 8)..<(base + 24)]) else { return }
    guard target == gateway6 || target == nameServer6 || target == linkLocal6,
      source != .unspecified
    else { return }
    var body: [UInt8] = []
    body += [136, 0, 0, 0]
    body.natPut32(0xe000_0000)  // router, solicited, override
    body.natPut6(target)
    body += [2, 1]
    body += configuration.gatewayMac
    let sealedMessage = sealed6(body, proto: 58, source: target, destination: source, checksumAt: 2)
    // Neighbour advertisements, like the router's, carry hop limit 255.
    deliver6(proto: 58, source: target, destination: source, payload: sealedMessage, hopLimit: 255)
  }

  // MARK: Echo

  /// An ICMPv6 echo request. To the engine's own stations the reply is
  /// the request turned around; anywhere else it is carried on a host
  /// echo socket exactly as the IPv4 half carries one.
  private func echo6(source: Nat6Address, destination: Nat6Address, _ message: ArraySlice<UInt8>) {
    let base = message.startIndex
    guard message.count >= 8, message[base + 1] == 0, linkStation6(source) else { return }
    if destination == gateway6 || destination == nameServer6 || destination == linkLocal6 {
      var reply = Array(message)
      reply[0] = 129
      reply.natSet16(2, 0)
      reply = sealed6(reply, proto: 58, source: destination, destination: source, checksumAt: 2)
      deliver6(proto: 58, source: destination, destination: source, payload: reply)
      return
    }
    guard let address = route6(destination, port: 0),
      let socket = datagramSocket6(
        DatagramKey6(kind: .echo, address: source, port: natWord16(message, 4), host6: true))
    else { return }
    _ = sockets.send6(socket, to: address, port: 0, Array(message))
  }

  // MARK: Datagrams

  private func datagram6(source: Nat6Address, destination: Nat6Address, _ message: ArraySlice<UInt8>) {
    guard message.count >= 8, Int(natWord16(message, 4)) >= 8,
      Int(natWord16(message, 4)) <= message.count
    else { return }
    let sourcePort = natWord16(message, 0)
    let port = natWord16(message, 2)
    let payload = message[(message.startIndex + 8)..<(message.startIndex + Int(natWord16(message, 4)))]
    guard linkStation6(source), port != 0 else { return }
    // The name server's translation: the question goes to the host's
    // IPv4 resolver on a host IPv4 socket, exactly as the IPv4 guest's
    // own questions do. DNS payload is family-independent.
    if destination == nameServer6, port == Self.namePort {
      guard let resolver = configuration.resolver,
        let socket = datagramSocket6(
          DatagramKey6(kind: .udp, address: source, port: sourcePort, host6: false))
      else { return }
      _ = sockets.send(socket, to: resolver, port: port, Array(payload))
      return
    }
    guard let address = route6(destination, port: port),
      let socket = datagramSocket6(
        DatagramKey6(kind: .udp, address: source, port: sourcePort, host6: true))
    else { return }
    _ = sockets.send6(socket, to: address, port: port, Array(payload))
  }

  /// The socket of a guest IPv6 flow, opened at its first datagram. The
  /// two families share one table limit, so a guest cannot double its
  /// allowance by dual-stacking; a full table gives up the flow that has
  /// been quiet longest, of either family.
  private func datagramSocket6(_ key: DatagramKey6) -> UInt64? {
    if let socket = datagrams6[key] {
      datagramOrder6.touch(key)
      return socket
    }
    if datagramOrder6.count + datagramOrderCount4 >= configuration.datagramLimit {
      if let oldest = datagramOrder6.first {
        closeDatagram6(oldest)
      } else if let oldest = oldestDatagram4 {
        closeDatagram(oldest)
      }
    }
    let opened: UInt64? = key.host6 ? sockets.open6(key.kind) : sockets.open(key.kind)
    guard let socket = opened else { return nil }
    datagrams6[key] = socket
    datagramOfSocket6[socket] = key
    datagramOrder6.touch(key)
    sockets.watch(socket, readable: true, writable: false)
    return socket
  }

  func closeDatagram6(_ key: DatagramKey6) {
    guard let socket = datagrams6.removeValue(forKey: key) else { return }
    datagramOfSocket6.removeValue(forKey: socket)
    datagramOrder6.remove(key)
    sockets.close(socket)
  }

  /// Datagrams on a guest IPv6 flow's socket, answered toward the guest.
  /// IPv6 mandates the transport checksum: what the host gives is sealed
  /// whole, never left partial.
  func datagramsReady6(_ socket: UInt64, _ key: DatagramKey6) {
    for _ in 0..<Self.datagramsPerWake {
      if key.host6 {
        guard let (address, port, bytes) = sockets.receiveDatagram6(socket) else { return }
        datagramOrder6.touch(key)
        switch key.kind {
        case .udp:
          guard bytes.count <= 65_527 else { continue }
          var message: [UInt8] = []
          message.reserveCapacity(8 + bytes.count)
          message.natPut16(port)
          message.natPut16(key.port)
          message.natPut16(UInt16(8 + bytes.count))
          message.natPut16(0)
          message += bytes
          deliver6(
            proto: 17, source: address, destination: key.address,
            payload: sealed6(
              message, proto: 17, source: address, destination: key.address, checksumAt: 6))
        case .echo:
          // An echo reply, under the identifier the guest sent.
          guard bytes.count >= 8, bytes[0] == 129 else { continue }
          var reply = bytes
          reply.natSet16(4, key.port)
          reply.natSet16(2, 0)
          reply = sealed6(reply, proto: 58, source: address, destination: key.address, checksumAt: 2)
          deliver6(proto: 58, source: address, destination: key.address, payload: reply)
        }
      } else {
        // The name-server translation: the resolver's answer comes back
        // from the engine's own IPv6 name-service station, the address
        // the guest asked at.
        guard let (address, port, bytes) = sockets.receiveDatagram(socket) else { return }
        datagramOrder6.touch(key)
        guard key.kind == .udp, bytes.count <= 65_527 else { continue }
        guard address == configuration.resolver, port == Self.namePort else { continue }
        var message: [UInt8] = []
        message.reserveCapacity(8 + bytes.count)
        message.natPut16(port)
        message.natPut16(key.port)
        message.natPut16(UInt16(8 + bytes.count))
        message.natPut16(0)
        message += bytes
        deliver6(
          proto: 17, source: nameServer6, destination: key.address,
          payload: sealed6(
            message, proto: 17, source: nameServer6, destination: key.address, checksumAt: 6))
      }
    }
  }

  // MARK: Streams

  /// A TCP segment of the IPv6 link. The state machine is the IPv4 one
  /// generalized over the family in NatStream.swift; validation of the
  /// guest's station is the family-specific part, done here.
  private func stream6(source: Nat6Address, destination: Nat6Address, _ message: ArraySlice<UInt8>) {
    guard linkStation6(source) else { return }
    stream(source: source, destination: destination, v6: true, message)
  }

  // MARK: The router-advertisement clock

  /// Time passed for the IPv6 link: the advertisement is refreshed well
  /// inside its announced lifetime so a guest never ages its route out.
  func tick6(now: UInt64) {
    guard ipv6Active, configuration.ipv6.enabled, configuration.ipv6.valid else { return }
    guard nextAdvertisement != 0, now >= nextAdvertisement else { return }
    nextAdvertisement = now + configuration.ipv6.advertiseInterval
    advertise(to: nil)
  }
}

/// The key of a guest IPv6 datagram flow. `host6` says which socket
/// family carries it: the name-server translation is a host IPv4 socket
/// even though the guest speaks only IPv6.
struct DatagramKey6: Hashable {
  var kind: TvmmNatDatagramKind
  var address: Nat6Address
  /// The guest's port, or its echo identifier.
  var port: UInt16
  var host6: Bool
}
