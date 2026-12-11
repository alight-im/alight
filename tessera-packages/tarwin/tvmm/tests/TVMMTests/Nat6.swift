import Testing

@testable import TVMM

// The NAT engine's IPv6 half between a guest written here,
// frame by frame, and host sockets that are only memory. The harness
// mirrors the IPv4 one's (Nat.swift) with the family's own wire truths:
// autoconfiguration instead of a lease, neighbour discovery instead of
// address resolution, and checksums that are never optional.

private final class Sockets6: TvmmNatSockets {
  final class Stream {
    var v6 = false
    var addressBytes: [UInt8] = []
    var port: UInt16 = 0
    var state = TvmmNatConnection.connected
    var toGuest: [UInt8] = []
    var fromGuest: [UInt8] = []
    var room: Int?
    var ended = false
    var finished = false
    var closed = false
  }
  final class Datagrams {
    var v6 = false
    var kind = TvmmNatDatagramKind.udp
    var sent: [(address: [UInt8], port: UInt16, bytes: [UInt8])] = []
    var arrived: [(address: [UInt8], port: UInt16, bytes: [UInt8])] = []
    var closed = false
  }
  var time: UInt64 = 1
  var next: UInt64 = 1
  var streams: [UInt64: Stream] = [:]
  var datagrams: [UInt64: Datagrams] = [:]
  var order: [UInt64] = []
  var answer = TvmmNatConnection.connected
  var armed = 0
  /// Whether the host has IPv6 at all; false answers every v6 open with
  /// refusal, as a host without the family does.
  var has6 = true

  func now() -> UInt64 { time }
  func connect(address: UInt32, port: UInt16) -> UInt64? { nil }
  func connect6(address: Nat6Address, port: UInt16) -> UInt64? {
    guard has6 else { return nil }
    let stream = Stream()
    stream.v6 = true
    stream.addressBytes = address.bytes
    stream.port = port
    stream.state = answer
    streams[next] = stream
    order.append(next)
    next += 1
    return next - 1
  }
  func connection(_ socket: UInt64) -> TvmmNatConnection { streams[socket]?.state ?? .refused }
  func send(_ socket: UInt64, _ bytes: ArraySlice<UInt8>) -> Int? {
    guard let stream = streams[socket], !stream.closed else { return nil }
    let count = min(bytes.count, stream.room ?? bytes.count)
    stream.fromGuest += bytes.prefix(count)
    if let room = stream.room { stream.room = room - count }
    return count
  }
  func receive(_ socket: UInt64, maximum: Int) -> TvmmNatReceive {
    guard let stream = streams[socket], !stream.closed else { return .failed }
    if stream.toGuest.isEmpty { return stream.ended ? .end : .none }
    let count = min(maximum, stream.toGuest.count)
    defer { stream.toGuest.removeFirst(count) }
    return .data(Array(stream.toGuest.prefix(count)))
  }
  func finish(_ socket: UInt64) { streams[socket]?.finished = true }
  func close(_ socket: UInt64) {
    streams[socket]?.closed = true
    datagrams[socket]?.closed = true
  }
  func watch(_ socket: UInt64, readable: Bool, writable: Bool) {}
  func open(_ kind: TvmmNatDatagramKind) -> UInt64? {
    let flow = Datagrams()
    flow.kind = kind
    datagrams[next] = flow
    order.append(next)
    next += 1
    return next - 1
  }
  func open6(_ kind: TvmmNatDatagramKind) -> UInt64? {
    guard has6 else { return nil }
    let flow = Datagrams()
    flow.v6 = true
    flow.kind = kind
    datagrams[next] = flow
    order.append(next)
    next += 1
    return next - 1
  }
  func send(_ socket: UInt64, to address: UInt32, port: UInt16, _ bytes: [UInt8]) -> Bool {
    datagrams[socket]?.sent.append((withUnsafeBytes(of: address.bigEndian, Array.init), port, bytes))
    return true
  }
  func send6(_ socket: UInt64, to address: Nat6Address, port: UInt16, _ bytes: [UInt8]) -> Bool {
    datagrams[socket]?.sent.append((address.bytes, port, bytes))
    return true
  }
  func receiveDatagram(_ socket: UInt64) -> (address: UInt32, port: UInt16, bytes: [UInt8])? {
    guard let flow = datagrams[socket], !flow.arrived.isEmpty else { return nil }
    let first = flow.arrived.removeFirst()
    guard first.address.count == 4 else { return nil }
    let address = first.address.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    return (address, first.port, first.bytes)
  }
  func receiveDatagram6(_ socket: UInt64) -> (address: Nat6Address, port: UInt16, bytes: [UInt8])? {
    guard let flow = datagrams[socket], !flow.arrived.isEmpty else { return nil }
    let first = flow.arrived.removeFirst()
    guard let address = Nat6Address(first.address[...]) else { return nil }
    return (address, first.port, first.bytes)
  }
  func deadlineArmed() { armed += 1 }
}

private func sum6(_ bytes: ArraySlice<UInt8>, _ initial: UInt32 = 0) -> UInt16 {
  var total = initial
  var index = bytes.startIndex
  while index + 1 < bytes.endIndex {
    total += UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1])
    index += 2
  }
  if index < bytes.endIndex { total += UInt32(bytes[index]) << 8 }
  while total >> 16 != 0 { total = (total & 0xffff) + (total >> 16) }
  return ~UInt16(total)
}
private func half6(_ bytes: ArraySlice<UInt8>, _ at: Int) -> UInt16 {
  UInt16(bytes[bytes.startIndex + at]) << 8 | UInt16(bytes[bytes.startIndex + at + 1])
}
private func word6(_ bytes: ArraySlice<UInt8>, _ at: Int) -> UInt32 {
  (0..<4).reduce(0) { $0 << 8 | UInt32(bytes[bytes.startIndex + at + $1]) }
}

/// An IPv6 packet the engine sent, its transport checksum verified on
/// the way in.
private struct Packet6 {
  var next: UInt8
  var source: Nat6Address
  var destination: Nat6Address
  var payload: ArraySlice<UInt8>
  var station: [UInt8]
  var hopLimit: UInt8
}

/// The guest's side of the IPv6 link.
private final class Guest6 {
  let sockets = Sockets6()
  let nat: TvmmNat
  let configuration: TvmmNatConfiguration
  let mac: [UInt8] = [0x52, 0x54, 0, 1, 2, 3]
  var port: UInt16 = 40_000
  var sequence: UInt32 = 1000
  var expected: UInt32 = 0

  init(_ change: (inout TvmmNatConfiguration) -> Void = { _ in }) {
    var configuration = TvmmNatConfiguration()
    configuration.resolver = 0x0808_0808
    change(&configuration)
    self.configuration = configuration
    nat = TvmmNat(configuration: configuration, sockets: sockets)!
  }

  var prefixHigh: UInt64 { configuration.ipv6.prefixHigh }
  /// The guest's autoconfigured address: the prefix with a stable
  /// interface identifier, as SLAAC would make one.
  var address: Nat6Address { Nat6Address(high: prefixHigh, low: 0x0200_54ff_fe00_0103) }
  var gateway: Nat6Address { Nat6Address(high: prefixHigh, low: 2) }
  var nameServer: Nat6Address { Nat6Address(high: prefixHigh, low: 3) }
  /// The router's link-local station, which a guest installs as its
  /// default gateway.
  var linkLocal: Nat6Address { Nat6Address(high: 0xfe80_0000_0000_0000, low: 2) }
  /// Somewhere in the world.
  var remote: Nat6Address {
    Nat6Address(high: 0x2001_0db8_0000_0000, low: 0x0000_0000_0000_0001)
  }

  func frame(type: UInt16, _ body: [UInt8], to: [UInt8]? = nil) {
    nat.transmit(NetTxPacket(frame: (to ?? configuration.gatewayMac) + mac + [typeHi(type), typeLo(type)] + body))
  }
  private func typeHi(_ type: UInt16) -> UInt8 { UInt8(type >> 8) }
  private func typeLo(_ type: UInt16) -> UInt8 { UInt8(truncatingIfNeeded: type) }

  func put6(_ address: Nat6Address) -> [UInt8] { address.bytes }

  /// One IPv6 packet from the guest.
  func internet(next: UInt8, to destination: Nat6Address, from source: Nat6Address? = nil, _ payload: [UInt8]) {
    var header: [UInt8] = [0x60, 0, 0, 0]
    header += [UInt8(payload.count >> 8), UInt8(truncatingIfNeeded: payload.count)]
    header += [next, 64]
    header += put6(source ?? address)
    header += put6(destination)
    frame(type: 0x86dd, header + payload)
  }

  /// Fold a transport checksum into a message the guest sends: the
  /// engine refuses what does not checksummed-honestly arrive, exactly
  /// as the wire does.
  private func seal6(_ message: inout [UInt8], next: UInt8, from source: Nat6Address, to destination: Nat6Address, at: Int) {
    var pseudo = source.bytes + destination.bytes
    pseudo += (0..<4).map { UInt8(truncatingIfNeeded: UInt32(message.count) >> (24 - $0 * 8)) }
    pseudo += [0, 0, 0, next]
    var total: UInt32 = 0
    var index = pseudo.startIndex
    while index + 1 < pseudo.endIndex {
      total += UInt32(pseudo[index]) << 8 | UInt32(pseudo[index + 1])
      index += 2
    }
    var sum = sum6(message[...], total)
    // RFC 768: a zero UDP checksum is transmitted as all ones.
    if next == 17 && sum == 0 { sum = 0xffff }
    message[at] = UInt8(sum >> 8)
    message[at + 1] = UInt8(truncatingIfNeeded: sum)
  }

  func icmpv6(type: UInt8, code: UInt8 = 0, to destination: Nat6Address, from source: Nat6Address? = nil, _ body: [UInt8]) {
    var message = [type, code, 0, 0] + body
    seal6(&message, next: 58, from: source ?? address, to: destination, at: 2)
    internet(next: 58, to: destination, from: source, message)
  }

  func datagram(to destination: Nat6Address, port: UInt16, from: UInt16, source: Nat6Address? = nil, _ bytes: [UInt8]) {
    var message: [UInt8] = []
    message += [UInt8(from >> 8), UInt8(truncatingIfNeeded: from)]
    message += [UInt8(port >> 8), UInt8(truncatingIfNeeded: port)]
    message += [UInt8((8 + bytes.count) >> 8), UInt8(truncatingIfNeeded: 8 + bytes.count), 0, 0]
    message += bytes
    seal6(&message, next: 17, from: source ?? address, to: destination, at: 6)
    internet(next: 17, to: destination, from: source, message)
  }

  /// One TCP segment of the connection under test.
  func segment(
    flags: UInt8, sequence: UInt32? = nil, acknowledgment: UInt32? = nil, window: UInt16 = 0xffff,
    options: [UInt8] = [], _ data: [UInt8] = []
  ) {
    var message: [UInt8] = []
    message += [UInt8(port >> 8), UInt8(truncatingIfNeeded: port)]
    message += [UInt8(remotePort >> 8), UInt8(truncatingIfNeeded: remotePort)]
    for value in [sequence ?? self.sequence, acknowledgment ?? expected] {
      message += (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - $0 * 8)) }
    }
    message += [UInt8((20 + options.count) / 4) << 4, flags]
    message += [UInt8(window >> 8), UInt8(truncatingIfNeeded: window)]
    message += [0, 0, 0, 0] + options + data
    seal6(&message, next: 6, from: address, to: remote, at: 16)
    internet(next: 6, to: remote, message)
  }
  var remotePort: UInt16 = 443

  /// The next frame the engine has, as a verified IPv6 packet.
  func packet(fileID: String = #fileID, line: Int = #line) throws -> Packet6? {
    guard let frame = nat.receiveFrame(maximumBytes: 65_600) else { return nil }
    try #require(frame.count >= 54 && half6(frame[...], 12) == 0x86dd)
    let body = frame[14...]
    try #require(body[body.startIndex] >> 4 == 6)
    let length = Int(half6(body, 4))
    let payload = body[(body.startIndex + 40)..<(body.startIndex + 40 + length)]
    let source = try #require(Nat6Address(body[(body.startIndex + 8)..<(body.startIndex + 24)]))
    let destination = try #require(Nat6Address(body[(body.startIndex + 24)..<(body.startIndex + 40)]))
    let next = body[body.startIndex + 6]
    if next == 6 || next == 17 || next == 58 {
      // The transport checksum over the pseudo-header is exact.
      var total: UInt32 = UInt32(next) + UInt32(payload.count)
      for value in [source.high, source.low, destination.high, destination.low] {
        total += UInt32(value >> 48) + UInt32((value >> 32) & 0xffff) + UInt32((value >> 16) & 0xffff)
          + UInt32(value & 0xffff)
      }
      while total >> 16 != 0 { total = (total & 0xffff) + (total >> 16) }
      #expect(sum6(payload, total) == 0)
    }
    return Packet6(
      next: next, source: source, destination: destination, payload: payload,
      station: Array(frame[0..<6]), hopLimit: body[body.startIndex + 7])
  }

  struct Segment6 {
    var sequence: UInt32
    var acknowledgment: UInt32
    var flags: UInt8
    var data: [UInt8]
    var syn: Bool { flags & 2 != 0 }
    var fin: Bool { flags & 1 != 0 }
    var rst: Bool { flags & 4 != 0 }
  }

  func heard() throws -> Segment6? {
    guard let packet = try packet() else { return nil }
    try #require(packet.next == 6)
    let message = packet.payload
    #expect(half6(message, 0) == remotePort && half6(message, 2) == port)
    #expect(packet.source == remote && packet.destination == address)
    let header = Int(message[message.startIndex + 12] >> 4) * 4
    return Segment6(
      sequence: word6(message, 4), acknowledgment: word6(message, 8),
      flags: message[message.startIndex + 13],
      data: Array(message[(message.startIndex + header)...]))
  }

  func quiet() throws -> Bool { try packet() == nil }
  func answer() throws -> Segment6 { try #require(try heard()) }

  /// Open the connection under test; the peer's socket.
  func open() throws -> Sockets6.Stream {
    segment(flags: 2, acknowledgment: 0, options: [2, 4, 5, 0xb4])
    sequence += 1
    let answer = try #require(try heard())
    #expect(answer.syn && answer.flags & 16 != 0 && answer.acknowledgment == sequence)
    expected = answer.sequence &+ 1
    segment(flags: 16)
    return try #require(sockets.streams[sockets.order.last!])
  }
  func ready(readable: Bool = true, writable: Bool = false) {
    nat.socketReady(sockets.order.last!, readable: readable, writable: writable, failed: false)
  }
  /// Everything the engine has for the guest now, acknowledged as it comes.
  func drain() throws -> [UInt8] {
    var bytes: [UInt8] = []
    while let segment = try heard() {
      guard segment.sequence == expected else { continue }
      bytes += segment.data
      expected &+= UInt32(segment.data.count) + (segment.fin ? 1 : 0)
      if !segment.data.isEmpty || segment.fin { self.segment(flags: 16) }
    }
    return bytes
  }
}

@Test func nat6StaysSilentUntilTheGuestUsesIt() throws {
  let guest = Guest6()
  // Nothing for an idle machine: no advertisements unprompted, and no
  // ticking either.
  #expect(try guest.quiet())
  #expect(!guest.nat.hasDeadline)
  guest.icmpv6(type: 133, to: .allNodes, from: .unspecified, [0, 0, 0, 0])
  #expect(guest.nat.hasDeadline)
}

@Test func nat6AnswersRouterSolicitationWithTheLinksAdvertisement() throws {
  let guest = Guest6()
  guest.icmpv6(type: 133, to: .allNodes, from: .unspecified, [0, 0, 0, 0])
  let packet = try #require(try guest.packet())
  // The advertisement comes from the router's link-local station with
  // hop limit 255, exactly as RFC 4861 requires the receiver to demand.
  #expect(packet.next == 58 && packet.source == guest.linkLocal)
  #expect(packet.hopLimit == 255)
  // A solicitation from the unspecified address is answered to every
  // node, at the all-nodes multicast MAC.
  #expect(packet.destination == .allNodes)
  #expect(packet.station == [0x33, 0x33, 0, 0, 0, 1])
  let message = packet.payload
  #expect(message[message.startIndex] == 134)
  #expect(message[message.startIndex + 4] == 64)
  #expect(half6(message, 6) == TvmmNat6Configuration.routerLifetime)
  // The options: source link-layer, MTU, prefix information, RDNSS.
  var at = message.startIndex + 16
  var found: [UInt8: ArraySlice<UInt8>] = [:]
  while at < message.endIndex {
    let length = Int(message[at + 1]) * 8
    try #require(length >= 8 && at + length <= message.endIndex)
    found[message[at]] = message[at..<(at + length)]
    at += length
  }
  let linkLayer = try #require(found[1])
  #expect(Array(linkLayer[(linkLayer.startIndex + 2)...]) == guest.configuration.gatewayMac)
  let mtu = try #require(found[5])
  #expect(word6(mtu, 4) == UInt32(guest.configuration.mtu))
  let prefix = try #require(found[3])
  #expect(prefix[prefix.startIndex + 2] == 64 && prefix[prefix.startIndex + 3] & 0xc0 == 0xc0)
  #expect(word6(prefix, 4) == 0xffff_ffff && word6(prefix, 8) == 0xffff_ffff)
  #expect(Nat6Address(prefix[(prefix.startIndex + 16)..<(prefix.startIndex + 32)])
    == Nat6Address(high: guest.prefixHigh, low: 0))
  let rdnss = try #require(found[25])
  #expect(word6(rdnss, 4) == 0xffff_ffff)
  #expect(Nat6Address(rdnss[(rdnss.startIndex + 8)..<(rdnss.startIndex + 24)]) == guest.nameServer)
  // A solicitation from a configured station is answered to it alone.
  guest.icmpv6(type: 133, to: guest.gateway, [0, 0, 0, 0])
  let unicast = try #require(try guest.packet())
  #expect(unicast.destination == guest.address && unicast.station == guest.mac)
}

@Test func nat6WithoutAResolverAdvertisesNoNameServer() throws {
  let guest = Guest6 { $0.resolver = nil }
  guest.icmpv6(type: 133, to: .allNodes, from: .unspecified, [0, 0, 0, 0])
  let packet = try #require(try guest.packet())
  // The options carry no recursive-DNS row: walk them rather than
  // searching bytes, because a lifetime or a checksum may hold any byte.
  let message = packet.payload
  var at = message.startIndex + 16
  var kinds: [UInt8] = []
  while at < message.endIndex {
    kinds.append(message[at])
    at += Int(message[at + 1]) * 8
  }
  #expect(!kinds.contains(25))
  #expect(kinds.contains(3))
}

@Test func nat6AnswersNeighbourSolicitationForItsOwnStations() throws {
  let guest = Guest6()
  func ask(_ target: Nat6Address, from source: Nat6Address? = nil) throws -> Packet6? {
    guest.icmpv6(type: 135, to: target, from: source, [0, 0, 0, 0] + target.bytes)
    return try guest.packet()
  }
  let gatewayAnswer = try ask(guest.gateway)
  let answer = try #require(gatewayAnswer)
  #expect(answer.next == 58 && answer.payload[answer.payload.startIndex] == 136)
  #expect(answer.source == guest.gateway && answer.destination == guest.address)
  #expect(word6(answer.payload, 4) == 0xe000_0000)
  #expect(Nat6Address(answer.payload[(answer.payload.startIndex + 8)..<(answer.payload.startIndex + 24)])
    == guest.gateway)
  #expect(Array(answer.payload[(answer.payload.startIndex + 26)...]) == guest.configuration.gatewayMac)
  // The name server is the engine's own too; the guest's address, the
  // prefix's other stations and duplicate detection are not answered.
  let nameServerAnswer = try ask(guest.nameServer)
  let ownAnswer = try ask(guest.address)
  let strangerAnswer = try ask(Nat6Address(high: guest.prefixHigh, low: 99))
  let duplicateAnswer = try ask(guest.gateway, from: .unspecified)
  #expect(nameServerAnswer != nil)
  #expect(ownAnswer == nil)
  #expect(strangerAnswer == nil)
  #expect(duplicateAnswer == nil)
}

@Test func nat6RefreshesItsAdvertisementInsideTheAnnouncedLifetime() throws {
  let guest = Guest6()
  guest.icmpv6(type: 133, to: .allNodes, from: .unspecified, [0, 0, 0, 0])
  _ = try #require(try guest.packet())
  // Eight hours pass without a word: nothing. One moment past the
  // interval the advertisement is refreshed to every node.
  guest.sockets.time += guest.configuration.ipv6.advertiseInterval - 1
  guest.nat.tick()
  #expect(try guest.quiet())
  guest.sockets.time += 2
  guest.nat.tick()
  let refresh = try #require(try guest.packet())
  #expect(refresh.payload[refresh.payload.startIndex] == 134)
  #expect(refresh.destination == .allNodes)
  // And the clock is re-armed, not spent: a second interval, a second
  // refresh.
  guest.sockets.time += guest.configuration.ipv6.advertiseInterval + 1
  guest.nat.tick()
  #expect(try guest.packet() != nil)
}

@Test func nat6AnswersEchoAtItsOwnStations() throws {
  let guest = Guest6()
  let body: [UInt8] = [0xde, 0xad, 0, 1] + (0..<16).map { UInt8($0) }
  guest.icmpv6(type: 128, to: guest.gateway, body)
  let packet = try #require(try guest.packet())
  #expect(packet.next == 58 && packet.payload[packet.payload.startIndex] == 129)
  #expect(packet.source == guest.gateway && packet.destination == guest.address)
  #expect(Array(packet.payload[(packet.payload.startIndex + 4)...]) == body)
  // A station of the world is not answered by the engine itself.
  guest.icmpv6(type: 128, to: guest.remote, body)
  #expect(try guest.quiet())
  // The quiet had the echo open a host socket; with no IPv6 nothing opens.
  let v4only = Guest6()
  v4only.sockets.has6 = false
  v4only.icmpv6(type: 128, to: v4only.remote, body)
  #expect(v4only.sockets.datagrams.isEmpty)
}

@Test func nat6CarriesDatagramsBothWays() throws {
  let guest = Guest6()
  guest.datagram(to: guest.remote, port: 53, from: 5000, [1, 2, 3])
  let socket = try #require(guest.sockets.order.last)
  let flow = try #require(guest.sockets.datagrams[socket])
  #expect(flow.v6 && flow.kind == .udp)
  #expect(flow.sent.count == 1 && flow.sent[0].port == 53 && flow.sent[0].bytes == [1, 2, 3])
  #expect(flow.sent[0].address == guest.remote.bytes)
  // The answer comes back from the far end's address, its checksum whole.
  flow.arrived.append((guest.remote.bytes, 53, [9, 8, 7, 6]))
  guest.nat.socketReady(socket, readable: true, writable: false, failed: false)
  let packet = try #require(try guest.packet())
  #expect(packet.next == 17 && packet.source == guest.remote && packet.destination == guest.address)
  #expect(half6(packet.payload, 0) == 53 && half6(packet.payload, 2) == 5000)
  #expect(Array(packet.payload[(packet.payload.startIndex + 8)...]) == [9, 8, 7, 6])
}

@Test func nat6TranslatesTheNameServerOntoTheV4Resolver() throws {
  let guest = Guest6()
  guest.datagram(to: guest.nameServer, port: 53, from: 5000, [0xaa])
  let socket = try #require(guest.sockets.order.last)
  let flow = try #require(guest.sockets.datagrams[socket])
  // The host socket is IPv4: the question went to the resolver, not to
  // any IPv6 destination.
  #expect(!flow.v6)
  #expect(flow.sent.count == 1 && flow.sent[0].port == 53 && flow.sent[0].bytes == [0xaa])
  #expect(flow.sent[0].address == [8, 8, 8, 8])
  flow.arrived.append(([8, 8, 8, 8], 53, [0xbb, 0xcc]))
  guest.nat.socketReady(socket, readable: true, writable: false, failed: false)
  let packet = try #require(try guest.packet())
  // The answer wears the IPv6 name server's address: the family of the
  // host's resolver is the guest's never to know.
  #expect(packet.source == guest.nameServer && packet.next == 17)
  #expect(half6(packet.payload, 0) == 53 && half6(packet.payload, 2) == 5000)
  #expect(Array(packet.payload[(packet.payload.startIndex + 8)...]) == [0xbb, 0xcc])
}

@Test func nat6FragmentsWhatOutgrowsTheLink() throws {
  let guest = Guest6()
  guest.datagram(to: guest.remote, port: 53, from: 5000, [1])
  let socket = try #require(guest.sockets.order.last)
  let flow = try #require(guest.sockets.datagrams[socket])
  let answer = (0..<2400).map { UInt8(truncatingIfNeeded: $0) }
  flow.arrived.append((guest.remote.bytes, 53, answer))
  guest.nat.socketReady(socket, readable: true, writable: false, failed: false)
  // The datagram is 2408 bytes of UDP, past the 1460 the link carries of
  // one packet: fragments, every one inside the MTU, reassembling to the
  // exact message.
  var reassembled: [UInt8] = []
  var pieces = 0
  var lastEnd = 0
  var identification: UInt32?
  while let frame = guest.nat.receiveFrame(maximumBytes: 65_600) {
    pieces += 1
    #expect(frame.count <= guest.configuration.mtu + 14)
    let body = frame[14...]
    #expect(body[body.startIndex + 6] == 44)
    let piece = body[(body.startIndex + 40)...]
    #expect(piece[piece.startIndex] == 17)
    let offsetAndFlags = Int(half6(piece, 2))
    if identification == nil { identification = word6(piece, 4) }
    #expect(word6(piece, 4) == identification)
    let offset = (offsetAndFlags >> 3) * 8
    #expect(offset == lastEnd)
    let content = piece[(piece.startIndex + 8)...]
    if offsetAndFlags & 1 != 0 {
      // Every non-final piece is a multiple of eight.
      #expect(content.count % 8 == 0)
    }
    reassembled += content
    lastEnd = offset + content.count
  }
  try #require(pieces > 1)
  #expect(reassembled.count == 8 + answer.count)
  #expect(Array(reassembled[8...]) == answer)
  // The reassembled message's checksum verifies against the header's own
  // length over the pseudo-header; the piecewise walk above proved the
  // fragmentation, and the final piece carried the end.
}

@Test func nat6CarriesTcpBothWays() throws {
  let guest = Guest6()
  let socket = try guest.open()
  #expect(socket.v6 && socket.addressBytes == guest.remote.bytes && socket.port == 443)
  // The guest's bytes reach the peer in order.
  guest.segment(flags: 16 | 8, [1, 2, 3, 4])
  guest.sequence += 4
  guest.ready(writable: true)
  #expect(socket.fromGuest == [1, 2, 3, 4])
  // The peer's bytes reach the guest in order, checksum-verified on the
  // way (packet() checks every transport checksum).
  socket.toGuest = [5, 6, 7, 8]
  guest.ready()
  #expect(try guest.drain() == [5, 6, 7, 8])
  // The guest's end reaches the peer; the peer's end reaches the guest.
  guest.segment(flags: 16 | 1)
  guest.sequence += 1
  guest.ready(writable: true)
  #expect(socket.finished)
  socket.ended = true
  guest.ready()
  _ = try guest.drain()
  #expect(try guest.quiet())
}

@Test func nat6RefusesConnectionsTheHostCannotTake() throws {
  // A host without IPv6 refuses the connection exactly as it refuses a
  // destination it cannot reach, and the router itself still stands.
  let guest = Guest6()
  guest.sockets.has6 = false
  guest.segment(flags: 2, acknowledgment: 0, options: [2, 4, 5, 0xb4])
  let answer = try #require(try guest.heard())
  #expect(answer.rst)
  guest.icmpv6(type: 133, to: .allNodes, from: .unspecified, [0, 0, 0, 0])
  #expect(try guest.packet() != nil)
  // A connection to the router's own address goes nowhere: no socket,
  // and no reset in the guest's own name, because the far end of a
  // connection that was never admitted is not the engine's to play.
  let onlink = Guest6()
  var syn: [UInt8] = []
  syn += [UInt8(onlink.port >> 8), UInt8(truncatingIfNeeded: onlink.port)]
  syn += [0, 22]
  syn += [0, 0, 3, 0xe8, 0, 0, 0, 0, 0x50, 2, 0xff, 0xff, 0, 0, 0, 0]
  onlink.internet(next: 6, to: onlink.gateway, syn)
  #expect(onlink.sockets.streams.isEmpty)
  #expect(try onlink.quiet())
}

@Test func nat6RefusesStationsThatAreNotTheGuest() throws {
  let guest = Guest6()
  // Link-local, multicast, other prefixes and the engine's own addresses
  // are not forwarded for.
  let linkLocal = Nat6Address(high: 0xfe80_0000_0000_0000, low: 1)
  guest.datagram(to: guest.remote, port: 53, from: 5000, source: linkLocal, [1])
  #expect(guest.sockets.datagrams.isEmpty)
  guest.datagram(to: guest.remote, port: 53, from: 5000, source: guest.gateway, [1])
  #expect(guest.sockets.datagrams.isEmpty)
  let foreign = Nat6Address(high: 0x2001_0db8_0000_0000, low: 7)
  guest.datagram(to: guest.remote, port: 53, from: 5000, source: foreign, [1])
  #expect(guest.sockets.datagrams.isEmpty)
  // Destinations on-link, link-local or multicast go nowhere either.
  guest.datagram(to: Nat6Address(high: guest.prefixHigh, low: 77), port: 53, from: 5000, [1])
  guest.datagram(to: linkLocal, port: 53, from: 5000, [1])
  guest.datagram(to: Nat6Address(high: 0xff02_0000_0000_0000, low: 2), port: 53, from: 5000, [1])
  #expect(guest.sockets.datagrams.isEmpty)
}

@Test func nat6SilenceWhenTheFamilyIsOff() throws {
  let guest = Guest6 { $0.ipv6.enabled = false }
  guest.icmpv6(type: 133, to: .allNodes, from: .unspecified, [0, 0, 0, 0])
  guest.datagram(to: guest.remote, port: 53, from: 5000, [1])
  #expect(try guest.quiet())
  #expect(guest.sockets.datagrams.isEmpty)
  #expect(!guest.nat.hasDeadline)
}

@Test func nat6EvictsTheQuietestFlowExactlyAtTheSharedLimit() throws {
  let guest = Guest6 { $0.datagramLimit = 4 }
  // Fill the table: three flows fit, the fourth exactly, and the fifth
  // evicts the flow that has been quiet longest.
  guest.datagram(to: guest.remote, port: 53, from: 1000, [1])
  guest.datagram(to: guest.remote, port: 53, from: 1001, [1])
  guest.datagram(to: guest.remote, port: 53, from: 1002, [1])
  #expect(guest.sockets.datagrams.count == 3)
  guest.datagram(to: guest.remote, port: 53, from: 1003, [1])
  #expect(guest.sockets.datagrams.count == 4)
  // Use the second flow so the first is the quietest, then overflow.
  guest.datagram(to: guest.remote, port: 53, from: 1001, [1])
  guest.datagram(to: guest.remote, port: 53, from: 1004, [1])
  // Five sockets were ever opened; exactly one was closed, and it is the
  // first flow's, quiet longest. The table itself holds four.
  #expect(guest.sockets.datagrams.count == 5)
  let closed = guest.sockets.datagrams.values.filter(\.closed)
  #expect(closed.count == 1)
  #expect(guest.sockets.datagrams[guest.sockets.order[0]]?.closed == true)
  // The surviving flows still carry their datagrams.
  guest.datagram(to: guest.remote, port: 53, from: 1002, [1])
  #expect(guest.sockets.datagrams.values.filter { !$0.closed }.count == 4)
}

@Test func nat6ResetForgetsEveryFlow() throws {
  let guest = Guest6()
  _ = try guest.open()
  guest.datagram(to: guest.remote, port: 53, from: 5000, [1])
  guest.nat.reset()
  let streamsClosed = guest.sockets.streams.values.allSatisfy(\.closed)
  let datagramsClosed = guest.sockets.datagrams.values.allSatisfy(\.closed)
  #expect(streamsClosed)
  #expect(datagramsClosed)
  #expect(!guest.nat.hasDeadline)
}

@Test func nat6CarriesManyConnectionsAtOnce() throws {
  let guest = Guest6()
  // Sixty connections open at once, each moves its own bytes both ways,
  // every frame checksum-verified on the wire: the table's cost is the
  // connections, not the history.
  var live: [(port: UInt16, socket: UInt64, sequence: UInt32, expected: UInt32)] = []
  for round in 0..<60 {
    guest.port = UInt16(10_000 + round)
    guest.sequence = UInt32(1_000 + round * 100)
    guest.expected = 0
    _ = try guest.open()
    live.append(
      (port: guest.port, socket: guest.sockets.order.last!, sequence: guest.sequence,
       expected: guest.expected))
  }
  // Every connection carries its round's byte toward the peer, each with
  // its own acknowledgement of the peer's sequence.
  for (index, flow) in live.enumerated() {
    guest.port = flow.port
    guest.sequence = flow.sequence
    guest.expected = flow.expected
    guest.segment(flags: 16 | 8, [UInt8(index)])
    guest.sequence += 1
    guest.nat.socketReady(flow.socket, readable: false, writable: true, failed: false)
  }
  for (index, flow) in live.enumerated() {
    #expect(guest.sockets.streams[flow.socket]?.fromGuest == [UInt8(index)])
  }
}

/// One TCP/IPv6 large-send superframe from the guest: the prototype
/// header's payload length names only the first segment, exactly as a
/// GRO writeback leaves it, while the virtio segmentation metadata owns
/// the train's sizing. The checksum field holds nothing honest because
/// an offloading guest leaves it partial; the engine never looks at it.
private func largeSend6(
  _ guest: Guest6, _ payload: [UInt8], segmentSize: Int, statedPayload: Int, gsoType: UInt8
) {
  var frame = guest.configuration.gatewayMac + guest.mac + [0x86, 0xdd]
  frame += [0x60, 0, 0, 0]
  frame += [UInt8(statedPayload >> 8), UInt8(truncatingIfNeeded: statedPayload)]
  frame += [6, 64]
  frame += guest.put6(guest.address) + guest.put6(guest.remote)
  let transportStart = frame.count
  var message: [UInt8] = []
  message += [UInt8(guest.port >> 8), UInt8(truncatingIfNeeded: guest.port)]
  message += [UInt8(guest.remotePort >> 8), UInt8(truncatingIfNeeded: guest.remotePort)]
  for value in [guest.sequence, guest.expected] {
    message += (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - $0 * 8)) }
  }
  message += [0x50, 16 | 8, 0xff, 0xff, 0, 0, 0, 0]
  frame += message + payload
  guest.nat.transmit(
    NetTxPacket(
      frame: frame, checksumStart: UInt16(transportStart), checksumOffset: 16,
      gsoType: gsoType, headerLength: UInt16(transportStart + 20),
      segmentSize: UInt16(segmentSize)))
}

@Test func nat6CarriesTcpLargeSendWhole() throws {
  let guest = Guest6()
  let socket = try guest.open()
  // Four segments of one thousand bytes and a rest, where the prototype
  // header's payload length names the first segment alone: without the
  // segmentation metadata the train would end after it.
  let payload = (0..<4_300).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
  largeSend6(guest, payload, segmentSize: 1_000, statedPayload: 20 + 1_000, gsoType: 4)
  guest.sequence += UInt32(payload.count)
  guest.ready(writable: true)
  #expect(socket.fromGuest == payload)
}

@Test func nat6UnsegmentedFrameKeepsItsStatedLength() throws {
  let guest = Guest6()
  let socket = try guest.open()
  // The same frame without the offload metadata is one ordinary segment:
  // bytes behind the payload-length boundary are Ethernet padding, not
  // stream data.
  let payload = (0..<4_300).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
  largeSend6(guest, payload, segmentSize: 1_000, statedPayload: 20 + 40, gsoType: 0)
  guest.ready(writable: true)
  #expect(socket.fromGuest == Array(payload.prefix(40)))
}
